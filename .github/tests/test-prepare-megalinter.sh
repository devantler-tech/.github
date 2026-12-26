#!/usr/bin/env bash
# A failed download may only make the scan slower: MegaLinter must still start, and must not be
# pointed at a database that is missing or incomplete.
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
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
  stub sha256sum 'cat >/dev/null; exit "${CHECKSUM_STATUS:-0}"'
  stub docker 'echo "$*" >>"$CALLS"; exit "${PULL_STATUS:-0}"'
  stub timeout 'shift 2; exec "$@"'
  stub tar 'cp "$(dirname "$0")/fake-grype" "$4/grype"'
  stub fake-grype '
    [[ "$2" != update ]] || echo data >"$GRYPE_DB_CACHE_DIR/vulnerability.db"
    [[ "$2" != "${GRYPE_FAILS_ON:-}" ]]'
}

# Runs the step for one flavor in a fresh runner folder. The remaining arguments are the faults.
prepare() {
  local flavor=$1
  shift
  runner="$scratch/runner-$((++runs))"
  mkdir -p "$runner/_temp" "$runner/repository/repository"
  env PATH="$scratch/bin:$PATH" CALLS="$runner/calls" GITHUB_ENV="$runner/env" \
    RUNNER_TEMP="$runner/_temp" GITHUB_WORKSPACE="$runner/repository/repository" \
    ACTION_PATH="$root/.github/actions/prepare-megalinter" FLAVOR="$flavor" "$@" \
    bash "$root/.github/actions/prepare-megalinter/prepare.sh" >"$runner/log" 2>&1
}
fail() {
  echo "TEST FAIL -- $1" >&2
  cat "$runner/log" >&2
  exit 1
}
runs=0

for flavor in cupcake go; do
  prepare "$flavor" || fail "$flavor: the preparation must succeed"
  cmp -s "$runner/_temp/run-megalinter/action.yaml" "$root/.github/actions/run-megalinter-$flavor/action.yaml" ||
    fail "$flavor: the next step must find the pinned action"
  grep -Eqx "pull --quiet ghcr\.io/oxsecurity/megalinter-$flavor:v[0-9]+\.[0-9]+\.[0-9]+" "$runner/calls" ||
    fail "$flavor: the image must have the version of the pinned action"
  grep -Fxq 'GRYPE_DB_CACHE_DIR=/github/runner_temp/grype-database' "$runner/env" ||
    fail "$flavor: the scan must use the prepared database"
done

for fault in CURL_STATUS=22 CHECKSUM_STATUS=1 GRYPE_FAILS_ON=update GRYPE_FAILS_ON=status; do
  prepare cupcake "$fault" || fail "$fault: the scan must still start"
  [[ ! -e "$runner/env" && ! -e "$runner/_temp/grype-database" ]] ||
    fail "$fault: the scan must not use an incomplete database"
  [[ -f "$runner/_temp/run-megalinter/action.yaml" ]] || fail "$fault: the pinned action is missing"
  grep -Fq '::warning::The vulnerability database could not be prepared.' "$runner/log" ||
    fail "$fault: the run must say why it is slower"
done

prepare cupcake PULL_STATUS=1 || fail 'a failed image download must not stop the scan'
[[ -s "$runner/env" ]] || fail 'a failed image download must not discard the database'

if prepare unknown; then fail 'an unknown flavor must be refused'; fi
if prepare cupcake GITHUB_WORKSPACE="$scratch/bin"; then fail 'an unexpected workspace must be refused'; fi
echo "PASS: $runs preparations, with and without failed downloads"
