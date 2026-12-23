#!/usr/bin/env bash
set -euo pipefail

guard=${1:-.github/tests/test-ci-harden-runner-first.sh}
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)
workspace_action="$root/actions/prepare-read-only-workspace/action.yaml"
tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/ci-harden-runner-first.XXXXXX")"
trap 'rm -rf "$tmp_dir"' EXIT

fail() {
  printf 'ci harden-runner negative guard: %s\n' "$1" >&2
  exit 1
}

assert_blocked() {
  local fixture=$1
  local expected=$2
  local output="$tmp_dir/output"

  if bash "$guard" "$fixture" "${3:-}" >"$output" 2>&1; then
    fail "guard accepted invalid fixture: $fixture"
  fi

  grep -qF "$expected" "$output" ||
    fail "guard rejected $fixture without expected diagnostic: $expected"
}

cat >"$tmp_dir/missing.yaml" <<'YAML'
jobs:
  test:
    steps:
      - uses: step-security/harden-runner@05e31511f85b41b11d1cf0ef85d0992719546e2c
        with:
          egress-policy: audit
YAML

cat >"$tmp_dir/reusable.yaml" <<'YAML'
jobs:
  ci-required-checks:
    uses: ./.github/workflows/other.yaml
  test:
    steps:
      - uses: step-security/harden-runner@05e31511f85b41b11d1cf0ef85d0992719546e2c
        with:
          egress-policy: audit
YAML

cat >"$tmp_dir/scalar-steps.yaml" <<'YAML'
jobs:
  ci-required-checks:
    steps: invalid
  test:
    steps:
      - uses: step-security/harden-runner@05e31511f85b41b11d1cf0ef85d0992719546e2c
        with:
          egress-policy: audit
YAML

assert_blocked "$tmp_dir/missing.yaml" "ci-required-checks must exist as an inline job"
assert_blocked "$tmp_dir/reusable.yaml" "ci-required-checks must not call a reusable workflow"
assert_blocked "$tmp_dir/scalar-steps.yaml" "ci-required-checks must define inline steps as a sequence"

cat >"$tmp_dir/probe.yaml" <<'YAML'
jobs:
  ci-required-checks:
    steps:
      - run: echo ok
  test:
    steps:
      - uses: step-security/harden-runner@05e31511f85b41b11d1cf0ef85d0992719546e2c
        with:
          egress-policy: audit
  test-create-release-egress:
    strategy:
      matrix:
        policy: [block, audit]
    steps:
      - uses: step-security/harden-runner@05e31511f85b41b11d1cf0ef85d0992719546e2c
        with:
          egress-policy: ${{ matrix.policy }}
YAML

bash "$guard" "$tmp_dir/probe.yaml"
yq '.jobs.test.steps[0].with."egress-policy" = "block"' "$tmp_dir/probe.yaml" >"$tmp_dir/ordinary-block.yaml"
assert_blocked "$tmp_dir/ordinary-block.yaml" "do not start with SHA-pinned harden-runner under the required policy"
yq '.jobs."test-create-release-egress".steps[0].uses = "step-security/harden-runner@v2"' "$tmp_dir/probe.yaml" >"$tmp_dir/unpinned.yaml"
assert_blocked "$tmp_dir/unpinned.yaml" "do not start with SHA-pinned harden-runner under the required policy"
yq '.jobs."test-create-release-egress".strategy.matrix.policy = ["audit"]' "$tmp_dir/probe.yaml" >"$tmp_dir/audit-only.yaml"
assert_blocked "$tmp_dir/audit-only.yaml" "test-create-release-egress must exercise exactly block and audit"
yq '.jobs."test-create-release-egress".steps[0].with."egress-policy" = "audit"' "$tmp_dir/probe.yaml" >"$tmp_dir/hardcoded.yaml"
assert_blocked "$tmp_dir/hardcoded.yaml" "do not start with SHA-pinned harden-runner under the required policy"

yq '.jobs.test-prepare-read-only-workspace = {
  "permissions": {"contents": "read"},
  "steps": [{"name": "Prepare read-only workspace", "uses": "$/actions/prepare-read-only-workspace"}]
}' "$tmp_dir/probe.yaml" >"$tmp_dir/workspace.yaml"
bash "$guard" "$tmp_dir/workspace.yaml"
yq '.jobs.test-prepare-read-only-workspace.permissions.contents = "write"' \
  "$tmp_dir/workspace.yaml" >"$tmp_dir/workspace-write.yaml"
assert_blocked "$tmp_dir/workspace-write.yaml" "must call the defining revision of the workspace action first with contents-read only"
yq '.jobs.test.steps[0] = .jobs.test-prepare-read-only-workspace.steps[0]' \
  "$tmp_dir/workspace.yaml" >"$tmp_dir/workspace-other-job.yaml"
assert_blocked "$tmp_dir/workspace-other-job.yaml" "do not start with SHA-pinned harden-runner under the required policy"

for mutation in '.runs.steps |= reverse' \
  '.runs.steps[0].with."egress-policy" = "block"' \
  '.runs.steps[1].uses = "actions/checkout@v7"' \
  '.runs.steps[1].with."persist-credentials" = true'; do
  yq "$mutation" "$workspace_action" >"$tmp_dir/mutated-action.yaml"
  assert_blocked "$tmp_dir/workspace.yaml" \
    "workspace action must audit the runner before a SHA-pinned checkout without persistent credentials" \
    "$tmp_dir/mutated-action.yaml"
done

printf 'ci harden-runner negative guard: invalid exemptions and runner policies were blocked\n'
