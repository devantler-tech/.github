#!/usr/bin/env bash
# GitHub downloads the image of a Docker action before the first step, and nothing else can run
# meanwhile. So this starts the image itself, and prepares the vulnerability database while the image
# loads and the first checks run. Only grype waits for it, in grype-with-database.sh.
set -euo pipefail

case "$FLAVOR" in
cupcake | go) ;;
*)
  echo '::error::MegaLinter flavor must be cupcake or go.'
  exit 1
  ;;
esac

report="$RUNNER_TEMP/megalinter-report/mega-linter-report.json"
if [[ ${DEFER_LINT_VERDICT:-false} == true && ( -e "$report" || -L "$report" ) ]]; then
  echo '::error::A MegaLinter report already exists before the scan.'
  exit 1
fi

# Dependabot updates the commit there, and CI requires the same one everywhere. The action at that
# commit names the image, so the version in the comment is never trusted.
pinned="$ACTION_PATH/../../workflows/validate-go-project.yaml"
commit="$(sed -nE 's|.*uses: oxsecurity/megalinter/flavors/go@([0-9a-f]{40}) .*|\1|p' "$pinned")"
source="https://raw.githubusercontent.com/oxsecurity/megalinter/$commit/flavors/$FLAVOR/action.yml"
image="$(curl --disable --fail --silent --show-error --proto '=https' --retry 5 --retry-all-errors \
  --max-time 30 "$source" | sed -nE 's|^ *image: "?docker://([^"]+)"?$|\1|p')"
if ! [[ "$image" =~ ^ghcr\.io/oxsecurity/megalinter-$FLAVOR:v[0-9.]+$ ]]; then
  echo '::error::The pinned MegaLinter action does not name its image.'
  exit 1
fi
directory="$RUNNER_TEMP/run-megalinter"
mkdir -m 0755 "$directory" "$directory/database"
install -m 0755 "$ACTION_PATH/grype-with-database.sh" "$directory/grype-with-database"

prepare_database() {
  # Any version that reads the same database format as the grype in the image will do. If the
  # formats ever differ, that grype downloads its own database.
  local version=0.121.0
  local checksum=64e07133d3486115de647a66581461dccf5c732748a0a3119077395565f15519
  curl --disable --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
    --retry 5 --retry-all-errors --max-time 60 --output "$directory/grype.tar.gz" \
    "https://github.com/anchore/grype/releases/download/v${version}/grype_${version}_linux_amd64.tar.gz" &&
    printf '%s  %s\n' "$checksum" "$directory/grype.tar.gz" | sha256sum --check --status &&
    tar -xzf "$directory/grype.tar.gz" -C "$directory" grype &&
    GRYPE_DB_CACHE_DIR="$directory/database" timeout --kill-after=5s 300s "$directory/grype" db update &&
    GRYPE_DB_CACHE_DIR="$directory/database" "$directory/grype" db status
}

(
  if prepare_database; then touch "$directory/ready"; fi
  touch "$directory/finished"
) >"$directory/database.log" 2>&1 &
database_job=$!
trap 'kill "$database_job" 2>/dev/null || true' EXIT

for delay in 5 15 0; do
  docker pull --quiet "$image" && break
  if ((delay == 0)); then
    echo '::error::The MegaLinter image could not be downloaded.'
    exit 1
  fi
  sleep "$delay"
done

# Pass on the settings, and the GitHub values with the folders as the container sees them.
arguments=()
names="$(jq -r 'keys[] | select(IN("ACTION_PATH", "FLAVOR", "DEFER_LINT_VERDICT", "SETTINGS") | not)' <<<"$SETTINGS")"
while IFS= read -r name; do
  arguments+=(--env "$name")
done <<<"$names"
while IFS= read -r name; do
  value="${!name}"
  value="${value/#"$GITHUB_WORKSPACE"//github/workspace}"
  arguments+=(--env "$name=${value/#"$RUNNER_TEMP"//github/runner_temp}")
done < <(compgen -e | grep -E '^(GITHUB|RUNNER)_' | grep -Ev '^GITHUB_ACTION_PATH$')

mkdir "$directory/home"
result=0
docker run --rm --pull never --workdir /github/workspace \
  "${arguments[@]}" --env CI=true --env HOME=/github/home \
  --env REPOSITORY_GRYPE_CLI_EXECUTABLE=/github/runner_temp/run-megalinter/grype-with-database \
  --volume "$directory/home:/github/home" \
  --volume "$RUNNER_TEMP:/github/runner_temp" \
  --volume "$GITHUB_WORKSPACE:/github/workspace" \
  "$image" || result=$?

if [[ -e "$directory/finished" && ! -e "$directory/ready" ]]; then
  cat "$directory/database.log"
  echo '::warning::The vulnerability database could not be prepared. The scan downloaded it itself.'
fi

# Exit 1 with a fresh report can reflect lint findings. Only the required report check in the
# calling workflow may accept them. Setup and other container exit codes still fail here.
if ((result == 1)) && [[ ${DEFER_LINT_VERDICT:-false} == true && -f "$report" && -s "$report" && ! -L "$report" ]]; then
  echo 'MegaLinter exited with findings. The workflow will check the native report.'
  exit 0
fi
exit "$result"
