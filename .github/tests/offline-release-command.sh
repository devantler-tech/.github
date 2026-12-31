#!/usr/bin/env bash

offline_release_command() {
  local workflow="$1" run expected
  run="$(yq -r '.jobs.release.steps[] | select(.name == "🎉 Release") | .run' "$workflow")"
  expected="$(
    cat <<'RELEASE'
release_args=()
if [[ "$DISABLE_ISSUE_SIDE_EFFECTS" == true ]]; then
  release_args+=(--success false --fail false)
fi
if [[ "$RELEASE_DRY_RUN" == true ]]; then
  release_args+=(--dry-run)
fi
"${RELEASE_TOOL_DIR:?}/node_modules/.bin/semantic-release" "${release_args[@]}"
RELEASE
  )"
  if [[ "$run" != "$expected" ]]; then
    echo 'FAIL: unsupported shipped release command' >&2
    return 1
  fi
  printf '%s\n' "$run"
}

run_offline_release() {
  local repo="$1" tool_dir="$2" disabled="$3" remote="$4" run="$5"
  (
    cd "$repo" && env -i PATH="$PATH" RELEASE_TOOL_DIR="$tool_dir" \
      DISABLE_ISSUE_SIDE_EFFECTS="$disabled" RELEASE_DRY_RUN=true \
      GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_COUNT=0 GIT_ALLOW_PROTOCOL=file \
      bash -eo pipefail -c "$run \"\$@\"" release-fixture --no-ci --repository-url "file://$remote"
  )
}
