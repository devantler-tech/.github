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
  unknown 'a merge group check requires the repository and base branch'
BASE_REF="${BASE_REF#refs/heads/}"

# GitHub names the branch of a merge group after the pull request it adds and the commit it adds it to.
queue_ref="${HEAD_REF:-}"
queue_ref="${queue_ref#refs/heads/}"
queued="${queue_ref#"gh-readonly-queue/$BASE_REF/pr-"}"
number="${queued%"-$BASE_SHA"}"
[[ "$queue_ref" == "gh-readonly-queue/$BASE_REF/pr-$number-$BASE_SHA" && "$number" =~ ^[1-9][0-9]*$ ]] ||
  unknown 'the merge group branch does not name its pull request and base commit'

if ! commits="$(git --no-replace-objects rev-list --first-parent --reverse "$BASE_SHA..$HEAD_SHA")"; then
  unknown 'the merge group commits are not available in the checkout'
fi
[[ -n "$commits" ]] || unknown 'the merge group has no candidate commits'

# Sets actor and branch when the queued pull request comes from an App's branch in this repository.
# A workflow token cannot read the merge queue itself, so this reads the pull request.
identify_queued_pull() {
  local pull
  if ! pull="$(gh api "repos/$GITHUB_REPOSITORY/pulls/$number")"; then
    unknown "could not read queued pull request #$number from GitHub"
  fi
  jq -e --argjson number "$number" --arg base "$BASE_REF" '
    .number == $number and .base.ref == $base and
    (.user.login | type) == "string" and (.head.ref | type) == "string"
  ' <<<"$pull" >/dev/null || unknown "the details of queued pull request #$number are incomplete"
  if jq -e --arg repository "$GITHUB_REPOSITORY" '
    .user.type == "Bot" and .head.repo.full_name == $repository
  ' <<<"$pull" >/dev/null; then
    actor="$(jq -r '.user.login' <<<"$pull")"
    branch="$(jq -r '.head.ref' <<<"$pull")"
  fi
}

previous="$BASE_SHA"
while IFS= read -r candidate; do
  if ! parent="$(git --no-replace-objects rev-parse --verify "$candidate^1")" || [[ "$parent" != "$previous" ]]; then
    unknown 'merge group commits do not form a first-parent chain from the event base'
  fi
  actor=''
  branch=''
  # Only the last commit belongs to the named pull request, so only that one can be an authorized
  # update. A group that leaves the skills alone needs no answer from GitHub.
  if [[ "$candidate" == "$HEAD_SHA" ]]; then
    changed=0
    git --no-replace-objects diff --quiet --no-ext-diff "$previous" "$candidate" -- .agents/skills || changed=$?
    case "$changed" in
    0) ;;
    1) identify_queued_pull ;;
    *) unknown 'could not compare the skills in the merge group' ;;
    esac
  fi
  check_change "$previous" "$candidate" "$actor" "$branch"
  previous="$candidate"
done <<<"$commits"
[[ "$previous" == "$HEAD_SHA" ]] || unknown 'the merge group head is missing from the checked commits'
