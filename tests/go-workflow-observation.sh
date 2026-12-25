#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fail() {
  printf 'go-workflow-observation: %s\n' "$*" >&2
  return 1
}
# shellcheck source=tests/ruleset.shlib
source "$root/tests/ruleset.shlib"
# The captured complete live policy is independent of the desired manifest.
# Apply the maintained workflow source and the enrollment exclusion to that
# baseline. Encode the ID-less bypass and absent ref exclusions for the
# provider.
fixture="$root/tests/fixtures/go-workflow-ruleset-observed.json"
fixture_hash="$(sha256sum "$fixture" | cut -d ' ' -f 1)"
[[ "$fixture_hash" == 70b116550ab2adaf1d55a5e8a622536e12245ea65387817713045f3adfc44c66 ]] || {
  fail 'observed policy fixture changed; rebind the complete live policy before adoption'
  exit 1
}
expected="$(jq -ce '
  if .rulesetId != 10320335 or
      .forProvider.rules[0].requiredWorkflows[0].requiredWorkflow[0].repositoryId != 948529001 then
    error("wrong observed identity or legacy source")
  else {
    managementPolicies:["Observe","Update"],
    forProvider:(.forProvider
      | .bypassActors |= map(if .actorType == "OrganizationAdmin" and .actorId == 0 then del(.actorId) else . end)
      | .conditions[0].refName[0].exclude = []
      | .conditions[0].repositoryProperty[0].exclude =
          [{name:"AlwaysValidateGoProject",propertyValues:["true"],source:"custom"}]
      | .rules[0].requiredWorkflows[0].requiredWorkflow[0].repositoryId = 933213756),
    providerConfigRef:{kind:"ProviderConfig",name:"default"}
  } end' "$fixture")"
check_rule() {
  local observed
  observed="$(select_rendered "$1" '.kind == "OrganizationRuleset" and (.metadata.name == "require-workflows-go" or .metadata.annotations["crossplane.io/external-name"] == "10320335")')" || return 1
  jq -e --argjson expected "$expected" '
    length == 1 and .[0].apiVersion == "enterprise.github.m.upbound.io/v1alpha1"
    and .[0].metadata.name == "require-workflows-go"
    and (.[0].metadata | has("namespace") | not)
    and .[0].metadata.annotations["crossplane.io/external-name"] == "10320335"
    and .[0].spec == $expected
  ' <<<"$observed" >/dev/null || {
    fail 'unexpected Go observation policy'
    return 1
  }
}
kubectl kustomize "$root/deploy" >"$work/render.yaml" || {
  fail 'render failed'
  exit 1
}
check_rule "$work/render.yaml"
check_ci "$root/.github/workflows/ci.yaml" 'bash tests/go-workflow-observation.sh'
# Mutate the real rendered policy. Update is allowed only with the complete
# captured policy backfilled; no other authority or policy change is admitted.
mutations=(
  'del(.spec.managementPolicies)'
  '.spec.managementPolicies = ["Observe"]'
  '.spec.managementPolicies += ["Create"]'
  '.spec.managementPolicies += ["Delete"]'
  '.spec.managementPolicies += ["LateInitialize"]'
  '.spec.managementPolicies = ["*"]'
  '.metadata.annotations."crossplane.io/external-name" = "123"'
  'del(.metadata.annotations."crossplane.io/external-name")'
  '.metadata.name = "another-import"'
  '.metadata.namespace = "another-namespace"'
  '.spec.forProvider.name = "another-rule"'
  '.spec.forProvider.target = "tag"'
  '.spec.forProvider.enforcement = "disabled"'
  'del(.spec.forProvider.rules)'
  '.spec.forProvider.rules[0].requiredWorkflows[0].requiredWorkflow[0].repositoryId = 948529001'
  '.spec.forProvider.rules[0].requiredWorkflows[0].requiredWorkflow[0].path = ".github/workflows/other.yaml"'
  '.spec.forProvider.rules[0].requiredWorkflows[0].requiredWorkflow[0].ref = "refs/heads/other"'
  '.spec.forProvider.rules[0].requiredWorkflows[0].requiredWorkflow += [{"repositoryId":123,"path":"other.yaml","ref":"refs/heads/main"}]'
  '.spec.forProvider.rules[0].requiredWorkflows[0].doNotEnforceOnCreate = false'
  '.spec.forProvider.rules[0].requiredSignatures = true'
  'del(.spec.forProvider.conditions)'
  '.spec.forProvider.conditions = [{"repositoryName":[{"include":["~ALL"],"exclude":[]}]}]'
  '.spec.forProvider.conditions[0].refName[0].include = ["~ALL"]'
  'del(.spec.forProvider.conditions[0].refName[0].exclude)'
  '.spec.forProvider.conditions[0].refName[0].exclude = ["~DEFAULT_BRANCH"]'
  '.spec.forProvider.conditions[0].repositoryProperty[0].include[0].name = "other"'
  '.spec.forProvider.conditions[0].repositoryProperty[0].include[0].propertyValues = ["Rust"]'
  '.spec.forProvider.conditions[0].repositoryProperty[0].include[0].source = "custom"'
  'del(.spec.forProvider.conditions[0].repositoryProperty[0].exclude)'
  '.spec.forProvider.conditions[0].repositoryProperty[0].exclude[0].name = "ScanGitHubActions"'
  '.spec.forProvider.conditions[0].repositoryProperty[0].exclude[0].propertyValues = ["false"]'
  '.spec.forProvider.conditions[0].repositoryProperty[0].exclude[0].source = "system"'
  '.spec.forProvider.bypassActors = []'
  '.spec.forProvider.bypassActors[0].actorId = 0'
  '.spec.forProvider.bypassActors[0].actorType = "Team"'
  '.spec.forProvider.bypassActors[0].bypassMode = "pull_request"'
  '.spec.forProvider.bypassActors += [{"actorId":123,"actorType":"Integration","bypassMode":"always"}]'
  '.apiVersion = "repo.github.m.upbound.io/v1alpha1"'
  '.spec.providerConfigRef.name = "another-provider"'
  '.spec.providerConfigRef.kind = "ClusterProviderConfig"'
)
selector='select(.kind == "OrganizationRuleset" and .metadata.name == "require-workflows-go")'
for mutation in "${mutations[@]}"; do
  yq "($selector) |= ($mutation)" "$work/render.yaml" >"$work/bad.yaml"
  refuse "mutation $mutation" 'unexpected Go observation policy' check_rule "$work/bad.yaml"
done
# A second name must not adopt the same external identity.
yq "[$selector | .metadata.name = \"duplicate-go-import\"] + [.] | .[]" "$work/render.yaml" >"$work/bad.yaml"
refuse 'duplicate external identity' 'unexpected Go observation policy' check_rule "$work/bad.yaml"
yq "del($selector)" "$work/render.yaml" >"$work/bad.yaml"
refuse 'missing import' 'unexpected Go observation policy' check_rule "$work/bad.yaml"
# Plausible output followed by a reader failure is not successful evidence.
refuse_failed_reader check_rule
refuse_weakened_ci 'bash tests/go-workflow-observation.sh'
printf 'go-workflow-observation: PASS; canonical policy preserves observed protections; %s rejection controls\n' "$((${#mutations[@]} + 6))"
