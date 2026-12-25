#!/usr/bin/env bash
# Run `go mod tidy`, and run it again only when a module download failed in transit.
# Tidy writes go.mod and go.sum only when it succeeds, and it keeps the modules it already
# downloaded, so a new attempt continues where the last one stopped. Any other failure,
# such as a checksum mismatch or a missing version, ends the job on its first occurrence,
# even when a transport error appears next to it. Each attempt's errors stay in the log.
set -euo pipefail
module="$1"
max_attempts="${TIDY_MAX_ATTEMPTS:-3}"
delay="${TIDY_BASE_DELAY:-5}"
cd "$module"

errors="$(mktemp)"
trap 'rm -f "$errors"' EXIT

transport='TLS handshake timeout|bad record MAC|i/o timeout|connection reset by peer|connection refused|connection timed out|network is unreachable|no route to host|broken pipe|temporary failure in name resolution|server misbehaving|server closed idle connection|unexpected EOF$|: EOF$|stream error: |http2: |Client\.Timeout exceeded|context deadline exceeded|: (429|500|502|503|504) [A-Z]'
permanent='checksum mismatch|SECURITY ERROR|unknown revision|no matching versions|errors parsing|: (400|401|403|404|410) [A-Z]'

for ((attempt = 1; ; attempt++)); do
  status=0
  go mod tidy 2>&1 | tee "$errors" >&2 || status="${PIPESTATUS[0]}"
  if ((status == 0)); then exit 0; fi
  if grep -qiE "$permanent" "$errors" || ! grep -qiE "$transport" "$errors"; then
    exit "$status"
  fi
  if ((attempt >= max_attempts)); then
    echo "::error::go mod tidy could not download the modules after $max_attempts attempts (see the errors above)." >&2
    exit "$status"
  fi
  echo "::warning::go mod tidy lost a module download; attempt $attempt/$max_attempts, retrying in ${delay}s" >&2
  sleep "$delay"
  delay=$((delay * 2))
done
