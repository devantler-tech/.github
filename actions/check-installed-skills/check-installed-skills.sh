#!/usr/bin/env bash
set -euo pipefail

own_action_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"

unknown() {
  printf 'UNKNOWN: %s\n' "$1" >&2
  exit 2
}

check_change() {
  env -u GH_TOKEN -u GITHUB_TOKEN BASE_SHA="$1" HEAD_SHA="$2" \
    SKILL_ROOT=.agents/skills CHANGED_PATHS= PR_ACTOR="$3" PR_HEAD_BRANCH="$4" \
    SYNC_ACTOR='botantler-1[bot] botantler-2[bot]' SYNC_BRANCH=deps/agent-skills-update \
    bash "$own_action_dir/guard-installed-skill-edits.sh"
}

[[ "${BASE_SHA:-}" =~ ^[0-9a-f]{40}$ && "${HEAD_SHA:-}" =~ ^[0-9a-f]{40}$ ]] ||
  unknown 'both immutable commit IDs are required to check installed skills'

case "${GITHUB_EVENT_NAME:-}" in
pull_request)
  if [[ "${PR_SAME_REPOSITORY:-}" == true ]]; then
    check_change "$BASE_SHA" "$HEAD_SHA" "${PR_ACTOR:-}" "${PR_HEAD_BRANCH:-}"
  else
    check_change "$BASE_SHA" "$HEAD_SHA" '' ''
  fi
  exit
  ;;
merge_group) ;;
*) unknown 'installed skills can only be checked for a pull request or merge group' ;;
esac

[[ "${GITHUB_REPOSITORY:-}" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ && -n "${BASE_REF:-}" ]] ||
  unknown 'merge queue lookup requires the repository and base branch'
BASE_REF="${BASE_REF#refs/heads/}"
if ! commits="$(git --no-replace-objects rev-list --first-parent --reverse "$BASE_SHA..$HEAD_SHA")"; then
  unknown 'the merge group commits are not available in the checkout'
fi
[[ -n "$commits" ]] || unknown 'the merge group has no candidate commits'

queue_query="$(
  cat <<'GRAPHQL'
query($owner:String!,$repo:String!,$base:String!){
  repository(owner:$owner,name:$repo){mergeQueue(branch:$base){
    configuration{mergeMethod}
    entries(first:100){totalCount nodes{baseCommit{oid} headCommit{oid}
      pullRequest{number author{__typename login} headRefName baseRefName isCrossRepository}}}
  }}
}
GRAPHQL
)"
if ! queue="$(gh api graphql -f query="$queue_query" \
  -f owner="${GITHUB_REPOSITORY%%/*}" -f repo="${GITHUB_REPOSITORY#*/}" -f base="$BASE_REF")"; then
  unknown 'could not read merge queue entries from GitHub'
fi
if ! entries="$(jq -ce '
  .data.repository.mergeQueue | select(.configuration.mergeMethod == "SQUASH") |
  .entries | select((.totalCount | type) == "number" and (.nodes | type) == "array") |
  select(.totalCount == (.nodes | length)) | .nodes
' <<<"$queue")"; then
  unknown 'merge queue evidence is incomplete or the queue does not squash'
fi

previous="$BASE_SHA"
while IFS= read -r candidate; do
  if ! parent="$(git --no-replace-objects rev-parse --verify "$candidate^1")" || [[ "$parent" != "$previous" ]]; then
    unknown 'merge group commits do not form a first-parent chain from the event base'
  fi
  if ! pull="$(jq -ce --arg candidate "$candidate" --arg previous "$previous" \
    --arg base "$BASE_SHA" --arg branch "$BASE_REF" '
      map(select(.headCommit.oid == $candidate)) | select(length == 1) | .[0] |
      select(.baseCommit.oid == $previous or .baseCommit.oid == $base) | .pullRequest |
      select((.number | type) == "number" and .baseRefName == $branch and
        (.headRefName | type) == "string" and (.isCrossRepository | type) == "boolean")
    ' <<<"$entries")"; then
    unknown 'a merge group commit has no unique pull request in the queue evidence'
  fi
  actor=''
  branch=''
  if jq -e '.isCrossRepository == false and .author.__typename == "Bot"' <<<"$pull" >/dev/null; then
    # GraphQL returns an App login without the suffix present in pull_request events.
    actor="$(jq -r '.author.login | sub("\\[bot\\]$"; "") + "[bot]"' <<<"$pull")"
    branch="$(jq -r '.headRefName' <<<"$pull")"
  fi
  check_change "$previous" "$candidate" "$actor" "$branch"
  previous="$candidate"
done <<<"$commits"
[[ "$previous" == "$HEAD_SHA" ]] || unknown 'the merge group head is missing from the checked commits'
