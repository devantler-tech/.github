#!/usr/bin/env bash
set -euo pipefail

workflow=${1:-.github/workflows/ci.yaml}
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)
workspace_action=${2:-"$root/actions/prepare-read-only-workspace/action.yaml"}
exempt_job=ci-required-checks

fail() {
  printf 'ci harden-runner first-step guard: %s\n' "$1" >&2
  exit 1
}

[ -f "$workflow" ] || fail "workflow not found: $workflow"

exempt_job_type="$(JOB_ID="$exempt_job" yq -r '.jobs[strenv(JOB_ID)] | type' "$workflow")"
[ "$exempt_job_type" = "!!map" ] ||
  fail "$exempt_job must exist as an inline job"

exempt_job_uses="$(JOB_ID="$exempt_job" yq -r '.jobs[strenv(JOB_ID)].uses // ""' "$workflow")"
[ -z "$exempt_job_uses" ] ||
  fail "$exempt_job must not call a reusable workflow"

exempt_steps_type="$(JOB_ID="$exempt_job" yq -r '.jobs[strenv(JOB_ID)].steps | type' "$workflow")"
[ "$exempt_steps_type" = "!!seq" ] ||
  fail "$exempt_job must define inline steps as a sequence"

exempt_job_uses="$(JOB_ID="$exempt_job" yq -r '[.jobs[strenv(JOB_ID)].steps[]? | select(.uses != null)] | length' "$workflow")"
[ "$exempt_job_uses" = 0 ] ||
  fail "$exempt_job must remain action-free, got $exempt_job_uses uses steps"

jobs=()
while IFS= read -r job; do
  jobs+=("$job")
done < <(EXEMPT_JOB="$exempt_job" yq -r '.jobs
  | to_entries
  | .[]
  | select(.value.steps | type == "!!seq")
  | select(.key != strenv(EXEMPT_JOB))
  | .key' "$workflow")

[ "${#jobs[@]}" -gt 0 ] ||
  fail "no step-bearing jobs were found"

validate_workspace_fixture() {
  JOB_ID="$1" yq -o=json '.jobs[strenv(JOB_ID)]' "$workflow" |
    jq -e '
      .permissions == {contents: "read"} and
      (.env == null) and
      (.["continue-on-error"] == null) and
      ((.steps[0] | keys | sort) == ["name", "uses"]) and
      .steps[0].uses == "$/actions/prepare-read-only-workspace"
    ' >/dev/null ||
    fail "$1 must call the defining revision of the workspace action first with contents-read only"

  yq -o=json '.' "$workspace_action" |
    jq -e '
      (keys | sort) == ["author", "description", "name", "runs"] and
      ((.runs | keys | sort) == ["steps", "using"]) and
      .runs.using == "composite" and
      (.runs.steps | length == 2) and
      ([.runs.steps[] | keys | sort] | all(. == ["name", "uses", "with"])) and
      (.runs.steps[0].uses | test("^step-security/harden-runner@[a-f0-9]{40}$")) and
      .runs.steps[0].with == {"egress-policy": "audit"} and
      (.runs.steps[1].uses | test("^actions/checkout@[a-f0-9]{40}$")) and
      .runs.steps[1].with == {"persist-credentials": false}
    ' >/dev/null ||
    fail "workspace action must audit the runner before a SHA-pinned checkout without persistent credentials"
}

missing=()
for job in "${jobs[@]}"; do
  if [ "$job" = test-prepare-read-only-workspace ]; then
    validate_workspace_fixture "$job"
    continue
  fi

  first_uses="$(
    JOB_ID="$job" yq -r '.jobs[strenv(JOB_ID)].steps[0].uses // ""' "$workflow"
  )"
  egress_policy="$(
    JOB_ID="$job" yq -r '.jobs[strenv(JOB_ID)].steps[0].with."egress-policy" // ""' "$workflow"
  )"

  expected_policy=audit
  if [ "$job" = test-create-release-egress ]; then
    expected_policy="\${{ matrix.policy }}"
    matrix="$(JOB_ID="$job" yq -o=json -I=0 '.jobs[strenv(JOB_ID)].strategy.matrix' "$workflow")"
    [ "$matrix" = '{"policy":["block","audit"]}' ] ||
      fail "$job must exercise exactly block and audit"
  fi

  if [[ ! "$first_uses" =~ ^step-security/harden-runner@[0-9a-f]{40}$ ]] ||
    [[ "$egress_policy" != "$expected_policy" ]]; then
    missing+=("$job")
  fi
done

if [ "${#missing[@]}" -gt 0 ]; then
  printf 'ci harden-runner first-step guard: %d of %d eligible step-bearing jobs do not start with SHA-pinned harden-runner under the required policy:\n' "${#missing[@]}" "${#jobs[@]}" >&2
  printf '  %s\n' "${missing[@]}" >&2
  exit 1
fi

printf 'ci harden-runner first-step guard: all %d eligible step-bearing jobs are hardened first\n' "${#jobs[@]}"
