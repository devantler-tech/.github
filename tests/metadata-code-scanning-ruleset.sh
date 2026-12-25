#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fail() {
  printf 'metadata-code-scanning-ruleset: %s\n' "$*" >&2
  return 1
}
# shellcheck source=tests/ruleset.shlib
source "$root/tests/ruleset.shlib"
expected='{"managementPolicies":["Observe","Create","Update","LateInitialize"],"forProvider":{"name":"Require code scanning results - Metadata","target":"branch","enforcement":"active","bypassActors":[],"conditions":[{"refName":[{"include":["~DEFAULT_BRANCH"],"exclude":[]}],"repositoryId":[933213756,786274843]}],"rules":[{"requiredCodeScanning":[{"requiredCodeScanningTool":[{"tool":"CodeQL","alertsThreshold":"all","securityAlertsThreshold":"all"}]}]}]},"providerConfigRef":{"kind":"ProviderConfig","name":"default"}}'
check_rule() {
  local observed
  observed="$(select_rendered "$1" '.kind == "OrganizationRuleset" and .metadata.name == "require-metadata-code-scanning-results"')" || return 1
  jq -e --argjson expected "$expected" '
    length == 1 and .[0].apiVersion == "enterprise.github.m.upbound.io/v1alpha1"
    and .[0].spec == $expected
    and ((.[0].metadata.annotations // {}) | has("crossplane.io/external-name") | not)
  ' <<<"$observed" >/dev/null || {
    fail 'unexpected CodeQL policy'
    return 1
  }
}
kubectl kustomize "$root/deploy" >"$work/render.yaml" || {
  fail 'render failed'
  exit 1
}
check_rule "$work/render.yaml"
check_ci "$root/.github/workflows/ci.yaml" 'bash tests/metadata-code-scanning-ruleset.sh'
# Exercise the rendered policy, not a second synthetic resource.
mutations=(
  'del(.spec.managementPolicies)'
  '.spec.managementPolicies += ["Delete"]'
  '.spec.managementPolicies = ["Observe"]'
  '.spec.managementPolicies = ["Observe","Create","LateInitialize"]'
  '.spec.forProvider.name = "another-rule"'
  '.spec.forProvider.target = "tag"'
  '.spec.forProvider.enforcement = "disabled"'
  '.spec.forProvider.bypassActors = [{"actorId":0,"actorType":"OrganizationAdmin","bypassMode":"always"}]'
  '.spec.forProvider.conditions[0].repositoryId += [123]'
  '.spec.forProvider.conditions[0].repositoryId = [933213756]'
  '.spec.forProvider.conditions[0].repositoryId[0] = 123'
  '.spec.forProvider.conditions[0].repositoryProperty = [{"name":"Type","propertyValues":["Metadata"],"source":"custom"}]'
  '.spec.forProvider.conditions[0].refName[0].include = ["refs/heads/control"]'
  '.spec.forProvider.conditions[0].refName[0].exclude = ["~DEFAULT_BRANCH"]'
  '.spec.forProvider.rules = []'
  '.spec.forProvider.rules[0].requiredCodeScanning[0].requiredCodeScanningTool[0].tool = "another-scanner"'
  '.spec.forProvider.rules[0].requiredCodeScanning[0].requiredCodeScanningTool[0].alertsThreshold = "errors"'
  '.spec.forProvider.rules[0].requiredCodeScanning[0].requiredCodeScanningTool[0].securityAlertsThreshold = "high_or_higher"'
  '.metadata.annotations."crossplane.io/external-name" = "6455804"'
  '.apiVersion = "repo.github.m.upbound.io/v1alpha1"'
  '.spec.providerConfigRef.name = "another-provider"'
)
selector='select(.kind == "OrganizationRuleset" and .metadata.name == "require-metadata-code-scanning-results")'
for mutation in "${mutations[@]}"; do
  yq "($selector) |= ($mutation)" "$work/render.yaml" >"$work/bad.yaml"
  refuse "mutation $mutation" 'unexpected CodeQL policy' check_rule "$work/bad.yaml"
done
# Plausible output followed by reader failure must not satisfy a conditional call.
refuse_failed_reader check_rule
refuse_weakened_ci 'bash tests/metadata-code-scanning-ruleset.sh'
printf 'metadata-code-scanning-ruleset: PASS; exact rename-stable organization scope, all findings, no bypass and 25 rejection controls\n'
