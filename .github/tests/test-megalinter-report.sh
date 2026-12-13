#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
workflow="$root/.github/workflows/validate-megalinter.yaml"
production_pin="$(yq -er '.jobs.lint.steps[] | select(.id == "scan").uses' "$workflow")"
go_pin="$(yq -er '.jobs.lint.steps[] | select(.id == "scan-go").uses' "$workflow")"
shared_go_pin="$(yq -er '.jobs.lint.steps[] | select(.id == "ml").uses' \
  "$root/.github/workflows/validate-go-project.yaml")"
advisory_pin="$(yq -er '.jobs["test-megalinter-advisory"].steps[] | select(.id == "scan").uses' \
  "$root/.github/workflows/ci.yaml")"
if [[ "$production_pin" != oxsecurity/megalinter/flavors/cupcake@* || "$production_pin" != "$advisory_pin" ]]; then
  echo 'The required gate and its advisory fixture must use the same pinned MegaLinter action.' >&2
  exit 1
fi
if ! [[ "$go_pin" == "$shared_go_pin" && "$shared_go_pin" == "oxsecurity/megalinter/flavors/go@${production_pin##*@}" ]]; then
  echo 'Both required gate flavors and the shared Go workflow must use the same MegaLinter revision.' >&2
  exit 1
fi

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

scope="$(yq -er '.jobs.lint.steps[] | select(.id == "scope").run' "$workflow")"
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
  bash -euo pipefail -c "$scope" > "$scratch/unknown.log" 2>&1; then
  echo 'The required gate must reject unsupported MegaLinter flavors.' >&2
  exit 1
fi
grep -Fq 'MegaLinter flavor must be cupcake or go.' "$scratch/unknown.log"
[[ ! -e "$scratch/refused-unknown" ]]

export RUNNER_TEMP="$scratch"
report="$scratch/megalinter-report/mega-linter-report.json"
mkdir -p "$(dirname "$report")"
guard="$(yq -er '.jobs.lint.steps[] | select(.id == "report").run' "$workflow")"

jq -n '{
  status: "success",
  return_code: 0,
  has_updated_sources: 0,
  linters: [{files_number: 1, total_number_errors: 0, total_number_warnings: 0, number_fixed: 0}]
}' > "$scratch/clean.json"

refuses_report() {
  local scenario="$1"
  if bash -euo pipefail -c "$guard" > "$scratch/output" 2>&1; then
    echo "Expected the report gate to reject $scenario" >&2
    exit 1
  fi
  grep -Fq 'MegaLinter must scan files and report zero findings and fixes.' "$scratch/output"
}

cp "$scratch/clean.json" "$report"
bash -euo pipefail -c "$guard"

rm "$report"
refuses_report "a missing report"
echo '{' > "$report"
refuses_report "malformed JSON"

jq '.linters = []' "$scratch/clean.json" > "$report"
refuses_report "an empty linter list"
jq '.linters[0].files_number = 0' "$scratch/clean.json" > "$report"
refuses_report "a scan that examined no files"
jq '.linters[0].total_number_errors = 1' "$scratch/clean.json" > "$report"
refuses_report "a reported error with exit zero"
jq '.linters[0].total_number_warnings = 1' "$scratch/clean.json" > "$report"
refuses_report "a reported warning with exit zero"
jq '.has_updated_sources = 1' "$scratch/clean.json" > "$report"
refuses_report "a checkout changed by the scan"

echo 'MegaLinter report gate validated the clean and refusal cases.'
