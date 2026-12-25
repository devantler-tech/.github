#!/usr/bin/env bash
# Runs inside the scan image, without a network, with the TruffleHog it ships.
# Arguments: the options MegaLinter adds, then the options our shared lint adds.
# A local server stands in for the service that a made-up secret belongs to.
set -euo pipefail

default=$1
shared=$2
work=$(mktemp -d)
server=
trap '[[ -z "$server" ]] || kill "$server"; rm -rf -- "$work"' EXIT

mkdir "$work/files"
echo 'madeup_token = madeup-0123456789abcdef' >"$work/files/settings.txt"
cat >"$work/detector.yml" <<'YAML'
detectors:
  - name: madeup
    keywords: [madeup]
    regex:
      token: 'madeup-[0-9a-f]{16}'
    verify:
      - endpoint: http://127.0.0.1:8978/
        unsafe: true
YAML

# check <answer of the service> <options> <expected exit> <findings>
check() {
  local answer=$1 options=$2 expected=$3 findings=$4 status=0
  if [[ "$answer" != none ]]; then
    node -e "require('http').createServer((q, r) => { r.statusCode = $answer; r.end(); }).listen(8978, '127.0.0.1')" &
    server=$!
    until (: </dev/tcp/127.0.0.1/8978) 2>/dev/null; do sleep 0.1; done
  fi
  # The options are plain words, so splitting them is intended.
  # shellcheck disable=SC2086
  trufflehog $options --config "$work/detector.yml" --json filesystem "$work/files" >"$work/found" 2>"$work/log" || status=$?
  if [[ -n "$server" ]]; then
    kill "$server"
    wait "$server" 2>/dev/null || true
    server=
  fi
  if [[ "$status" != "$expected" || "$(grep -c '"DetectorName"' "$work/found")" != "$findings" ]]; then
    echo "FAIL: service answers $answer, options $options: exit $status" >&2
    cat "$work/found" "$work/log" >&2
    exit 1
  fi
  echo "PASS: service answers $answer, options $options: exit $status, findings $findings"
}

# The fault itself: MegaLinter's own options drop a secret nobody could check.
check none "$default" 0 0
check 200 "$shared" 183 1
check none "$shared" 183 1
check 403 "$shared" 0 0
