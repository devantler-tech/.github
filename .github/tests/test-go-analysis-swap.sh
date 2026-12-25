#!/usr/bin/env bash
# Exercise the production setup/cleanup shells. Linux CI also activates real swap.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
workflow="$root/.github/workflows/validate-go-project.yaml"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fail() {
  echo "FAIL: $*" >&2
  exit 1
}

setup_count="$(yq '[.jobs.govulncheck.steps[] | select(.id == "scan-swap")] | length' "$workflow")"
[[ "$setup_count" == 1 ]] || fail 'scanner must prepare swap exactly once before scanning'
yq -r '.jobs.govulncheck.steps[] | select(.id == "scan-swap") | .run' "$workflow" >"$work/setup.sh"
yq -r '.jobs.govulncheck.steps[] | select(.id == "scan-swap-cleanup") | .run' "$workflow" >"$work/cleanup.sh"
[[ -s "$work/setup.sh" && -s "$work/cleanup.sh" ]] || fail 'missing swap shells'
[[ "$(yq -r '.jobs.govulncheck.steps[] | select(.id == "scan-swap-cleanup") | .if' "$workflow")" == *'always()'* ]] || fail 'cleanup must run after failed scans too'
ids="$(yq -r '.jobs.govulncheck.steps[].id // ""' "$workflow")"
[[ "$ids" == *'scan-swap'*'scan-clock'*'scan-timeout'*'scan-swap-cleanup'* ]] || fail 'swap must span both bounded scan attempts'
readonly_workflow="$root/.github/workflows/validate-go-project-readonly.yaml"
for step in scan-swap scan-swap-cleanup; do
  export step
  expected="$(yq -o=json '.jobs.govulncheck.steps[] | select(.id == strenv(step))' "$workflow")"
  actual="$(yq -o=json '.jobs.govulncheck.steps[] | select(.id == strenv(step))' "$readonly_workflow")"
  [[ "$actual" == "$expected" ]] || fail "the read-only workflow must keep the same $step step"
done

export RUNNER_TEMP="$work/runner" GITHUB_OUTPUT="$work/output"
mkdir -p "$RUNNER_TEMP"
: >"$GITHUB_OUTPUT"
if [[ "${1:-}" == --live ]]; then
  [[ "$(uname -s)" == Linux ]] || fail 'live swap proof requires Linux'
  bash "$work/setup.sh"
  SWAP_FILE="$(sed -n 's/^path=//p' "$GITHUB_OUTPUT")"
  export SWAP_FILE
  [[ -n "$SWAP_FILE" ]] || fail 'setup did not publish its owned swap path'
  # Preserve cleanup even if a native assertion fails.
  trap 'bash "$work/cleanup.sh"; rm -rf "$work"' EXIT
  [[ "$(stat -c %a "$SWAP_FILE")" == 600 ]] || fail 'swap must be private'
  bytes="$(swapon --show=NAME,SIZE --bytes --noheadings --raw | awk -v p="$SWAP_FILE" '$1 == p { print $2 }')"
  [[ "$bytes" =~ ^[0-9]+$ && "$bytes" -ge 8589930496 ]] || fail 'native kernel did not activate eight GiB of swap'
  [[ "$(cat /sys/module/zswap/parameters/enabled)" == Y ]] || fail 'the native kernel does not compress swapped memory'
  [[ "$(cat /sys/module/zswap/parameters/max_pool_percent)" == 40 ]] || fail 'the compressed pool has the wrong limit'
  [[ "$(cat /sys/module/zswap/parameters/compressor)" == lzo ]] || fail 'swapped memory uses an unmeasured compressor'
  bash "$work/cleanup.sh"
  [[ ! -e "$SWAP_FILE" ]] || fail 'native cleanup left its file behind'
  trap 'rm -rf "$work"' EXIT
  echo 'PASS: native kernel swap activation, private mode and cleanup'
  exit 0
fi

# Only privileged Linux host operations are substituted on the macOS agent host.
# Real mktemp/files and the actual production shells execute in every case.
mkdir -p "$work/bin"
export SWAP_TEST_STATE="$work/state" SWAP_TEST_LOG="$work/calls"
cat >"$work/bin/sudo" <<'SH'
#!/usr/bin/env bash
if [[ "$1" == sh ]]; then
  [[ "$*" == 'sh -c cd /sys/module/zswap/parameters && echo lzo >compressor && echo 40 >max_pool_percent && echo Y >enabled' ]] || exit 91
  echo compress >>"$SWAP_TEST_LOG"
  [[ "${SWAP_TEST_FAIL:-}" != compress ]]
  exit
fi
exec "$@"
SH
cat >"$work/bin/df" <<'SH'
#!/usr/bin/env bash
printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\nfixture 40000000 0 %s 0%% /\n' "${SWAP_TEST_FREE_KIB:-20971520}"
SH
cat >"$work/bin/fallocate" <<'SH'
#!/usr/bin/env bash
printf 'allocate %s\n' "$*" >>"$SWAP_TEST_LOG"
[[ "$1" == -l && "$2" == "${SWAP_TEST_BYTES:-8589934592}" && "$3" == -- && -f "$4" ]] || exit 90
[[ "${SWAP_TEST_FAIL:-}" != allocate ]]
SH
cat >"$work/bin/mkswap" <<'SH'
#!/usr/bin/env bash
[[ "${SWAP_TEST_FAIL:-}" != format ]]
SH
cat >"$work/bin/swapon" <<'SH'
#!/usr/bin/env bash
if [[ "$1" == --show=NAME ]]; then
  [[ "${SWAP_TEST_FAIL:-}" != readback ]] && cat "$SWAP_TEST_STATE"
else
  [[ "${SWAP_TEST_FAIL:-}" != activate ]] || exit 1
  printf '%s\n' "${!#}" >"$SWAP_TEST_STATE"
fi
SH
cat >"$work/bin/swapoff" <<'SH'
#!/usr/bin/env bash
rm -f "$SWAP_TEST_STATE"
SH
chmod +x "$work/bin/"*
export PATH="$work/bin:$PATH"

bash "$work/setup.sh"
SWAP_FILE="$(sed -n 's/^path=//p' "$GITHUB_OUTPUT")"
export SWAP_FILE
[[ -f "$SWAP_FILE" && "$(cat "$SWAP_TEST_STATE")" == "$SWAP_FILE" ]] || fail 'setup did not activate its owned file'
grep -qx compress "$SWAP_TEST_LOG" || fail 'setup did not compress swapped memory'
if [[ "$(uname -s)" == Darwin ]]; then mode="$(stat -f %Lp "$SWAP_FILE")"; else mode="$(stat -c %a "$SWAP_FILE")"; fi
[[ "$mode" == 600 ]] || fail 'swap file permissions are not private'
bash "$work/cleanup.sh"
[[ ! -e "$SWAP_FILE" && ! -e "$SWAP_TEST_STATE" ]] || fail 'cleanup failed to retire owned swap'
echo 'PASS: prepare, confirm and retire owned swap'

: >"$GITHUB_OUTPUT"
SWAP_TEST_FAIL="compress" bash "$work/setup.sh" >"$work/notice.log" || fail 'a kernel without compression must not fail the scan'
grep -q '^::notice::' "$work/notice.log" || fail 'missing compression must be reported'
SWAP_FILE="$(sed -n 's/^path=//p' "$GITHUB_OUTPUT")"
[[ -n "$SWAP_FILE" ]] || fail 'swap without compression was not published'
bash "$work/cleanup.sh"
: >"$GITHUB_OUTPUT"
SWAP_TEST_FREE_KIB=20971519 SWAP_TEST_BYTES=4294967296 bash "$work/setup.sh" >/dev/null || fail 'a smaller disk must get the smaller swap file'
SWAP_FILE="$(sed -n 's/^path=//p' "$GITHUB_OUTPUT")"
bash "$work/cleanup.sh"
echo 'PASS: no compression and a smaller disk still get swap'

for failure in allocate format activate readback; do
  export SWAP_TEST_FAIL="$failure"
  : >"$GITHUB_OUTPUT"
  if bash "$work/setup.sh" >"$work/failure.log" 2>&1; then fail "$failure must fail the preflight"; fi
  [[ ! -s "$GITHUB_OUTPUT" ]] || fail "$failure published unverified swap"
  [[ ! -e "$SWAP_TEST_STATE" ]] || fail "$failure left active swap behind"
  [[ -z "$(find "$RUNNER_TEMP" -name 'govulncheck-swap.*')" ]] || fail "$failure left its swap file behind"
  echo "PASS: $failure cannot publish successful preparation"
done
unset SWAP_TEST_FAIL
export SWAP_TEST_FREE_KIB=8000000
: >"$GITHUB_OUTPUT"
: >"$SWAP_TEST_LOG"
if bash "$work/setup.sh" >"$work/failure.log" 2>&1; then fail 'insufficient disk must fail before allocation'; fi
grep -q 'Insufficient disk' "$work/failure.log" || fail 'disk refusal failed for another reason'
[[ ! -s "$SWAP_TEST_LOG" && ! -s "$GITHUB_OUTPUT" ]] || fail 'disk refusal allocated or published swap'
echo 'PASS: insufficient disk fails before allocation'
