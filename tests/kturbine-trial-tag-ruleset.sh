#!/usr/bin/env bash
# Pins the rule that nobody makes a version tag in KTurbine's test repository during its trial (#1421).
# KTurbine's token comes from an App that the organization's tag rule lets through, so this one has no
# bypass at all. While the token's policy exists, the rule has to be in force.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fail() {
  printf 'kturbine-trial-tag-ruleset: %s\n' "$*" >&2
  return 1
}
# shellcheck source=tests/ruleset.shlib
source "$root/tests/ruleset.shlib"
expected="$(jq -cn '{
  managementPolicies: ["Observe", "Create", "Update", "LateInitialize"],
  forProvider: {
    repository: "provider-umami", name: "Forbid version tags (KTurbine trial)",
    target: "tag", enforcement: "active",
    conditions: [{refName: [{include: ["refs/tags/v*", "refs/tags/v*/**/*"], exclude: []}]}],
    rules: [{creation: true}]
  },
  providerConfigRef: {kind: "ProviderConfig", name: "default"}
}')"
check_rules() {
  local observed
  observed="$(select_rendered "$1" '.kind == "RepositoryRuleset" and .metadata.name == "provider-umami-forbid-version-tags"')" || return 1
  jq -e --argjson expected "$expected" '
    length == 1 and .[0].apiVersion == "repo.github.m.upbound.io/v1alpha1" and .[0].spec == $expected
  ' <<<"$observed" >/dev/null || {
    fail 'unexpected version tag rule'
    return 1
  }
}
policy="$root/.github/chainguard/kturbine.sts.yaml"
if [[ ! -e "$policy" ]]; then
  printf 'kturbine-trial-tag-ruleset: PASS; KTurbine has no token, so no rule is needed\n'
  exit 0
fi
[[ "$(yq -o=json -I=0 '.repository_ids' "$policy")" == '[1486045217]' ]] || {
  fail 'the token is valid for another repository than the one the rule covers'
  exit 1
}
kubectl kustomize "$root/deploy" >"$work/render.yaml" || {
  fail 'render failed'
  exit 1
}
check_rules "$work/render.yaml"
check_ci "$root/.github/workflows/ci.yaml" 'bash tests/kturbine-trial-tag-ruleset.sh'
selector='select(.kind == "RepositoryRuleset" and .metadata.name == "provider-umami-forbid-version-tags")'
for change in \
  '.spec.forProvider.enforcement = "disabled"' \
  '.spec.forProvider.enforcement = "evaluate"' \
  '.spec.forProvider.target = "branch"' \
  '.spec.forProvider.repository = "ksail"' \
  '.spec.forProvider.rules[0].creation = false' \
  '.spec.forProvider.conditions[0].refName[0].include = ["refs/tags/v1*"]' \
  '.spec.forProvider.conditions[0].refName[0].exclude = ["refs/tags/v2*"]' \
  '.spec.forProvider.bypassActors = [{"actorType": "Integration", "actorId": 1025824, "bypassMode": "always"}]' \
  '.spec.forProvider.bypassActors = [{"actorType": "OrganizationAdmin", "bypassMode": "always"}]' \
  '.metadata.name = "other"'; do
  yq "(${selector}) |= (${change})" "$work/render.yaml" >"$work/bad.yaml"
  refuse "$change" 'unexpected version tag rule' check_rules "$work/bad.yaml"
done
refuse_failed_reader check_rules
refuse_weakened_ci 'bash tests/kturbine-trial-tag-ruleset.sh'
printf 'kturbine-trial-tag-ruleset: PASS\n'
