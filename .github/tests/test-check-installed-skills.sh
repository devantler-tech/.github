#!/usr/bin/env bash
# Exercise the catalogue entrypoint with local Git history and recorded pull request responses.
set -euo pipefail
root="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
guard="$root/actions/check-installed-skills/check-installed-skills.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
repository="$work/repository"
skills=.agents/skills
imported="$skills/imported"
reference="$imported/references/topics/overview.md"
upstream=example-org/skills-source
updater="botantler-1[bot]"
update_branch=deps/agent-skills-update
cases=0
number=101
# Whether a merge group case has to read its pull request.
lookup=yes

fixture_git() {
  env -i PATH="$PATH" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_ALLOW_PROTOCOL=file \
    git -c core.hooksPath=/dev/null -c init.templateDir= -c commit.gpgsign=false "$@"
}

mkdir -p "$work/bin" "$work/home"
cat >"$work/bin/gh" <<'GH'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' called >>"$GH_FIXTURE_CALLS"
[[ "$#" == 2 && "$1" == api && "$2" == "repos/devantler-tech/fixture/pulls/$GH_FIXTURE_NUMBER" ]] || {
  echo "unexpected gh invocation: $*" >&2
  exit 99
}
if [[ "$GH_FIXTURE_STATUS" != 0 ]]; then
  echo 'fixture pull request read failed' >&2
  exit "$GH_FIXTURE_STATUS"
fi
cat "$GH_FIXTURE_RESPONSE"
GH
chmod +x "$work/bin/gh"

fixture_git init --quiet -b main "$repository"
fixture_git -C "$repository" config user.name 'Installed skills fixture'
fixture_git -C "$repository" config user.email 'fixture@example.invalid'
mkdir -p "$repository/${reference%/*}" "$repository/$skills/local"
cat >"$repository/$imported/SKILL.md" <<EOF_SKILL
---
name: imported
metadata:
  github-repo: $upstream
---
Imported skill instructions.
EOF_SKILL
printf '%s\n' 'Imported nested reference.' >"$repository/$reference"
printf '%s\n' '---' 'name: local' '---' 'Local skill instructions.' >"$repository/$skills/local/SKILL.md"
printf '%s\n' 'Repository documentation.' >"$repository/README.md"
fixture_git -C "$repository" add --all
fixture_git -C "$repository" commit --quiet -m 'Baseline skills'
base="$(fixture_git -C "$repository" rev-parse HEAD)"

new_case() {
  checkout="$work/$1"
  fixture_git -C "$repository" worktree add --quiet --detach "$checkout" "$base"
}

commit_case() {
  fixture_git -C "$checkout" add --all
  fixture_git -C "$checkout" commit --quiet -m "$1"
  fixture_git -C "$checkout" rev-parse HEAD
}

expect_guard() {
  local label="$1" expected="$2" diagnostic="$3" event="$4" head called actual=0
  shift 4
  head="$(fixture_git -C "$checkout" rev-parse HEAD)"
  : >"$work/gh-calls"
  (cd "$checkout" && env -i PATH="$work/bin:$PATH" HOME="$work/home" \
    GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_ALLOW_PROTOCOL=file \
    GITHUB_EVENT_NAME="$event" GITHUB_REPOSITORY=devantler-tech/fixture \
    BASE_REF=main BASE_SHA="$base" HEAD_SHA="$head" \
    HEAD_REF="refs/heads/gh-readonly-queue/main/pr-$number-$base" GH_FIXTURE_NUMBER="$number" \
    PR_ACTOR=developer PR_HEAD_BRANCH=manual-edit PR_SAME_REPOSITORY=true \
    GH_FIXTURE_CALLS="$work/gh-calls" GH_FIXTURE_RESPONSE="$work/pull.json" GH_FIXTURE_STATUS=0 \
    "$@" bash "$guard") >"$work/output" 2>&1 || actual=$?
  if [[ "$actual" != "$expected" ]] || { [[ -n "$diagnostic" ]] && ! grep -qiF "$diagnostic" "$work/output"; }; then
    printf 'FAIL: %s expected exit %s and diagnostic %q, got exit %s\n' "$label" "$expected" "$diagnostic" "$actual" >&2
    cat "$work/output" >&2
    exit 1
  fi
  called=no
  [[ ! -s "$work/gh-calls" ]] || called=yes
  if [[ "$event" == merge_group && "$called" != "$lookup" || "$event" == pull_request && "$called" == yes ]]; then
    printf 'FAIL: %s made an unexpected pull request read or left out a required one\n' "$label" >&2
    exit 1
  fi
  if [[ "$(fixture_git -C "$checkout" rev-parse HEAD)" != "$head" || -n "$(fixture_git -C "$checkout" status --porcelain)" ]]; then
    printf 'FAIL: %s changed the consumer checkout\n' "$label" >&2
    exit 1
  fi
  ((cases += 1))
  printf 'PASS: %s\n' "$label"
}

new_case nested-edit
printf '%s\n' 'Changed reference.' >>"$checkout/$reference"
commit_case 'Edit nested reference' >/dev/null
expect_guard 'imported nested edit names its upstream' 1 "$upstream" pull_request
expect_guard 'first same-repository updater is allowed' 0 '' pull_request PR_ACTOR="$updater" PR_HEAD_BRANCH="$update_branch"
expect_guard 'second same-repository updater is allowed' 0 '' pull_request PR_ACTOR='botantler-2[bot]' PR_HEAD_BRANCH="$update_branch"
expect_guard 'wrong updater actor is refused' 1 "$upstream" pull_request PR_ACTOR="${updater}-lookalike" PR_HEAD_BRANCH="$update_branch"
expect_guard 'wrong updater branch is refused' 1 "$upstream" pull_request PR_ACTOR="$updater" PR_HEAD_BRANCH="${update_branch}-extra"
expect_guard 'fork on the updater branch is refused' 1 "$upstream" pull_request PR_ACTOR="$updater" PR_HEAD_BRANCH="$update_branch" PR_SAME_REPOSITORY=false
expect_guard 'missing base commit cannot exempt an updater' 2 'UNKNOWN' pull_request PR_ACTOR="$updater" PR_HEAD_BRANCH="$update_branch" \
  BASE_SHA=0000000000000000000000000000000000000000

new_case skill-edit
printf '%s\n' 'Changed skill instructions.' >>"$checkout/$imported/SKILL.md"
commit_case 'Edit imported skill' >/dev/null
expect_guard 'imported skill instructions are protected' 1 "$upstream" pull_request

new_case rename
fixture_git -C "$checkout" mv "$reference" "$skills/local/moved-reference.md"
commit_case 'Move imported reference into a local skill' >/dev/null
expect_guard 'rename out of an imported skill is refused' 1 "$upstream" pull_request

new_case remove-provenance
printf '%s\n' '---' 'name: imported' '---' 'Edited instructions with no provenance.' >"$checkout/$imported/SKILL.md"
commit_case 'Edit an imported skill and remove its provenance' >/dev/null
expect_guard 'editing a skill while removing provenance is refused' 1 "$upstream" pull_request

new_case retire
fixture_git -C "$checkout" rm -qr "$imported"
commit_case 'Retire entire skill' >/dev/null
expect_guard 'complete removal is allowed' 0 '' pull_request

new_case install
mkdir "$checkout/$skills/new-import"
sed 's/^name: imported$/name: new-import/' "$checkout/$imported/SKILL.md" >"$checkout/$skills/new-import/SKILL.md"
commit_case 'Install new skill' >/dev/null
expect_guard 'new installation is allowed' 0 '' pull_request

new_case local-edit
printf '%s\n' 'Changed local instructions.' >>"$checkout/$skills/local/SKILL.md"
commit_case 'Edit local skill' >/dev/null
expect_guard 'local skill edit is allowed' 0 '' pull_request

new_case documentation
printf '%s\n' 'Changed repository documentation.' >>"$checkout/README.md"
commit_case 'Edit repository documentation' >/dev/null
expect_guard 'unrelated edit is allowed' 0 '' pull_request

# queued_pull <number> <login> <type> <branch>: the pull request GitHub returns for the merge group.
queued_pull() {
  number="$1"
  jq -n --argjson number "$1" --arg actor "$2" --arg type "$3" --arg branch "$4" '
    {number:$number,user:{login:$actor,type:$type},base:{ref:"main"},
      head:{ref:$branch,repo:{full_name:"devantler-tech/fixture"}}}' >"$work/pull.json"
}

change_pull() {
  jq "$1" "$work/pull.json" >"$work/changed.json"
  mv "$work/changed.json" "$work/pull.json"
}

new_case queue
printf '%s\n' 'Scheduled refresh.' >>"$checkout/$reference"
refresh="$(commit_case 'Squash queued skill refresh')"
queued_pull 101 "$updater" Bot "$update_branch"
expect_guard 'queued updater refresh is allowed without PR event identity' 0 '' merge_group \
  PR_ACTOR='' PR_HEAD_BRANCH='' PR_SAME_REPOSITORY=''

change_pull '.user.login = "botantler-1-lookalike[bot]"'
expect_guard 'queued refresh with the wrong actor is refused' 1 "$upstream" merge_group
queued_pull 101 "$updater" User "$update_branch"
expect_guard 'queued User with the updater login is refused' 1 "$upstream" merge_group
queued_pull 101 "$updater" Bot "${update_branch}-extra"
expect_guard 'queued refresh with the wrong branch is refused' 1 "$upstream" merge_group
queued_pull 101 "$updater" Bot "$update_branch"
change_pull '.head.repo.full_name = "someone/fixture"'
expect_guard 'queued refresh from a fork is refused' 1 "$upstream" merge_group
change_pull '.head.repo = null'
expect_guard 'queued refresh from a deleted fork is refused' 1 "$upstream" merge_group

queued_pull 101 "$updater" Bot "$update_branch"
expect_guard 'a failed pull request read fails closed' 2 'UNKNOWN' merge_group GH_FIXTURE_STATUS=1
change_pull '.number = 102'
expect_guard 'another pull request in the answer fails closed' 2 'UNKNOWN' merge_group GH_FIXTURE_NUMBER=101
queued_pull 101 "$updater" Bot "$update_branch"
change_pull '.base.ref = "release"'
expect_guard 'a pull request for another base branch fails closed' 2 'UNKNOWN' merge_group
queued_pull 101 "$updater" Bot "$update_branch"
change_pull 'del(.user)'
expect_guard 'an answer without an author fails closed' 2 'UNKNOWN' merge_group

lookup=no
expect_guard 'a merge group branch for another base commit fails closed' 2 'UNKNOWN' merge_group \
  HEAD_REF="refs/heads/gh-readonly-queue/main/pr-101-$refresh"
expect_guard 'a branch outside the merge queue fails closed' 2 'UNKNOWN' merge_group HEAD_REF=refs/heads/main
expect_guard 'a missing merge group branch fails closed' 2 'UNKNOWN' merge_group HEAD_REF=
expect_guard 'a merge group branch without a number fails closed' 2 'UNKNOWN' merge_group \
  HEAD_REF="refs/heads/gh-readonly-queue/main/pr--$base"

queued_pull 101 "$updater" Bot "$update_branch"
# The branch names only the pull request that GitHub added last.
printf '%s\n' 'Unrelated queued edit.' >>"$checkout/README.md"
commit_case 'Squash queued documentation change' >/dev/null
expect_guard 'an earlier refresh in the group cannot borrow the last identity' 1 "$upstream" merge_group
lookup=yes

new_case queued-documentation
printf '%s\n' 'Unrelated queued edit.' >>"$checkout/README.md"
commit_case 'Squash queued documentation change' >/dev/null
lookup=no
expect_guard 'a queued change outside the skills needs no pull request read' 0 '' merge_group GH_FIXTURE_STATUS=1
lookup=yes
printf '%s\n' 'Scheduled refresh.' >>"$checkout/$reference"
commit_case 'Squash queued skill refresh' >/dev/null
expect_guard 'a queued refresh behind an unrelated change is allowed' 0 '' merge_group

printf '%s\n' 'Manual edit queued behind a refresh.' >>"$checkout/$imported/SKILL.md"
commit_case 'Squash queued manual skill edit' >/dev/null
base="$(fixture_git -C "$checkout" rev-parse HEAD^)"
queued_pull 103 developer User manual-edit
expect_guard 'a queued manual skill edit is refused' 1 "$upstream" merge_group \
  PR_ACTOR="$updater" PR_HEAD_BRANCH="$update_branch"

printf 'PASS: %d installed-skill guard scenarios\n' "$cases"
