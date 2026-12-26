#!/usr/bin/env bash
# The scan must get every setting and end with MegaLinter's own result. A lost database download
# may only make it slower.
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
action="$root/.github/actions/run-megalinter"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

mkdir "$scratch/bin"
stub() {
  printf '#!/usr/bin/env bash\n%s\n' "$2" >"$scratch/bin/$1"
  chmod +x "$scratch/bin/$1"
}
# shellcheck disable=SC2016 # The stubs expand these when they run.
{
  stub curl 'exit "${CURL_STATUS:-0}"'
  stub sleep ''
  stub sha256sum 'cat >/dev/null; exit "${CHECKSUM_STATUS:-0}"'
  stub docker '
    printf "%s\n" "$@" >>"$CALLS"
    if [[ "$1" == pull ]]; then exit "${PULL_STATUS:-0}"; else exit "${SCAN_STATUS:-0}"; fi'
  stub timeout 'shift 2; exec "$@"'
  stub tar 'cp "$(dirname "$0")/fake-grype" "$4/grype"'
  stub fake-grype '
    [[ "$2" != update ]] || echo data >"$GRYPE_DB_CACHE_DIR/vulnerability.db"
    [[ "$2" != "${GRYPE_FAILS_ON:-}" ]]'
}

# Runs the action for one flavor in a fresh runner folder. The remaining arguments are the faults.
run() {
  local flavor=$1
  shift
  runner="$scratch/runner-$((++runs))"
  mkdir -p "$runner/_temp" "$runner/repository"
  env PATH="$scratch/bin:$PATH" CALLS="$runner/calls" RUNNER_TEMP="$runner/_temp" \
    GITHUB_WORKSPACE="$runner/repository" GITHUB_OUTPUT="$runner/_temp/commands/output" \
    ACTIONS_RUNTIME_TOKEN=placeholder APPLY_FIXES=none \
    SETTINGS='{"APPLY_FIXES": "none", "FLAVOR": "x", "SETTINGS": ""}' \
    ACTION_PATH="$action" FLAVOR="$flavor" "$@" bash "$action/run.sh" >"$runner/log" 2>&1
}
fail() {
  echo "TEST FAIL -- $1" >&2
  cat "$runner/log" "$runner/calls" >&2
  exit 1
}
has() { grep -Fxq -- "$1" "$runner/calls"; }
runs=0

version="$(sed -nE 's|.*megalinter/flavors/go@.* # (v.*)|\1|p' "$root/.github/workflows/validate-go-project.yaml")"
for flavor in cupcake go; do
  run "$flavor" || fail "$flavor: a clean scan must pass"
  [[ "$(grep -Fxc "ghcr.io/oxsecurity/megalinter-$flavor:$version" "$runner/calls")" == 2 ]] ||
    fail "$flavor: the pinned version must be downloaded and run"
  for argument in APPLY_FIXES CI=true GITHUB_WORKSPACE=/github/workspace \
    GITHUB_OUTPUT=/github/runner_temp/commands/output RUNNER_TEMP=/github/runner_temp \
    GRYPE_DB_CACHE_DIR=/github/runner_temp/grype-database \
    "$runner/repository:/github/workspace" "$runner/_temp:/github/runner_temp"; do
    has "$argument" || fail "$flavor: the scan did not get $argument"
  done
  for argument in FLAVOR SETTINGS ACTION_PATH ACTIONS_RUNTIME_TOKEN; do
    ! has "$argument" || fail "$flavor: the scan must not get $argument"
  done
done

if run cupcake SCAN_STATUS=1; then fail 'a scan with findings must fail'; fi

for fault in CURL_STATUS=22 CHECKSUM_STATUS=1 GRYPE_FAILS_ON=update GRYPE_FAILS_ON=status; do
  run cupcake "$fault" || fail "$fault: the scan must still run"
  has run || fail "$fault: the scan must still run"
  if has GRYPE_DB_CACHE_DIR=/github/runner_temp/grype-database || [[ -e "$runner/_temp/grype-database" ]]; then
    fail "$fault: the scan must not use an incomplete database"
  fi
  if run cupcake "$fault" SCAN_STATUS=1; then fail "$fault: a scan with findings must fail"; fi
done

if run cupcake PULL_STATUS=1; then fail 'a scan without its image must fail'; fi
[[ "$(grep -Fxc pull "$runner/calls")" == 3 ]] || fail 'the image download must be tried three times'
if has run; then fail 'a scan without its image must not start'; fi

if run unknown; then fail 'an unknown flavor must be refused'; fi
echo "PASS: $runs runs, with and without failed downloads"
