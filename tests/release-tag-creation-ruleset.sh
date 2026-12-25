#!/usr/bin/env bash
# Pins who may create a release tag (#924): the one creation ruleset covers every repository
# and carries exactly the release identities from the census, and "Protect release tags" keeps
# no bypass actor, because a bypass there would also bypass its delete and force-move rules.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fail() {
  printf 'release-tag-creation-ruleset: %s\n' "$*" >&2
  return 1
}
# shellcheck source=tests/ruleset.shlib
source "$root/tests/ruleset.shlib"
lifecycle='["Observe","Create","Update","LateInitialize"]'
refs='[{"include":["refs/tags/v*","refs/tags/v*/**/*"],"exclude":[]}]'
provider='{"kind":"ProviderConfig","name":"default"}'
organization="$(jq -cn --argjson lifecycle "$lifecycle" --argjson refs "$refs" --argjson provider "$provider" '{
  managementPolicies: $lifecycle,
  forProvider: {
    name: "Restrict release tag creation", target: "tag", enforcement: "active",
    bypassActors: [
      {actorType: "Integration", actorId: 1025824, bypassMode: "always"},
      {actorType: "Integration", actorId: 4126012, bypassMode: "always"},
      {actorType: "OrganizationAdmin", bypassMode: "always"}
    ],
    conditions: [{refName: $refs, repositoryName: [{include: ["~ALL"], exclude: []}]}],
    rules: [{creation: true}]
  },
  providerConfigRef: $provider
}')"
protection="$(jq -cn --argjson provider "$provider" '{
  managementPolicies: ["Observe", "Create", "Update"],
  forProvider: {
    name: "Protect release tags", target: "tag", enforcement: "active",
    conditions: [{
      refName: [{include: ["~ALL"], exclude: []}],
      repositoryName: [{include: ["~ALL"], exclude: []}]
    }],
    rules: [{deletion: true, nonFastForward: true}]
  },
  providerConfigRef: $provider
}')"
check_rules() {
  local observed
  observed="$(select_rendered "$1" '.kind == "OrganizationRuleset"')" || return 1
  jq -e --argjson organization "$organization" --argjson protection "$protection" '
    def one($name): [.[] | select(.metadata.name == $name)];
    def created($name; $spec):
      one($name) | length == 1
        and .[0].apiVersion == "enterprise.github.m.upbound.io/v1alpha1"
        and .[0].spec == $spec
        and ((.[0].metadata.annotations // {}) | has("crossplane.io/external-name") | not);
    created("restrict-release-tag-creation"; $organization)
    # Only this ruleset may restrict tag creation, so no other bypass list applies to it.
    and ([.[] | select(.spec.forProvider.target == "tag" and any(.spec.forProvider.rules[]?; .creation == true))
          | .metadata.name] == ["restrict-release-tag-creation"])
    and created("protect-release-tags"; $protection)
  ' <<<"$observed" >/dev/null || {
    fail 'unexpected release tag policy'
    return 1
  }
}
kubectl kustomize "$root/deploy" >"$work/render.yaml" || {
  fail 'render failed'
  exit 1
}
check_rules "$work/render.yaml"
check_ci "$root/.github/workflows/ci.yaml" 'bash tests/release-tag-creation-ruleset.sh'
# Exercise the rendered policies, not second synthetic resources.
organization_selector='select(.kind == "OrganizationRuleset" and .metadata.name == "restrict-release-tag-creation")'
protect_selector='select(.kind == "OrganizationRuleset" and .metadata.name == "protect-release-tags")'
mutations=(
  "${organization_selector}|del(.spec.managementPolicies)"
  "${organization_selector}|.spec.managementPolicies += [\"Delete\"]"
  "${organization_selector}|.spec.managementPolicies = [\"Observe\"]"
  "${organization_selector}|.spec.managementPolicies = [\"Observe\",\"Create\",\"Update\"]"
  "${organization_selector}|.spec.forProvider.enforcement = \"disabled\""
  "${organization_selector}|.spec.forProvider.enforcement = \"evaluate\""
  "${organization_selector}|.spec.forProvider.target = \"branch\""
  "${organization_selector}|.spec.forProvider.rules = []"
  "${organization_selector}|.spec.forProvider.rules[0].creation = false"
  "${organization_selector}|.spec.forProvider.bypassActors += [{\"actorType\":\"Integration\",\"actorId\":15368,\"bypassMode\":\"always\"}]"
  "${organization_selector}|.spec.forProvider.bypassActors += [{\"actorType\":\"RepositoryRole\",\"actorId\":5,\"bypassMode\":\"always\"}]"
  "${organization_selector}|.spec.forProvider.bypassActors += [{\"actorType\":\"DeployKey\",\"bypassMode\":\"always\"}]"
  "${organization_selector}|.spec.forProvider.bypassActors[0].actorId = 4126012"
  "${organization_selector}|.spec.forProvider.bypassActors[1].actorType = \"RepositoryRole\""
  "${organization_selector}|del(.spec.forProvider.bypassActors[1])"
  "${organization_selector}|del(.spec.forProvider.bypassActors[2])"
  "${organization_selector}|.spec.forProvider.bypassActors[1].actorId = 1025824"
  "${organization_selector}|.spec.forProvider.bypassActors[0].bypassMode = \"exempt\""
  "${organization_selector}|.spec.forProvider.bypassActors += [{\"actorType\":\"Integration\",\"actorId\":2880167,\"bypassMode\":\"always\"}]"
  "${organization_selector}|.spec.forProvider.bypassActors += [{\"actorType\":\"Integration\",\"actorId\":5498800,\"bypassMode\":\"always\"}]"
  "${organization_selector}|.spec.forProvider.conditions[0].refName[0].include = [\"refs/tags/v*\"]"
  "${organization_selector}|.spec.forProvider.conditions[0].refName[0].include = [\"refs/tags/v1*\",\"refs/tags/v*/**/*\"]"
  "${organization_selector}|.spec.forProvider.conditions[0].refName[0].exclude = [\"refs/tags/v0*\"]"
  "${organization_selector}|.spec.forProvider.conditions[0].repositoryName[0].exclude += [\"platform\"]"
  "${organization_selector}|.spec.forProvider.conditions[0].repositoryName[0].exclude = [\"agent-plugins\"]"
  "${organization_selector}|.spec.forProvider.conditions[0].repositoryName[0].include = [\"ksail\"]"
  "${organization_selector}|.metadata.annotations.\"crossplane.io/external-name\" = \"18136026\""
  "${organization_selector}|.apiVersion = \"repo.github.m.upbound.io/v1alpha1\""
  "${organization_selector}|.spec.providerConfigRef.name = \"another-provider\""
  "${protect_selector}|.spec.managementPolicies += [\"LateInitialize\"]"
  "${protect_selector}|.spec.forProvider.rules[0].tagNamePattern = [{\"operator\":\"prefix\",\"pattern\":\"v\"}]"
  "${protect_selector}|.spec.forProvider.bypassActors = [{\"actorType\":\"Integration\",\"actorId\":1025824,\"bypassMode\":\"always\"}]"
  "${protect_selector}|.spec.forProvider.bypassActors = [{\"actorType\":\"OrganizationAdmin\",\"bypassMode\":\"always\"}]"
  "${protect_selector}|.spec.forProvider.rules[0].creation = true"
  "${protect_selector}|.spec.forProvider.rules[0].deletion = false"
  "${protect_selector}|del(.spec.forProvider.rules[0].nonFastForward)"
)
for mutation in "${mutations[@]}"; do
  selector="${mutation%%|*}"
  change="${mutation#*|}"
  yq "(${selector}) |= (${change})" "$work/render.yaml" >"$work/bad.yaml"
  refuse "mutation ${change} on ${selector}" 'unexpected release tag policy' check_rules "$work/bad.yaml"
done
# A duplicate or a third ruleset restricting tag creation would add another bypass list.
for control in duplicate extra-creation; do
  case "$control" in
  duplicate)
    {
      cat "$work/render.yaml"
      printf -- '---\n'
      yq "${organization_selector}" "$work/render.yaml"
    } >"$work/bad.yaml"
    ;;
  extra-creation)
    {
      cat "$work/render.yaml"
      printf -- '---\n'
      yq "${organization_selector} | .metadata.name = \"another-creation-rule\" | .spec.forProvider.bypassActors = [{\"actorType\":\"Integration\",\"actorId\":15368,\"bypassMode\":\"always\"}] | .spec.forProvider.conditions[0].repositoryName[0] = {\"include\":[\"ksail\"],\"exclude\":[]}" "$work/render.yaml"
    } >"$work/bad.yaml"
    ;;
  esac
  refuse "$control ruleset" 'unexpected release tag policy' check_rules "$work/bad.yaml"
done
# Plausible output followed by reader failure must not satisfy a conditional call.
refuse_failed_reader check_rules
refuse_weakened_ci 'bash tests/release-tag-creation-ruleset.sh'
printf 'release-tag-creation-ruleset: PASS; exact release-identity bypass lists, bypass-free tag immutability and %d rejection controls\n' "$((${#mutations[@]} + 2 + 1 + 3))"
