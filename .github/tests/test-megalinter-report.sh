#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
workflow="$root/.github/workflows/validate-megalinter.yaml"
go_workflow="$root/.github/workflows/validate-go-project.yaml"
verdict_action="$root/.github/actions/read-megalinter-verdict/action.yaml"
production_pin="$(yq -er '.jobs["scan-cupcake"].steps[] | select(.id == "scan").uses' "$workflow")"
go_pin="$(yq -er '.jobs["scan-go"].steps[] | select(.id == "scan").uses' "$workflow")"
shared_go_pin="$(yq -er '.jobs.lint.steps[] | select(.id == "ml").uses' "$go_workflow")"
advisory_pin="$(yq -er '.jobs["test-megalinter-advisory"].steps[] | select(.id == "scan").uses' \
  "$root/.github/workflows/ci.yaml")"
formatter_pin="$(yq -er '.jobs["test-megalinter-advisory"].steps[] | select(.id == "scan-fixable").uses' \
  "$root/.github/workflows/ci.yaml")"
if [[ "$production_pin" != oxsecurity/megalinter/flavors/cupcake@* || "$production_pin" != "$advisory_pin" ]]; then
  echo 'The required gate and its advisory fixture must use the same pinned MegaLinter action.' >&2
  exit 1
fi
if ! [[ "$go_pin" == "$shared_go_pin" && "$go_pin" == "$formatter_pin" &&
  "$shared_go_pin" == "oxsecurity/megalinter/flavors/go@${production_pin##*@}" ]]; then
  echo 'Both required gate flavors and the shared Go workflow must use the same MegaLinter revision.' >&2
  exit 1
fi

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

scope="$(yq -er '.jobs["scan-cupcake"].steps[] | select(.id == "scope").run' "$workflow")"
for flavor in cupcake go; do
  CATALOGUE_FIXTURE=false CALLER=devantler-tech/example FLAVOR="$flavor" GITHUB_OUTPUT="$scratch/root-$flavor" \
    bash -euo pipefail -c "$scope"
  grep -Fxq 'workspace=/github/workspace' "$scratch/root-$flavor"
  if CATALOGUE_FIXTURE=true CALLER=devantler-tech/example FLAVOR="$flavor" GITHUB_OUTPUT="$scratch/refused-$flavor" \
    bash -euo pipefail -c "$scope"; then
    echo 'Only the catalogue can select its lint fixture.' >&2
    exit 1
  fi
done
CATALOGUE_FIXTURE=true CALLER=devantler-tech/.github FLAVOR=cupcake GITHUB_OUTPUT="$scratch/fixture-scope" \
  bash -euo pipefail -c "$scope"
grep -Fxq 'workspace=/github/workspace/.github/fixtures/megalinter-clean' "$scratch/fixture-scope"
CATALOGUE_FIXTURE=true CALLER=devantler-tech/.github FLAVOR=go GITHUB_OUTPUT="$scratch/go-fixture-scope" \
  bash -euo pipefail -c "$scope"
grep -Fxq 'workspace=/github/workspace/.github/fixtures/megalinter-go-clean' "$scratch/go-fixture-scope"
if CATALOGUE_FIXTURE=false CALLER=devantler-tech/example FLAVOR=unknown GITHUB_OUTPUT="$scratch/refused-unknown" \
  bash -euo pipefail -c "$scope" >"$scratch/unknown.log" 2>&1; then
  echo 'The required gate must reject unsupported MegaLinter flavors.' >&2
  exit 1
fi
grep -Fq 'MegaLinter flavor must be cupcake or go.' "$scratch/unknown.log"
[[ ! -e "$scratch/refused-unknown" ]]

queue_precheck="$(yq -er '.jobs["scan-cupcake"].steps[] | select(.id == "workflow-queues").run' "$workflow")"
yq -o=json . "$workflow" | jq -e '
  .on.workflow_call.inputs["validate-workflow-queues"].default == false and
  .jobs.lint.name == "MegaLinter" and .jobs.lint.if == "always()" and
  .jobs.lint.needs == ["scan-cupcake", "scan-go"] and
  .jobs["scan-cupcake"].env == .jobs["scan-go"].env and
  .jobs["scan-cupcake"].permissions == .jobs["scan-go"].permissions and
  (.jobs["scan-cupcake"].steps | map(select(.id != "scan"))) ==
    (.jobs["scan-go"].steps | map(select(.id != "scan"))) and
  all(.jobs | to_entries[] | select(.key | startswith("scan-"));
    (.key | sub("^scan-"; "")) as $flavor |
    .value.if == ("inputs.flavor == "+($flavor | @sh)) and
    (any(.value.steps[]; .id == "report" and
      .if == "${{ !cancelled() && (steps.scan.outcome == '\''success'\'' || steps.scan.outcome == '\''failure'\'') }}")) and
    (.value.steps |
      ([.[] | .uses // "" | select(startswith("oxsecurity/megalinter/flavors/"))] |
        length == 1 and (.[0] | startswith("oxsecurity/megalinter/flavors/"+$flavor+"@"))) and
      (map(.id) | index("scope") < index("workflow-queues") and
        index("workflow-queues") < index("scan") and index("scan") < index("report")) and
      (any(.[]; .id == "workflow-queues" and .if == "inputs.validate-workflow-queues" and
        (has("continue-on-error") | not))) and
      (any(.[]; .id == "report" and .uses == "$/.github/actions/read-megalinter-verdict"))))
' >/dev/null
(
  # Execute the shipped step with offline transport and checksum controls.
  curl() { printf '%s\n' 'exit "${VALIDATOR_STATUS:?}"'; }
  sha256sum() {
    cat >/dev/null
    return "$CHECKSUM_STATUS"
  }
  export -f curl sha256sum
  export RUNNER_TEMP="$scratch" GITHUB_WORKSPACE="$scratch" SCAN_WORKSPACE=/github/workspace
  export GITHUB_ENV="$scratch/queue-env"
  queue_args="$(yq -er '.jobs.lint.steps[] | select(.id == "ml").env.ACTION_ACTIONLINT_ARGUMENTS' "$go_workflow")"
  export CHECKSUM_STATUS=0 VALIDATOR_STATUS=0
  bash --noprofile --norc -eo pipefail -c "$queue_precheck"
  grep -Fxq "ACTION_ACTIONLINT_ARGUMENTS=$queue_args" "$GITHUB_ENV"
  for status_pair in '1 0' '0 1'; do
    read -r CHECKSUM_STATUS VALIDATOR_STATUS <<<"$status_pair"
    : >"$GITHUB_ENV"
    if bash --noprofile --norc -eo pipefail -c "$queue_precheck"; then
      echo 'The queue compatibility step must reject a bad checksum or a failed validator.' >&2
      exit 1
    fi
    [[ ! -s "$GITHUB_ENV" ]]
  done
)

export RUNNER_TEMP="$scratch"
report="$scratch/megalinter-report/mega-linter-report.json"
mkdir -p "$(dirname "$report")"
guard="$(yq -er '.runs.steps[] | select(.id == "report").run' "$verdict_action")"
go_gate="$(yq -er '.jobs["require-clean-megalinter"].steps[] | select(.name == "Require a clean report").run' "$go_workflow")"

workflow_gate="$(yq -er '.jobs.lint.steps[0].run' "$workflow")"
FLAVOR=cupcake CUPCAKE_RESULT=success GO_RESULT=skipped bash -euo pipefail -c "$workflow_gate"
FLAVOR=go CUPCAKE_RESULT=skipped GO_RESULT=success bash -euo pipefail -c "$workflow_gate"
for results in 'cupcake failure skipped' 'cupcake cancelled skipped' 'cupcake skipped skipped' \
  'go skipped cancelled' 'go success success' 'unknown skipped skipped'; do
  read -r flavor cupcake_result go_result <<<"$results"
  if FLAVOR="$flavor" CUPCAKE_RESULT="$cupcake_result" GO_RESULT="$go_result" \
    bash -euo pipefail -c "$workflow_gate" >"$scratch/route-error" 2>&1; then
    echo "Expected the reusable workflow to reject routing results '$results'." >&2
    exit 1
  fi
  grep -Fq 'The selected MegaLinter scan must finish with a clean verdict.' "$scratch/route-error"
done

yq -o=json . "$go_workflow" | jq -e '
  .jobs["require-clean-megalinter"].needs == ["changes", "lint"] and
  (.jobs["apply-fixes"].needs | index("require-clean-megalinter") == null) and
  (.jobs.lint.steps | map(.id) | index("verdict") < index("fixes")) and
  (.jobs.lint.steps[] | select(.id == "verdict") |
    .uses == "$/.github/actions/read-megalinter-verdict" and
    (has("continue-on-error") | not)) and
  (.jobs.lint.outputs["findings-clean"] | contains("steps.fixes.outputs.changed == '\''false'\''"))
' >/dev/null

jq -n '{
  status: "success",
  return_code: 0,
  has_updated_sources: 0,
  linters: [{files_number: 1, total_number_errors: 0, total_number_warnings: 0, number_fixed: 0}]
}' >"$scratch/clean.json"

expects_verdict() {
  local expected="$1"
  local scenario="$2"
  : >"$scratch/output"
  GITHUB_OUTPUT="$scratch/output" bash -euo pipefail -c "$guard" 2>"$scratch/error"
  if [[ "$(cat "$scratch/output")" != "clean=$expected" ]]; then
    echo "Expected verdict $expected for $scenario" >&2
    exit 1
  fi
}

cp "$scratch/clean.json" "$report"
expects_verdict true "a complete clean report"

rm "$report"
expects_verdict false "a missing report"
echo '{' >"$report"
expects_verdict false "malformed JSON"

jq '.linters = []' "$scratch/clean.json" >"$report"
expects_verdict false "an empty linter list"
jq '.linters[0].files_number = 0' "$scratch/clean.json" >"$report"
expects_verdict false "a scan that examined no files"
jq '.linters[0].total_number_errors = 1' "$scratch/clean.json" >"$report"
expects_verdict false "a reported error with exit zero"
jq '.linters[0].total_number_warnings = 1' "$scratch/clean.json" >"$report"
expects_verdict false "a reported warning with exit zero"
jq '.linters[0].number_fixed = 1' "$scratch/clean.json" >"$report"
expects_verdict false "an applied fix with exit zero"
jq '.has_updated_sources = 1' "$scratch/clean.json" >"$report"
expects_verdict false "a checkout changed by the scan"

annotations="$(yq -er '.runs.steps[] | select(.name == "Annotate linter findings").run' "$verdict_action")"
jq '.linters[0] += {name: "YAML_YAMLLINT"}' "$scratch/clean.json" >"$report"
[[ -z "$(bash -euo pipefail -c "$annotations")" ]]
jq '.linters[0] += {total_number_errors: 2, total_number_warnings: 3, number_fixed: 1}' "$report" >"$scratch/findings.json"
cp "$scratch/findings.json" "$report"
[[ "$(bash -euo pipefail -c "$annotations")" == '::warning title=MegaLinter findings::YAML_YAMLLINT: errors=2, warnings=3, fixes=1' ]]
jq '[range(11) as $index | .linters[0] | .name = "LINTER_\($index)"] as $linters | .linters = $linters' \
  "$scratch/findings.json" >"$report"
bash -euo pipefail -c "$annotations" >"$scratch/annotations"
[[ "$(wc -l <"$scratch/annotations")" -eq 10 ]]
grep -Fq 'LINTER_9: errors=2, warnings=3, fixes=1; LINTER_10: errors=2, warnings=3, fixes=1' "$scratch/annotations"
jq '.linters[0].name = "YAML_YAMLLINT\n::error::injected"' "$scratch/findings.json" >"$report"
[[ "$(bash -euo pipefail -c "$annotations")" == '::warning title=MegaLinter report::No readable native MegaLinter report.' ]]
rm "$report"
[[ "$(bash -euo pipefail -c "$annotations")" == '::warning title=MegaLinter report::No readable native MegaLinter report.' ]]

LINT_RESULT=success FINDINGS_CLEAN=true bash -euo pipefail -c "$go_gate"
for pair in 'success false' 'success' 'skipped true' 'failure true'; do
  read -r result verdict <<<"$pair"
  if LINT_RESULT="$result" FINDINGS_CLEAN="$verdict" bash -euo pipefail -c "$go_gate" >"$scratch/error" 2>&1; then
    echo "Expected the Go workflow to reject lint result '$result' with verdict '$verdict'" >&2
    exit 1
  fi
  grep -Fq 'MegaLinter must scan files and report zero findings and fixes.' "$scratch/error"
done

echo 'MegaLinter report gate validated the clean and refusal cases.'
