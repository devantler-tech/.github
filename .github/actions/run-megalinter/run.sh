#!/usr/bin/env bash
# GitHub downloads the image of a Docker action before the first step, and nothing else can run
# meanwhile. So this starts the image itself, and downloads the vulnerability database while the
# image loads. If the database can't be prepared, MegaLinter downloads it itself as before.
set -euo pipefail

case "$FLAVOR" in
  cupcake | go) ;;
  *)
    echo '::error::MegaLinter flavor must be cupcake or go.'
    exit 1
    ;;
esac

# Dependabot updates the version there. CI requires the same one everywhere.
pinned="$ACTION_PATH/../../workflows/validate-go-project.yaml"
version="$(sed -nE 's|.*uses: oxsecurity/megalinter/flavors/go@[0-9a-f]{40} # (v[0-9]+\.[0-9]+\.[0-9]+)$|\1|p' "$pinned")"
if ! [[ "$version" =~ ^v[0-9.]+$ ]]; then
  echo '::error::The shared Go workflow must name exactly one MegaLinter version.'
  exit 1
fi
image="ghcr.io/oxsecurity/megalinter-$FLAVOR:$version"
database="$RUNNER_TEMP/grype-database"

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

echo "::group::Download $image and the vulnerability database"
prepare_database >"$RUNNER_TEMP/grype-database.log" 2>&1 &
database_job=$!
for delay in 5 15 0; do
  docker pull --quiet "$image" && break
  if ((delay == 0)); then
    echo '::error::The MegaLinter image could not be downloaded.'
    exit 1
  fi
  sleep "$delay"
done
arguments=()
if wait "$database_job"; then
  arguments+=(--env GRYPE_DB_CACHE_DIR=/github/runner_temp/grype-database)
else
  rm -rf -- "$database"
  echo '::warning::The vulnerability database could not be prepared. The scan downloads it itself.'
fi
cat "$RUNNER_TEMP/grype-database.log"
echo '::endgroup::'

# Pass on the settings, and the GitHub values with the folders as the container sees them.
while IFS= read -r name; do
  arguments+=(--env "$name")
done < <(jq -r 'keys[] | select(IN("ACTION_PATH", "FLAVOR", "SETTINGS") | not)' <<<"$SETTINGS")
while IFS= read -r name; do
  value="${!name}"
  value="${value/#"$GITHUB_WORKSPACE"//github/workspace}"
  arguments+=(--env "$name=${value/#"$RUNNER_TEMP"//github/runner_temp}")
done < <(compgen -e | grep -E '^(GITHUB|RUNNER)_' | grep -Ev '^GITHUB_ACTION_PATH$')

mkdir -p "$RUNNER_TEMP/megalinter-home"
docker run --rm --pull never --workdir /github/workspace \
  "${arguments[@]}" --env CI=true --env HOME=/github/home \
  --volume "$RUNNER_TEMP/megalinter-home:/github/home" \
  --volume "$RUNNER_TEMP:/github/runner_temp" \
  --volume "$GITHUB_WORKSPACE:/github/workspace" \
  "$image"
