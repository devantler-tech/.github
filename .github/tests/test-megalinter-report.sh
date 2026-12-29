#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
workflow="$root/.github/workflows/validate-megalinter.yaml"
go_workflow="$root/.github/workflows/validate-go-project.yaml"
verdict_action="$root/.github/actions/read-megalinter-verdict/action.yaml"
copy_paste_action="$root/.github/actions/require-zero-jscpd/action.yaml"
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
  .on.workflow_call.inputs["use-current-actionlint"].default == false and
  .on.workflow_call.inputs["use-current-zizmor"].default == false and
  .on.workflow_call.inputs["linters-with-open-findings"].default == "" and
  .on.workflow_call.inputs["required-linters"].default == "" and
  .on.workflow_call.inputs["required-linters"].type == "string" and
  .jobs.lint.name == "MegaLinter" and .jobs.lint.if == "always()" and
  .jobs.lint.needs == ["scan-cupcake", "scan-go", "scan-parallel"] and
  .on.workflow_call.inputs["download-in-parallel"] == {
    description: .on.workflow_call.inputs["download-in-parallel"].description, type: "boolean", default: false} and
  .jobs["scan-parallel"].if == "inputs.download-in-parallel" and
  (.jobs["scan-go"] | del(.name, .if, .steps)) == (.jobs["scan-parallel"] | del(.name, .if, .steps)) and
  ([.jobs["scan-go"], .jobs["scan-parallel"]] | map(.steps | map(select(.id == "scan") |=
    del(.name, .uses, .with, ."continue-on-error") |
    if .id == "current-actionlint-fixture" or .id == "current-zizmor-fixture" then
      .if |= ltrimstr("inputs.flavor == '\''go'\'' && ") else . end)) | .[0] == .[1]) and
  ([.jobs["scan-parallel"].steps[] | select(.id == "scan")] | length == 1 and
    .[0].uses == "$/.github/actions/run-megalinter" and (.[0] | has("continue-on-error") | not) and
    .[0].with == {flavor: "${{ inputs.flavor }}",
      "defer-lint-verdict": "${{ inputs.linters-with-open-findings != '\'''\'' }}"}) and
  (.jobs["scan-parallel"].steps[-2:] | all(.if | startswith("inputs.flavor == '\''go'\'' && "))) and
  .jobs["scan-cupcake"].env == .jobs["scan-go"].env and
  .jobs["scan-cupcake"].permissions == .jobs["scan-go"].permissions and
  (.jobs["scan-cupcake"].steps | map(select(.id != "scan"))) ==
    (.jobs["scan-go"].steps | map(select(.id != "scan" and
      .id != "current-actionlint-fixture" and .id != "current-zizmor-fixture"))) and
  (.jobs["scan-go"].steps[-2] |
    .id == "current-actionlint-fixture" and .if == "inputs.catalogue-fixture && inputs.use-current-actionlint" and
    (.run | contains("ACTION_ACTIONLINT") and contains(".files_number == 1")) and
    (has("continue-on-error") | not)) and
  (.jobs["scan-go"].steps[-1] |
    .id == "current-zizmor-fixture" and .if == "inputs.catalogue-fixture && inputs.use-current-zizmor" and
    (.run | contains("ACTION_ZIZMOR") and contains(".files_number == 1")) and
    (has("continue-on-error") | not)) and
  all(.jobs | to_entries[] | select(.key == "scan-cupcake" or .key == "scan-go");
    (.key | sub("^scan-"; "")) as $flavor |
    .value.if == ("inputs.flavor == "+($flavor | @sh)+" && !inputs.download-in-parallel") and
    (any(.value.steps[]; .id == "report" and
      .if == "${{ !cancelled() && (steps.scan.outcome == '\''success'\'' || steps.scan.outcome == '\''failure'\'') }}")) and
    (.value.steps |
      ([.[] | .uses // "" | select(startswith("oxsecurity/megalinter/flavors/"))] |
        length == 1 and (.[0] | startswith("oxsecurity/megalinter/flavors/"+$flavor+"@"))) and
      (map(.id) | index("scope") < index("workflow-queues") and
        index("workflow-queues") < index("current-actionlint") and
        index("current-actionlint") < index("current-zizmor") and
        index("current-zizmor") < index("copy-paste-policy") and
        index("copy-paste-policy") < index("scan") and index("schema-downloads") < index("scan") and
        index("scan") < index("report")) and
      (any(.[]; .id == "workflow-queues" and .if == "inputs.validate-workflow-queues" and
        (has("continue-on-error") | not))) and
      (any(.[]; .id == "current-actionlint" and .if == "inputs.use-current-actionlint" and
        .uses == "$/.github/actions/setup-current-actionlint" and
        (has("continue-on-error") | not))) and
      (any(.[]; .id == "current-zizmor" and .if == "inputs.use-current-zizmor" and
        .uses == "$/.github/actions/setup-current-zizmor" and
        (has("continue-on-error") | not))) and
      (any(.[]; .id == "copy-paste-policy" and .uses == "$/.github/actions/require-zero-jscpd" and
        (has("if") | not) and (has("continue-on-error") | not))) and
      (any(.[]; .id == "schema-downloads" and .uses == "$/.github/actions/retry-schema-downloads" and
        (has("if") | not) and (has("continue-on-error") | not))) and
      (any(.[]; .id == "unavailable-sites" and .uses == "$/.github/actions/tolerate-unavailable-sites" and
        (has("if") | not) and (has("continue-on-error") | not))) and
      (map(.id) | index("unavailable-sites") < index("scan")) and
      (any(.[]; .id == "unchecked-links" and .uses == "$/.github/actions/show-unchecked-links" and
        .if == "${{ !cancelled() }}" and ."continue-on-error" == true)) and
      (map(.id) | index("scan") < index("unchecked-links")) and
      (any(.[]; .id == "scan" and
        ."continue-on-error" == "${{ inputs.linters-with-open-findings != '\'''\'' }}")) and
      (any(.[]; .id == "report" and .uses == "$/.github/actions/read-megalinter-verdict" and
        .with == {"linters-with-open-findings": "${{ inputs.linters-with-open-findings }}",
          "required-linters": "${{ inputs.required-linters }}"})) and
      (any(.[]; .name == "Require a complete report with zero findings" and
        .if == "steps.report.outputs.clean != '\''true'\''" and (has("continue-on-error") | not)))))
' >/dev/null
export RUNNER_TEMP="$scratch"
yq -o=json . "$verdict_action" | jq -e '
  .inputs["required-linters"].default == "" and
  any(.runs.steps[]; .id == "report" and .env.REQUIRED_LINTERS == "${{ inputs.required-linters }}")
' >/dev/null
(
  # Execute the shipped step with offline transport and checksum controls.
  mkdir "$scratch/queue-bin"
  cat >"$scratch/queue-bin/curl" <<'STUB'
#!/usr/bin/env bash
until [[ "$1" == --output ]]; do shift || exit 2; done
printf '%s\n' "exit \"\${VALIDATOR_STATUS:?}\"" >"$2"
STUB
  cat >"$scratch/queue-bin/sha256sum" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
exit "$CHECKSUM_STATUS"
STUB
  chmod +x "$scratch/queue-bin/curl" "$scratch/queue-bin/sha256sum"
  export GITHUB_WORKSPACE="$scratch" SCAN_WORKSPACE=/github/workspace
  export GITHUB_ENV="$scratch/queue-env"
  queue_args="$(yq -er '.jobs.lint.steps[] | select(.id == "ml").env.ACTION_ACTIONLINT_ARGUMENTS' "$go_workflow")"
  export CHECKSUM_STATUS=0 VALIDATOR_STATUS=0 USE_CURRENT_ACTIONLINT=false
  PATH="$scratch/queue-bin:$PATH" bash --noprofile --norc -eo pipefail -c "$queue_precheck"
  grep -Fxq "ACTION_ACTIONLINT_ARGUMENTS=$queue_args" "$GITHUB_ENV"
  : >"$GITHUB_ENV"
  PATH="$scratch/queue-bin:$PATH" USE_CURRENT_ACTIONLINT=true bash --noprofile --norc -eo pipefail -c "$queue_precheck"
  [[ ! -s "$GITHUB_ENV" ]]
  for status_pair in '1 0' '0 1'; do
    read -r CHECKSUM_STATUS VALIDATOR_STATUS <<<"$status_pair"
    : >"$GITHUB_ENV"
    if PATH="$scratch/queue-bin:$PATH" bash --noprofile --norc -eo pipefail -c "$queue_precheck"; then
      echo 'The queue compatibility step must reject a bad checksum or a failed validator.' >&2
      exit 1
    fi
    [[ ! -s "$GITHUB_ENV" ]]
  done
)

report="$scratch/megalinter-report/mega-linter-report.json"
mkdir -p "$(dirname "$report")"
guard="$(yq -er '.runs.steps[] | select(.id == "report").run' "$verdict_action")"
go_gate="$(yq -er '.jobs["require-clean-megalinter"].steps[] | select(.name == "Require a clean report").run' "$go_workflow")"

copy_paste_setup="$(yq -er '.runs.steps[0].run' "$copy_paste_action")"
GITHUB_ENV="$scratch/copy-paste.env" bash -euo pipefail -c "$copy_paste_setup"
copy_paste_command="$(sed -n 's|^COPYPASTE_JSCPD_CLI_EXECUTABLE=/github/runner_temp/||p' "$scratch/copy-paste.env")"
test -x "$scratch/$copy_paste_command"
mkdir "$scratch/bin"
cat >"$scratch/bin/jscpd" <<'BASH'
#!/usr/bin/env bash
printf '%s\n' "$@"
exit "${JSCPD_STUB_STATUS:-0}"
BASH
chmod +x "$scratch/bin/jscpd"
(
  export PATH="$scratch/bin:$PATH"
  "$scratch/$copy_paste_command" --threshold 5 --ignore 'path with spaces/**' >"$scratch/copy-paste-arguments"
  printf '%s\n' --ignore 'path with spaces/**' --threshold 0 >"$scratch/expected-arguments"
  cmp "$scratch/expected-arguments" "$scratch/copy-paste-arguments"
  "$scratch/$copy_paste_command" --threshold=5 -t 6 -t7 -t=8 -- 'input with spaces' >"$scratch/copy-paste-arguments"
  printf '%s\n' --threshold 0 -- 'input with spaces' >"$scratch/expected-arguments"
  cmp "$scratch/expected-arguments" "$scratch/copy-paste-arguments"
  "$scratch/$copy_paste_command" -abt100 -st=75 -at 50 '-itest/**' -- -t >"$scratch/copy-paste-arguments"
  printf '%s\n' -ab -s -a '-itest/**' --threshold 0 -- -t >"$scratch/expected-arguments"
  cmp "$scratch/expected-arguments" "$scratch/copy-paste-arguments"
  result=0
  "$scratch/$copy_paste_command" --threshold --ignore another-path >/dev/null 2>"$scratch/copy-paste-error" || result=$?
  test "$result" = 2
  grep -Fq 'The copy-paste threshold option requires a value.' "$scratch/copy-paste-error"
  result=0
  "$scratch/$copy_paste_command" -abt -- >/dev/null 2>"$scratch/copy-paste-error" || result=$?
  test "$result" = 2
  grep -Fq 'The copy-paste threshold option requires a value.' "$scratch/copy-paste-error"
  result=0
  JSCPD_STUB_STATUS=1 "$scratch/$copy_paste_command" --threshold 5 >/dev/null || result=$?
  test "$result" = 1
)

workflow_gate="$(yq -er '.jobs.lint.steps[0].run' "$workflow")"
for results in 'cupcake success skipped skipped' 'go skipped success skipped' \
  'cupcake skipped skipped success' 'go skipped skipped success'; do
  read -r flavor cupcake_result go_result parallel_result <<<"$results"
  FLAVOR="$flavor" CUPCAKE_RESULT="$cupcake_result" GO_RESULT="$go_result" PARALLEL_RESULT="$parallel_result" \
    bash -euo pipefail -c "$workflow_gate"
done
for results in 'cupcake failure skipped skipped' 'cupcake cancelled skipped skipped' 'cupcake skipped skipped skipped' \
  'go skipped cancelled skipped' 'go success success skipped' 'unknown skipped skipped skipped' \
  'cupcake skipped skipped failure' 'go skipped skipped cancelled' 'cupcake success skipped success' \
  'go skipped failure success' 'unknown skipped skipped success'; do
  read -r flavor cupcake_result go_result parallel_result <<<"$results"
  if FLAVOR="$flavor" CUPCAKE_RESULT="$cupcake_result" GO_RESULT="$go_result" PARALLEL_RESULT="$parallel_result" \
    bash -euo pipefail -c "$workflow_gate" >"$scratch/route-error" 2>&1; then
    echo "Expected the reusable workflow to reject routing results '$results'." >&2
    exit 1
  fi
  grep -Fq 'The selected MegaLinter scan must finish with a clean verdict.' "$scratch/route-error"
done

yq -o=json . "$go_workflow" | jq -e '
  .jobs["require-clean-megalinter"].needs == ["changes", "lint"] and
  (.jobs["apply-fixes"].needs | index("require-clean-megalinter") == null) and
  (.jobs.lint.steps | map(.id) | index("copy-paste-policy") < index("ml")) and
  (.jobs.lint.steps[] | select(.id == "copy-paste-policy") |
    .uses == "$/.github/actions/require-zero-jscpd" and
    .if == "needs.changes.outputs.require-clean-megalinter == '\''true'\''" and
    (has("continue-on-error") | not)) and
  (.jobs.lint.steps | map(.id) | index("schema-downloads") < index("ml")) and
  (.jobs.lint.steps[] | select(.id == "schema-downloads") |
    .uses == "$/.github/actions/retry-schema-downloads" and
    (has("if") | not) and (has("continue-on-error") | not)) and
  (.jobs.lint.steps | map(.id) | index("unavailable-sites") < index("ml")) and
  (.jobs.lint.steps[] | select(.id == "unavailable-sites") |
    .uses == "$/.github/actions/tolerate-unavailable-sites" and
    (has("if") | not) and (has("continue-on-error") | not)) and
  (.jobs.lint.steps | map(.id) | index("ml") < index("unchecked-links")) and
  (.jobs.lint.steps[] | select(.id == "unchecked-links") |
    .uses == "$/.github/actions/show-unchecked-links" and
    .if == "${{ !cancelled() }}" and ."continue-on-error" == true) and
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
jq '.status = "error"' "$scratch/clean.json" >"$report"
expects_verdict false "a failed scan without counted findings"
jq '.return_code = 1' "$scratch/clean.json" >"$report"
expects_verdict false "a failing exit code without counted findings"

# A repository can name linters that still have findings. Every other linter must be
# clean, although the overall result of the scan is then an error.
jq '.status = "error" | .return_code = 1 | .linters = [
  {name: "BASH_SHFMT", status: "success", return_code: 0, files_number: 1,
    total_number_errors: 0, total_number_warnings: 0, number_fixed: 0},
  {name: "SPELL_CSPELL", status: "error", return_code: 1, files_number: 1,
    total_number_errors: 9, total_number_warnings: 0, number_fixed: 0}
]' "$scratch/clean.json" >"$scratch/open.json"
cp "$scratch/open.json" "$report"
expects_verdict false "findings when no linter is named"
export OPEN_FINDINGS=' SPELL_CSPELL '
expects_verdict true "findings in the named linter only"
(
  export REQUIRED_LINTERS=' BASH_SHFMT '
  expects_verdict true "the required tool passed while another tool has open findings"
  while IFS='|' read -r scenario mutation; do
    jq "$mutation" "$scratch/open.json" >"$report"
    expects_verdict false "$scenario"
  done <<'CASES'
no required result|del(.linters[0])
duplicate required result|.linters += [.linters[0]]
one empty result and one valid result|.linters += [.linters[0] | .files_number = 0]
missing file count|del(.linters[0].files_number)
zero files|.linters[0].files_number = 0
negative file count|.linters[0].files_number = -1
fractional file count|.linters[0].files_number = 0.5
text file count|.linters[0].files_number = "1"
null file count|.linters[0].files_number = null
boolean file count|.linters[0].files_number = true
CASES
  cp "$scratch/open.json" "$report"
  REQUIRED_LINTERS="BASH_SHFMT BASH_SHELLCHECK" expects_verdict false "a second required tool missing"
  grep -Fq 'BASH_SHELLCHECK must report one successful scan' "$scratch/error"
  REQUIRED_LINTERS='  ' expects_verdict false "a blank list of required tools"
  REQUIRED_LINTERS='::error::injected' expects_verdict false "a malformed linter name"
  [[ ! -s "$scratch/error" ]]
  REQUIRED_LINTERS=SPELL_CSPELL expects_verdict false "an exception cannot excuse a required result"

  unset OPEN_FINDINGS
  jq '.status = "success" | .return_code = 0 | .linters = [
    .linters[0], (.linters[0] | .name = "BASH_SHELLCHECK")
  ]' "$scratch/open.json" >"$scratch/strict.json"
  cp "$scratch/strict.json" "$report"
  export REQUIRED_LINTERS="BASH_SHFMT BASH_SHELLCHECK"
  expects_verdict true "both required tools passed without exceptions"
  while IFS='|' read -r scenario mutation; do
    jq "$mutation" "$scratch/strict.json" >"$report"
    expects_verdict false "$scenario despite an overall success"
  done <<'CASES'
unsuccessful result|.linters[1].status = "error"
failed exit code|.linters[1].return_code = 1
missing status|del(.linters[1].status)
missing exit code|del(.linters[1].return_code)
missing scan|del(.linters[1])
CASES
)
while IFS='|' read -r scenario mutation; do
  jq "$mutation" "$scratch/open.json" >"$report"
  expects_verdict false "$scenario"
done <<'CASES'
an error in another linter|.linters[0].total_number_errors = 1
a warning in another linter|.linters[0].total_number_warnings = 1
another linter that failed without a count|.linters[0] += {status: "error", return_code: 1}
another linter with a warning status|.linters[0].status = "warning"
a fix by the named linter|.linters[1].number_fixed = 1
a changed checkout|.has_updated_sources = 1
a named linter that did not run|del(.linters[1])
no scanned files|.linters[].files_number = 0
an empty list of linters|.linters = []
CASES
cp "$scratch/open.json" "$report"
OPEN_FINDINGS='SPELL_CSPELL COPYPASTE_JSCPD' expects_verdict false "a misspelled or disabled second name"
OPEN_FINDINGS='SPELL' expects_verdict false "a part of a linter name"
rm "$report"
expects_verdict false "a missing report with a named linter"

finished="$(yq -er '.runs.steps[] | select(.name == "Name linters that no longer have findings").run' "$verdict_action")"
cp "$scratch/open.json" "$report"
[[ -z "$(bash -euo pipefail -c "$finished")" ]]
jq '.linters[1] += {status: "success", return_code: 0, total_number_errors: 0}' "$scratch/open.json" >"$report"
expects_verdict true "a named linter without findings"
[[ "$(bash -euo pipefail -c "$finished")" == '::notice title=MegaLinter::SPELL_CSPELL has no findings left. Remove it from linters-with-open-findings.' ]]
unset OPEN_FINDINGS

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
# A listed name that the scan did not run is named, so a misspelling is easy to find.
jq '.linters[0].name = "SPELL_CSPELL"' "$scratch/clean.json" >"$report"
[[ "$(OPEN_FINDINGS='SPELL_CSPELL SPELL_CSPEL ::error::x' bash -euo pipefail -c "$annotations")" == '::warning title=MegaLinter::SPELL_CSPEL is in linters-with-open-findings, but the scan did not run it.' ]]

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
