#!/usr/bin/env bash
# Removing a job guard or bypassing required fixture execution must fail CI.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
yq -o=json '.' "${1:-$root/.github/workflows/enable-auto-merge.yaml}" >"$work/workflow.json"
yq -o=json '.' "${2:-$root/.github/workflows/ci.yaml}" >"$work/ci.json"
jq -n --slurpfile workflow "$work/workflow.json" --slurpfile ci "$work/ci.json" \
  '{workflow:$workflow[0],ci:$ci[0]}' >"$work/bundle.json"
condition="\${{ github.event_name != 'merge_group' && !startsWith(github.event.head_commit.message, 'chore(main): release ') }}"
reviewers="$(jq -r '.env.TRUSTED_REVIEW_ACTORS' "$work/workflow.json")"
eligibility="!inputs.dry-run && (github.event_name != 'issue_comment' || (github.event.issue.pull_request && contains(fromJSON('$reviewers'), github.event.comment.user.login)))"
# Bind the hosted fixture to the production expression. The only substitutions
# supply the event name, the issue and comment objects and the disabled dry-run input.
fixture_route() {
  local event_expression="fromJSON(steps.comment-payloads.outputs.$1)"
  local predicate="${eligibility//inputs.dry-run/${event_expression}.dry_run}"
  predicate="${predicate//github.event_name/${event_expression}.event_name}"
  predicate="${predicate//github.event.issue/${event_expression}.issue}"
  predicate="${predicate//github.event.comment/${event_expression}.comment}"
  printf "\${{ (%s) && 'run' || 'skip' }}" "$predicate" | tr -d '[:space:]'
}

ordinary_comment_route="$(fixture_route ordinary)"
pull_request_comment_route="$(fixture_route pull_request)"
review_comment_route="$(fixture_route review)"
# required-ci-call.jq holds the rule for a call that gates required CI.
guard() {
  jq -L "$root/.github/tests" -e --arg condition "$condition" --arg eligibility "$eligibility" \
    --arg ordinary_route "$ordinary_comment_route" --arg pr_route "$pull_request_comment_route" \
    --arg review_route "$review_comment_route" '
    include "required-ci-call";
    def runnable: .if == null and (.["continue-on-error"] // false) == false and
      (.shell == null or .shell == "bash") and .["working-directory"] == null;
    .workflow as $w | .ci as $ci | $w.jobs["dry-run"] as $job |
    if $w.on.workflow_call.inputs["dry-run"].type != "boolean" or
      $w.on.workflow_call.inputs["dry-run"].default != false
    then error("dry-run must be default-off")
    elif $w.on.workflow_call | has("secrets")
    then error("the workflow must declare no secrets at all")
    elif $w.jobs.eligibility.if != $eligibility or
      $w.jobs.eligibility.permissions != {} or $w.jobs.eligibility.needs != null or
      ($w.jobs.eligibility["continue-on-error"] // false) != false
    then error("eligibility boundary must skip dry runs and comments that no reviewer bot wrote on a pull request and preserve live pull request and merge-group reporting")
    elif ($w.jobs["auto-merge"].if | gsub("\\s";"")) != "!inputs.dry-run&&needs.eligibility.outputs.eligible=='\''true'\''&&(github.event_name=='\''pull_request'\''||inputs.enforce-review-gates||vars.ENFORCE_MERGE_GATES=='\''true'\'')" or
      $w.jobs["disarm-untrusted-update"].if != "!inputs.dry-run && needs.eligibility.outputs.disarm == '\''true'\''"
    then error("dry-run must exclude every privileged job")
    elif ($w.concurrency.group | endswith("${{ inputs.dry-run && format('\''-dry-run-{0}-{1}'\'', github.run_id, github.run_attempt) || '\'''\'' }}")) | not
    then error("dry-run must isolate its concurrency lane")
    elif ($w.concurrency["cancel-in-progress"] | startswith("${{ !inputs.dry-run && ")) | not
    then error("dry-run must never cancel a live evaluation")
    elif $job.if != "inputs.dry-run" or $job.needs != null or
      ($job["continue-on-error"] // false) != false
    then error("dry-run must execute independently")
    elif $job.permissions != {contents:"read"} or
      ($job | tostring | test("secrets\\.|create-github-app-token|github.token")) or
      ($w.env | tostring | test("secrets\\.|TOKEN|PRIVATE_KEY"))
    then error("offline job must have only read permission and no credentials")
    elif [$job.steps[] | select(.uses != null)] | length != 2
    then error("offline job must use only hardening and checkout actions")
    elif [$job.steps[] | select(.with.path == ".devantler-tech-actions" and
      .with.repository == "${{ job.workflow_repository }}" and
      .with.ref == "${{ job.workflow_sha }}" and .with["persist-credentials"] == false and .if == null)] | length != 1
    then error("fixture must come from this immutable workflow commit")
    elif (["test-auto-merge-fixture.sh","test-enable-auto-merge-author-gate.sh",
      "test-enable-auto-merge-pentad-gate.sh","test-disarm-auto-merge.sh",
      "test-is-current-pull-request-lifecycle.sh"] | all(. as $script |
        [$job.steps[] | select(.run == "bash .github/tests/"+$script)] |
        length == 1 and all(runnable))) | not or
      $job.defaults.run != {shell:"bash", "working-directory":".devantler-tech-actions"}
    then error("actual offline decision suites must execute")
    elif (["test-enable-auto-merge","test-enable-auto-merge-actor-trust","test-enable-auto-merge-queued"] |
      all(. as $name | $ci.jobs[$name].uses == "$/.github/workflows/enable-auto-merge-dry-run.yaml" and
        $ci.jobs[$name].with["dry-run"] == true and secret_free_required_call($ci; $name; $condition))) | not
    then error("secret-free reusable calls must gate required CI")
    elif (["test-auto-merge-dry-run.sh","test-auto-merge-fixture.sh","test-auto-merge-fixture-controls.sh"] | all(. as $script |
      [$ci.jobs["test-enable-auto-merge-author-gate"].steps[] |
        select(.run == "bash .github/tests/"+$script)] | length == 1 and all(runnable))) | not
    then error("boundary and behavior regressions must execute in CI")
    elif [$ci.jobs["test-enable-auto-merge-author-gate"].steps[] |
        select(.id == "comment-payloads" or .id == "comment-eligibility")] as $fixture |
      ($fixture | map(.id)) != ["comment-payloads","comment-eligibility"] or
      any($fixture[]; (runnable | not) or .uses != null) or
      ($fixture[0].env | map_values(fromjson)) != {
        ORDINARY_COMMENT_EVENT:{event_name:"issue_comment",dry_run:false,issue:{},comment:{user:{login:"coderabbitai[bot]"}}},
        PULL_REQUEST_COMMENT_EVENT:{event_name:"issue_comment",dry_run:false,issue:{pull_request:{url:"https://example.test/1"}},comment:{user:{login:"github-code-quality[bot]"}}},
        REVIEW_COMMENT_EVENT:{event_name:"issue_comment",dry_run:false,issue:{pull_request:{url:"https://example.test/1"}},comment:{user:{login:"chatgpt-codex-connector[bot]"}}}} or
      $fixture[0].run != "echo \"ordinary=$ORDINARY_COMMENT_EVENT\" >> \"$GITHUB_OUTPUT\"\necho \"pull_request=$PULL_REQUEST_COMMENT_EVENT\" >> \"$GITHUB_OUTPUT\"\necho \"review=$REVIEW_COMMENT_EVENT\" >> \"$GITHUB_OUTPUT\"\n" or
      ($fixture[1].env | map_values(gsub("\\s";""))) != {ISSUE_COMMENT_ROUTE:$ordinary_route, PULL_REQUEST_COMMENT_ROUTE:$pr_route, REVIEW_COMMENT_ROUTE:$review_route} or
      $fixture[1].run != "test \"$ISSUE_COMMENT_ROUTE\" = skip\ntest \"$PULL_REQUEST_COMMENT_ROUTE\" = skip\ntest \"$REVIEW_COMMENT_ROUTE\" = run\n"
    then error("hosted comment fixture must evaluate every production route")
    else true end' "$1"
}
guard "$work/bundle.json" >/dev/null
[[ "${3:-}" != --guard-only ]] || exit 0
count=0
# shellcheck source=.github/tests/mutation-cases.sh
source "$root/.github/tests/mutation-cases.sh"
refuse_declared_secrets "$work/bundle.json"
refuse_mutations "$work/bundle.json" <<'CASES'
live path changed	.workflow.on.workflow_call.inputs["dry-run"].default=true	default-off
redundant eligibility runner	.workflow.jobs.eligibility.if=null	eligibility boundary
ordinary issue comment allocates a runner	.workflow.jobs.eligibility.if="!inputs.dry-run"	eligibility boundary
any PR comment allocates a runner	.workflow.jobs.eligibility.if="!inputs.dry-run && (github.event_name != 'issue_comment' || github.event.issue.pull_request)"	eligibility boundary
a reviewer missing from the job condition	.workflow.jobs.eligibility.if |= sub(",\"chatgpt-codex-connector\\[bot\\]\"";"")	eligibility boundary
PR comments lose review and revocation	.workflow.jobs.eligibility.if="!inputs.dry-run && github.event_name != 'issue_comment'"	eligibility boundary
reversed eligibility	.workflow.jobs.eligibility.if="inputs.dry-run"	eligibility boundary
event-gated live reporting	.workflow.jobs.eligibility.if="!inputs.dry-run && github.event_name == 'pull_request'"	eligibility boundary
actor-gated live reporting	.workflow.jobs.eligibility.if="!inputs.dry-run && github.actor == 'dependabot[bot]'"	eligibility boundary
blocked eligibility	.workflow.jobs.eligibility.needs="dry-run"	eligibility boundary
eligibility write token	.workflow.jobs.eligibility.permissions={contents:"write"}	eligibility boundary
approval boundary lost	.workflow.jobs["auto-merge"].if |= sub("!inputs.dry-run && ";"")	privileged job
disarm boundary lost	.workflow.jobs["disarm-untrusted-update"].if |= sub("!inputs.dry-run && ";"")	privileged job
shared concurrency lane	.workflow.concurrency.group |= sub("\\$\\{\\{ inputs.dry-run.*$";"")	isolate its concurrency lane
live cancellation	.workflow.concurrency["cancel-in-progress"] |= sub("!inputs.dry-run && ";"")	never cancel
missing offline job	.workflow.jobs |= del(.["dry-run"])	execute independently
skipped offline job	.workflow.jobs["dry-run"].if="false"	execute independently
blocked offline job	.workflow.jobs["dry-run"].needs="auto-merge"	execute independently
ignored offline failure	.workflow.jobs["dry-run"]["continue-on-error"]=true	execute independently
write token	.workflow.jobs["dry-run"].permissions.contents="write"	only read permission
App key	.workflow.jobs["dry-run"].env.KEY="${{ secrets.APP_PRIVATE_KEY }}"	no credentials
implicit token	.workflow.jobs["dry-run"].permissions=null	only read permission
token forwarding	.workflow.jobs["dry-run"].env.GH_TOKEN="${{ github.token }}"	no credentials
extra action	.workflow.jobs["dry-run"].steps += [{uses:"some/action@main"}]	only hardening and checkout
mutable checkout	.workflow.jobs["dry-run"].steps |= map(if .with.path then .with.ref="main" else . end)	immutable workflow commit
persisted token	.workflow.jobs["dry-run"].steps |= map(if .with.path then .with["persist-credentials"]=true else . end)	immutable workflow commit
fixture bypass	.workflow.jobs["dry-run"].steps |= map(if .run == "bash .github/tests/test-auto-merge-fixture.sh" then .run="echo PASS" else . end)	decision suites
fixture failure ignored	.workflow.jobs["dry-run"].steps |= map(if .run == "bash .github/tests/test-auto-merge-fixture.sh" then .["continue-on-error"]=true else . end)	decision suites
shadow working directory	.workflow.jobs["dry-run"].defaults.run["working-directory"]="shadow"	decision suites
fake shell	.workflow.jobs["dry-run"].defaults.run.shell="true {0}"	decision suites
default secret	.ci.jobs["test-enable-auto-merge"].secrets="inherit"	secret-free reusable calls
actor live mode	.ci.jobs["test-enable-auto-merge-actor-trust"].with["dry-run"]=false	secret-free reusable calls
queued secret	.ci.jobs["test-enable-auto-merge-queued"].secrets.APP_PRIVATE_KEY="key"	secret-free reusable calls
queued test skipped	.ci.jobs["test-enable-auto-merge-queued"].if="false"	secret-free reusable calls
lost aggregation	.ci.jobs["ci-required-checks"].needs |= map(select(. != "test-enable-auto-merge"))	gate required CI
lost result	.ci.jobs["ci-required-checks"].steps |= map(if .env.JOB_RESULTS then .env.JOB_RESULTS |= gsub("needs.test-enable-auto-merge.result";"needs.other.result") else . end)	gate required CI
boundary test skipped	.ci.jobs["test-enable-auto-merge-author-gate"].steps |= map(if .run == "bash .github/tests/test-auto-merge-dry-run.sh" then .if="false" else . end)	regressions must execute
behavior test lost	.ci.jobs["test-enable-auto-merge-author-gate"].steps |= map(select(.run != "bash .github/tests/test-auto-merge-fixture.sh"))	regressions must execute
comment routing fixture omitted	.ci.jobs["test-enable-auto-merge-author-gate"].steps |= map(select(.id != "comment-eligibility"))	hosted comment fixture
comment routing fixture disabled	.ci.jobs["test-enable-auto-merge-author-gate"].steps |= map(if .id == "comment-eligibility" then .if="false" else . end)	hosted comment fixture
ordinary issue payload replaced	.ci.jobs["test-enable-auto-merge-author-gate"].steps |= map(if .id == "comment-payloads" then .env.ORDINARY_COMMENT_EVENT=.env.PULL_REQUEST_COMMENT_EVENT else . end)	hosted comment fixture
pull request comment fixture replaced	.ci.jobs["test-enable-auto-merge-author-gate"].steps |= map(if .id == "comment-eligibility" then .env.PULL_REQUEST_COMMENT_ROUTE=.env.ISSUE_COMMENT_ROUTE else . end)	hosted comment fixture
CASES
echo "PASS: auto-merge dry-run boundary rejects $count independent regressions"

# Exercise the real no-op reporter; the public revision binds hosted empty-input
# proof to the changed workflow rather than a ruleset still reading older main.
yq -r '.jobs.eligibility.steps[] | select(.id == "ineligible") | .run' \
  "${1:-$root/.github/workflows/enable-auto-merge.yaml}" >"$work/complete.sh"
WORKFLOW_SOURCE_SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  bash -euo pipefail "$work/complete.sh" >"$work/receipt"
grep -qxF 'Eligibility workflow source SHA: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' "$work/receipt"
grep -qxF '::notice::This event is not eligible for privileged bot auto-merge; completing the required workflow as a safe no-op.' "$work/receipt"
echo 'PASS: native ineligible reporter preserves successful completion and exposes its public source revision'
