#!/usr/bin/env bash
# Preserve the scanner's working directory, inputs, and exit status.
set -euo pipefail

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
# Some hosted runners need HTTP/1.1 for Go's verified downloads. Both downloads are
# tried up to three times, so one lost connection does not fail the scan. The scan runs once.
download_godebug="${GODEBUG:+$GODEBUG,}http2client=0"
# This fixture requires the latest Go language version scanned by the catalogue.
compiler="$(GODEBUG="$download_godebug" GOTOOLCHAIN=auto \
  bash "$root/.scripts/retry.sh" go -C "$root/.github/tests/golangci-lint-fixture" env GOVERSION)"
if [[ ! $compiler =~ ^go[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  printf '%s\n' 'OSV source scan needs a stable fixture-compatible Go compiler.' >&2
  exit 1
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# Older releases crash on Go 1.27 code. "+auto" lets the scanner build with a
# newer compiler when its own release needs one.
GODEBUG="$download_godebug" GOBIN="$work" GOTOOLCHAIN="$compiler+auto" \
  bash "$root/.scripts/retry.sh" go install github.com/google/osv-scanner/v2/cmd/osv-scanner@v2.8.0
status=0
GOTOOLCHAIN="$compiler" "$work/osv-scanner" "$@" || status=$?
exit "$status"
