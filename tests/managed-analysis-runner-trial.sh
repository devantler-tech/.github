#!/usr/bin/env bash
# Exercise the exact GET-only plan and fail-closed readback using native response fixtures.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
planner="$root/scripts/plan-managed-analysis-runner-trial.sh"
declaration="$root/managed-analysis-runners/khoist.json"
base=b82e1540150ba705d5463882ff85126b271113a8
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

mkdir "$work/bin"
cat >"$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
[[ "$#" == 9 && "$1" == api && "$2" == --hostname && "$3" == github.com &&
  "$4" == --method && "$5" == GET && "$6" == -H &&
  "$7" == 'X-GitHub-Api-Version: 2026-03-10' && "$8" == -- ]] || exit 78
printf '%s\n' "$9" >>"$FIXTURE_DIR/requests"
prefix=repos/devantler-tech/khoist
amd='{"runner_type":"standard","runner_label":""}'
arm='{"runner_type":"labeled","runner_label":"ubuntu-24.04-arm"}'

case "$9" in
"$prefix")
  count=0
  if [[ -s "$FIXTURE_DIR/pass" ]]; then read -r count <"$FIXTURE_DIR/pass"; fi
  printf '%s\n' "$((count + 1))" >"$FIXTURE_DIR/pass"
  if [[ "$SCENARIO" == private ]]; then
    printf '%s\n' '{"id":1350892700,"full_name":"devantler-tech/khoist","private":true,"archived":false,"default_branch":"main"}'
  else
    printf '%s\n' '{"id":1350892700,"full_name":"devantler-tech/khoist","private":false,"archived":false,"default_branch":"main"}'
  fi
  ;;
"$prefix/git/ref/heads/main")
  sha="$FIXTURE_BASE"
  if [[ "$SCENARIO" == stale ]]; then sha=9999999999999999999999999999999999999999; fi
  printf '{"ref":"refs/heads/main","object":{"type":"commit","sha":"%s"}}\n' "$sha"
  ;;
"$prefix/code-security-configuration")
  runner=not_set
  if [[ "$SCENARIO" == org_runner ]]; then runner=labeled; fi
  printf '{"status":"enforced","configuration":{"id":242309,"code_scanning_default_setup":"enabled","code_scanning_default_setup_options":{"runner_type":"%s","runner_label":null}}}\n' "$runner"
  ;;
"$prefix/code-scanning/default-setup")
  selected="$amd"
  if [[ "$SCENARIO" == trial_applied || "$SCENARIO" == partial_trial ]]; then selected="$arm"; fi
  jq -cn --argjson selected "$selected" '
    {state:"configured", languages:["go","actions","java-kotlin","javascript-typescript"],
      query_suite:"extended", schedule:"weekly", threat_model:"remote", updated_at:"2026-12-15T20:01:00Z"} + $selected
  '
  if [[ "$SCENARIO" == plausible_failed_output ]]; then exit 19; fi
  ;;
"$prefix/code-quality/setup")
  selected="$amd"
  option=disabled
  if [[ "$SCENARIO" == trial_applied ]]; then selected="$arm"; fi
  if [[ "$SCENARIO" == other_runner ]]; then selected='{"runner_type":"labeled","runner_label":"ubuntu-26.04-arm"}'; fi
  if [[ "$SCENARIO" == changed_coverage ]]; then option=on_push; fi
  jq -cn --argjson selected "$selected" --arg option "$option" '
    {state:"configured", languages:["go","java-kotlin","javascript-typescript"],
      ai_findings_option:$option, schedule:"weekly"} + $selected
  '
  ;;
"$prefix/rules/branches/main?per_page=100&page=1")
  read -r pass <"$FIXTURE_DIR/pass"
  jq -c --arg case "$SCENARIO" --arg pass "$pass" '
    .required_rules
    | if $case == "wrong_threshold" then .[0].parameters.severity = "errors" else . end
    | if $case == "late_rule" and $pass == "2" then
        . + [{type:"required_status_checks",ruleset_id:42}]
      else .
      end
  ' "$FIXTURE_DECLARATION"
  ;;
"$prefix/rules/branches/main?per_page=100&page=2")
  if [[ "$SCENARIO" == extra_rule_page ]]; then
    printf '%s\n' '[{"type":"required_status_checks","ruleset_id":42}]'
  else
    printf '%s\n' '[]'
  fi
  ;;
*) exit 79 ;;
esac
STUB
chmod +x "$work/bin/gh"
export PATH="$work/bin:$PATH" FIXTURE_DIR="$work" FIXTURE_BASE="$base" FIXTURE_DECLARATION="$declaration"

run() {
  local scenario="$1" mode="$2"
  rm -f "$work/pass" "$work/requests"
  SCENARIO="$scenario" bash "$planner" "$mode" "$base" "${3:-$declaration}" >"$work/plan" 2>"$work/error"
}

run baseline trial
jq -e --arg base "$base" '
  .scope == "managed_analysis_runner_trial_plan" and .state == "observed" and .base_sha == $base and
  (.observation_sha256 | test("^[a-f0-9]{64}$")) and
  (.services | keys == ["code_quality","code_scanning"]) and
  all(.services[]; .observed == {runner_type:"standard",runner_label:null} and
    .proposed_body == {runner_type:"labeled",runner_label:"ubuntu-24.04-arm"})
' "$work/plan" >/dev/null
[[ "$(wc -l <"$work/requests" | tr -d '[:space:]')" == 14 ]]

run trial_applied trial
jq -e 'all(.services[]; .proposed_body == null)' "$work/plan" >/dev/null

run partial_trial rollback
jq -e '
  .services.code_scanning.proposed_body == {runner_type:"standard",runner_label:null} and
  .services.code_quality.proposed_body == null
' "$work/plan" >/dev/null

for scenario in private stale org_runner other_runner changed_coverage wrong_threshold late_rule extra_rule_page plausible_failed_output; do
  status=0
  run "$scenario" trial || status=$?
  if [[ "$status" != 2 || -s "$work/plan" ]]; then
    printf 'unexpected result for %s (status %s)\n' "$scenario" "$status" >&2
    exit 1
  fi
done
grep -q 'the scanning observation failed' "$work/error"

jq '.repository.full_name = "devantler-tech/platform"' "$declaration" >"$work/wrong-target"
status=0
run baseline trial "$work/wrong-target" || status=$?
[[ "$status" == 2 && ! -s "$work/plan" && ! -e "$work/requests" ]]

echo 'PASS: runner-only trial and rollback, unchanged settings, stale base and policy drift refusal, GET-only API'
