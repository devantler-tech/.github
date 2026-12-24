#!/usr/bin/env bash
# Exercise the actual installer against controlled GitHub CLI and runner boundaries.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

installer="$root/actions/setup-ksail-cli/install.sh"
assets="$tmp/assets"
mkdir "$tmp/bin" "$tmp/payload" "$assets"

# The stub serves local files, so a test decides exactly what a release contains.
cat >"$tmp/bin/gh" <<'GH'
#!/usr/bin/env bash
set -euo pipefail
echo "$1 $2 ${3:-}" >>"$GH_CALLS"
if (( $(wc -l <"$GH_CALLS") <= FAIL_COUNT )); then exit 42; fi
case "$1 $2" in
  'release view') echo v9.8.7 ;;
  'release download')
    shift 3
    while (( $# )); do
      case "$1" in
        --dir) dir="$2"; shift 2 ;;
        --pattern) cp "$ASSETS/$2" "$PENDING/"; shift 2 ;;
        --repo) [[ "$2" == devantler-tech/ksail ]] || exit 98; shift 2 ;;
        --clobber) shift ;;
        *) exit 99 ;;
      esac
    done
    mv "$PENDING"/* "$dir/"
    ;;
  *) exit 97 ;;
esac
GH
cat >"$tmp/payload/ksail" <<'KSAIL'
#!/usr/bin/env bash
echo "ksail version 9.8.7"
KSAIL
chmod +x "$tmp/bin/gh" "$tmp/payload/ksail"

digest() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }
sums="$assets/ksail_9.8.7_checksums.txt"
publish() {
  : >"$sums"
  local platform
  for platform in linux_amd64 linux_arm64 darwin_arm64; do
    tar -czf "$assets/ksail_9.8.7_$platform.tar.gz" -C "$tmp/payload" ksail
    printf '%s  ksail_9.8.7_%s.tar.gz\n' "$(digest "$assets/ksail_9.8.7_$platform.tar.gz")" "$platform" >>"$sums"
  done
}

export PATH="$tmp/bin:$PATH" ASSETS="$assets" PENDING="$tmp/pending" GH_CALLS="$tmp/calls"
export RETRY_BASE_DELAY=0 RETRY_MAX_ATTEMPTS=3 RETRY_MAX_DELAY=0 FAIL_COUNT=0
export RUNNER_OS RUNNER_ARCH KSAIL_VERSION
case_number=0

# check <name> <ok|fail> <text expected in the output>
check() {
  local name="$1" expected="$2" text="$3" status=0
  case_number=$((case_number + 1))
  export RUNNER_TEMP="$tmp/run$case_number" GITHUB_PATH="$tmp/path$case_number"
  mkdir -p "$RUNNER_TEMP" "$PENDING"
  : >"$GITHUB_PATH"
  : >"$GH_CALLS"
  bash "$installer" >"$tmp/output" 2>&1 || status=$?
  local problem=''
  grep -qF -- "$text" "$tmp/output" || problem='expected text is missing'
  if [[ "$expected" == ok ]]; then
    [[ "$status" == 0 ]] || problem="exit $status"
    [[ -s "$GITHUB_PATH" && -x "$(cat "$GITHUB_PATH")/ksail" ]] || problem='ksail is not on the path'
  else
    [[ "$status" != 0 ]] || problem='unexpected success'
    [[ ! -s "$GITHUB_PATH" ]] || problem='a refused download reached the path'
    [[ -z "$(find "$RUNNER_TEMP" -name ksail -type f)" ]] || problem='a refused download was unpacked'
  fi
  if [[ -n "$problem" ]]; then
    echo "FAIL: $name ($problem)" >&2
    cat "$tmp/output" >&2
    exit 1
  fi
  echo "PASS: $name"
}

publish
RUNNER_OS=Linux RUNNER_ARCH=X64 KSAIL_VERSION=9.8.7
check 'installs a chosen version on Linux amd64' ok 'ksail version 9.8.7'
if grep -q 'release view' "$GH_CALLS"; then
  echo 'FAIL: a chosen version must not look up the newest one' >&2
  exit 1
fi
RUNNER_ARCH=ARM64
check 'installs on Linux arm64' ok 'ksail_9.8.7_linux_arm64.tar.gz'
RUNNER_OS=macOS
check 'installs on macOS arm64' ok 'ksail_9.8.7_darwin_arm64.tar.gz'
RUNNER_OS=Linux RUNNER_ARCH=X64 KSAIL_VERSION=v9.8.7
check 'accepts a leading v' ok 'ksail version 9.8.7'
KSAIL_VERSION=latest
check 'finds the newest release' ok 'ksail version 9.8.7'
KSAIL_VERSION=9.8.7 FAIL_COUNT=2
check 'recovers from a brief download failure' ok 'ksail version 9.8.7'
FAIL_COUNT=3
check 'stops when the download keeps failing' fail ''
FAIL_COUNT=0

RUNNER_OS=Windows
check 'names the supported runners' fail 'Linux (X64, ARM64) and macOS (ARM64)'
RUNNER_OS=macOS RUNNER_ARCH=X64
check 'refuses macOS on Intel, which has no release archive' fail 'Linux (X64, ARM64) and macOS (ARM64)'
RUNNER_OS=Linux KSAIL_VERSION='9.8.7/../x'
check 'refuses a malformed version' fail 'is not a KSail version'

KSAIL_VERSION=9.8.7
printf '%064d  ksail_9.8.7_linux_amd64.tar.gz\n' 0 >"$sums"
check 'refuses a download that does not match its checksum' fail 'does not match its published checksum'
echo 'unrelated  other.tar.gz' >"$sums"
check 'refuses a download without a published checksum' fail 'No single published checksum'
