#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fail() {
  printf 'code-scanning-ruleset: %s\n' "$*" >&2
  return 1
}
# shellcheck source=tests/ruleset.shlib
source "$root/tests/ruleset.shlib"
expected='{"managementPolicies":["Observe"],"forProvider":{"name":"Require code scanning results","target":"branch","enforcement":"active"},"providerConfigRef":{"kind":"ProviderConfig","name":"default"}}'
check_rule() {
  local observed
  observed="$(select_rendered "$1" '.kind == "OrganizationRuleset" and .metadata.name == "require-code-scanning-results"')" || return 1
  jq -e --argjson expected "$expected" '
    length == 1 and .[0].apiVersion == "enterprise.github.m.upbound.io/v1alpha1"
    and .[0].spec == $expected
    and (.[0].metadata.annotations["crossplane.io/external-name"] == "6455804")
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
check_ci "$root/.github/workflows/ci.yaml" 'bash tests/code-scanning-ruleset.sh'
# Exercise the rendered policy, not a second synthetic resource.
mutations=(
  'del(.spec.managementPolicies)'
  '.spec.managementPolicies += ["Update"]'
  '.spec.managementPolicies += ["Create"]'
  '.spec.managementPolicies += ["Delete"]'
  '.spec.managementPolicies += ["LateInitialize"]'
  '.metadata.annotations."crossplane.io/external-name" = "123"'
  'del(.metadata.annotations."crossplane.io/external-name")'
  '.spec.forProvider.name = "another-rule"'
  '.spec.forProvider.target = "tag"'
  '.spec.forProvider.enforcement = "disabled"'
  '.spec.forProvider.rules = [{"deletion":true}]'
  '.spec.forProvider.conditions = [{"repositoryName":[{"include":["~ALL"],"exclude":[]}]}]'
  '.apiVersion = "repo.github.m.upbound.io/v1alpha1"'
  '.spec.providerConfigRef.name = "another-provider"'
)
selector='select(.kind == "OrganizationRuleset" and .metadata.name == "require-code-scanning-results")'
for mutation in "${mutations[@]}"; do
  yq "($selector) |= ($mutation)" "$work/render.yaml" >"$work/bad.yaml"
  refuse "mutation $mutation" 'unexpected CodeQL policy' check_rule "$work/bad.yaml"
done
# Plausible output followed by reader failure must not satisfy a conditional call.
refuse_failed_reader check_rule
refuse_weakened_ci 'bash tests/code-scanning-ruleset.sh'
printf 'code-scanning-ruleset: PASS; exact rendered Observe-only import and 18 rejection controls\n'
