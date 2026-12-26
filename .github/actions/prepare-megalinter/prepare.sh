#!/usr/bin/env bash
# GitHub downloads the image of a pinned Docker action before the first step, and nothing else can
# run meanwhile. An action in a local folder is only read when its step starts. So this puts the
# pinned action there, and downloads its image and the vulnerability database side by side.
#
# Only the copy has to succeed. If a download fails, MegaLinter does it again itself.
set -euo pipefail

source_action="$ACTION_PATH/../run-megalinter-$FLAVOR/action.yaml"
action="$RUNNER_TEMP/run-megalinter"
database="$RUNNER_TEMP/grype-database"

case "$FLAVOR" in
  cupcake | go) ;;
  *)
    echo '::error::MegaLinter flavor must be cupcake or go.'
    exit 1
    ;;
esac
# The next step names this folder relative to the workspace.
if [[ "$(realpath "$GITHUB_WORKSPACE/../../_temp")" != "$(realpath "$RUNNER_TEMP")" ]]; then
  echo "::error::The runner's temporary folder is not where the MegaLinter step expects it."
  exit 1
fi
mkdir -m 0755 "$action"
install -m 0644 "$source_action" "$action/action.yaml"

prepare_database() {
  # Any version that reads the same database format as the grype in the image will do. If the
  # formats ever differ, that grype downloads its own database.
  local version=0.121.0 directory="$RUNNER_TEMP/grype-download"
  local checksum=64e07133d3486115de647a66581461dccf5c732748a0a3119077395565f15519
  mkdir "$directory" "$database" &&
    curl --disable --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
      --retry 5 --retry-all-errors --max-time 60 --output "$directory/grype.tar.gz" \
      "https://github.com/anchore/grype/releases/download/v${version}/grype_${version}_linux_amd64.tar.gz" &&
    printf '%s  %s\n' "$checksum" "$directory/grype.tar.gz" | sha256sum --check --status &&
    tar -xzf "$directory/grype.tar.gz" -C "$directory" grype &&
    GRYPE_DB_CACHE_DIR="$database" timeout --kill-after=5s 300s "$directory/grype" db update &&
    GRYPE_DB_CACHE_DIR="$database" "$directory/grype" db status
}

prepare_database >"$RUNNER_TEMP/grype-database.log" 2>&1 &
database_job=$!

version="$(sed -nE "s|.*oxsecurity/megalinter/flavors/$FLAVOR@[0-9a-f]{40} # (v[0-9.]+)\$|\\1|p" "$source_action")"
docker pull --quiet "ghcr.io/oxsecurity/megalinter-$FLAVOR:$version" ||
  echo '::warning::The MegaLinter image could not be downloaded in advance. The scan downloads it itself.'

if wait "$database_job"; then
  # MegaLinter runs in a container that sees the runner's temporary folder here.
  echo 'GRYPE_DB_CACHE_DIR=/github/runner_temp/grype-database' >>"$GITHUB_ENV"
else
  rm -rf -- "$database"
  echo '::warning::The vulnerability database could not be prepared. The scan downloads it itself.'
fi
cat "$RUNNER_TEMP/grype-database.log"
