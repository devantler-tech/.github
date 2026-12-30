#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fail() {
  echo "FAIL: $*" >&2
  exit 1
}
workflow="${1:-$root/.github/workflows/validate-go-project.yaml}"
yq -o=json '.' "$workflow" >"$work/workflow.json"
# shellcheck disable=SC2016 # Literal GitHub expressions are the source contract.
cat >"$work/contract.jq" <<'JQ'
 .on.workflow_call.inputs["go-memory-limit"].type == "string" and
 .on.workflow_call.inputs["go-memory-limit"].default == "8GiB" and
 (.concurrency.group | contains("inputs.go-memory-limit")) and
 ([.jobs | to_entries[] | select(.value.env.GOMEMLIMIT != null)] as $jobs |
  (["deadcode", "govulncheck"] - [$jobs[].key] | length) == 0 and all($jobs[];
    .value.env.GOMEMLIMIT == "8GiB" and
    .value.env.GO_MEMORY_LIMIT == "${{ toJSON(inputs) == '{}' && '8GiB' || inputs.go-memory-limit }}" and
    (.value.steps as $steps |
      [$steps[] | select(.id == "memory-limit")] as $guard |
      ($guard | length) == 1 and $guard[0].shell == "bash" and
      ($guard[0] | has("if") or has("continue-on-error") | not) and
      ($guard[0].run | contains("validate-go-memory-limit.sh") and contains("$GO_MEMORY_LIMIT") and contains("$GITHUB_ENV")) and
      ([$steps[] | select(.with.path == ".devantler-tech-actions") |
        .with.repository == "${{ job.workflow_repository }}" and .with.ref == "${{ job.workflow_sha }}" and .with["persist-credentials"] == false] == [true]) and
      ([range(0; $steps|length) | select($steps[.].with.path == ".devantler-tech-actions")][0] <
       [range(0; $steps|length) | select($steps[.].id == "memory-limit")][0]) and
      all(range(0; $steps|length); . as $i |
        if (($steps[$i].uses // "" | startswith("actions/setup-go@")) or
           ($steps[$i].id // "") == "scan" or ($steps[$i].run // "" | test("(^|\\n) *go |deadcode -test")))
        then [range(0; $steps|length) | select($steps[.].id == "memory-limit")][0] < $i else true end))))
JQ
jq -e -f "$work/contract.jq" "$work/workflow.json" >/dev/null || fail 'Go memory override interface or preflight wiring'
# golangci-lint takes no caller value, so its cap is a literal on the lint step itself.
jq -e '[.jobs["golangci-lint"].steps[] | select(.uses // "" | startswith("golangci/golangci-lint-action@")) | .env.GOMEMLIMIT] == ["8GiB"]' "$work/workflow.json" >/dev/null ||
  fail 'Go memory override interface or preflight wiring: golangci-lint step must set GOMEMLIMIT 8GiB'

# Cloudflare runs gosec separately with the same cap, before the fix exporter.
cat >"$work/gosec-contract.jq" <<'JQ'
def steps_with_id($id): map(select(.value.id == $id));
.jobs["golangci-lint"].steps | to_entries |
steps_with_id("golangci-lint") as $lint |
steps_with_id("gosec-by-package") as $gosec |
steps_with_id("fixes") as $fixes |
"github.repository == 'devantler-tech/provider-cloudflare'" as $cloudflare |
select(
  ($lint | length) == 1 and ($gosec | length) == 1 and ($fixes | length) == 1 and
  $gosec[0].key == ($lint[0].key + 1) and $gosec[0].key < $fixes[0].key and
  ($lint[0].value.uses // "" | startswith("golangci/golangci-lint-action@")) and
  $lint[0].value.with.args == ("${{ " + $cloudflare + " && '--fix --disable=gosec' || '--fix' }}") and
  $fixes[0].value.uses == "$/.github/actions/prepare-fixes" and
  ($gosec[0].value | .if == $cloudflare and .shell == "bash" and
    .env.GOMEMLIMIT == $lint[0].value.env.GOMEMLIMIT and
    (has("continue-on-error") | not) and (.run | type == "string" and length > 0))
) | $gosec[0].value
JQ
jq -e -f "$work/gosec-contract.jq" "$work/workflow.json" >"$work/gosec-step.json" ||
  fail 'Cloudflare gosec must run immediately after the scoped lint action and before fix export under the same memory cap'
jq -r '.run' "$work/gosec-step.json" >"$work/gosec.sh"
gosec_limit="$(jq -r '.env.GOMEMLIMIT' "$work/gosec-step.json")"

module="$work/module with spaces"
mkdir -p "$work/bin" "$module/internal/broken" "$module/internal/later"
cat >"$work/bin/go" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
[[ "$#" == 4 && "$1" == list && "$2" == -f && "$3" == '{{.Dir}}' && "$4" == ./... ]]
printf 'go list\n' >>"$GOSEC_TEST_CALLS"
case "$GOSEC_TEST_CASE" in
  empty) exit 0 ;;
  incomplete) printf '%s\n' "$PWD"; exit 23 ;;
esac
printf '%s\n' "$PWD" "$PWD/internal/broken" "$PWD/internal/later"
SH
cat >"$work/bin/golangci-lint" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
[[ "$#" == 4 && "$1" == run && "$2" == --fix && "$3" == --enable-only=gosec && "$GOMEMLIMIT" == 8GiB ]]
printf '%s\n' "$4" >>"$GOSEC_TEST_CALLS"
[[ "$GOSEC_TEST_CASE" != finding || "$4" != "$PWD/internal/broken" ]]
SH
chmod +x "$work/bin/go" "$work/bin/golangci-lint"

check_gosec() {
  local scenario="$1" expected_result="$2" expected_calls="$3" result=failure
  : >"$work/gosec-calls"
  if (
    cd "$module" &&
      PATH="$work/bin:$PATH" GOMEMLIMIT="$gosec_limit" GOSEC_TEST_CASE="$scenario" GOSEC_TEST_CALLS="$work/gosec-calls" \
        bash --noprofile --norc -eo pipefail "$work/gosec.sh"
  ) >"$work/output" 2>&1; then
    result=success
  fi
  [[ "$result" == "$expected_result" ]] || fail "gosec $scenario returned $result: $(cat "$work/output")"
  [[ "$(cat "$work/gosec-calls")" == "$expected_calls" ]] || fail "gosec $scenario used unexpected commands: $(cat "$work/gosec-calls")"
}
all_packages="$(printf '%s\n' 'go list' "$module" "$module/internal/broken" "$module/internal/later")"
check_gosec complete success "$all_packages"
check_gosec incomplete failure 'go list'
check_gosec empty failure 'go list'
check_gosec finding failure "$all_packages"
echo 'PASS: Cloudflare gosec wiring, bounded package scans, incomplete and empty inventory rejection, and continued scans after a finding'

# Exercise the shipped preflight and actual Go runtime, never a second parser.
cat >"$work/probe.go" <<'GO'
package main
import ("fmt"; "runtime/debug")
func main() { fmt.Print(debug.SetMemoryLimit(-1)) }
GO
go build -o "$work/probe" "$work/probe.go"
for job in deadcode govulncheck; do
  yq -r ".jobs[\"$job\"].steps[] | select(.id == \"memory-limit\") | .run" "$workflow" >"$work/preflight"
  mkdir -p "$work/workspace/.devantler-tech-actions/.github/scripts"
  cp "$root/.github/scripts/validate-go-memory-limit.sh" "$work/workspace/.devantler-tech-actions/.github/scripts/"
  for value in 4GiB 8GiB 08GiB 8589934592 8589934592B 8388608KiB 8192MiB 000000000000000000008GiB; do
    : >"$work/env"
    GO_MEMORY_LIMIT="$value" GITHUB_WORKSPACE="$work/workspace" GITHUB_ENV="$work/env" \
      bash -euo pipefail "$work/preflight" >"$work/output" 2>&1 || fail "$job rejected $value"
    [[ "$(cat "$work/env")" == "GOMEMLIMIT=$value" ]] || fail "$job did not export exactly the validated limit"
    expected=8589934592
    [[ "$value" != 4GiB ]] || expected=4294967296
    [[ "$(GOMEMLIMIT="$value" "$work/probe")" == "$expected" ]] || fail "$job disagrees with Go for $value"
  done
  for value in '' 12GB 8589934593B 9GiB 010GiB 1TiB 9999999999999999999 '8/0' $'4GiB\nINJECT=true'; do
    : >"$work/env"
    if GO_MEMORY_LIMIT="$value" GITHUB_WORKSPACE="$work/workspace" GITHUB_ENV="$work/env" \
      bash -euo pipefail "$work/preflight" >"$work/output" 2>&1; then fail "$job accepted unsafe input"; fi
    [[ ! -s "$work/env" ]] || fail "$job exported an invalid limit"
  done
done
echo 'PASS: memory override wiring, literal lint cap, 16 native Go observations and 18 rejected invalid overrides'
