#!/usr/bin/env bash
# Runs propose-website-news.sh against a real git checkout and a fake GitHub that keeps one
# branch: what is committed, when nothing is, and that an old proposal never survives a newer list.
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
helper="$root/.github/scripts/propose-website-news.sh"
workflow="$root/.github/workflows/update-website-news.yaml"
policy="$root/.github/chainguard/update-website-news.sts.yaml"
tmp="$(mktemp -d)"
trap 'rm -r "$tmp"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

mkdir -p "$tmp/bin" "$tmp/site/src/lib"
# The fake keeps the proposed commit in $FAKE/branch.json and appends every write to $FAKE/writes.
cat >"$tmp/bin/gh" <<'FAKE_GH'
#!/usr/bin/env bash
set -euo pipefail
case "$*" in
"api repos/example/site/git/matching-refs/heads/chore/website-news")
  [[ -z "${FAKE_DOWN:-}" ]] || exit 1
  # A longer name also matches the prefix, and is not the proposal.
  jq -n --argjson there "$([[ -f "$FAKE/branch.json" ]] && echo true || echo false)" \
    '[{ref: "refs/heads/chore/website-news-old"}] + if $there then [{ref: "refs/heads/chore/website-news"}] else [] end'
  ;;
"api repos/example/site/commits/chore/website-news") cat "$FAKE/branch.json" ;;
"api --method DELETE repos/example/site/git/refs/heads/chore/website-news")
  rm "$FAKE/branch.json"
  echo delete >>"$FAKE/writes"
  ;;
"api --method POST repos/example/site/git/refs -f ref=refs/heads/chore/website-news -f sha="*)
  [[ ! -f "$FAKE/branch.json" ]] || exit 1
  echo branch >>"$FAKE/writes"
  ;;
"api graphql --input "*)
  cp "$4" "$FAKE/commit.json"
  jq -r '.variables.input.fileChanges.additions[0].contents' "$4" | base64 -d >"$FAKE/proposed"
  jq --arg sha "$(git hash-object --no-filters "$FAKE/proposed")" '.variables.input |
    {parents: [{sha: .expectedHeadOid}], files: [{filename: .fileChanges.additions[0].path, sha: $sha}]}' "$4" >"$FAKE/branch.json"
  echo commit >>"$FAKE/writes"
  ;;
"pr create --repo example/site --head chore/website-news --base main "*) echo pr >>"$FAKE/writes" ;;
*)
  echo "unexpected call: $*" >&2
  exit 96
  ;;
esac
FAKE_GH
chmod +x "$tmp/bin/gh"
export FAKE="$tmp/fake"
mkdir "$FAKE"

site="$tmp/site"
news="$site/src/lib/news.json"
in_site() { git -C "$site" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
commit_all() {
  in_site add -A
  in_site commit -q -m "$1"
  base="$(in_site rev-parse HEAD)"
}
# propose <expected exit> <expected writes, separated by spaces> <case>
propose() {
  local status=0
  : >"$FAKE/writes"
  (cd "$site" && PATH="$tmp/bin:$PATH" GITHUB_REPOSITORY=example/site bash "$helper" "$base") >"$tmp/out" 2>&1 || status=$?
  [[ "$status" == "$1" ]] || {
    cat "$tmp/out" >&2
    fail "$3: exit $status, want $1"
  }
  [[ "$(xargs <"$FAKE/writes")" == "$2" ]] || fail "$3: wrote '$(xargs <"$FAKE/writes")', want '$2'"
}

in_site init -q -b main
printf '[]\n' >"$news"
printf 'a page\n' >"$site/page.txt"
commit_all start

propose 0 '' 'no new posts'

# Something else changed in the checkout too. Only the news is proposed.
printf '[{"id":"første"}]\n' >"$news"
printf 'defaced\n' >"$site/page.txt"
printf 'new\n' >"$site/extra.txt"
propose 0 'branch commit pr' 'the first post'
cmp -s "$news" "$FAKE/proposed" || fail 'the proposed news differs from the fetched news'
committed="$(jq -c '.variables.input | [.branch.repositoryNameWithOwner, .branch.branchName, (.fileChanges | keys), [.fileChanges.additions[].path]]' "$FAKE/commit.json")"
[[ "$committed" == '["example/site","chore/website-news",["additions"],["src/lib/news.json"]]' ]] || fail 'the commit holds more than the news'
in_site checkout -q -- page.txt
rm "$site/extra.txt"

propose 0 '' 'the same posts again'

printf '[{"id":"anden"}]\n' >"$news"
propose 0 'delete branch commit pr' 'a newer list'

# The website moved on, so the proposal is made again on top of it.
in_site stash -q
printf 'another page\n' >"$site/page.txt"
commit_all 'another change'
in_site stash pop -q
propose 0 'delete branch commit pr' 'a newer website'

# The customer took the change back before it was merged.
in_site checkout -q -- src/lib/news.json
propose 0 delete 'a change that was taken back'

printf '[{"id":"tredje"}]\n' >"$news"
FAKE_DOWN=1 propose 1 '' 'GitHub does not answer'
base=main propose 1 '' 'a base that is not a commit'
rm "$news"
ln -s ../../page.txt "$news"
propose 1 '' 'a link instead of the news'

# The workflow passes the address through the environment, never into the script's text, and
# only the shared helper sees the token.
[[ "$(yq -o=json -I=0 '.jobs.update-website-news.permissions' "$workflow")" == '{"contents":"read","id-token":"write"}' ]] ||
  fail 'the job may only read contents and prove its identity'
[[ "$(yq '[.jobs[].steps[] | select((.run // "") | test("\$\{\{"))] | length' "$workflow")" == 0 ]] ||
  fail 'an expression is written into a script'
[[ "$(yq '[.jobs[].steps[] | select(.env.GH_TOKEN) | .name] | join(",")' "$workflow")" == '📰 Propose the newest posts' ]] ||
  fail 'only the last step may get the token'
[[ "$(yq -o=json -I=0 '[.caller_repository, .permissions]' "$policy")" == '[true,{"contents":"write","pull_requests":"write"}]' ]] ||
  fail 'the token must stay in the calling repository, without rights to its workflows'

echo 'PASS: the news of a website is proposed alone, once and never late'
