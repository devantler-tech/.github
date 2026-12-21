#!/usr/bin/env bash
# Keep hosted allowlist/strict fixtures on the production implementation, whose
# scanner pin is now declared once inside the shared internal action.
set -euo pipefail
workflow="${1:-.github/workflows/validate-go-project.yaml}"
ci="${2:-.github/workflows/ci.yaml}"
fail() {
  echo "FAIL: $*" >&2
  exit 1
}
gate="$(yq -r '.jobs.govulncheck.steps[] | select(.id == "scan") | .uses' "$workflow")"
[[ "$gate" == '$/.github/actions/govulncheck' ]] || fail 'scan must use the shared internal implementation'
for job in test-govulncheck-allowlist-honored test-govulncheck-strict-blocks; do
  uses="$(yq -r ".jobs.\"$job\".steps[] | select(.with.\"work-dir\" != null and .with.phase != \"prepare\") | .uses" "$ci")"
  [[ "$uses" == "$gate" ]] || fail "$job does not exercise the production scanner"
done
fixture_steps="$(yq -o=json '.jobs.test-govulncheck-allowlist-honored.steps' "$ci")"
jq -e --arg action "$gate" '
  [ .[] | select(.uses == $action) | .with ] as $calls |
  ($calls | map(.phase)) == ["prepare", "scan"] and
  $calls[0]["work-dir"] == $calls[1]["work-dir"] and
  $calls[0]["go-version-file"] == $calls[1]["go-version-file"]
' <<<"$fixture_steps" >/dev/null || fail 'allowlist fixture must prepare once and then scan the same module'
checkout="$(yq -o=json '[.jobs.govulncheck.steps[] | select(.with.path == ".devantler-tech-actions")]' "$workflow")"
jq -e '
  length == 1 and
  .[0].with.repository == "${{ job.workflow_repository }}" and
  .[0].with.ref == "${{ job.workflow_sha }}" and
  .[0].with["persist-credentials"] == false
' <<<"$checkout" >/dev/null || fail 'scanner checkout must use the workflow repository and exact commit without persisted credentials'
echo 'PASS: hosted fixtures exercise the exact implementation used by callers'

if (($# == 0)); then
  work="$(mktemp -d)"
  trap 'rm -rf "$work"' EXIT
  blocks() {
    local label="$1" mutation="$2" expected="$3" out
    cp "$workflow" "$work/workflow.yaml"
    yq -i "$mutation" "$work/workflow.yaml"
    if out="$(bash "$0" "$work/workflow.yaml" "$ci" 2>&1)"; then
      fail "$label: accepted broken wiring"
    fi
    [[ "$out" == *"$expected"* ]] || fail "$label: wrong refusal: $out"
    echo "PASS: rejects $label"
  }
  blocks 'a different production scanner' \
    '(.jobs.govulncheck.steps[] | select(.id == "scan")).uses = "./another-action"' \
    'scan must use the shared internal implementation'
  blocks 'a workspace implementation substitution' \
    '(.jobs.govulncheck.steps[] | select(.id == "scan")).uses = "./.devantler-tech-actions/.github/actions/govulncheck"' \
    'scan must use the shared internal implementation'
  blocks 'a mutable native implementation' \
    '(.jobs.govulncheck.steps[] | select(.id == "scan")).uses = "$/.github/actions/govulncheck@main"' \
    'scan must use the shared internal implementation'
  blocks 'missing implementation checkout' \
    'del(.jobs.govulncheck.steps[] | select(.with.path == ".devantler-tech-actions"))' \
    'scanner checkout must use the workflow repository and exact commit'
  blocks 'mutable implementation checkout' \
    '(.jobs.govulncheck.steps[] | select(.with.path == ".devantler-tech-actions")).with.ref = "main"' \
    'scanner checkout must use the workflow repository and exact commit'
fi
