#!/usr/bin/env bash

set -euo pipefail

workflow="${1:-.github/workflows/template-sync.yaml}"
# GitHub evaluates this expression; the shell compares it as a literal contract.
# shellcheck disable=SC2016
expected_token='${{ steps.app-token.outputs.token || github.token }}'

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

step_count="$(
  yq -r \
    '[.jobs.template-sync.steps[] | select((.uses // "") | contains("AndreasAugustin/actions-template-sync@"))] | length' \
    "$workflow"
)"
[[ "$step_count" == "1" ]] || fail "expected exactly one actions-template-sync step, found $step_count"

default_use_app_token="$(yq -r '.on.workflow_call.inputs.use-app-token.default' "$workflow")"
[[ "$default_use_app_token" == "false" ]] ||
  fail "use-app-token must default to false so unreviewed template content cannot trigger caller CI"

app_token_guard="$(
  yq -r \
    '.jobs.template-sync.steps[]
      | select(.id == "app-token")
      | .if // ""' \
    "$workflow"
)"
# GitHub evaluates this expression; the shell compares it as a literal contract.
# shellcheck disable=SC2016
expected_app_token_guard='${{ inputs.use-app-token }}'
[[ "$app_token_guard" == "$expected_app_token_guard" ]] ||
  fail "the App-token path must run only when use-app-token is explicitly enabled"

keep_workflow_files="$(yq -r '.jobs.template-sync.env.KEEP_WORKFLOW_FILES // ""' "$workflow")"
# shellcheck disable=SC2016
[[ "$keep_workflow_files" == '${{ inputs.leave-out-workflow-files && !inputs.use-app-token }}' ]] ||
  fail "workflow files may be left out only when the caller asks for it and has no App token"
[[ "$(yq -r '.on.workflow_call.inputs.leave-out-workflow-files.default' "$workflow")" == "false" ]] ||
  fail "leave-out-workflow-files must default to false, so existing callers see no change"

source_token="$(
  yq -r \
    '.jobs.template-sync.steps[]
      | select((.uses // "") | contains("AndreasAugustin/actions-template-sync@"))
      | .with.source_gh_token // ""' \
    "$workflow"
)"
target_token="$(
  yq -r \
    '.jobs.template-sync.steps[]
      | select((.uses // "") | contains("AndreasAugustin/actions-template-sync@"))
      | .with.target_gh_token // ""' \
    "$workflow"
)"
deprecated_token="$(
  yq -r \
    '.jobs.template-sync.steps[]
      | select((.uses // "") | contains("AndreasAugustin/actions-template-sync@"))
      | .with.github_token // ""' \
    "$workflow"
)"

[[ "$source_token" == "$expected_token" ]] ||
  fail "source_gh_token must use the minted App token with the documented fallback"
[[ "$target_token" == "$expected_token" ]] ||
  fail "target_gh_token must use the minted App token so workflow-file pushes do not fall back to GITHUB_TOKEN"
[[ -z "$deprecated_token" ]] ||
  fail "deprecated github_token input must not mask missing source/target routing"

# The preview's explicit steps follow the same preparation and merge checks.
# Its token stays read-only even when the caller sets use-app-token.
# shellcheck disable=SC2016
publish_guard='${{ !inputs.dry-run && !inputs.preview }}'
# shellcheck disable=SC2016
preview_guard='${{ !inputs.dry-run && inputs.preview }}'
# shellcheck disable=SC2016
preview_mode='${{ inputs.preview }}'
# shellcheck disable=SC2016
preview_branch="\${{ inputs.preview && format('template-sync-preview/{0}-{1}', github.run_id, github.run_attempt) || inputs.pr-branch-name-prefix }}"
# shellcheck disable=SC2016
read_token='${{ github.token }}'
yq -o=json '.' "$workflow" |
  jq -e --arg publish_guard "$publish_guard" --arg preview_guard "$preview_guard" \
    --arg preview_mode "$preview_mode" --arg preview_branch "$preview_branch" \
    --arg publish_token "$expected_token" --arg read_token "$read_token" '
      .jobs["template-sync"] as $publish |
      .jobs.preview as $preview |
      $preview.steps[2].with.ref as $helper_ref |
      ($publish.steps[0:7] | map(select(.id != "app-token")) |
        walk(if type == "string" and . == $publish_token then $read_token else . end) |
        .[2].with.repository = "devantler-tech/.github" | .[2].with.ref = $helper_ref) as $read_steps |
      .on.workflow_call.inputs.preview.default == false and
      $publish.if == $publish_guard and
      $preview.if == $preview_guard and
      $preview.permissions == {"contents":"read"} and
      $preview.env == $publish.env and
      ($helper_ref | test("^[a-f0-9]{40}$")) and
      ($preview.steps | length) == 7 and
      $preview.steps[0:6] == $read_steps and
      ($preview.steps[5] | (.uses | startswith("AndreasAugustin/actions-template-sync@"))
        and .with.is_dry_run == $preview_mode and .with.pr_branch_name_prefix == $preview_branch) and
      $preview.steps[6].name == "Report the proposed template changes"
    ' >/dev/null ||
  fail "preview must share the sync checks with read-only permissions, dry-run publishing disabled, and a distinct branch prefix"

echo "PASS: Template Sync preserves publish routing and runs preview with read-only access"
