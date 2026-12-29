#!/usr/bin/env bash
# Exercise the catalogue entrypoint with local Git history and recorded queue responses.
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
queue_updater=botantler-1
updater="${queue_updater}[bot]"
update_branch=deps/agent-skills-update
cases=0

fixture_git() {
  env -i PATH="$PATH" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_ALLOW_PROTOCOL=file \
    git -c core.hooksPath=/dev/null -c init.templateDir= -c commit.gpgsign=false "$@"
}

mkdir -p "$work/bin" "$work/home"
cat >"$work/bin/gh" <<'GH'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' called >>"$GH_FIXTURE_CALLS"
[[ "$#" -ge 2 && "$1" == api && "$2" == graphql ]] || {
  echo 'unexpected gh invocation' >&2
  exit 99
}
query=''
owner=''
repo=''
branch=''
for argument in "${@:3}"; do
  case "$argument" in
    query=*) query="${argument#query=}" ;;
    owner=*) owner="${argument#owner=}" ;;
    repo=*) repo="${argument#repo=}" ;;
    base=*) branch="${argument#base=}" ;;
  esac
done
[[ "$query" == query*mergeQueue* && "$owner" == devantler-tech && "$repo" == fixture && "$branch" == main ]] || {
  echo 'unexpected GraphQL query or repository and branch arguments' >&2
  exit 99
}
if [[ "$GH_FIXTURE_STATUS" != 0 ]]; then
  echo 'fixture GraphQL request failed' >&2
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
  local label="$1" expected="$2" diagnostic="$3" event="$4" head actual=0
  shift 4
  head="$(fixture_git -C "$checkout" rev-parse HEAD)"
  : >"$work/gh-calls"
  (cd "$checkout" && env -i PATH="$work/bin:$PATH" HOME="$work/home" \
    GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_ALLOW_PROTOCOL=file \
    GITHUB_EVENT_NAME="$event" GITHUB_REPOSITORY=devantler-tech/fixture \
    BASE_REF=main BASE_SHA="$base" HEAD_SHA="$head" \
    PR_ACTOR=developer PR_HEAD_BRANCH=manual-edit PR_SAME_REPOSITORY=true \
    GH_FIXTURE_CALLS="$work/gh-calls" GH_FIXTURE_RESPONSE="$work/queue.json" GH_FIXTURE_STATUS=0 \
    "$@" bash "$guard") >"$work/output" 2>&1 || actual=$?
  if [[ "$actual" != "$expected" ]] || { [[ -n "$diagnostic" ]] && ! grep -qiF "$diagnostic" "$work/output"; }; then
    printf 'FAIL: %s expected exit %s and diagnostic %q, got exit %s\n' "$label" "$expected" "$diagnostic" "$actual" >&2
    cat "$work/output" >&2
    exit 1
  fi
  if [[ "$event" == merge_group && ! -s "$work/gh-calls" || "$event" == pull_request && -s "$work/gh-calls" ]]; then
    printf 'FAIL: %s made an unexpected GraphQL lookup or omitted a required lookup\n' "$label" >&2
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

queue_node() {
  jq -cn --arg base "$1" --arg head "$2" --arg actor "$3" --arg branch "$4" --argjson number "$5" --arg actor_type "${6:-User}" '
    {baseCommit:{oid:$base},headCommit:{oid:$head},pullRequest:{author:{login:$actor,__typename:$actor_type},
      headRefName:$branch,baseRefName:"main",isCrossRepository:false,number:$number}}'
}

queue_response() {
  printf '%s\n' "$@" | jq -s --arg base "$base" '
    {data:{repository:{ref:{target:{oid:$base}},mergeQueue:{configuration:{mergeMethod:"SQUASH"},
      entries:{totalCount:length,nodes:.}}}}}' >"$work/queue.json"
}

new_case queue
printf '%s\n' 'Scheduled refresh.' >>"$checkout/$reference"
refresh="$(commit_case 'Squash queued skill refresh')"
refresh_node="$(queue_node "$base" "$refresh" "$queue_updater" "$update_branch" 101 Bot)"
queue_response "$refresh_node"
expect_guard 'queued updater refresh is allowed without PR event identity' 0 '' merge_group \
  PR_ACTOR='' PR_HEAD_BRANCH='' PR_SAME_REPOSITORY=''

queue_response "$(jq -c '.pullRequest.author.login += "-lookalike"' <<<"$refresh_node")"
expect_guard 'queued refresh with the wrong actor is refused' 1 "$upstream" merge_group
queue_response "$(jq -c '.pullRequest.author.__typename = "User"' <<<"$refresh_node")"
expect_guard 'queued User with the updater login is refused' 1 "$upstream" merge_group
queue_response "$(jq -c '.pullRequest.headRefName += "-extra"' <<<"$refresh_node")"
expect_guard 'queued refresh with the wrong branch is refused' 1 "$upstream" merge_group
queue_response "$(jq -c '.pullRequest.isCrossRepository = true' <<<"$refresh_node")"
expect_guard 'queued refresh from a fork is refused' 1 "$upstream" merge_group

printf '%s\n' 'Unrelated queued edit.' >>"$checkout/README.md"
documentation="$(commit_case 'Squash queued documentation change')"
documentation_node="$(queue_node "$refresh" "$documentation" developer documentation 102)"
queue_response "$refresh_node" "$documentation_node"
expect_guard 'queued updater with an unrelated manual PR is allowed' 0 '' merge_group

printf '%s\n' 'Manual edit queued alongside a refresh.' >>"$checkout/$imported/SKILL.md"
manual="$(commit_case 'Squash queued manual skill edit')"
manual_node="$(queue_node "$documentation" "$manual" developer manual-edit 103)"
queue_response "$refresh_node" "$documentation_node" "$manual_node"
expect_guard 'queued updater cannot exempt a manual skill edit' 1 "$upstream" merge_group \
  PR_ACTOR="$updater" PR_HEAD_BRANCH="$update_branch"

queue_response "$refresh_node" "$documentation_node"
expect_guard 'missing queue entry for the event head fails closed' 2 'UNKNOWN' merge_group

queue_response "$refresh_node" "$documentation_node" "$manual_node"
jq '.data.repository.mergeQueue.entries.totalCount += 1' "$work/queue.json" >"$work/truncated.json"
mv "$work/truncated.json" "$work/queue.json"
expect_guard 'truncated queue results fail closed' 2 'UNKNOWN' merge_group

queue_response "$refresh_node" "$documentation_node" "$manual_node"
expect_guard 'GraphQL failure fails closed' 2 'UNKNOWN' merge_group GH_FIXTURE_STATUS=1

printf 'PASS: %d installed-skill guard scenarios\n' "$cases"
