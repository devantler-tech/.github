#!/usr/bin/env bash
# Exercise the exact composite step with no access to the runner's real cleanup.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch/bin" "$scratch/workspace" "$scratch/temp" "$scratch/docker"
export DISK_FIXTURE="$scratch"
export GITHUB_WORKSPACE="$scratch/workspace"
export RUNNER_TEMP="$scratch/temp"

cat >"$scratch/bin/docker" <<'DOCKER'
#!/usr/bin/env bash
case "$DISK_CASE" in
  missing-docker) exit 1 ;;
  malformed-docker) printf '%s\n' relative ;;
  *) printf '%s\n' "$DISK_FIXTURE/docker" ;;
esac
DOCKER
cat >"$scratch/bin/df" <<'DF'
#!/usr/bin/env bash
if [[ "$*" == '-h /' ]]; then
  if [[ "$DISK_CASE" == initial-report-unavailable && ! -s "$DISK_FIXTURE/cleanup" ]]; then
    exit 7
  fi
  printf '%s\n' 'Root filesystem report'
  exit 0
fi
available=80740352
if [[ "${*: -1}" == "$DISK_FIXTURE/docker" ]]; then
  case "$DISK_CASE" in
    boundary) available=67108864 ;;
    low-docker|initial-report-unavailable) available=67108863 ;;
    inconsistent) available=94371841 ;;
    malformed) available=unknown ;;
    empty) exit 0 ;;
  esac
elif [[ "$DISK_CASE" == low-workspace && "${*: -1}" == "$GITHUB_WORKSPACE" ]]; then
  available=67108863
elif [[ "$DISK_CASE" == low-temp && "${*: -1}" == "$RUNNER_TEMP" ]]; then
  available=67108863
elif [[ "$DISK_CASE" == low-root && "${*: -1}" == / ]]; then
  available=67108863
fi
printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\nfixture 104857600 10485760 %s 10%% /\n' "$available"
case "$DISK_CASE" in
  extra) printf '%s\n' 'extra 2 0 2 0% /extra' ;;
  partial) exit 7 ;;
esac
DF
cat >"$scratch/bin/sudo" <<'SUDO'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$DISK_FIXTURE/cleanup"
exit "${DISK_CLEANUP_EXIT:-0}"
SUDO
chmod +x "$scratch/bin/docker" "$scratch/bin/df" "$scratch/bin/sudo"
export PATH="$scratch/bin:$PATH"

action="$root/.github/actions/reserve-megalinter-disk/action.yaml"
yq -er '.runs.steps[0].run' "$action" >"$scratch/step"
test -s "$scratch/step"

run_case() {
  local scenario="$1" expected="$2"
  : >"$scratch/cleanup"
  if ! DISK_CASE="$scenario" bash "$scratch/step" >"$scratch/output" 2>&1; then
    cat "$scratch/output" >&2
    printf 'FAIL: %s did not complete\n' "$scenario" >&2
    return 1
  fi
  if [[ "$(cat "$scratch/cleanup")" != "$expected" ]]; then
    printf 'FAIL: %s did not produce the expected cleanup decision\n' "$scenario" >&2
    return 1
  fi
  printf 'ok: %s\n' "$scenario"
}

run_case high ''
run_case boundary ''
cleanup='rm -rf -- /usr/local/lib/android /usr/share/dotnet'
for scenario in low-root low-workspace low-temp low-docker inconsistent malformed empty extra partial \
  missing-docker malformed-docker initial-report-unavailable; do
  run_case "$scenario" "$cleanup"
done

if DISK_CASE=low-root DISK_CLEANUP_EXIT=23 bash "$scratch/step" >"$scratch/output" 2>&1; then
  printf 'FAIL: a failed cleanup was reported as success\n' >&2
  exit 1
fi
printf 'ok: cleanup errors fail the action\n'

workflow="$root/.github/workflows/validate-megalinter.yaml"
for job in scan-cupcake scan-go; do
  JOB_ID="$job" yq -o=json '.jobs[strenv(JOB_ID)].steps' "$workflow" | jq -e '
    .[0].name == "Harden runner" and
    .[1].uses == "$/.github/actions/reserve-megalinter-disk" and
    .[2].name == "Checkout consumer"
  ' >/dev/null
done
printf 'ok: both workflows guard disk space before checkout\n'
