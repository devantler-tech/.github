#!/bin/sh
# Runs inside the scanner image. Waits for the database that run.sh prepares meanwhile. Without it,
# grype downloads its own.
set -eu

directory=$(dirname "$0")
if [ "${1:-}" != version ]; then
  waited=0
  until [ -e "$directory/finished" ] || [ "$waited" -ge 180 ]; do
    sleep 1
    waited=$((waited + 1))
  done
  if [ -e "$directory/ready" ]; then
    export GRYPE_DB_CACHE_DIR="$directory/database"
  fi
fi
exec grype "$@"
