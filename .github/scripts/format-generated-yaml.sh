#!/usr/bin/env bash
# Use the Prettier version installed by the pinned MegaLinter image.
set -euo pipefail

if [[ $# != 1 ]]; then
  echo 'usage: format-generated-yaml.sh <destination>' >&2
  exit 2
fi

destination="$1"
formatted="$(mktemp "${destination}.XXXXXX")"
trap 'rm -f -- "$formatted"' EXIT

npx --yes --package=prettier@3.9.10 -- prettier --parser yaml >"$formatted"
chmod 0644 "$formatted"
mv -f -- "$formatted" "$destination"
