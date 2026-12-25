#!/usr/bin/env bash
# The scanner action downloads its module dependencies and the scanner itself before
# the scan, through the shared bounded retry, so a module-proxy blip is retried instead
# of failing as a scan. Pin that wiring, then drive the real commands and the real
# retry helper; only the `go` process is a fixture.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
action="${1:-$root/.github/actions/govulncheck/action.yaml}"
fail() {
  echo "FAIL: $*" >&2
  exit 1
}

wiring="$(
  cat <<'JQ'
  .runs.steps as $steps |
  ($steps | map(.id // .name)) as $order |
  ($steps | map(select((.run // "") | contains("download.sh")))) as $download |
  ($steps | map(select((.run // "") | contains("go install")))) as $install |
  ($steps | map(select(.id == "scan"))) as $scan |
  ($download | length == 1) and ($scan | length == 1) and
  ($order | index("go-mod-cache")) < ($order | index($download[0].name)) and
  ($order | index($download[0].name)) < ($order | index("scan")) and
  $download[0].run == "bash \"$ACTION_PATH/download.sh\" \"$WORK_DIR\" \"$ACTION_PATH/../../../.scripts/retry.sh\"" and
  $download[0].env.ACTION_PATH == "${{ github.action_path }}" and
  $download[0].env.WORK_DIR == "${{ inputs.work-dir }}" and
  $download[0].env.RETRY_MAX_ATTEMPTS == "3" and
  $download[0].env.RETRY_BASE_DELAY == "5" and
  $download[0].env.GOTOOLCHAIN == $scan[0].env.GOTOOLCHAIN and
  ($download[0]["continue-on-error"] // false) == false and
  ($install | length == 1) and
  ($order | index($install[0].name)) < ($order | index("scan")) and
  ($install[0].run | test("^bash \"\\$ACTION_PATH/../../../.scripts/retry.sh\" go install golang.org/x/vuln/cmd/govulncheck@v[0-9.]+$")) and
  $install[0].env.ACTION_PATH == "${{ github.action_path }}" and
  $install[0].env.RETRY_MAX_ATTEMPTS == "3" and
  $install[0].env.RETRY_BASE_DELAY == "5" and
  $install[0].if == "${{ inputs.phase != 'scan' }}" and
  ($install[0]["continue-on-error"] // false) == false and
  .inputs.phase.default == "all" and
  $download[0].if == "${{ inputs.phase != 'scan' }}" and
  $scan[0].if == "${{ inputs.phase != 'prepare' }}" and
  ($scan[0].run | contains("retry") | not)
JQ
)"
yq -o=json . "$action" | jq -e "$wiring" >/dev/null ||
  fail 'the scan must follow one 3-attempt retried module download and scanner install during preparation'
[[ -f "$(dirname "$action")/../../../.scripts/retry.sh" ]] || fail 'the shared retry helper must resolve from the action'
echo 'PASS: the module download and the scanner install are tried 3 times before a scan that runs once'

if (($# > 0)); then exit 0; fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
# shellcheck source=.github/tests/download-wiring-cases.sh
source "$root/.github/tests/download-wiring-cases.sh"
blocks() { refuse_wiring "$action" "$work" "$@"; }
blocks 'a missing download' 'del(.runs.steps[] | select((.run // "") | contains("download.sh")))'
blocks 'a download after the scan' \
  '.runs.steps = ([.runs.steps[] | select((.run // "") | contains("download.sh") | not)] + [.runs.steps[] | select((.run // "") | contains("download.sh"))])'
blocks 'a download before the cache restore' \
  '.runs.steps = ([.runs.steps[] | select((.run // "") | contains("download.sh"))] + [.runs.steps[] | select((.run // "") | contains("download.sh") | not)])'
blocks 'an unbounded attempt count' '(.runs.steps[] | select((.run // "") | contains("download.sh")) | .env) |= del(.RETRY_MAX_ATTEMPTS)'
blocks 'more attempts' '(.runs.steps[] | select((.run // "") | contains("download.sh")) | .env.RETRY_MAX_ATTEMPTS) = "5"'
blocks 'a download that cannot fail the job' '(.runs.steps[] | select((.run // "") | contains("download.sh")) | .["continue-on-error"]) = true'
blocks 'a skippable download' '(.runs.steps[] | select((.run // "") | contains("download.sh")) | .if) = "false"'
blocks 'a skipped scan outside preparation' '(.runs.steps[] | select(.id == "scan") | .if) = "false"'
blocks 'a different Go toolchain from the scan' '(.runs.steps[] | select((.run // "") | contains("download.sh")) | .env.GOTOOLCHAIN) = "auto"'
install='.runs.steps[] | select((.run // "") | contains("go install"))'
blocks 'a scanner install without a retry' "($install | .run) |= sub(\"^.*retry.sh\\\" \", \"\")"
blocks 'an unbounded scanner install' "($install | .env) |= del(.RETRY_MAX_ATTEMPTS)"
blocks 'a scanner install that cannot fail the job' "($install | .[\"continue-on-error\"]) = true"
blocks 'a retried scan' "$(
  cat <<'JQ'
(.runs.steps[] | select(.id == "scan") | .run) = "bash \"$ACTION_PATH/../../../.scripts/retry.sh\" bash \"$ACTION_PATH/scan.sh\""
JQ
)"

# The load must cover exactly what the scan reads: the same ./... pattern, without tests.
script="$root/.github/actions/govulncheck/download.sh"
retry="$root/.scripts/retry.sh"
grep -qF "\"\${scan_command[@]}\" -format=json -scan=symbol ./...)" "$root/.github/actions/govulncheck/scan.sh" ||
  fail 'the scan must load ./... without tests, as the download does'
grep -qF "bash \"\$retry\" go list -deps ./... >/dev/null" "$script" ||
  fail 'the download must load the packages the scan reads, through the retry helper'
echo 'PASS: the download loads exactly the packages the scan reads'

# Drive the real download script and retry helper. The fixture `go` fails the
# first FAILURES loads the way the proxy does, then succeeds.
attempts="$(yq -r '.runs.steps[] | select((.run // "") | contains("download.sh")) | .env.RETRY_MAX_ATTEMPTS' "$action")"
mkdir -p "$work/bin" "$work/module with spaces"
cat >"$work/bin/go" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
printf '%s|%s\n' "$PWD" "$*" >>"$CALLS"
calls="$(wc -l <"$CALLS")"
if ((calls <= FAILURES)); then
  echo 'stream error: stream ID 1; INTERNAL_ERROR; received from peer' >&2
  exit 1
fi
echo 'example.com/m'
SH
chmod +x "$work/bin/go"
export PATH="$work/bin:$PATH" CALLS="$work/calls" RETRY_MAX_ATTEMPTS="$attempts" RETRY_BASE_DELAY=0
module="$work/module with spaces"
run() { # run <label> <failures> <want-exit> <want-calls> <expected-output>
  local label="$1" rc=0 out calls=0
  : >"$CALLS"
  out="$(cd "$work" && FAILURES="$2" bash "$script" "module with spaces" "$retry" 2>&1)" || rc=$?
  [[ -s "$CALLS" ]] && calls="$(wc -l <"$CALLS")"
  if [[ "$rc" != "$3" ]] || ((calls != $4)) || [[ "$out" != *"$5"* ]]; then
    printf 'FAIL: %s: wanted exit %s after %s loads with %s; got exit %s after %s loads\n%s\n' \
      "$label" "$3" "$4" "$5" "$rc" "$calls" "$out" >&2
    exit 1
  fi
  if grep -vqxF "$module|list -deps ./..." "$CALLS"; then
    fail "$label: Go ran outside the module or with other arguments: $(cat "$CALLS")"
  fi
  [[ "$out" != *'example.com/m'* ]] || fail "$label: the package listing must not reach the log"
  echo "PASS: $label"
}
run 'available packages load once' 0 0 1 'Every package the scan reads is available.'
run 'a transient proxy error is retried' 2 0 3 'Every package the scan reads is available.'
run 'an unreachable proxy fails naming the load' 3 1 3 'The scan did not run; this is not a vulnerability finding.'
echo 'PASS: module download retry and failure boundaries'

# Drive the install step exactly as the action writes it. A lost download is tried again; a
# lasting error, such as a wrong version, fails the job with Go's own message.
install_run="$(yq -r "$install | .run" "$action")"
attempts="$(yq -r "$install | .env.RETRY_MAX_ATTEMPTS" "$action")"
install_case() { # install_case <label> <failures> <want-exit> <want-calls>
  local rc=0 out calls
  : >"$CALLS"
  out="$(FAILURES="$2" ACTION_PATH="$root/.github/actions/govulncheck" RETRY_MAX_ATTEMPTS="$attempts" \
    bash -c "$install_run" 2>&1)" || rc=$?
  calls="$(grep -cF '|install golang.org/x/vuln/cmd/govulncheck@' "$CALLS")" || true
  [[ "$rc" == "$3" && "$calls" == "$4" ]] ||
    fail "$1: wanted exit $3 after $4 installs; got exit $rc after $calls: $out"
  [[ "$(grep -cF 'stream error: ' <<<"$out")" == "$(($2 < $4 ? $2 : $4))" ]] ||
    fail "$1: every failed install must keep Go's error in the log: $out"
  echo "PASS: $1"
}
install_case 'an available scanner installs once' 0 0 1
install_case 'a lost scanner download is retried' 2 0 3
install_case 'a scanner that never downloads fails the job' 9 1 3
