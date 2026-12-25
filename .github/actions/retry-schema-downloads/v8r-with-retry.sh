#!/usr/bin/env bash
# Run v8r, and never report success when it could not download a schema.
#
# MegaLinter starts v8r with --ignore-errors, so that files without a known
# schema pass. That option also hides a failed download: v8r then skips the
# files and exits 0. This script tries again, and fails if that does not help.
# v8r keeps finished downloads for ten minutes, so a new try only repeats the rest.
set -uo pipefail

waits=(10 30)
output=$(mktemp)
trap 'rm -f -- "$output"' EXIT

for ((try = 0; ; try++)); do
  status=0
  v8r "$@" >"$output" 2>&1 || status=$?

  # v8r starts its own errors with this mark. 99 means that a file is invalid.
  failed=$(grep -E '^[^[:alnum:]]*✖.* (Failed fetching|Malformed catalog at) ' "$output" | sort -u)
  if [[ -z "$failed" ]] || ((status == 99)); then
    cat -- "$output"
    exit "$status"
  fi
  ((try < ${#waits[@]})) || break

  echo "A schema download failed. Trying again in ${waits[try]} seconds."
  sleep "${waits[try]}"
done

cat -- "$output"
echo "The schema check could not download what it needs, so it did not check every file:"
printf '%s\n' "$failed"
exit 1
