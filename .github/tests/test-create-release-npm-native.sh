#!/usr/bin/env bash
# Replay the shipped alignment with Node's bundled tools in disposable job directories.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
workflow="$root/.github/workflows/create-release.yaml"
mode="${1:-native}"
[[ "$mode" == native || "$mode" == --check-fixtures ]] || exit 2
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fail() {
  echo "FAIL: $*" >&2
  exit 1
}
yq -o=json '.' "$workflow" | jq -e '
  (.on.workflow_call.inputs | has("align-npm-with-consumer-contract") | not) and
  ([.jobs.release.steps[] | select(.name == "📦 Align npm with consumer contract") |
    select((has("if") | not) and .shell == "bash")] | length == 1) and
  ([.jobs.release.steps[] | select(.name == "📦 Setup Node.js") |
    select(.with["package-manager-cache"] == false)] | length == 1)
' >/dev/null || fail 'unsupported alignment admission or pre-alignment npm cache probe'
yq -r '.jobs.release.steps[] | select(.name == "📦 Align npm with consumer contract") | .run' "$workflow" >"$work/alignment.sh"
[[ -s "$work/alignment.sh" ]] || fail 'missing production alignment body'
[[ "$mode" != --check-fixtures ]] || {
  echo 'PASS: release binds to unconditional production npm alignment'
  exit 0
}
base_path="$PATH"
base_version="$(npm --version)"
[[ "${base_version%%.*}" == 10 ]] || fail 'native proof requires the production Node 22 bundled npm 10'
: >"$work/user.npmrc"
: >"$work/global.npmrc"
run_case() {
  local name="$1" contract="$2" expected="$3" workspace runner github_path toolchain version npx_version
  workspace="$work/$name/workspace"
  runner="$work/$name/runner"
  github_path="$runner/github-path"
  mkdir -p "$workspace" "$runner"
  : >"$github_path"
  printf '%s\n' "$contract" >"$workspace/package.json"
  if ! (
    cd "$workspace"
    env -i PATH="$base_path" GITHUB_WORKSPACE="$workspace" RUNNER_TEMP="$runner" GITHUB_PATH="$github_path" \
      COREPACK_INTEGRITY_KEYS=invalid-json \
      npm_config_userconfig="$work/user.npmrc" npm_config_globalconfig="$work/global.npmrc" \
      bash -euo pipefail "$work/alignment.sh"
  ) >"$work/$name.log" 2>&1; then
    if [[ "$expected" == rejected ]] && grep -F 'Unsupported packageManager npm descriptor' "$work/$name.log" >/dev/null; then
      [[ ! -s "$github_path" ]] || fail 'malformed contract changed the job PATH'
      [[ "$(cat "$workspace/package.json")" == "$contract" ]] || fail "$name changed the consumer contract"
      echo "PASS: actual npm rejects $name before installation"
      return 0
    fi
    cat "$work/$name.log" >&2
    fail "actual npm replay failed: $name"
  fi
  [[ "$expected" != rejected ]] || fail 'malformed contract was accepted'
  if [[ "$expected" == unchanged ]]; then
    version="$base_version"
    [[ ! -s "$github_path" ]] || fail "$name changed the job PATH"
  else
    toolchain="$(cat "$github_path")"
    [[ "$toolchain" == "$runner/release-npm."* && -x "$toolchain/npm" && -x "$toolchain/npx" ]] ||
      fail "$name did not publish both job-local shims"
    version="$(env -i PATH="$toolchain:$base_path" npm --version)"
    npx_version="$(env -i PATH="$toolchain:$base_path" npx --version)"
    [[ "$npx_version" == "$version" ]] || fail "$name selected different npm and npx versions"
    [[ "$version" == "$expected" || ("$expected" == 11 && "${version%%.*}" == 11) ]] ||
      fail "$name activated npm $version instead of $expected"
  fi
  [[ "$(cat "$workspace/package.json")" == "$contract" ]] || fail "$name changed the consumer contract"
  echo "PASS: actual npm $name ($version)"
}
contract='{"devEngines":{"packageManager":{"name":"npm","version":"^11.0.0","onFail":"error"}}}'
run_case npm-contract "$contract" 11
run_case exact-npm '{"packageManager":"npm@11.2.0"}' 11.2.0
run_case no-contract '{"name":"fixture"}' unchanged
run_case non-npm-object '{"devEngines":{"packageManager":{"name":"pnpm"}}}' unchanged
run_case non-npm-alternatives '{"devEngines":{"packageManager":[{"name":"pnpm"},{"name":"yarn","version":"4.x"}]}}' unchanged
run_case malformed '{"packageManager":"npm@11.2.0+unverified-integrity"}' rejected
[[ "$(npm --version)" == "$base_version" ]] || fail 'native replay modified the bundled npm'
echo 'PASS: real npm alignment preserves bundled tooling and consumer files'
