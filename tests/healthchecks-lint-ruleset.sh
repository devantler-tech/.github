#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
kubectl kustomize "$root/deploy/repository-rulesets" |
  yq -o=json -I=0 "." |
  jq -es '
    [.[] | select(.kind == "RepositoryRuleset" and (
      .metadata.name == "healthchecks-require-current-ci" or
      (.spec.forProvider.repository == "healthchecks" and
        .spec.forProvider.name == "Require CI on the current base")
    ))] == [{
      apiVersion: "repo.github.m.upbound.io/v1alpha1",
      kind: "RepositoryRuleset",
      metadata: {name: "healthchecks-require-current-ci"},
      spec: {
        managementPolicies: ["Observe", "Create", "Update", "LateInitialize"],
        forProvider: {
          repository: "healthchecks",
          name: "Require CI on the current base",
          target: "branch",
          enforcement: "active",
          conditions: [{refName: [{include: ["~DEFAULT_BRANCH"], exclude: []}]}],
          rules: [{requiredStatusChecks: [{
            requiredCheck: [{context: "CI - Required Checks", integrationId: 15368}],
            strictRequiredStatusChecksPolicy: true
          }]}]
        },
        providerConfigRef: {kind: "ProviderConfig", name: "default"}
      }
    }]
  ' >/dev/null
