#!/usr/bin/env bash

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
production_render="$(mktemp)"
policy_source="$(mktemp)"
trap 'rm -f "$production_render" "$policy_source"' EXIT

kubectl kustomize "$repo_root/deploy" >"$production_render"

fail() {
  echo "admins-policy test: $*" >&2
  exit 1
}

require_count() {
  local expected="$1" pattern="$2" file="$3" actual
  actual="$(grep -Ec "$pattern" "$file" || true)"
  [[ "$actual" == "$expected" ]] ||
    fail "expected $expected matches for '$pattern', got $actual"
}

require_fixed_count() {
  local expected="$1" value="$2" file="$3" actual
  actual="$(grep -Fxc "$value" "$file" || true)"
  [[ "$actual" == "$expected" ]] ||
    fail "expected $expected exact matches for '$value', got $actual"
}

repositories=(
  .github
  agent-plugins
  setup-agent-skills-action
  update-agent-skills-action
  guard-installed-skill-edits-action
  bookkeeper
  ascoachingogvaner
  aws
  business-site
  fleet-gitops
  application-template
  homebrew-tap
  ksail
  kyverno-policies
  monorepo
  platform
  platform-template
  anthropic
  provider-anthropic
  healthchecks
  provider-healthchecks
  provider-umami
  provider-upjet-unifi
  unifi
  wedding-app
  world-at-ruin
  cloudflare
  khoist
)

grant_count="${#repositories[@]}"
require_count 1 '^  name: admins$' "$production_render"
require_count 1 '^  name: admins-devantler$' "$production_render"
require_count "$((grant_count + 1))" '^  name: admins-' "$production_render"
require_count "$grant_count" '^    permission: admin$' "$production_render"
require_count "$((grant_count + 1))" '^      name: admins$' "$production_render"

grant_files=("$repo_root"/deploy/team-repositories/grant-admins-on-*.yaml)
policy_files=(
  "$repo_root/deploy/teams/admins.yaml"
  "$repo_root/deploy/team-memberships/add-devantler-to-admins.yaml"
  "${grant_files[@]}"
)
[[ "${#grant_files[@]}" == "$grant_count" ]] ||
  fail "expected $grant_count Admins grants, got ${#grant_files[@]}"
cat "${policy_files[@]}" >"$policy_source"

for repository in "${repositories[@]}"; do
  require_fixed_count 1 "    repository: ${repository}" "$policy_source"
done

require_count 0 '^    repository: doggy-countdown$' "$policy_source"
require_count 0 '^    repository: reusable-workflows$' "$policy_source"
require_count 0 '^    repository: maintenance$' "$policy_source"
require_count 0 '^    repository: actions$' "$policy_source"
require_count 0 '^    repository: go-template$' "$policy_source"
require_count 0 '^    repository: dotnet-template$' "$policy_source"
require_count 0 '^    repository: zitadel$' "$policy_source"
require_count 0 '^    repository: provider-upjet-zitadel$' "$policy_source"

if grep -Eq '^[[:space:]]*managementPolicies:.*Delete|crossplane.io/external-name' \
  "${policy_files[@]}"; then
  fail "net-new Admins resources must not claim Delete or an external name"
fi

require_count 1 '^    createDefaultMaintainer: false$' "$production_render"
require_count 1 '^    privacy: secret$' "$production_render"

for maintainers_grant in "$repo_root"/deploy/team-repositories/grant-maintainers-on-*.yaml; do
  grep -Eq '^    permission: maintain$' "$maintainers_grant" ||
    fail "existing Maintainers permission changed in $maintainers_grant"
done
