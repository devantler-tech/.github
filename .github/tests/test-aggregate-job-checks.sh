#!/usr/bin/env bash

# Exercise aggregate-job-checks' actual run block against every class of job result it can be
# handed, asserting the exit status AND which message was printed (#1098). Three default failure paths
# exist and must stay distinguishable, because each points the reader at a different remedy:
#
#   * failure / cancelled  -> a job genuinely failed; fix or re-run it;
#   * abandoned            -> GitHub gave up on a job (a runner/infrastructure outcome, not in the
#                             four documented needs.<job>.result values, but emitted in practice:
#                             devantler-tech/ksail#6655); re-run it;
#   * anything else        -> a malformed `job-results` input; fix the calling workflow.
#
# An exit status alone cannot tell those apart, so every case checks the message too.

set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
action="$root/actions/aggregate-job-checks/action.yaml"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

yq -r '.runs.steps[] | select(.name == "📊 Summarize workflow result") | .run' "$action" >"$work/aggregate.sh"
[[ -s "$work/aggregate.sh" ]] || {
  echo "FAIL: no run block extracted from $action" >&2
  exit 1
}

check_name="Fixture Check"
passed_msg="✅ ${check_name} — all jobs succeeded or were skipped."
strict_passed_msg="✅ ${check_name} — all required jobs succeeded."
strict_skipped_msg="❌ ${check_name} — at least one required job was skipped."
strict_empty_msg="❌ ${check_name} — require-complete-ci needs a nonempty result list on one line."
failed_msg="❌ ${check_name} — at least one job failed or was cancelled."
abandoned_msg="❌ ${check_name} — at least one job was abandoned by GitHub"
unknown_prefix="❌ ${check_name} — unknown job result:"

failures=0

# check <label> <job-results> <expected-exit> <must-contain...> -- <must-not-contain...>
check() {
  local label="$1" results="$2" want_rc="$3" out rc=0 needle
  shift 3
  out="$(JOB_RESULTS="$results" CHECK_NAME="$check_name" REQUIRE_COMPLETE_CI="${REQUIRE_COMPLETE_CI:-}" \
    bash "$work/aggregate.sh" 2>&1)" || rc=$?
  if [[ "$rc" != "$want_rc" ]]; then
    echo "FAIL: ${label} — exit ${rc}, want ${want_rc}; output: ${out}" >&2
    failures=$((failures + 1))
    return
  fi
  local mode=want
  for needle in "$@"; do
    if [[ "$needle" == "--" ]]; then
      mode=reject
      continue
    fi
    if [[ "$mode" == want && "$out" != *"$needle"* ]]; then
      echo "FAIL: ${label} — missing '${needle}'; output: ${out}" >&2
      failures=$((failures + 1))
      return
    fi
    if [[ "$mode" == reject && "$out" == *"$needle"* ]]; then
      echo "FAIL: ${label} — unexpected '${needle}'; output: ${out}" >&2
      failures=$((failures + 1))
      return
    fi
  done
  echo "ok: ${label}"
}

# Passing classes.
check "empty input passes" "" 0 "$passed_msg" -- "❌"
check "success and skipped pass" "success skipped success" 0 "$passed_msg" -- "❌"

# failure / cancelled: the job-failed message, never the abandoned or malformed-input one.
check "a failed job fails" "success failure skipped" 1 "$failed_msg" -- "$abandoned_msg" "$unknown_prefix"
check "a cancelled job fails" "success cancelled" 1 "$failed_msg" -- "$abandoned_msg" "$unknown_prefix"

# Every line counts, however the caller wrote the list (#1121).
check "results on several lines pass" $'success\nskipped\n\n  success\n' 0 "$passed_msg" -- "❌"
check "a failed job on a later line fails" $'success\nfailure' 1 "$failed_msg" -- "$passed_msg"
check "a cancelled job after a blank line fails" $'success\n\n  cancelled\n' 1 "$failed_msg" -- "$passed_msg"
check "an abandoned job on a later line fails" $'success\nabandoned' 1 "$abandoned_msg" -- "$passed_msg"
check "an unrecognised value on a later line fails" $'success\nbogus' 1 "${unknown_prefix} 'bogus'." -- "$passed_msg"

# abandoned: fails (passing it would be the unsafe direction) with its own message and remedy.
check "an abandoned job fails as abandoned" "success abandoned skipped" 1 \
  "$abandoned_msg" "Re-run" -- "$unknown_prefix" "$failed_msg" "$passed_msg"
check "abandoned beside a real failure reports both" "abandoned failure" 1 \
  "$abandoned_msg" "$failed_msg" -- "$unknown_prefix"

# Anything else: the unchanged malformed-input message, even when an abandoned job is also
# present, so a broken `job-results` input can never be mistaken for a GitHub-side outcome.
check "an unrecognised value fails as malformed input" "success unknown-status" 1 \
  "${unknown_prefix} 'unknown-status'. Allowed values: success, failure, cancelled, skipped." -- "$abandoned_msg" "$failed_msg"
check "an unrecognised value outranks an abandoned job" "abandoned bogus" 1 \
  "${unknown_prefix} 'bogus'." -- "$abandoned_msg"
check "a glob is reported literally, never expanded" "*" 1 "${unknown_prefix} '*'." -- "$abandoned_msg"

REQUIRE_COMPLETE_CI=true check "strict mode accepts every successful job" "success success" 0 \
  "$strict_passed_msg" -- "$passed_msg" "❌"
REQUIRE_COMPLETE_CI=true check "strict mode rejects a skipped job" "success skipped" 1 \
  "$strict_skipped_msg" -- "$strict_passed_msg" "$passed_msg"
REQUIRE_COMPLETE_CI=true check "strict mode rejects an empty result list" "" 1 "$strict_empty_msg"
REQUIRE_COMPLETE_CI=true check "strict mode rejects a whitespace-only list" $' \t ' 1 "$strict_empty_msg"
REQUIRE_COMPLETE_CI=true check "strict mode rejects a multiline list" $'success\nfailure' 1 "$strict_empty_msg"
REQUIRE_COMPLETE_CI=true check "strict mode rejects a failed job" "success failure" 1 "$failed_msg"
REQUIRE_COMPLETE_CI=true check "strict mode rejects a cancelled job" "success cancelled" 1 "$failed_msg"
REQUIRE_COMPLETE_CI=true check "strict mode rejects an abandoned job" "abandoned" 1 "$abandoned_msg"
REQUIRE_COMPLETE_CI=true check "strict mode rejects an unknown result" "success bogus" 1 "$unknown_prefix"
REQUIRE_COMPLETE_CI=yes check "strict input must be true or false" "success" 2 \
  "require-complete-ci must be true or false" -- "$passed_msg"

[[ "$failures" -eq 0 ]] || {
  echo "FAIL: ${failures} aggregate-job-checks case(s) failed" >&2
  exit 1
}
echo "PASS: aggregate-job-checks classifies every job result and reports it distinctly"
