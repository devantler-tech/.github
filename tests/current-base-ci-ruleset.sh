#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
kubectl kustomize "$root/deploy" |
  yq -o=json -I=0 "." |
  jq -es --arg context "CI - Required Checks" '
    [{refName: [{include: ["~DEFAULT_BRANCH"], exclude: []}]}] as $default |
    [.[] | select(.kind == "Repository" and .spec.forProvider.archived != true)
      | .spec.forProvider.name] as $active |
    [.[] | select(.kind == "RepositoryRuleset" and .spec.forProvider.enforcement == "active")
      | .spec.forProvider
      | select(.conditions == $default)
      | select(
          any(.rules[]?; (.mergeQueue // [] | length) > 0) or
          any(.rules[]?.requiredStatusChecks[]?; .strictRequiredStatusChecksPolicy == true and
            any(.requiredCheck[]?; .context == $context and .integrationId == 15368))
        )
      # These repositories have a queue and the organization rule, so the rule must still cover them.
      | .repository | select(IN("monorepo", "business-site", "khoist", ".github") | not)] as $covered |
    ($active | length > 0 and length == (unique | length) and all(.[]; type == "string")) and
    [ .[] | select(.kind == "OrganizationRuleset" and (
        .metadata.name == "require-current-ci" or .spec.forProvider.name == "Require CI on the current base"
      )) | .spec ] == [{
        managementPolicies: ["Observe", "Create", "Update", "LateInitialize"],
        forProvider: {
          name: "Require CI on the current base",
          target: "branch",
          enforcement: "active",
          conditions: [{
            refName: $default[0].refName,
            repositoryName: [{include: (($active - $covered) | sort), exclude: [], protected: false}]
          }],
          rules: [{requiredStatusChecks: [{
            doNotEnforceOnCreate: true,
            requiredCheck: [{context: $context, integrationId: 15368}],
            strictRequiredStatusChecksPolicy: true
          }]}]
        },
        providerConfigRef: {kind: "ProviderConfig", name: "default"}
      }]
  ' >/dev/null || {
  echo "The current-base CI rule does not match the rendered portfolio or protection policy." >&2
  exit 1
}
