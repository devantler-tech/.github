#!/usr/bin/env bash
# Only release a superseded catalogue PR run held by its unassigned verdict.
set -euo pipefail

repo=devantler-tech/.github
repo_id=933213756
workflow_id=295904608
workflow_path=.github/workflows/ci.yaml

usage() {
  echo 'usage: release-superseded-ci.sh <preview|apply> [replacement-run-id]' >&2
  exit 2
}
[[ $# == 1 || $# == 2 ]] || usage
[[ "$1" == preview || "$1" == apply ]] || usage
mode="$1"

if [[ $# == 1 ]]; then
  pages="$(gh api --method GET "repos/$repo/actions/workflows/$workflow_id/runs" --paginate --slurp \
    -f event=pull_request -f status=pending -F per_page=100)"
  pending="$(jq -er '
    .[0].total_count as $count | [.[].workflow_runs[]] as $runs |
    if ($count | type) != "number" or ($runs | length) != $count or ($runs | map(.id) | unique | length) != $count
      or any($runs[]; .status != "pending" or (.id | type != "number" or . <= 0 or . != floor))
    then error("incomplete or inconsistent pending-run inventory")
    else ($runs | sort_by(.created_at) | map(.id | tostring) | join("\n")) end
  ' <<<"$pages")"
  [[ -n "$pending" ]] || exit 0
  result=0
  while IFS= read -r id; do
    bash "${BASH_SOURCE[0]}" "$mode" "$id" || result=1
  done <<<"$pending"
  exit "$result"
fi

[[ "$2" =~ ^[1-9][0-9]*$ ]] || usage
replacement_id="$2"

no_action() {
  echo "No run cancelled: $1"
  exit 0
}

run() {
  gh api "repos/$repo/actions/runs/$1"
}

catalogue_run() {
  jq -e --argjson repo "$repo_id" --argjson workflow "$workflow_id" --arg path "$workflow_path" '
    def positive_integer: type == "number" and . > 0 and . == floor;
    .event == "pull_request" and .path == $path and .workflow_id == $workflow
    and .repository.id == $repo and .head_repository.id == $repo
    and (.id | positive_integer) and (.run_number | positive_integer) and .run_attempt == 1
    and (.head_sha | type == "string" and test("^[0-9a-f]{40}$"))
    and (.head_branch | type == "string" and length > 0)
    and (.pull_requests | type == "array" and length == 1)
    and (.pull_requests[0].number | positive_integer)
    and .pull_requests[0].head.repo.id == $repo and .pull_requests[0].head.ref == .head_branch
    and .pull_requests[0].base.repo.id == $repo and .pull_requests[0].base.ref == "main"
  ' >/dev/null
}

replacement="$(run "$replacement_id")"
catalogue_run <<<"$replacement" || no_action 'replacement is outside the catalogue PR scope'
jq -e --argjson id "$replacement_id" '.id == $id and .status == "pending"' \
  <<<"$replacement" >/dev/null || no_action 'replacement is not pending'
number="$(jq -er '.pull_requests[0].number' <<<"$replacement")"
branch="$(jq -er '.head_branch' <<<"$replacement")"
head="$(jq -er '.head_sha' <<<"$replacement")"
sequence="$(jq -er '.run_number' <<<"$replacement")"

pr_is_current() {
  local pr
  pr="$(gh api "repos/$repo/pulls/$number")" || return 2
  jq -e --argjson number "$number" --argjson repo "$repo_id" --arg branch "$branch" --arg sha "$head" '
    .number == $number and .state == "open" and .merged == false
    and .head.sha == $sha and .head.ref == $branch and .head.repo.id == $repo
    and .base.ref == "main" and .base.repo.id == $repo
  ' <<<"$pr" >/dev/null
}

result=0
pr_is_current || result=$?
case "$result" in
  0) ;;
  1) no_action 'pull request is closed or has a different head' ;;
  *) exit "$result" ;;
esac
queued="$(gh api --method GET "repos/$repo/actions/workflows/$workflow_id/runs" --paginate --slurp \
  -f event=pull_request -f status=queued -f branch="$branch" -F per_page=100)"
eligible="$(jq -ce --argjson number "$number" --argjson sequence "$sequence" --arg branch "$branch" --arg sha "$head" '
  .[0].total_count as $count | [.[].workflow_runs[]] as $runs |
  if ($count | type) != "number" or ($runs | length) != $count or ($runs | map(.id) | unique | length) != $count then
    error("incomplete or duplicate workflow runs")
  else
    [$runs[] | select(.head_branch == $branch and .head_sha != $sha and .run_number < $sequence
      and (.pull_requests | length == 1) and .pull_requests[0].number == $number)]
  end
' <<<"$queued")"
jq -e 'length == 1' <<<"$eligible" >/dev/null || no_action 'there is no unique older queued CI attempt'
old="$(jq -ce '.[0]' <<<"$eligible")"
catalogue_run <<<"$old" || no_action 'older run is outside the catalogue PR scope'
old_id="$(jq -er '.id' <<<"$old")"
old_head="$(jq -er '.head_sha' <<<"$old")"
[[ "$old_id" != "$replacement_id" ]] || no_action 'run identifiers match'

ancestry="$(gh api "repos/$repo/compare/$old_head...$head")"
jq -e --arg old "$old_head" '
  .status == "ahead" and .ahead_by > 0 and .behind_by == 0
  and .base_commit.sha == $old and .merge_base_commit.sha == $old
' <<<"$ancestry" >/dev/null || no_action 'older head is not a strict ancestor of the replacement'

unassigned_verdict() (
  errors="$(mktemp)" || return 2
  trap 'rm -f -- "$errors"' EXIT
  # Full catalogue runs can return 502 on larger pages. Match the required
  # verdict's page size and retry only transient server failures.
  for attempt in 1 2 3; do
    if pages="$(gh api "repos/$repo/actions/runs/$old_id/attempts/1/jobs?per_page=50" --paginate --slurp 2>"$errors")"; then
      break
    fi
    if [[ "$attempt" == 3 ]] || ! grep -Eq '\(HTTP (500|502|503|504)\)' "$errors"; then
      echo 'Unable to read the superseded run job inventory.' >&2
      return 2
    fi
    sleep 2
  done
  jq -er --argjson run "$old_id" --arg sha "$old_head" --arg branch "$branch" '
    .[0].total_count as $count | [.[].jobs[]] as $jobs |
    if ($count | type) != "number" or ($jobs | length) != $count or $count < 2
      or ($jobs | map(.id) | unique | length) != $count
      or any($jobs[]; .run_id != $run or .run_attempt != 1 or .head_sha != $sha or .head_branch != $branch
        or (.id | type != "number" or . <= 0 or . != floor)
        or (.status == "completed" and (.conclusion | type != "string")))
    then error("incomplete, duplicate or unbound job inventory")
    else
      ($jobs | map(select(.name == "CI - Required Checks"))) as $verdict |
      ($jobs | map(select(.status != "completed"))) as $unfinished |
      if ($verdict | length) == 1 and $unfinished == $verdict and $verdict[0].status == "queued"
        and $verdict[0].runner_id == 0 and $verdict[0].steps == []
        and $verdict[0].conclusion == null and $verdict[0].completed_at == null
      then $verdict[0].id else "none" end
    end
  ' <<<"$pages"
)

old_job="$(unassigned_verdict)"
[[ "$old_job" != none ]] || no_action 'an older job still has work or cleanup'

recheck() {
  local latest_old latest_replacement latest_job
  latest_old="$(run "$old_id")" || return 2
  latest_replacement="$(run "$replacement_id")" || return 2
  catalogue_run <<<"$latest_old" && catalogue_run <<<"$latest_replacement" || return 1
  jq -e --argjson id "$old_id" --argjson number "$number" --arg branch "$branch" --arg sha "$old_head" '
    .id == $id and .head_sha == $sha and .head_branch == $branch
    and .status == "queued" and .pull_requests[0].number == $number
  ' <<<"$latest_old" >/dev/null || return 1
  jq -e --argjson id "$replacement_id" --argjson number "$number" --arg branch "$branch" --arg sha "$head" '
    .id == $id and .head_sha == $sha and .head_branch == $branch
    and .status == "pending" and .pull_requests[0].number == $number
  ' <<<"$latest_replacement" >/dev/null || return 1
  latest_job="$(unassigned_verdict)" || return 2
  [[ "$latest_job" == "$old_job" ]] || return 1
  # Read the live PR last so a newer push or closure invalidates both operations.
  pr_is_current
}

result=0
recheck || result=$?
case "$result" in
  0) ;;
  1) no_action 'run, verdict or pull request changed before cancellation' ;;
  *) exit "$result" ;;
esac
printf 'PR %s replacement %s waits on superseded run %s, unassigned verdict %s.\n' \
  "$number" "$replacement_id" "$old_id" "$old_job"
[[ "$mode" == apply ]] || exit 0

gh api --method POST "repos/$repo/actions/runs/$old_id/cancel" --silent
printf 'Requested ordinary cancellation of superseded run %s.\n' "$old_id"
# GitHub may accept ordinary cancellation without releasing an always() job.
sleep 60
result=0
recheck || result=$?
# GitHub accepts cancellation by run ID. A runner may start the obsolete
# verdict after the final check. The replacement still runs its own checks.
case "$result" in
  0) gh api --method POST "repos/$repo/actions/runs/$old_id/force-cancel" --silent ;;
  1) printf 'No force cancellation requested for run %s; the run or PR state changed.\n' "$old_id"; exit 0 ;;
  *) exit "$result" ;;
esac
printf 'Requested force cancellation of superseded run %s.\n' "$old_id"
