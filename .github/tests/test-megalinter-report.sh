#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
export RUNNER_TEMP="$scratch"
report="$scratch/megalinter-report/mega-linter-report.json"
mkdir -p "$(dirname "$report")"
guard="$(yq -r '.jobs.lint.steps[] | select(.id == "report") | .run' \
  "$root/.github/workflows/validate-megalinter.yaml")"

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
