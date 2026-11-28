#!/usr/bin/env bash
# Table-driven test for the fail-closed review/pre-merge gate the privileged
# auto-merge workflow runs before approving a trusted-bot PR. Enforced mode
# leaves arming to the maintenance agent after its live pentad check
# (actions#548). Each fixture is a (reviews.json, comments.json) pair plus the
# expected verdict; the gate must treat every missing, stale, mixed, failed,
# superseded, or unparseable state as NOT green.

set -euo pipefail

script="${1:-.scripts/check-merge-gates.sh}"
fixtures_dir="${2:-.github/tests/merge-gate-fixtures}"
workflow="${3:-.github/workflows/enable-auto-merge.yaml}"
readme="${6:-README.md}"

head_sha="$(printf 'a%.0s' {1..40})"
# The freshness floor supplied by the workflow: fixture summaries dated on or
# after it are fresh; earlier ones are stale.
head_seen_at="2026-07-11T09:00:00Z"
status=0

# The workflow must actually consume the gate: the gates step runs the script,
# and both privileged steps are conditioned on its armable output. Enforced
# runs deliberately do not auto-arm because mutable review evidence cannot be
# bound atomically to `gh pr merge`; the maintenance agent performs that final
# live pentad check.
if [[ "$(grep -c 'check-merge-gates.sh' "$workflow")" -lt 1 ]]; then
  echo "::error file=$workflow::auto-merge workflow must run check-merge-gates.sh in the gates step"
  status=1
fi

# Backward compatibility for workflow_call consumers: a called workflow's
# GITHUB_TOKEN permissions can only be downgraded by callers' grants, so the
# job must never request more than the legacy documented minimum plus the
# id-token grant its GitHub token broker exchanges need (the enforced path's
# extra read scopes come from the gate-lookup token).
job_permissions="$(yq -r '.jobs."auto-merge".permissions | keys | sort | join(",")' "$workflow")"
if [[ "$job_permissions" != "contents,id-token,pull-requests" ]]; then
  echo "::error file=$workflow::auto-merge job permissions must stay at the legacy caller minimum (contents, pull-requests) plus id-token; got: $job_permissions"
  status=1
fi

# Every App token now comes from the GitHub token broker (devantler-tech/monorepo
# ADR 0020), so a step's scopes live in the trust policy its identity names.
# policy_permission <step id> <permission>: that policy's grant, or empty.
policy_permission() {
  local identity policy
  identity="$(yq -r "[.jobs.\"auto-merge\".steps[] | select(.id == \"$1\") | .with.identity // \"\"] | join(\"\n\")" "$workflow")"
  [[ "$identity" =~ ^[a-z0-9-]+$ ]] || return 0
  policy="$(dirname "$workflow")/../chainguard/$identity.sts.yaml"
  [[ -f "$policy" ]] || return 0
  yq -r ".permissions.$2 // \"\"" "$policy"
}

# Pin the broker boundary exactly, as test-create-release-config.sh does. Each token step mints
# from the commit-pinned octo-sts action, at the broker's domain and organization scope, under its
# own identity, and no other step reaches the broker. Each identity's trust policy admits only this
# workflow on main, scoped to the calling repository, with exactly its reviewed grants. The
# policies admit pull_request subjects, so admitting a commit SHA in job_workflow_ref would let a
# pull request call an unmerged revision; the controls below refuse that and the other widenings.
broker_dir="$(mktemp -d)"
trap 'rm -rf "$broker_dir"' EXIT
policy_dir="$(dirname "$workflow")/../chainguard"
broker_identities=(enable-auto-merge enable-auto-merge-base enable-auto-merge-gates)

# check_broker <workflow.json> <policies.json>: prints the first broken boundary and fails.
check_broker() {
  local id identity grants
  for id in app-token app-token-base gate-token; do
    case "$id" in
      app-token) identity=enable-auto-merge ;;
      app-token-base) identity=enable-auto-merge-base ;;
      gate-token) identity=enable-auto-merge-gates ;;
    esac
    jq -e --arg id "$id" --arg identity "$identity" '
      [.jobs["auto-merge"].steps[] | select(.id == $id)] |
      length == 1 and ((.[0].uses // "") | test("^octo-sts/action@[0-9a-f]{40}$")) and
      .[0].with == {domain:"sts.platform.devantler.tech", scope:"devantler-tech", identity:$identity}
    ' "$1" >/dev/null ||
      {
        echo "the $id broker step must mint from a commit-pinned octo-sts/action at sts.platform.devantler.tech, scope devantler-tech, as $identity"
        return 1
      }
  done
  jq -e '[.jobs[].steps[]? | select((.uses // "") | startswith("octo-sts/"))] | length == 3' "$1" >/dev/null ||
    {
      echo 'no step but app-token, app-token-base and gate-token may reach the broker'
      return 1
    }
  for identity in "${broker_identities[@]}"; do
    case "$identity" in
      enable-auto-merge) grants='{"contents":"write","pull_requests":"write","workflows":"write"}' ;;
      enable-auto-merge-base) grants='{"contents":"write","pull_requests":"write"}' ;;
      enable-auto-merge-gates) grants='{"actions":"read","contents":"read","pull_requests":"read"}' ;;
    esac
    jq -e --arg identity "$identity" --argjson grants "$grants" '.[$identity] == {
        issuer:"https://token.actions.githubusercontent.com",
        subject_pattern:"repo:devantler-tech(/[A-Za-z0-9._-]+|@178524219/[A-Za-z0-9._-]+@[0-9]+):(pull_request|ref:refs/heads/main|ref:refs/pull/[0-9]+/merge)",
        claim_pattern:{repository_owner_id:"178524219",
          job_workflow_ref:"devantler-tech/\\.github/\\.github/workflows/enable-auto-merge\\.yaml@refs/heads/main"},
        caller_repository:true, permissions:$grants}' "$2" >/dev/null ||
      {
        echo "the $identity trust policy must admit only this workflow on main, scoped to the calling repository, with exactly its reviewed grants"
        return 1
      }
  done
}

broker_ready=true
yq -o=json '.' "$workflow" >"$broker_dir/workflow.json" || broker_ready=false
for identity in "${broker_identities[@]}"; do
  yq -o=json '.' "$policy_dir/$identity.sts.yaml" | jq --arg identity "$identity" '{($identity): .}' \
    >"$broker_dir/policy-$identity.json" || broker_ready=false
done
if [[ "$broker_ready" != true ]] || ! jq -s 'add' "$broker_dir/policy-enable-auto-merge.json" \
  "$broker_dir/policy-enable-auto-merge-base.json" "$broker_dir/policy-enable-auto-merge-gates.json" \
  >"$broker_dir/policies.json"; then
  echo "::error file=$workflow::cannot read the auto-merge workflow or its three broker trust policies"
  status=1
elif ! broker_result="$(check_broker "$broker_dir/workflow.json" "$broker_dir/policies.json")"; then
  echo "::error file=$workflow::$broker_result"
  status=1
else
  broker_controls=0
  while IFS=$'\t' read -r scope mutation diagnostic; do
    cp "$broker_dir/workflow.json" "$broker_dir/m-workflow.json"
    cp "$broker_dir/policies.json" "$broker_dir/m-policies.json"
    jq "$mutation" "$broker_dir/$scope.json" >"$broker_dir/m-$scope.json"
    if jq -e --slurp '.[0] == .[1]' "$broker_dir/$scope.json" "$broker_dir/m-$scope.json" >/dev/null; then
      echo "::error file=$0::broker control mutation changed nothing: $mutation"
      status=1
    elif broker_result="$(check_broker "$broker_dir/m-workflow.json" "$broker_dir/m-policies.json")"; then
      echo "::error file=$0::the broker boundary accepted: $mutation"
      status=1
    elif [[ "$broker_result" != *"$diagnostic"* ]]; then
      echo "::error file=$0::the broker boundary refused $mutation for another reason: $broker_result"
      status=1
    else
      broker_controls=$((broker_controls + 1))
    fi
  done <<'CASES'
policies	.["enable-auto-merge"].claim_pattern.job_workflow_ref |= sub("@refs/heads/main$"; "@([0-9a-f]{40}|refs/heads/main)")	the enable-auto-merge trust policy
policies	del(.["enable-auto-merge-base"].caller_repository)	the enable-auto-merge-base trust policy
policies	.["enable-auto-merge-gates"].permissions.administration = "write"	the enable-auto-merge-gates trust policy
policies	.["enable-auto-merge"].subject_pattern |= sub("^repo:devantler-tech"; "repo:[^:]+")	the enable-auto-merge trust policy
workflow	(.jobs["auto-merge"].steps[] | select(.id == "gate-token")).with.identity = "enable-auto-merge"	the gate-token broker step
workflow	(.jobs["auto-merge"].steps[] | select(.id == "app-token")).uses = "octo-sts/action@v1.1.1"	the app-token broker step
workflow	(.jobs["auto-merge"].steps[] | select(.id == "app-token-base")).with.domain = "sts.example.com"	the app-token-base broker step
workflow	.jobs["auto-merge"].steps += [{id:"extra-token", uses:"octo-sts/action@f603d3be9d8dd9871a265776e625a27b00effe05", with:{domain:"sts.platform.devantler.tech", scope:"devantler-tech", identity:"enable-auto-merge"}}]	no step but app-token
CASES
  echo "broker boundary: steps and trust policies pinned; $broker_controls regressions refused"
fi

gate_contents_permission="$(policy_permission gate-token contents)"
if [[ "$gate_contents_permission" != "read" ]]; then
  echo "::error file=$workflow::the enforced gate token needs Contents: read to resolve abbreviated Codex commit IDs uniquely"
  status=1
fi

armable_conditions="$(yq -r '
  [.jobs."auto-merge".steps[]
   | select(.name == "✅ Approve PR" or .name == "🔀 Enable Auto-Merge")
   | .if // ""]
  | join("\n")' "$workflow")"
if [[ "$(grep -c "steps.gates.outputs.armable == 'true'" <<<"$armable_conditions")" -ne 2 ]]; then
  echo "::error file=$workflow::Approve and Enable Auto-Merge steps must both be gated on steps.gates.outputs.armable"
  status=1
fi

# The disarm step must fail CLOSED when the gate step itself failed (a lookup
# error), not silently inherit success() and leave a stale arming in place: it
# needs a status-check override plus an explicit outcome-failure branch.
disarm_condition="$(yq -r '
  [.jobs."auto-merge".steps[]
   | select(.name == "🔒 Disarm auto-merge on failed gates")
   | .if // ""]
  | join("\n")' "$workflow")"
if [[ "$disarm_condition" != *"!cancelled()"* ||
  "$disarm_condition" != *"steps.gates.outcome == 'failure'"* ||
  "$disarm_condition" != *"steps.gate-token.outcome == 'failure'"* ]]; then
  echo "::error file=$workflow::the disarm step must run on gate-step AND gate-token-mint failure (!cancelled() + both outcome == 'failure' branches), not only on armable == 'false'"
  status=1
fi

# When both broker exchanges fail, every step after them is skipped, the
# failed-gates disarm included. A dedicated step must then revoke stale arming
# with the job's own token, after a checkout of the same commit that runs on
# that same failure.
mint_disarm_condition="$(yq -r '
  [.jobs."auto-merge".steps[]
   | select(.name == "🔒 Disarm auto-merge after failed token exchanges")
   | .if // ""]
  | join("\n")' "$workflow")"
mint_disarm_token="$(yq -r '
  [.jobs."auto-merge".steps[]
   | select(.name == "🔒 Disarm auto-merge after failed token exchanges")
   | .env.GH_TOKEN // ""]
  | join("\n")' "$workflow")"
mint_checkout="$(yq -r '
  [.jobs."auto-merge".steps[]
   | select(.name == "📥 Checkout the disarm script after failed token exchanges")
   | (.if // "") + " ref=" + (.with.ref // "") + " path=" + (.with.path // "")]
  | join("\n")' "$workflow")"
# shellcheck disable=SC2016 # the expected values are literal Actions expressions.
if [[ "$mint_disarm_condition" != *"failure()"* ||
  "$mint_disarm_condition" != *"steps.app-token-base.outcome == 'failure'"* ||
  "$mint_disarm_token" != '${{ github.token }}' ||
  "$mint_checkout" != *"failure()"* ||
  "$mint_checkout" != *"steps.app-token-base.outcome == 'failure'"* ||
  "$mint_checkout" != *' ref=${{ job.workflow_sha }} path=.devantler-tech-actions' ]]; then
  echo "::error file=$workflow::a failed exchange of both broker tokens must still revoke stale arming: a checkout of job.workflow_sha and a github.token disarm, both gated on failure() and steps.app-token-base.outcome == 'failure'"
  status=1
fi

# Deleted reviewer evidence (a removed pre-merge summary or Codex clean pass)
# must re-trigger the gate so stale legacy arming is actively revoked.
issue_comment_types="$(yq -r '.on.issue_comment.types | join(",")' "$workflow")"
if [[ "$issue_comment_types" != *"deleted"* ]]; then
  echo "::error file=$workflow::issue_comment trigger must include the deleted type (evidence deletion is a disarm path); got: $issue_comment_types"
  status=1
fi

pull_request_review_types="$(yq -r '.on.pull_request_review.types | join(",")' "$workflow")"
if [[ "$pull_request_review_types" != *"edited"* ]]; then
  echo "::error file=$workflow::pull_request_review trigger must include the edited type so changed reviewer evidence re-evaluates the gate; got: $pull_request_review_types"
  status=1
fi

if ! grep -q 'lastEditedAt' "$workflow" || ! grep -q 'last_edited_at' "$script"; then
  echo "::error file=$workflow::review snapshots must preserve GraphQL lastEditedAt so edited CodeRabbit bodies are ordered by their durable edit time"
  status=1
fi
if ! grep -q 'author{login __typename}' "$workflow" ||
  ! grep -q 'author.__typename == "Bot"' "$workflow"; then
  echo "::error file=$workflow::GraphQL Bot logins must be normalized to the REST-style [bot] names consumed by the gate parser"
  status=1
fi

# The broker admits only the required-workflow path. A ruleset starts that
# workflow on pull request and merge-group events only: its review and comment
# triggers fire only in this repository, where the file lives. Consumer runs
# confirm it (ksail, platform and agent-plugins since 2026-11-20 show only
# pull_request and merge_group). So the Usage block must not list review or
# comment triggers as ruleset triggers, and must say a ruleset never starts it
# on them.
readme_auto_merge="$(awk '
  /^### .*Enable Auto-Merge/ { in_section = 1 }
  in_section { print }
  in_section && /^### .*Publish App/ { exit }
' "$readme")"
if grep -Eq '^ *(pull_request_review|issue_comment):' <<<"$readme_auto_merge" ||
  ! grep -Fq 'A ruleset never starts it on a review or a comment.' <<<"$readme_auto_merge"; then
  echo "::error file=$readme::the Enable Auto-Merge Usage must not list review or comment triggers for the ruleset path, and must say a ruleset never starts it on a review or a comment"
  status=1
fi

# Codex findings are submitted as pull-request reviews, not issue comments.
# The classifier must therefore re-evaluate for both supported reviewer bots;
# parsing Codex review objects is ineffective if their submitted event never
# reaches the privileged job.
classifier_condition="$(yq -r '
  [(.jobs.eligibility.steps // [])[]
   | select(.id == "classify")
   | .if // ""]
  | join("\n")' "$workflow")"
normalized_classifier="$(tr -d '[:space:]' <<<"$classifier_condition")"
expected_reviewers_json='["coderabbitai[bot]","chatgpt-codex-connector[bot]"]'
reviewers_json="$(yq -r '.env.TRUSTED_REVIEW_ACTORS // ""' "$workflow")"
review_branch="github.event_name=='pull_request_review'&&contains(fromJSON(env.TRUSTED_REVIEW_ACTORS),github.event.review.user.login)"
comment_branch="github.event_name=='issue_comment'&&github.event.issue.pull_request&&github.event.issue.state=='open'&&contains(fromJSON(env.TRUSTED_REVIEW_ACTORS),github.event.comment.user.login)"
if [[ "$reviewers_json" != "$expected_reviewers_json" ||
  "$normalized_classifier" != *"$review_branch"* ||
  "$normalized_classifier" != *"$comment_branch"* ||
  "$(grep -oF 'fromJSON(env.TRUSTED_REVIEW_ACTORS)' <<<"$normalized_classifier" | wc -l | tr -d ' ')" -ne 2 ]]; then
  echo "::error file=$workflow::both reviewer-driven branches must bind CodeRabbit and Codex to their event-specific actor"
  status=1
fi

# A branch returning to an earlier SHA re-uses that SHA's original check
# suites, so the freshness floor must also consider the newest force-push
# time — otherwise a summary written for an intervening head passes as fresh.
# The floor lives in the shared compute-head-seen-floor.sh, and the workflow
# must consume it in the gate step.
floor_script="${4:-.scripts/compute-head-seen-floor.sh}"
if ! grep -q 'head_ref_force_pushed' "$floor_script"; then
  echo "::error file=$floor_script::the head-seen freshness floor must be raised by the newest head_ref_force_pushed timeline event"
  status=1
fi
if [[ "$(grep -c 'compute-head-seen-floor.sh' "$workflow")" -lt 1 ]]; then
  echo "::error file=$workflow::the workflow must compute the freshness floor via compute-head-seen-floor.sh in the gate step"
  status=1
fi

# Commit metadata is never a safe floor: pushing a previously-created commit
# carries an old committer date, and a summary from the PREVIOUS head can
# postdate it. The floor script must fail closed instead of falling back.
if grep -q -- '--jq .commit.committer.date' "$floor_script"; then
  echo "::error file=$floor_script::the freshness floor must never fall back to the commit committer date (fail closed instead)"
  status=1
fi

# Revocation must cover BOTH arming shapes (autoMergeRequest + merge-queue
# entry) and fire from all three safety points: the red-gate disarm step,
# before an enforced approval (approval itself may satisfy a stale arming),
# and the enforced green handoff after approval.
disarm_script="${5:-.scripts/disarm-auto-merge.sh}"
if ! grep -q 'dequeuePullRequest' "$disarm_script"; then
  echo "::error file=$disarm_script::disarm must dequeue merge-queue entries (dequeuePullRequest), not only --disable-auto"
  status=1
fi
if [[ "$(grep -c 'disarm-auto-merge.sh' "$workflow")" -lt 3 ]]; then
  echo "::error file=$workflow::the workflow must revoke in the red-gate step, before enforced approval, and in the enforced green handoff"
  status=1
fi

# Mutable review/pre-merge evidence can turn red after any final snapshot and
# before `gh pr merge`; GitHub has no atomic merge primitive that binds those
# surfaces. Enforced mode must therefore take the issue's conservative
# fallback: always revoke stale arming and exit before the merge call, leaving
# arming to the maintenance agent's live pentad check. The step must still run
# after an approval failure so it can revoke a previous arming first.
pre_arm_run="$(yq -r '
  [.jobs."auto-merge".steps[]
   | select(.name == "🔀 Enable Auto-Merge")
  | .run // ""]
  | join("\n")' "$workflow")"

approve_id="$(yq -r '
  [.jobs."auto-merge".steps[]
   | select(.name == "✅ Approve PR")
   | .id // ""]
  | join("\n")' "$workflow")"
if [[ "$approve_id" != "approve" ]]; then
  echo "::error file=$workflow::Approve PR step must expose id=approve so enforced cleanup can observe approval failure"
  status=1
fi

approve_run="$(yq -r '
  [.jobs."auto-merge".steps[]
   | select(.name == "✅ Approve PR")
   | .run // ""]
  | join("\n")' "$workflow")"
approve_disarm_line="$(grep -nF 'disarm-auto-merge.sh' <<<"$approve_run" | head -1 | cut -d: -f1 || true)"
# shellcheck disable=SC2016 # Match the literal workflow shell, not this test's variables.
approve_api_line="$(grep -nF 'gh api "repos/$REPOSITORY/pulls/$PR_NUMBER/reviews"' <<<"$approve_run" | head -1 | cut -d: -f1 || true)"
if [[ -z "$approve_disarm_line" || -z "$approve_api_line" || "$approve_disarm_line" -ge "$approve_api_line" ]]; then
  echo "::error file=$workflow::enforced approval must revoke stale auto-merge state BEFORE posting the approval"
  status=1
fi

enable_condition="$(yq -r '
  [.jobs."auto-merge".steps[]
   | select(.name == "🔀 Enable Auto-Merge")
   | .if // ""]
  | join("\n")' "$workflow")"
if [[ "$enable_condition" != *"!cancelled()"* ||
  "$enable_condition" != *"steps.gates.outputs.armable == 'true'"* ]]; then
  echo "::error file=$workflow::Enable Auto-Merge must run after approval failure (!cancelled + armable) so enforced cleanup cannot be skipped"
  status=1
fi

if ! grep -Fq 'APPROVE_OUTCOME' <<<"$pre_arm_run"; then
  echo "::error file=$workflow::Enable Auto-Merge must check the Approve PR outcome after enforced cleanup"
  status=1
fi
if ! grep -Fq 'enforced fallback leaves auto-arming to the maintenance agent' <<<"$pre_arm_run"; then
  echo "::error file=$workflow::enforced mode must document the conservative no-auto-arm fallback"
  status=1
fi
# shellcheck disable=SC2016 # Match the literal workflow shell, not this test's variables.
if ! grep -Fq 'bash .devantler-tech-actions/.scripts/disarm-auto-merge.sh "$REPOSITORY" "$PR_NUMBER"' <<<"$pre_arm_run"; then
  echo "::error file=$workflow::enforced green runs must revoke any stale auto-merge request before handing off"
  status=1
fi
if grep -Fq 'check-merge-gates.sh' <<<"$pre_arm_run" || grep -Fq 'GATE_TOKEN' <<<"$pre_arm_run"; then
  echo "::error file=$workflow::Enable Auto-Merge must not pretend a second mutable evidence snapshot makes auto-arming atomic"
  status=1
fi

handoff_line="$(grep -nF 'enforced fallback leaves auto-arming to the maintenance agent' <<<"$pre_arm_run" | head -1 | cut -d: -f1 || true)"
handoff_exit_line="$(awk -v start="$handoff_line" 'NR > start && /exit 0/ {print NR; exit}' <<<"$pre_arm_run")"
# shellcheck disable=SC2016 # Match the literal workflow shell, not this test's variables.
merge_line="$(grep -nF 'gh pr merge "$PR_NUMBER" --auto' <<<"$pre_arm_run" | head -1 | cut -d: -f1 || true)"
if [[ -z "$handoff_line" || -z "$handoff_exit_line" || -z "$merge_line" || "$handoff_exit_line" -ge "$merge_line" ]]; then
  echo "::error file=$workflow::enforced fallback must exit before the legacy default-off gh pr merge call"
  status=1
fi

# Arming auto-merge on a PR that modifies .github/workflows/ is refused unless
# the App token carries Workflows: write (GitHub treats
# enablePullRequestAutoMerge as updating the workflow). The arming App token
# must request that scope so workflow-touching PRs can be armed on installations
# that grant it (actions#559).
app_token_workflows="$(policy_permission app-token workflows)"
if [[ "$app_token_workflows" != "write" ]]; then
  echo "::error file=$workflow::the arming App token must request Workflows: write so auto-merge can be armed on PRs that modify .github/workflows/ (actions#559)"
  status=1
fi

# An installation WITHOUT the Workflows grant cannot mint a Workflows-scoped
# token — create-github-app-token 422s rather than intersecting the scope away —
# which would fail the required check for EVERY PR there before the arming
# step's graceful-degrade could run. So the Workflows-scoped mint must be
# non-fatal (continue-on-error) and fall back to a base-scoped token with NO
# Workflows scope, reached only on that failure (actions#559).
app_token_coe="$(yq -r '
  [.jobs."auto-merge".steps[]
   | select(.id == "app-token")
   | .["continue-on-error"] // false]
  | join("\n")' "$workflow")"
if [[ "$app_token_coe" != "true" ]]; then
  echo "::error file=$workflow::the Workflows-scoped App token mint must be continue-on-error so a 422 on a grant-less installation does not fail the required check (actions#559)"
  status=1
fi
fallback_count="$(yq -r '
  [.jobs."auto-merge".steps[] | select(.id == "app-token-base")] | length' "$workflow")"
fallback_workflows="$(policy_permission app-token-base workflows)"
fallback_workflows="${fallback_workflows:-ABSENT}"
[[ -n "$(policy_permission app-token-base contents)" ]] || fallback_workflows=UNREADABLE
fallback_if="$(yq -r '
  [.jobs."auto-merge".steps[]
   | select(.id == "app-token-base")
   | .if // ""]
  | join("\n")' "$workflow")"
if [[ "$fallback_count" != "1" || "$fallback_workflows" != "ABSENT" || "$fallback_if" != *"steps.app-token.outcome"* ]]; then
  echo "::error file=$workflow::a base-scoped fallback mint (id app-token-base, NO permission-workflows) gated on steps.app-token.outcome == 'failure' must back the non-fatal Workflows-scoped mint (actions#559)"
  status=1
fi

# The arming step must degrade gracefully on the workflows-permission refusal
# (warn + exit 0) rather than fail the required check, while any OTHER merge
# failure stays a hard error (actions#559).
if ! grep -Fq "without \`workflows\` permission" <<<"$pre_arm_run"; then
  echo "::error file=$workflow::Enable Auto-Merge must detect the 'without \`workflows\` permission' arming refusal and degrade gracefully (actions#559)"
  status=1
fi
graceful_line="$(grep -nF "without \`workflows\` permission" <<<"$pre_arm_run" | head -1 | cut -d: -f1 || true)"
graceful_exit_line="$(awk -v start="$graceful_line" 'NR >= start && /exit 0/ {print NR; exit}' <<<"$pre_arm_run")"
hard_error_line="$(grep -nF 'Failed to enable auto-merge' <<<"$pre_arm_run" | head -1 | cut -d: -f1 || true)"
if [[ -z "$graceful_line" || -z "$graceful_exit_line" || -z "$hard_error_line" ]]; then
  echo "::error file=$workflow::the workflows-permission refusal must warn+exit 0, and any other failure must still hard-error (actions#559)"
  status=1
fi

# The head-seen floor must ignore check suites created for some other PR that
# happened to use the same commit SHA. Reusing the oldest cross-branch suite
# makes a stale summary look newer than the PR's adoption of the head.
floor_test_dir="$(mktemp -d)"
trap 'rm -rf "$broker_dir" "$floor_test_dir"' EXIT
mkdir -p "$floor_test_dir/bin"
cat >"$floor_test_dir/bin/gh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
case "${2:-}" in
  repos/test/repo/commits/*/check-suites)
    cat <<'JSON'
{"check_suites":[
  {"id":1,"created_at":"2026-07-11T08:00:00Z","pull_requests":[{"number":999}]},
  {"id":2,"created_at":"2026-07-11T10:00:00Z","pull_requests":[{"number":42}]}
]}
JSON
    ;;
  repos/test/repo/issues/42/timeline)
    printf '[]\n'
    ;;
  repos/test/repo/commits/aaaaaaaaaa)
    if [[ "${MOCK_UNRESOLVABLE_PREFIX:-false}" == "true" ]]; then
      echo "ambiguous commit prefix" >&2
      exit 1
    fi
    printf '%s\n' "$(printf 'a%.0s' {1..40})"
    ;;
  *)
    echo "unexpected gh invocation: $*" >&2
    exit 1
    ;;
esac
EOF
chmod +x "$floor_test_dir/bin/gh"
floor_result="$(PATH="$floor_test_dir/bin:$PATH" bash "$floor_script" \
  test/repo 42 "$head_sha" '' issue_comment)" || status=1
if [[ "$floor_result" != "2026-07-11T10:00:00Z" ]]; then
  echo "::error file=$floor_script::head-seen floor must use this PR's earliest suite; got '$floor_result'"
  status=1
fi

while IFS= read -r fixture; do
  name="$(jq -r '.name' <<<"$fixture")"
  expect_green="$(jq -r '.expect_green' <<<"$fixture")"

  actual_green=false
  mock_unresolvable_prefix=false
  if [[ "$name" == "codex-abbreviated-head-unresolvable" ]]; then
    mock_unresolvable_prefix=true
  fi
  if REPOSITORY=test/repo MOCK_UNRESOLVABLE_PREFIX="$mock_unresolvable_prefix" \
    PATH="$floor_test_dir/bin:$PATH" bash "$script" "$head_sha" "$head_seen_at" \
    "$fixtures_dir/$name/reviews.json" \
    "$fixtures_dir/$name/comments.json" >/dev/null; then
    actual_green=true
  fi

  if [[ "$actual_green" != "$expect_green" ]]; then
    echo "::error file=$fixtures_dir/index.json::fixture '$name' expected green=$expect_green, got $actual_green"
    status=1
  else
    echo "fixture '$name': green=$actual_green"
  fi
done < <(jq -c '.[]' "$fixtures_dir/index.json")

exit "$status"
