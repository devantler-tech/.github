#!/usr/bin/env bash

set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
workflow="$repo_root/.github/workflows/create-release.yaml"
ci="$repo_root/.github/workflows/ci.yaml"

input_default="$(yq -r '.on.workflow_call.inputs."disable-issue-side-effects".default' "$workflow")"
input_type="$(yq -r '.on.workflow_call.inputs."disable-issue-side-effects".type' "$workflow")"
if [[ "$input_default" != "false" || "$input_type" != "boolean" ]]; then
  echo "create-release must keep issue-side-effect suppression opt-in" >&2
  exit 1
fi

release_run="$(
  yq -r '.jobs.release.steps[] | select(.name == "🎉 Release") | .run' "$workflow"
)"
if [[ -z "$release_run" || "$release_run" == *"\${{"* ]]; then
  echo "create-release must pass the caller's hook and dry-run settings through the environment" >&2
  exit 1
fi

check_release_toolchain() {
  jq -e '
    . as $workflow | .jobs.release as $job | $job.steps as $steps |
    [$steps | to_entries[] | select(.value.name == "📦 Install locked semantic-release")] as $install |
    [$steps | to_entries[] | select(.value.name == "🎉 Release")] as $release |
    ($install | length) == 1 and ($release | length) == 1 and $install[0].key < $release[0].key and
    ([$workflow.env, $job.env] | all((. // {}) | to_entries |
      all((.key | test("(^|_)(token|secret)(_|$)"; "i") | not) and
          (.value | tostring | test("outputs[.]token|github[.]token|\\bsecrets\\b"; "i") | not)))) and
    $release[0].value.env == {GITHUB_TOKEN:"${{ steps.app-token.outputs.token }}",
      DISABLE_ISSUE_SIDE_EFFECTS:"${{ inputs.disable-issue-side-effects }}", RELEASE_DRY_RUN:"${{ inputs.dry-run }}"} and
    ($install[0].value |
      .shell == "bash" and .if == null and (.["continue-on-error"] // false) == false and
      .env == {CATALOGUE_REPOSITORY:"${{ job.workflow_repository }}", CATALOGUE_SHA:"${{ job.workflow_sha }}"} and
      (.run | contains("mktemp -d \"$RUNNER_TEMP/") and
        contains("\"https://github.com/$CATALOGUE_REPOSITORY.git\" \"$CATALOGUE_SHA\"") and
        contains("source_path=\".github/toolchains/semantic-release/$file\"") and
        contains("\"$CATALOGUE_SHA:$source_path\"") and
        contains("cd \"$release_tool_dir\"\nnpm ci --ignore-scripts --no-audit --no-fund\n") and
        contains("RELEASE_TOOL_DIR=%s\\n")))
  ' >/dev/null
}
release_workflow="$(yq -o=json '.' "$workflow")"
if ! check_release_toolchain <<<"$release_workflow"; then
  echo "create-release must install from the immutable catalogue source without release credentials and bind release settings to caller inputs" >&2
  exit 1
fi
while IFS='|' read -r label mutation; do
  changed="$(jq "$mutation" <<<"$release_workflow")"
  if check_release_toolchain <<<"$changed"; then
    echo "release toolchain control was accepted: $label" >&2
    exit 1
  fi
done <<'EOF_TOOLCHAIN_CONTROLS'
caller commit|(.jobs.release.steps[] | select(.name == "📦 Install locked semantic-release").env.CATALOGUE_SHA) = "${{ github.sha }}"
mutable fetch|(.jobs.release.steps[] | select(.name == "📦 Install locked semantic-release").run) |= sub("[.]git\" \"[$]CATALOGUE_SHA\""; ".git\" main")
install runs in checkout|(.jobs.release.steps[] | select(.name == "📦 Install locked semantic-release").run) |= sub("cd \"[$]release_tool_dir\""; "cd \"$GITHUB_WORKSPACE\"")
lifecycle scripts allowed|(.jobs.release.steps[] | select(.name == "📦 Install locked semantic-release").run) |= sub(" --ignore-scripts"; "")
release token passed to install|(.jobs.release.steps[] | select(.name == "📦 Install locked semantic-release").env.GITHUB_TOKEN) = "${{ steps.app-token.outputs.token }}"
release token inherited by install|.jobs.release.env.GITHUB_TOKEN = "${{ steps.app-token.outputs.token }}"
EOF_TOOLCHAIN_CONTROLS

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT
release_tool_dir="$tmp_dir/release toolchain"
release_bin="$release_tool_dir/node_modules/.bin/semantic-release"
mkdir -p "$(dirname "$release_bin")"
cat >"$release_bin" <<'EOF_RELEASE'
#!/usr/bin/env bash
printf '%s\n' invoked "$@"
EOF_RELEASE
chmod +x "$release_bin"
for disable_hooks in false true; do
  for dry_run in false true; do
    expected_args=(invoked)
    [[ "$disable_hooks" == false ]] || expected_args+=(--success false --fail false)
    [[ "$dry_run" == false ]] || expected_args+=(--dry-run)
    if ! actual_args="$(env -i PATH="$PATH" RELEASE_TOOL_DIR="$release_tool_dir" \
      DISABLE_ISSUE_SIDE_EFFECTS="$disable_hooks" RELEASE_DRY_RUN="$dry_run" bash -eo pipefail -c "$release_run")" ||
      [[ "$actual_args" != "$(printf '%s\n' "${expected_args[@]}")" ]]; then
      echo "create-release passed unexpected arguments with hook suppression=$disable_hooks and dry-run=$dry_run" >&2
      exit 1
    fi
  done
done

# The release token comes from the GitHub token broker (devantler-tech/monorepo ADR 0020). Its
# grants live in two trust policies: create-release-with-hooks (contents, issues and pull requests
# write) by default, and create-release (contents write only) when the hooks are opted out.
token_step="$(yq -o=json -I=0 '[.jobs.release.steps[] | select(.id == "app-token")]' "$workflow")"
expected_identity="\${{ inputs.disable-issue-side-effects && 'create-release' || 'create-release-with-hooks' }}"
if ! jq -e --arg identity "$expected_identity" '
  length == 1 and (.[0].uses | test("^octo-sts/action@[0-9a-f]{40}$")) and
  .[0].with == {domain:"sts.platform.devantler.tech", scope:"devantler-tech", identity:$identity}
' <<<"$token_step" >/dev/null; then
  echo "create-release must mint its token from the broker, dropping issue and pull-request write only when opted in" >&2
  exit 1
fi
if [[ "$(yq -o=json -I=0 '.jobs.release.permissions' "$workflow")" != '{"id-token":"write"}' ]]; then
  echo "create-release's release job must ask for id-token: write and nothing else" >&2
  exit 1
fi
for identity in create-release create-release-with-hooks; do
  policy="$repo_root/.github/chainguard/$identity.sts.yaml"
  [[ "$identity" == create-release ]] && grants='{"contents":"write"}' ||
    grants='{"contents":"write","issues":"write","pull_requests":"write"}'
  if ! yq -o=json '.' "$policy" | jq -e --argjson grants "$grants" '. == {
      issuer:"https://token.actions.githubusercontent.com",
      subject_pattern:"repo:devantler-tech(/[A-Za-z0-9._-]+|@178524219/[A-Za-z0-9._-]+@[0-9]+):ref:refs/heads/main",
      claim_pattern:{repository_owner_id:"178524219",
        job_workflow_ref:"devantler-tech/\\.github/\\.github/workflows/create-release\\.yaml@([0-9a-f]{40}|refs/heads/main)"},
      caller_repository:true, permissions:$grants}' >/dev/null; then
    echo "the $identity trust policy must grant exactly its reviewed release authority" >&2
    exit 1
  fi
done

off_state="$(yq -r '.jobs."test-create-release".with."disable-issue-side-effects" // "unset"' "$ci")"
on_state="$(yq -r '.jobs."test-create-release-no-issue-side-effects".with."disable-issue-side-effects"' "$ci")"
if [[ "$off_state" != "unset" || "$on_state" != "true" ]]; then
  echo "create-release CI must exercise the default and opted-in states" >&2
  exit 1
fi

align_input="$(yq -r '.on.workflow_call.inputs | has("align-npm-with-consumer-contract")' "$workflow")"
align_conditional="$(yq -r '.jobs.release.steps[] | select(.name == "📦 Align npm with consumer contract") | has("if")' "$workflow")"
align_fixture_inputs="$(yq -r '[.jobs."test-create-release".with, .jobs."test-create-release-no-issue-side-effects".with] | map(has("align-npm-with-consumer-contract")) | any' "$ci")"
if [[ "$align_input" != "false" || "$align_conditional" != "false" || "$align_fixture_inputs" != "false" ]]; then
  echo "create-release must align npm unconditionally without the retired compatibility input" >&2
  exit 1
fi

align_npm_run="$(
  yq -r '.jobs.release.steps[] | select(.name == "📦 Align npm with consumer contract") | .run' "$workflow"
)"
if [[ -z "$align_npm_run" || "$align_npm_run" == "null" ]]; then
  echo "create-release must align npm with the checked-out consumer contract" >&2
  exit 1
fi

setup_node_cache="$(
  yq -r '.jobs.release.steps[] | select(.name == "📦 Setup Node.js") | .with."package-manager-cache"' \
    "$workflow"
)"
if [[ "$setup_node_cache" != "false" ]]; then
  echo "create-release must disable setup-node automatic npm probing before consumer alignment" >&2
  exit 1
fi

mkdir -p "$tmp_dir/bin" "$tmp_dir/runner" "$tmp_dir/workspace"
export GITHUB_PATH="$tmp_dir/runner/github-path"
cat >"$tmp_dir/bin/npm" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "$#" == 1 && "$1" == "--version" ]]; then
  cat "$RUNNER_TEMP/npm-version"
  exit 0
fi
printf 'unexpected npm invocation: %q' "$1" >&2
printf ' %q' "${@:2}" >&2
printf '\n' >&2
exit 1
EOF
cat >"$tmp_dir/bin/corepack" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
[[ -z "${COREPACK_INTEGRITY_KEYS+x}" && "$COREPACK_ENV_FILE" == 0 ]]
if [[ "$#" == 3 && "$1" == "install" && "$2" == "--global" ]]; then
  [[ "$PWD" == "$RUNNER_TEMP" ]]
  mkdir -p "$COREPACK_HOME"
  case "$3" in
    npm@11) printf '%s\n' '11.6.2' > "$COREPACK_HOME/npm-version" ;;
    npm@11.2.0) printf '%s\n' '11.2.0' > "$COREPACK_HOME/npm-version" ;;
    *) exit 1 ;;
  esac
  printf '%s\n' "$3" >> "$RUNNER_TEMP/npm-installs"
  exit 0
fi
if [[ "$#" == 2 && ( "$1" == npm || "$1" == npx ) && "$2" == "--version" ]]; then
  [[ "$COREPACK_ENABLE_PROJECT_SPEC" == 0 && "$COREPACK_ENABLE_NETWORK" == 0 ]]
  cat "$COREPACK_HOME/npm-version"
  exit 0
fi
printf 'unexpected Corepack invocation: %q' "$1" >&2
printf ' %q' "${@:2}" >&2
printf '\n' >&2
exit 1
EOF
chmod +x "$tmp_dir/bin/npm" "$tmp_dir/bin/corepack"

cat >"$tmp_dir/workspace/package.json" <<'EOF'
{
  "devEngines": {
    "packageManager": {
      "name": "npm",
      "version": "^11.0.0",
      "onFail": "error"
    }
  }
}
EOF
printf '%s\n' '10.9.9' >"$tmp_dir/runner/npm-version"
# setup-node's automatic cache probe invokes npm before the following alignment step. This fixture
# deliberately rejects that pre-alignment call, so the workflow-level cache guard above is what
# prevents the npm 10/devEngines npm 11 deadlock seen in the real release run for #401.
if (
  cd "$tmp_dir/workspace"
  env PATH="$tmp_dir/bin:$PATH" GITHUB_WORKSPACE="$tmp_dir/workspace" \
    RUNNER_TEMP="$tmp_dir/runner" npm config get cache
); then
  echo "fixture must reject setup-node's pre-alignment npm cache probe" >&2
  exit 1
fi
(
  cd "$tmp_dir/workspace"
  env PATH="$tmp_dir/bin:$PATH" GITHUB_WORKSPACE="$tmp_dir/workspace" \
    RUNNER_TEMP="$tmp_dir/runner" bash -c "$align_npm_run"
)
if [[ "$(cat "$tmp_dir/runner/npm-installs")" != "npm@11" ]]; then
  echo "create-release must install the npm major required by devEngines" >&2
  exit 1
fi

rm -f "$tmp_dir/runner/npm-installs"
cat >"$tmp_dir/workspace/package.json" <<'EOF'
{
  "packageManager": "npm@11.2.0",
  "devEngines": {"packageManager":{"name":"npm","version":"^11.0.0"}}
}
EOF
printf '%s\n' '10.9.9' >"$tmp_dir/runner/npm-version"
(
  cd "$tmp_dir/workspace"
  env PATH="$tmp_dir/bin:$PATH" GITHUB_WORKSPACE="$tmp_dir/workspace" \
    RUNNER_TEMP="$tmp_dir/runner" bash -c "$align_npm_run"
)
if [[ "$(cat "$tmp_dir/runner/npm-installs")" != "npm@11.2.0" ]]; then
  echo "create-release must resolve compatible packageManager and devEngines declarations" >&2
  exit 1
fi

rm -f "$tmp_dir/runner/npm-installs"
cat >"$tmp_dir/workspace/package.json" <<'EOF'
{
  "packageManager": "npm@11.2.0+sha224.00000000000000000000000000000000000000000000000000000000",
  "devEngines": {"packageManager":{"name":"npm","version":"^11.0.0"}}
}
EOF
printf '%s\n' '10.9.9' >"$tmp_dir/runner/npm-version"
if (
  cd "$tmp_dir/workspace"
  env PATH="$tmp_dir/bin:$PATH" GITHUB_WORKSPACE="$tmp_dir/workspace" \
    RUNNER_TEMP="$tmp_dir/runner" bash -c "$align_npm_run"
); then
  echo "create-release must reject packageManager integrity hashes it cannot verify" >&2
  exit 1
fi

rm -f "$tmp_dir/runner/npm-installs"
cat >"$tmp_dir/workspace/package.json" <<'EOF'
{
  "devEngines": {"packageManager":{"name":"npm","onFail":"error"}}
}
EOF
printf '%s\n' '10.9.9' >"$tmp_dir/runner/npm-version"
(
  cd "$tmp_dir/workspace"
  env PATH="$tmp_dir/bin:$PATH" GITHUB_WORKSPACE="$tmp_dir/workspace" \
    RUNNER_TEMP="$tmp_dir/runner" bash -c "$align_npm_run"
)
if [[ -e "$tmp_dir/runner/npm-installs" ]]; then
  echo "create-release must ignore a versionless npm devEngines declaration" >&2
  exit 1
fi

cat >"$tmp_dir/workspace/package.json" <<'EOF'
{
  "devEngines": {"packageManager":[]}
}
EOF
(
  cd "$tmp_dir/workspace"
  env PATH="$tmp_dir/bin:$PATH" GITHUB_WORKSPACE="$tmp_dir/workspace" \
    RUNNER_TEMP="$tmp_dir/runner" bash -c "$align_npm_run"
)
if [[ -e "$tmp_dir/runner/npm-installs" ]]; then
  echo "create-release must treat an empty npm devEngines alternatives array as no constraint" >&2
  exit 1
fi

cat >"$tmp_dir/workspace/package.json" <<'EOF'
{
  "packageManager": "npm@11.2.0",
  "devEngines": {
    "packageManager": [
      {"name":"npm"},
      {"name":"npm","version":"12.x","onFail":"error"}
    ]
  }
}
EOF
printf '%s\n' '11.2.0' >"$tmp_dir/runner/npm-version"
(
  cd "$tmp_dir/workspace"
  env PATH="$tmp_dir/bin:$PATH" GITHUB_WORKSPACE="$tmp_dir/workspace" \
    RUNNER_TEMP="$tmp_dir/runner" bash -c "$align_npm_run"
)
if [[ -e "$tmp_dir/runner/npm-installs" ]]; then
  echo "create-release must count a versionless alternative as satisfied" >&2
  exit 1
fi

cat >"$tmp_dir/workspace/package.json" <<'EOF'
{
  "devEngines": {
    "packageManager": [
      {"name":"npm","version":"10.x","onFail":"error"},
      {"name":"npm","version":"11.x","onFail":"error"}
    ]
  }
}
EOF
printf '%s\n' '11.6.2' >"$tmp_dir/runner/npm-version"
(
  cd "$tmp_dir/workspace"
  env PATH="$tmp_dir/bin:$PATH" GITHUB_WORKSPACE="$tmp_dir/workspace" \
    RUNNER_TEMP="$tmp_dir/runner" bash -c "$align_npm_run"
)
if [[ -e "$tmp_dir/runner/npm-installs" ]]; then
  echo "create-release must accept a satisfied alternative npm devEngines entry" >&2
  exit 1
fi

cat >"$tmp_dir/workspace/package.json" <<'EOF'
{
  "devEngines": {
    "packageManager": [
      {"name":"npm","version":"~10.0.0","onFail":"error"},
      {"name":"npm","version":"11.x","onFail":"error"}
    ]
  }
}
EOF
(
  cd "$tmp_dir/workspace"
  env PATH="$tmp_dir/bin:$PATH" GITHUB_WORKSPACE="$tmp_dir/workspace" \
    RUNNER_TEMP="$tmp_dir/runner" bash -c "$align_npm_run"
)
if [[ -e "$tmp_dir/runner/npm-installs" ]]; then
  echo "create-release must evaluate supported alternatives before rejecting a narrow one" >&2
  exit 1
fi

cat >"$tmp_dir/workspace/package.json" <<'EOF'
{
  "devEngines": {
    "packageManager": [
      {"name":"npm","version":"12.x","onFail":"error"},
      {"name":"npm","version":"11.x","onFail":"warn"}
    ]
  }
}
EOF
(
  cd "$tmp_dir/workspace"
  env PATH="$tmp_dir/bin:$PATH" GITHUB_WORKSPACE="$tmp_dir/workspace" \
    RUNNER_TEMP="$tmp_dir/runner" bash -c "$align_npm_run"
)
if [[ -e "$tmp_dir/runner/npm-installs" ]]; then
  echo "create-release must preserve non-blocking alternatives when one is already satisfied" >&2
  exit 1
fi

cat >"$tmp_dir/workspace/package.json" <<'EOF'
{
  "packageManager": "npm@10.9.9",
  "devEngines": {
    "packageManager": [
      {"name":"npm","version":"11.x","onFail":"error"},
      {"name":"npm","version":"12.x","onFail":"warn"}
    ]
  }
}
EOF
printf '%s\n' '10.9.9' >"$tmp_dir/runner/npm-version"
(
  cd "$tmp_dir/workspace"
  env PATH="$tmp_dir/bin:$PATH" GITHUB_WORKSPACE="$tmp_dir/workspace" \
    RUNNER_TEMP="$tmp_dir/runner" bash -c "$align_npm_run"
)
if [[ -e "$tmp_dir/runner/npm-installs" ]]; then
  echo "create-release must apply the final alternative's non-blocking policy" >&2
  exit 1
fi

cat >"$tmp_dir/workspace/package.json" <<'EOF'
{
  "devEngines": {
    "packageManager": {"name":"npm","version":"11.x","onFail":"download"}
  }
}
EOF
printf '%s\n' '10.9.9' >"$tmp_dir/runner/npm-version"
(
  cd "$tmp_dir/workspace"
  env PATH="$tmp_dir/bin:$PATH" GITHUB_WORKSPACE="$tmp_dir/workspace" \
    RUNNER_TEMP="$tmp_dir/runner" bash -c "$align_npm_run"
)
if [[ "$(cat "$tmp_dir/runner/npm-installs")" != "npm@11" ]]; then
  echo "create-release must align npm for the download failure policy" >&2
  exit 1
fi

rm -f "$tmp_dir/runner/npm-installs"
cat >"$tmp_dir/workspace/package.json" <<'EOF'
{
  "devEngines": {"packageManager":{"name":"npm","version":"12.0.0","onFail":"warn"}}
}
EOF
(
  cd "$tmp_dir/workspace"
  env PATH="$tmp_dir/bin:$PATH" GITHUB_WORKSPACE="$tmp_dir/workspace" \
    RUNNER_TEMP="$tmp_dir/runner" bash -c "$align_npm_run"
)
if [[ -e "$tmp_dir/runner/npm-installs" ]]; then
  echo "create-release must not turn warn-only npm preferences into release gates" >&2
  exit 1
fi

rm -f "$tmp_dir/runner/npm-installs"
cat >"$tmp_dir/workspace/package.json" <<'EOF'
{
  "devEngines": {"packageManager":{"name":"npm","version":"11.2.0"}}
}
EOF
printf '%s\n' '10.9.9' >"$tmp_dir/runner/npm-version"
if (
  cd "$tmp_dir/workspace"
  env PATH="$tmp_dir/bin:$PATH" GITHUB_WORKSPACE="$tmp_dir/workspace" \
    RUNNER_TEMP="$tmp_dir/runner" bash -c "$align_npm_run"
); then
  echo "create-release must reject a narrow npm requirement it cannot enforce exactly" >&2
  exit 1
fi

cat >"$tmp_dir/workspace/package.json" <<'EOF'
{
  "packageManager": "npm@11.0.0-beta.1",
  "devEngines": {"packageManager":{"name":"npm","version":"^11.0.0"}}
}
EOF
if (
  cd "$tmp_dir/workspace"
  env PATH="$tmp_dir/bin:$PATH" GITHUB_WORKSPACE="$tmp_dir/workspace" \
    RUNNER_TEMP="$tmp_dir/runner" bash -c "$align_npm_run"
); then
  echo "create-release must reject prerelease contracts it cannot compare semantically" >&2
  exit 1
fi

cat >"$tmp_dir/workspace/package.json" <<'EOF'
{"packageManager":"npm"}
EOF
if (
  cd "$tmp_dir/workspace"
  env PATH="$tmp_dir/bin:$PATH" GITHUB_WORKSPACE="$tmp_dir/workspace" \
    RUNNER_TEMP="$tmp_dir/runner" bash -c "$align_npm_run"
); then
  echo "create-release must reject malformed present npm packageManager declarations" >&2
  exit 1
fi

for malformed_dev_engines in \
  '{"devEngines":{"packageManager":{"name":"npm","version":null,"onFail":"error"}}}' \
  '{"devEngines":{"packageManager":{"name":"npm","version":"11.x","onFail":null}}}' \
  '{"devEngines":{"packageManager":"npm"}}' \
  '{"devEngines":{"packageManager":{"version":"11.x"}}}' \
  '{"devEngines":{"packageManager":{"name":"npm","version":"11.x","onFailure":"error"}}}'; do
  printf '%s\n' "$malformed_dev_engines" >"$tmp_dir/workspace/package.json"
  if (
    cd "$tmp_dir/workspace"
    env PATH="$tmp_dir/bin:$PATH" GITHUB_WORKSPACE="$tmp_dir/workspace" \
      RUNNER_TEMP="$tmp_dir/runner" bash -c "$align_npm_run"
  ); then
    echo "create-release must reject malformed npm devEngines declarations" >&2
    exit 1
  fi
done

rm -f "$tmp_dir/runner/npm-installs"
cat >"$tmp_dir/workspace/package.json" <<'EOF'
{"name":"consumer-without-an-npm-contract"}
EOF
(
  cd "$tmp_dir/workspace"
  env PATH="$tmp_dir/bin:$PATH" GITHUB_WORKSPACE="$tmp_dir/workspace" \
    RUNNER_TEMP="$tmp_dir/runner" bash -c "$align_npm_run"
)
if [[ -e "$tmp_dir/runner/npm-installs" ]]; then
  echo "create-release must retain the bundled npm when the consumer declares no npm contract" >&2
  exit 1
fi

cat >"$tmp_dir/workspace/package.json" <<'EOF'
{
  "packageManager": "npm@10.9.9",
  "devEngines": {"packageManager":{"name":"npm","version":"^11.0.0"}}
}
EOF
if (
  cd "$tmp_dir/workspace"
  env PATH="$tmp_dir/bin:$PATH" GITHUB_WORKSPACE="$tmp_dir/workspace" \
    RUNNER_TEMP="$tmp_dir/runner" bash -c "$align_npm_run"
); then
  echo "create-release must reject contradictory npm contracts" >&2
  exit 1
fi

# The release job always blocks unlisted egress. CI exercises both policies
# with the same runner image, hardening action and allow-list as the release.
check_block_egress() {
  local wf="$1" ci_file="$2" policy endpoints probe_run refusal probe
  probe='.jobs."test-create-release-egress"'
  local expected_endpoints='api.github.com:443 github.com:443 registry.npmjs.org:443 sts.platform.devantler.tech:443'
  [[ "$(yq -r '.on.workflow_call.inputs | has("block-egress")' "$wf")" == "false" ]] ||
    return 1
  policy="$(yq -r '.jobs.release.steps[0].with."egress-policy" // ""' "$wf")"
  endpoints="$(yq -r '.jobs.release.steps[0].with."allowed-endpoints" // ""' "$wf")"
  [[ "$policy" == "block" && "$endpoints" == "$expected_endpoints" ]] || return 1
  [[ "$(yq -o=json -I=0 '.jobs."offline-test".steps[0].with' "$wf")" == '{"egress-policy":"audit"}' ]] || return 1
  # Only the release job contacts the GitHub token broker.
  local hardening='[."runs-on", .steps[0].uses, .steps[0].with."allowed-endpoints"]' hosts="${expected_endpoints//:443/}"
  hosts="${hosts% sts.platform.devantler.tech}"
  [[ "$(yq -o=json -I=0 "$probe | $hardening" "$ci_file")" == "$(yq -o=json -I=0 ".jobs.release | $hardening" "$wf")" ]] || return 1
  [[ "$(yq -o=json -I=0 "$probe.strategy" "$ci_file")" == '{"fail-fast":false,"matrix":{"policy":["block","audit"]}}' ]] || return 1
  [[ "$(yq -r "$probe.steps[0].with.\"egress-policy\"" "$ci_file")" == "\${{ matrix.policy }}" ]] || return 1
  [[ "$(yq -o=json -I=0 "$probe.steps[1].env" "$ci_file")" == "{\"BLOCK_EGRESS\":\"\${{ matrix.policy == 'block' }}\"}" ]] || return 1
  [[ "$(yq -r "$probe.if" "$ci_file")" == "$(yq -r '.jobs."test-create-release".if' "$ci_file")" ]] || return 1
  [[ "$(yq -e '.jobs."ci-required-checks".needs[] | select(. == "test-create-release-egress")' "$ci_file")" == "test-create-release-egress" ]] || return 1
  [[ "$(yq -r '.jobs."ci-required-checks".steps[].env.JOB_RESULTS // ""' "$ci_file")" == *"\${{ needs.test-create-release-egress.result }}"* ]] || return 1
  [[ "$(yq -o=json -I=0 "$probe | [.permissions, (.\"continue-on-error\" // false), (.steps | length)]" "$ci_file")" == '[{},false,2]' ]] || return 1
  [[ "$(yq -o=json -I=0 "$probe.steps | map([(.if // \"none\"), (.\"continue-on-error\" // false)])" "$ci_file")" == '[["none",false],["none",false]]' ]] || return 1
  probe_run="$(yq -r "$probe.steps[1].run" "$ci_file")"
  # A refusal or timeout still needs a fresh matching denial from harden-runner.
  refusal="$(
    cat <<'EOF_REFUSAL'
  agent_log=/home/agent/agent.log
  [[ -r "$agent_log" ]] || {
    echo "::error::harden-runner's agent log $agent_log is unreadable, so a refusal cannot be attributed to the policy" >&2
    exit 1
  }
  before=$(wc -l <"$agent_log")
  status=0
  probe example.com || status=$?
  case "$status" in
    0)
      echo '::error::block mode reached unlisted host example.com' >&2
      exit 1
      ;;
    7|28) ;;
    *)
      echo "::error::the example.com probe failed with unexpected curl exit $status" >&2
      exit 1
      ;;
  esac
  denied=false
  for _ in 1 2 3 4 5; do
    if tail -n "+$((before + 1))" "$agent_log" | grep -F 'domain not allowed: example.com.' >/dev/null; then
      denied=true
      break
    fi
    sleep 1
  done
  [[ "$denied" == true ]] || {
    echo '::error::harden-runner recorded no denial of example.com for this failed connection' >&2
    exit 1
  }
  echo 'Block mode reached every listed host, and harden-runner denied the connection to example.com.'
EOF_REFUSAL
  )"
  [[ "$probe_run" == *"for host in $hosts; do"* && "$probe_run" == *"if [[ \"\$BLOCK_EGRESS\" == true ]]; then"* &&
    "$probe_run" == *"$refusal"* && "$probe_run" == *"  probe example.com || {"* ]] || return 1
}

if ! check_block_egress "$workflow" "$ci"; then
  echo "create-release must block egress, and required CI must exercise both policies" >&2
  exit 1
fi

# Exercise the block leg of the probe with controlled curl results and runner logs.
probe_run="$(yq -r '.jobs."test-create-release-egress".steps[1].run' "$ci")"
probe_run="${probe_run/\/home\/agent\/agent.log/\$PROBE_LOG}"
cat >"$tmp_dir/bin/curl" <<'EOF_PROBE_CURL'
#!/usr/bin/env bash
set -euo pipefail
[[ "${!#}" == https://example.com/ ]] || exit 0
fixture_dir="${0%/*}"
read -r curl_exit denial <"$fixture_dir/probe-result"
if [[ "$denial" == fresh ]]; then
  echo 'domain not allowed: example.com.' >>"$fixture_dir/probe-agent.log"
fi
exit "$curl_exit"
EOF_PROBE_CURL
chmod +x "$tmp_dir/bin/curl"

check_egress_result() (
  local curl_exit="$1" denial="$2" expected="$3" output actual=pass
  export BLOCK_EGRESS=true PROBE_LOG="$tmp_dir/bin/probe-agent.log"
  printf '%s %s\n' "$curl_exit" "$denial" >"$tmp_dir/bin/probe-result"
  : >"$PROBE_LOG"
  if [[ "$denial" == stale ]]; then
    echo 'domain not allowed: example.com.' >>"$PROBE_LOG"
  fi
  if ! output="$(PATH="$tmp_dir/bin:$PATH" bash -e -o pipefail -c "$probe_run" 2>&1)"; then
    actual=fail
  fi
  if [[ "$actual" != "$expected" ]]; then
    printf 'Egress probe with curl exit %s and %s denial: expected %s, got %s\n%s\n' \
      "$curl_exit" "$denial" "$expected" "$actual" "$output" >&2
    return 1
  fi
)
check_egress_result 7 fresh pass
check_egress_result 28 fresh pass
check_egress_result 28 absent fail
check_egress_result 28 stale fail
check_egress_result 60 fresh fail
check_egress_result 0 fresh fail

# Controls: the check must refuse each regression below.
while IFS='|' read -r label target expression; do
  cp "$workflow" "$tmp_dir/egress-workflow.yaml"
  cp "$ci" "$tmp_dir/egress-ci.yaml"
  yq -i "$expression" "$tmp_dir/egress-$target.yaml"
  if check_block_egress "$tmp_dir/egress-workflow.yaml" "$tmp_dir/egress-ci.yaml"; then
    echo "egress control was accepted: $label" >&2
    exit 1
  fi
done <<'EOF_CONTROLS'
release audits unlisted egress|workflow|.jobs.release.steps[0].with."egress-policy" = "audit"
retired input returns|workflow|.on.workflow_call.inputs."block-egress".default = true
offline fixture job blocks too|workflow|.jobs["offline-test"].steps[0].with."egress-policy" = "block"
probe drops audit mode|ci|.jobs["test-create-release-egress"].strategy.matrix.policy = ["block"]
probe hardening ignores the matrix|ci|.jobs["test-create-release-egress"].steps[0].with."egress-policy" = "audit"
probe runner differs from the release job|ci|.jobs["test-create-release-egress"]."runs-on" = "ubuntu-latest"
probe allow-list drifts from the release job|ci|.jobs["test-create-release-egress"].steps[0].with."allowed-endpoints" += " example.com:443"
probe is skipped|ci|.jobs["test-create-release-egress"].if = "false"
probe result omitted from required CI|ci|(.jobs["ci-required-checks"].steps[].env.JOB_RESULTS | select(. != null)) |= sub("needs.test-create-release-egress.result"; "needs.other.result")
probe script ignores the matrix|ci|del(.jobs["test-create-release-egress"].steps[1].env)
probe audit mode tolerates an unreachable host|ci|.jobs["test-create-release-egress"].steps[1].run |= sub("  probe example.com [|][|] [{]"; "  true || {")
probe treats any failure as a refusal|ci|.jobs["test-create-release-egress"].steps[1].run |= sub("    7[|]28[)] ;;"; "    *) ;;")
probe skips the denial record|ci|.jobs["test-create-release-egress"].steps[1].run |= sub("  denied=false"; "  denied=true")
probe skips a listed host|ci|.jobs["test-create-release-egress"].steps[1].run |= sub(" registry.npmjs.org; do"; "; do")
probe failure tolerated|ci|.jobs["test-create-release-egress"]."continue-on-error" = true
EOF_CONTROLS

echo "semantic-release issue side effects are opt-in disabled at least privilege"
echo "release egress blocks, required CI probes both modes, and regressions are rejected"
