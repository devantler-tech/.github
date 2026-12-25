#!/usr/bin/env bash
# Download the modules the job needs before it builds, tests or lints, through the
# shared bounded retry, so a transient module-proxy or network error is retried
# instead of failing the job. Only the download is retried. With every module
# already in the restored cache, Go makes no network request. A checksum mismatch
# or a missing version fails every attempt and still fails the job.
set -euo pipefail
module="$1" retry="$2" toolchain="${3:-}"
cd "$module"
if [[ -n "$toolchain" ]]; then
  # Go keeps toolchains in the module cache as versions of this module and takes one from
  # there without a download, also when a different Go in a container shares the cache.
  platform="$(go env GOHOSTOS)-$(go env GOHOSTARCH)"
  if ! bash "$retry" go mod download "golang.org/toolchain@v0.0.1-go$toolchain.$platform"; then
    echo "::error::Could not download Go $toolchain after ${RETRY_MAX_ATTEMPTS:-3} attempts (see the errors above). No build, test or lint step ran." >&2
    exit 1
  fi
fi
# A vendoring module builds from vendor/, not the module cache. `go mod download`
# would still fetch every module there, adding a network dependency it never had.
if [[ -f vendor/modules.txt ]]; then
  echo 'The module vendors its dependencies; nothing to download.'
  exit 0
fi
if ! bash "$retry" go mod download; then
  echo "::error::Could not download the Go modules after ${RETRY_MAX_ATTEMPTS:-3} attempts (see the errors above). No build, test or lint step ran." >&2
  exit 1
fi
echo 'Every Go module the job needs is available.'
