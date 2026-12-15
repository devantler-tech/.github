#!/usr/bin/env bash
# Observe the approved KHoist pilot and report the exact runner-only change.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"

fail() {
  printf 'runner trial unavailable — %s\n' "$1" >&2
  exit 2
}

if [[ $# -lt 2 || $# -gt 3 || ("$1" != trial && "$1" != rollback) || ! "$2" =~ ^[0-9a-f]{40}$ ]]; then
  fail "usage: $0 trial|rollback EXPECTED_BASE_SHA [declaration]"
fi

mode="$1"
base="$2"
declaration="${3:-$root/managed-analysis-runners/khoist.json}"
prefix=repos/devantler-tech/khoist
api_version=2026-03-10
export GH_PROMPT_DISABLED=1 GH_DEBUG=''

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

jq -ce -L "$root/scripts" -s '
  include "managed-analysis-runner-trial";
  single | select(valid_declaration)
' <"$declaration" >"$scratch/declaration" || fail 'invalid KHoist pilot declaration'

snapshot() {
  local entry name endpoint
  local endpoints=(
    "repository:$prefix"
    "ref:$prefix/git/ref/heads/main"
    "configuration:$prefix/code-security-configuration"
    "scanning:$prefix/code-scanning/default-setup"
    "quality:$prefix/code-quality/setup"
    "first_rules:$prefix/rules/branches/main?per_page=100&page=1"
    "last_rules:$prefix/rules/branches/main?per_page=100&page=2"
  )

  for entry in "${endpoints[@]}"; do
    name="${entry%%:*}"
    endpoint="${entry#*:}"
    if ! gh api --hostname github.com --method GET -H "X-GitHub-Api-Version: $api_version" -- "$endpoint" \
      >"$scratch/$name" 2>/dev/null; then
      fail "the $name observation failed"
    fi
  done

  jq -cS -n -L "$root/scripts" \
    --arg base "$base" \
    --slurpfile declaration "$scratch/declaration" \
    --slurpfile repository "$scratch/repository" \
    --slurpfile ref "$scratch/ref" \
    --slurpfile configuration "$scratch/configuration" \
    --slurpfile scanning "$scratch/scanning" \
    --slurpfile quality "$scratch/quality" \
    --slurpfile first_rules "$scratch/first_rules" \
    --slurpfile last_rules "$scratch/last_rules" '
      include "managed-analysis-runner-trial";
      ($declaration | single) as $d |
      trial_runner($d) as $trial |
      {
        repository: verified_repository(($repository | single); ($ref | single); $d; $base),
        organization_configuration: ($configuration | single | verified_configuration($d)),
        rules: observed_rules(($first_rules | single); ($last_rules | single); $d),
        services: {
          code_scanning: ($scanning | single | observed_service($d.services.code_scanning; $trial)),
          code_quality: ($quality | single | observed_service($d.services.code_quality; $trial))
        }
      }
    ' >"$1" || fail 'live configuration did not match the reviewed pilot'
}

snapshot "$scratch/first"
snapshot "$scratch/final"
cmp -s "$scratch/first" "$scratch/final" || fail 'live repository policy or runner settings changed during observation'
observation_hash="$(shasum -a 256 <"$scratch/final")"
jq -cS 'del(.services)' "$scratch/final" >"$scratch/policy"
policy_hash="$(shasum -a 256 <"$scratch/policy")"

jq -ce -L "$root/scripts" \
  --slurpfile declaration "$scratch/declaration" \
  --arg mode "$mode" --arg base "$base" \
  --arg observation_hash "${observation_hash%% *}" --arg policy_hash "${policy_hash%% *}" '
    include "managed-analysis-runner-trial";
    ($declaration | single) as $d |
    (if $mode == "trial" then trial_runner($d) else standard_runner end) as $target |
    {
      schema: 1,
      scope: "managed_analysis_runner_trial_plan",
      state: "observed",
      mode: $mode,
      repository,
      base_branch: $d.base_branch,
      base_sha: $base,
      observation_sha256: $observation_hash,
      policy_sha256: $policy_hash,
      services: (.services | map_values(runner_proposal($target)))
    }
  ' "$scratch/final"
