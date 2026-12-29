#!/usr/bin/env bash
# The scan must get its settings and keep failures unless the workflow will judge a fresh native
# report. A lost database download may only make it slower.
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
  stub curl '
    if [[ "${*: -1}" == */flavors/*/action.yml ]]; then
      echo "${*: -1}" >>"$CALLS"
      echo "  image: \"docker://${IMAGE:-ghcr.io/oxsecurity/megalinter-$FLAVOR:v1.2.3}\""
    else exit "${CURL_STATUS:-0}"; fi'
  stub sleep ''
  stub sha256sum 'cat >/dev/null; exit "${CHECKSUM_STATUS:-0}"'
  stub docker '
    printf "%s\n" "$@" >>"$CALLS"
    [[ "$1" != pull ]] || exit "${PULL_STATUS:-0}"
    until [[ -e "$RUNNER_TEMP/run-megalinter/finished" ]]; do /bin/sleep 0.1; done
    if [[ -v SCAN_REPORT ]]; then
      report="$RUNNER_TEMP/megalinter-report/mega-linter-report.json"
      mkdir -p "${report%/*}"
      printf "%s" "$SCAN_REPORT" >"$report"
    fi
    exit "${SCAN_STATUS:-0}"'
  stub timeout 'shift 2; exec "$@"'
  stub tar 'cp "$(dirname "$0")/fake-grype" "$4/grype"'
  stub fake-grype '
    [[ "$2" != update ]] || echo data >"$GRYPE_DB_CACHE_DIR/vulnerability.db"
    [[ "$2" != "${GRYPE_FAILS_ON:-}" ]]'
}

# The grype in the scanner image.
mkdir "$scratch/image"
# shellcheck disable=SC2016 # It expands this when it runs.
printf '#!/bin/sh\necho "${GRYPE_DB_CACHE_DIR:-none}"\n' >"$scratch/image/grype"
chmod +x "$scratch/image/grype"

# Runs the action for one flavor in a fresh runner folder. The remaining arguments are the faults.
run() {
  local flavor=$1
  shift
  runner="$scratch/runner-$((++runs))"
  report="$runner/_temp/megalinter-report/mega-linter-report.json"
  mkdir -p "$runner/_temp" "$runner/repository"
  : >"$runner/calls"
  if [[ -v PRIOR_REPORT ]]; then
    mkdir -p "${report%/*}"
    printf '%s' "$PRIOR_REPORT" >"$report"
  fi
  env -u DEFER_LINT_VERDICT -u SCAN_REPORT PATH="$scratch/bin:$PATH" CALLS="$runner/calls" RUNNER_TEMP="$runner/_temp" \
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
# Starts grype as the scan does, and prints the database that it is told to use.
database_of_grype() {
  PATH="$scratch/image:$PATH" "$runner/_temp/run-megalinter/grype-with-database" dir:.
}
runs=0

commit="$(sed -nE 's|.*megalinter/flavors/go@([^ ]+) .*|\1|p' "$root/.github/workflows/validate-go-project.yaml")"
for flavor in cupcake go; do
  run "$flavor" || fail "$flavor: a clean scan must pass"
  has "https://raw.githubusercontent.com/oxsecurity/megalinter/$commit/flavors/$flavor/action.yml" ||
    fail "$flavor: the pinned commit must decide which image runs"
  [[ "$(grep -Fxc "ghcr.io/oxsecurity/megalinter-$flavor:v1.2.3" "$runner/calls")" == 2 ]] ||
    fail "$flavor: that image must be downloaded and run"
  for argument in APPLY_FIXES CI=true GITHUB_WORKSPACE=/github/workspace \
    GITHUB_OUTPUT=/github/runner_temp/commands/output RUNNER_TEMP=/github/runner_temp \
    REPOSITORY_GRYPE_CLI_EXECUTABLE=/github/runner_temp/run-megalinter/grype-with-database \
    "$runner/repository:/github/workspace" "$runner/_temp:/github/runner_temp"; do
    has "$argument" || fail "$flavor: the scan did not get $argument"
  done
  for argument in FLAVOR SETTINGS ACTION_PATH ACTIONS_RUNTIME_TOKEN; do
    ! has "$argument" || fail "$flavor: the scan must not get $argument"
  done
  [[ "$(database_of_grype)" == "$runner/_temp/run-megalinter/database" ]] || fail "$flavor: grype must use the prepared database"
done

if run cupcake SCAN_STATUS=1; then fail 'a scan with findings must fail'; fi

finding_report='{
  "status":"error", "return_code":1, "has_updated_sources":0,
  "linters":[{"name":"JSON_JSONLINT", "status":"error", "return_code":1, "files_number":1,
    "total_number_errors":1, "total_number_warnings":0, "number_fixed":0}]
}'
if run cupcake SCAN_STATUS=1 SCAN_REPORT="$finding_report"; then
  fail 'a strict scan must fail even with a native report'
fi
[[ -s "$report" ]] || fail 'the strict fixture must have written a native report'

run cupcake SCAN_STATUS=1 SCAN_REPORT="$finding_report" DEFER_LINT_VERDICT=true \
  SETTINGS='{"APPLY_FIXES":"none","DEFER_LINT_VERDICT":"true"}' ||
  fail 'a scan with a fresh native report must let the workflow judge exit 1'
[[ -s "$report" && "$(<"$report")" == "$finding_report" ]] ||
  fail 'the deferred scan must leave the native report from the container for the workflow'
if grep -Eq '^DEFER_LINT_VERDICT(=|$)' "$runner/calls"; then
  fail 'the scan container must not get the workflow verdict setting'
fi

if run cupcake SCAN_STATUS=1 DEFER_LINT_VERDICT=true; then fail 'a missing native report must fail'; fi
has run || fail 'the missing-report fixture must start the scan'
if run cupcake SCAN_STATUS=1 SCAN_REPORT= DEFER_LINT_VERDICT=true; then fail 'an empty native report must fail'; fi
[[ -f "$report" && ! -s "$report" ]] || fail 'the empty-report fixture must write an empty file'

if PRIOR_REPORT="$finding_report" run cupcake SCAN_STATUS=1 DEFER_LINT_VERDICT=true; then
  fail 'a stale native report must fail'
fi
if has run; then fail 'a stale native report must be refused before the container starts'; fi

status=0
run cupcake SCAN_STATUS=125 SCAN_REPORT="$finding_report" DEFER_LINT_VERDICT=true || status=$?
[[ "$status" == 125 ]] || fail 'non-lint Docker failures must keep their exit status even with a fresh native report'
[[ -s "$report" ]] || fail 'the Docker failure fixture must have written a native report'

for fault in CURL_STATUS=22 CHECKSUM_STATUS=1 GRYPE_FAILS_ON=update GRYPE_FAILS_ON=status; do
  run cupcake "$fault" || fail "$fault: the scan must still run"
  has run || fail "$fault: the scan must still run"
  [[ "$(database_of_grype)" == none ]] || fail "$fault: grype must not use an incomplete database"
  grep -Fq '::warning::The vulnerability database could not be prepared.' "$runner/log" ||
    fail "$fault: the run must say why it is slower"
  if run cupcake "$fault" SCAN_STATUS=1; then fail "$fault: a scan with findings must fail"; fi
done

if run cupcake PULL_STATUS=1; then fail 'a scan without its image must fail'; fi
[[ "$(grep -Fxc pull "$runner/calls")" == 3 ]] || fail 'the image download must be tried three times'
if has run; then fail 'a scan without its image must not start'; fi

# Grype has to wait for a database that is still on its way, but never forever.
runner="$scratch/waiting"
mkdir -p "$runner/_temp/run-megalinter"
install -m 0755 "$action/grype-with-database.sh" "$runner/_temp/run-megalinter/grype-with-database"
(/bin/sleep 1 && touch "$runner/_temp/run-megalinter/ready" "$runner/_temp/run-megalinter/finished") &
[[ "$(PATH="${PATH#"$scratch/bin:"}" database_of_grype)" == "$runner/_temp/run-megalinter/database" ]] || fail 'grype did not wait'
rm "$runner/_temp/run-megalinter/"{ready,finished}
cp "$scratch/bin/sleep" "$scratch/image/sleep"
[[ "$(database_of_grype)" == none ]] || fail 'grype must give up on a database that never comes'

for image in '' example.com/other:v1.2.3 ghcr.io/oxsecurity/megalinter-go:v1.2.3; do
  if run cupcake IMAGE="${image:- }"; then fail "the image '$image' must be refused"; fi
  if has pull; then fail "the image '$image' must not be downloaded"; fi
done
if run cupcake SETTINGS='not json'; then fail 'a scan without its settings must fail'; fi
if has run; then fail 'a scan without its settings must not start'; fi
if run unknown; then fail 'an unknown flavor must be refused'; fi
echo "PASS: $runs runs, with and without failed downloads"
