#!/usr/bin/env bash
# Apply one reviewed runner change for the managed KHoist trial.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"

fail() {
  printf 'runner trial unavailable — %s\n' "$1" >&2
  exit 2
}

if [[ $# != 4 || ( "$1" != trial && "$1" != rollback ) ||
  ! "$3" =~ ^[0-9a-f]{40}$ || ! "$4" =~ ^[0-9a-f]{64}$ ]]; then
  fail "usage: $0 trial|rollback code_scanning|code_quality KHOIST_MAIN_SHA OBSERVATION_SHA256"
fi

mode="$1"
service="$2"
base="$3"
expected_observation="$4"
repository=devantler-tech/khoist
case "$service" in
  code_scanning) endpoint="repos/$repository/code-scanning/default-setup" ;;
  code_quality) endpoint="repos/$repository/code-quality/setup" ;;
  *) fail 'unknown analysis service' ;;
esac
export GH_PROMPT_DISABLED=1 GH_DEBUG=''

api() {
  gh api --hostname github.com -H 'X-GitHub-Api-Version: 2026-03-10' "$@"
}

require_reviewed_checkout() {
  local head protected relative
  head="$(git -C "$root" rev-parse --verify HEAD)" || fail 'cannot read the local catalogue head'
  protected="$(api --method GET -- 'repos/devantler-tech/.github/branches/main' |
    jq -ers 'if length == 1 then .[0] else error("invalid main response") end |
      select(.name == "main" and .protected == true) | .commit.sha |
      select(type == "string" and test("^[0-9a-f]{40}$"))')" ||
    fail 'cannot verify the protected catalogue head'
  [[ "$head" == "$protected" ]] || fail 'run the reconciler from current protected catalogue main'
  for relative in scripts/reconcile-managed-analysis-runner-trial.sh \
    scripts/plan-managed-analysis-runner-trial.sh scripts/managed-analysis-runner-trial.jq \
    managed-analysis-runners/khoist.json; do
    git -C "$root" show "$protected:$relative" | cmp -s - "$root/$relative" ||
      fail 'local reconciler files differ from protected catalogue main'
  done
}

require_reviewed_checkout
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

planner="$root/scripts/plan-managed-analysis-runner-trial.sh"
bash "$planner" "$mode" "$base" >"$scratch/before" || fail 'live plan refused the change'
jq -ce --arg observation "$expected_observation" --arg service "$service" '
  select(.observation_sha256 == $observation) | .services[$service] |
  if .observed == .desired and .proposed_body == null then "no_change"
  else .proposed_body | select(. == {runner_type:"standard",runner_label:null} or
    . == {runner_type:"labeled",runner_label:"ubuntu-24.04-arm"})
  end
' "$scratch/before" >"$scratch/body" || fail 'refresh the plan and use its current observation hash'

if grep -qx '"no_change"' "$scratch/body"; then
  jq -c --arg service "$service" '. + {state:"already_configured", service:$service}' "$scratch/before"
  exit 0
fi

require_reviewed_checkout
api --method PATCH --input "$scratch/body" -- "$endpoint" >"$scratch/receipt" 2>/dev/null ||
  fail 'the update was not confirmed, inspect live state before retrying'

receipt_id="$(jq -er -s --arg repo "$repository" '
  select(length == 1) | .[0] |
  select(.run_id | type == "number" and . > 0 and floor == .) |
  select(.run_url == ("https://api.github.com/repos/" + $repo + "/actions/runs/" + (.run_id | tostring))) |
  .run_id
' "$scratch/receipt" 2>/dev/null)" || receipt_id=''

bash "$planner" "$mode" "$base" >"$scratch/after" ||
  fail "update submitted, but live settings could not be verified (validation run: ${receipt_id:-unavailable})"
jq -e --arg service "$service" --slurpfile before "$scratch/before" '
  .policy_sha256 == $before[0].policy_sha256 and
  (.services | del(.[$service])) == ($before[0].services | del(.[$service]))
' "$scratch/after" >/dev/null ||
  fail "another runner or branch rule changed after the update (validation run: ${receipt_id:-unavailable})"

if jq -e --arg service "$service" '.services[$service].proposed_body == null' "$scratch/after" >/dev/null; then
  jq -c --arg service "$service" --arg run "$receipt_id" '
    . + {state:"runner_verified", service:$service, validation_run:($run | if . == "" then null else tonumber end)}
  ' "$scratch/after"
  exit 0
fi

if [[ -n "$receipt_id" ]]; then
  jq -cn --arg service "$service" --argjson run "$receipt_id" '
    {state:"validation_pending", repository:"devantler-tech/khoist", service:$service, validation_run:$run}
  '
  exit 3
fi
fail 'the runner change was not verified and GitHub returned no validation run'
