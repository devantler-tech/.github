#!/usr/bin/env bash
# Install one KSail release after comparing its archive with the release's published checksum.
# Nothing is unpacked or put on the path before the comparison succeeds.
set -euo pipefail

repository=devantler-tech/ksail
retry() { bash "$(dirname "${BASH_SOURCE[0]}")/../../.scripts/retry.sh" "$@"; }

case "${RUNNER_OS:-}/${RUNNER_ARCH:-}" in
  Linux/X64) platform=linux_amd64 ;;
  Linux/ARM64) platform=linux_arm64 ;;
  macOS/ARM64) platform=darwin_arm64 ;;
  *)
    echo "::error::KSail has no release for ${RUNNER_OS:-unknown} (${RUNNER_ARCH:-unknown}). Supported runners: Linux (X64, ARM64) and macOS (ARM64)." >&2
    exit 1
    ;;
esac

version="${KSAIL_VERSION:-latest}"
if [[ "$version" == latest ]]; then
  version="$(retry gh release view --repo "$repository" --json tagName --jq .tagName)"
fi
version="${version#v}"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]]; then
  echo "::error::'$version' is not a KSail version. Use a version such as 7.224.0, or latest." >&2
  exit 1
fi

archive="ksail_${version}_${platform}.tar.gz"
checksums="ksail_${version}_checksums.txt"
directory="$(mktemp -d "${RUNNER_TEMP:-/tmp}/setup-ksail.XXXXXX")"
echo "Installing $archive"
retry gh release download "v$version" --repo "$repository" --dir "$directory" --clobber \
  --pattern "$archive" --pattern "$checksums"

expected="$(awk -v name="$archive" '$2 == name { print $1 }' "$directory/$checksums")"
if [[ ! "$expected" =~ ^[0-9a-f]{64}$ ]]; then
  echo "::error::No single published checksum for $archive. Nothing was installed." >&2
  exit 1
fi
if command -v sha256sum >/dev/null; then
  actual="$(sha256sum "$directory/$archive")"
else
  actual="$(shasum -a 256 "$directory/$archive")"
fi
if [[ "${actual%% *}" != "$expected" ]]; then
  echo "::error::$archive does not match its published checksum. Nothing was installed." >&2
  exit 1
fi

mkdir "$directory/bin"
tar -xzf "$directory/$archive" -C "$directory/bin" ksail
"$directory/bin/ksail" --version
echo "$directory/bin" >>"$GITHUB_PATH"
