# CI feedback budget

The single-run check accepts one completed workflow run and an expected repository,
head commit, workflow path, event and attempt. It reads GitHub metadata only.
It does not certify an entire pull request: independent required workflows and
current-head reporting are separate concerns tracked in issue #654.

When a caller supplies the expected native workflow URL, the check requires an
exact match for its repository, workflow type and numeric ID. Repository-owned
and ruleset-injected executions can share a workflow file path. A strict receipt
includes the bound URL. Obtain the expected identity from reviewed enrollment
evidence.

The clock starts at the original workflow creation and ends at the latest actual
job completion. Runner waits, setup, job dependencies and teardown count. Workflow
update times do not determine completion. A rerun retains its original creation
time. A duration strictly below 900 seconds passes; 900 seconds or more fails.

Every page must advertise the same complete job count. Job identities are unique
and bound to the expected run and head. Successful reused jobs from earlier
attempts may appear in GitHub's latest-job view, but no job may belong to a future
attempt. All jobs must have terminal completion timestamps and report success or
an intentional native skip; at least one successful job must exist. Successful
jobs require chronological execution times. Native skips have no execution
interval: their completion counts, but a synthetic start stamped after completion
does not invalidate it. Failed commands, malformed responses,
partial pages, impossible timestamps and a changed final run identity produce
unknown evidence, never a pass.

The inspector uses bounded, read-only GitHub REST and GraphQL requests. It
reads metadata without fetching or executing candidate source, logs or artifacts.
API errors expose no response body or credential diagnostics. Disabled and
unsuccessful action calls publish no validation output.

## Protected branch policy

Capture the effective policy at the expected current base revision with the
inspector's `policy` command.

```sh
check-ci-run-budget policy --repository OWNER/REPO --base-branch main --base-sha FULL_SHA
```

The command reads the branch ref and classic branch protection with GraphQL,
and reads every page of active native ruleset rules. It repeats the observations
before producing a `branch_policy_snapshot` with a SHA-256 fingerprint. The
snapshot records required workflow sources, status contexts, scanning and
quality settings, and other active rule types. Use the calling repository's
read authority for the target branch. A changed base revision or policy,
partial response, or unavailable metadata yields `unknown`.

The snapshot records requirements at observation time. For a PR or merge-group
budget, resolve those requirements against current native outcomes for the
exact candidate. The snapshot by itself carries no validation or timing verdict.

## Pull request required statuses

Read the native check and job behind every status required by the current
rulesets and classic branch policy.

```sh
check-ci-run-budget statuses --repository OWNER/REPO --pull-request NUMBER \
  --head-sha HEAD_SHA --base-branch main --base-sha BASE_SHA
```

The receipt binds each exact context to its configured integration when the
policy names one. The inspector compares the Actions check, job, workflow run,
suite and latest attempt, then observes the status set, pull request and policy
again. It records the workflow's original creation time and the job's creation,
start and completion times. A successful required job can settle while other
jobs in its parent workflow are still running. A workflow independently named
by branch policy requires a complete verdict. The credential needs read access
to repository metadata, contents, checks, statuses, Actions and pull requests.

An absent or ambiguous native check, an overlapping legacy commit status, a
non-successful outcome, or a head, attempt or policy change yields `unknown`.
This command supports current GitHub Actions PR statuses with unambiguous exact
job evidence. The receipt carries the native workflow identity for a later join
to reviewed enrollment. Independent required workflows, managed analyses and
merge-group evidence still need their own observations for a complete budget.

## GitHub-managed CodeQL runs

For managed Code Scanning and Code Quality, the `managed` command inspects one
exact dynamic PR analysis. Supply its service name (`code-scanning` or
`code-quality`), repository, current PR and base identities, and native run
and workflow identities.

```sh
check-ci-run-budget managed --service code-quality --repository OWNER/REPO \
  --pull-request NUMBER --head-sha HEAD_SHA --base-branch main --base-sha BASE_SHA \
  --run-id RUN_ID --attempt ATTEMPT --workflow-url NATIVE_WORKFLOW_URL
```

The inspector binds the generated workflow path and GitHub Actions check suite
to the native `dynamic` run and the current open pull request. The job clock
and failure rules are the same as for other single-workflow receipts. The
inspector needs read access to Actions, checks and pull requests. A
`single_managed_analysis_run` receipt measures one analysis. GitHub retains
authority over the merge-policy result, including the applicable severity gates.

## Complete pull request timing

Measure a current PR against its active branch policy with the `pull-request`
command.

```sh
check-ci-run-budget pull-request --repository OWNER/REPO --pull-request NUMBER \
  --head-sha HEAD_SHA --base-branch main --base-sha BASE_SHA
```

The result joins required native statuses, ruleset workflows and managed CodeQL
analyses. For ruleset workflows, GitHub's immutable executed source must match
the configured repository and file. A SHA-pinned rule requires that SHA. A
branch rule requires the executed source to be on the verified ancestry of the
protected ref. The command records the ref and executed source separately.

For KSail, the observer includes repository-owned CodeQL when its branch rule
requires CodeQL and repository default setup is disabled. The observer verifies
the original first attempt, the workflow file against the protected base, and
one successful native upload inside each expected language job's interval. Uploads
from before the first of those jobs started belong to an earlier commit's run and
are ignored, unless they name the same analyzed commit. The observer matches the analyzed content and its ordered base and head parents against
GitHub's current PR integration. A successful native CodeQL check is necessary
and can precede the final upload, so the clock also includes the last analysis
job. Unsupported attempts or incomplete evidence withhold the receipt. Managed
Code Quality still contributes its own native clock.

For this repository-owned proof, a fine-grained credential also needs read access
to the repository's **Administration** and **Code scanning alerts** permissions.
The observer uses them to read the default setup configuration and native
analysis records, respectively. If either read is unavailable, the observer
returns unknown evidence and exits 2.
[GitHub code scanning API permissions](https://docs.github.com/en/rest/code-scanning/code-scanning#get-a-code-scanning-default-setup-configuration)

The feedback clock starts at the earliest required workflow's original creation
and ends at the last required completion. It spans overlapping workflows and
counts runner admission, setup, job dependencies and teardown. A current, complete
observation below 900 seconds exits 0. An over-budget result or a confirmed
non-successful required run exits 1. Missing, ambiguous, stale or unsupported
evidence exits 2, including native skips whose event policy is not yet enrolled.
The read-only command issues a timing receipt. GitHub continues to enforce
review, security severity, deployment and branch policy.

## Active merge-group timing

Use the queue entry’s integration SHA and the original pull request head to inspect
one live integration against the current protected base.

```sh
check-ci-run-budget merge-group --repository OWNER/REPO --pull-request NUMBER \
  --pr-head-sha PR_HEAD_SHA --head-sha INTEGRATION_SHA \
  --base-branch main --base-sha BASE_SHA
```

The observer verifies the live queue prefix, protected ancestry, and GitHub’s
temporary integration ref before joining original workflow creation and required
completion times. A status-gated workflow contributes its required job’s completion,
so a separate recovery observer does not extend the clock. Observed changes to
the queue entry, attempts, or policy withhold the elapsed time. The observer
revalidates the queue and policy before rereading the run inventory. GitHub
serves these reads separately, so a change after the corresponding final read
can make the receipt stale. A failure verdict also requires verified evidence
for every required workflow.

The catalogue Dependency Review and Go validation workflows skip merge groups by
design. The observer accepts such a skip only when all of these hold:

- Every job of the workflow, read at the commit that ran, carries the reviewed event
  condition or waits for a job that does. An edit elsewhere in the workflow needs no
  new review. A changed condition, or a job outside it, does: update
  `reviewedSkipConditions` in the same pull request, or the observer’s tests fail.
- Every native job in the merge group’s run was skipped.
- The same workflow ran on the pull request’s own head, passed with at least one
  executed job, and finished before the queue entry.

GitHub publishes its verdict on a Code Quality rule only after the merge, and that
verdict can say `pass` for a pull request on which the analysis never ran. The
observer therefore looks for the analysis itself: one passing Code Quality run on the
pull request’s own head, finished before the queue entry. Without it, the result is
unknown. The result is also unknown when Code Quality runs on the integration commit,
because its time would then belong in the queue’s clock.

The receipt lists these earlier runs under `before_queue`, outside the elapsed time.
They cover the pull request’s own head, not the integration commit. GitHub excludes
merge groups from Code Scanning merge protection, so the receipt names that rule under
`rules_not_applied_to_merge_groups` and makes no claim about its outcome.
[GitHub Code Scanning rule applicability](https://docs.github.com/en/code-security/concepts/code-scanning/merge-protection#exceptions-and-limitations)

A passing receipt needs the group to be green while it is still in the queue. GitHub
merges the first group seconds after its last required check, and the observer needs
about a minute. For that group it reports unknown once the merge moves the protected
branch.

The catalogue action is opt-in and default-off. Required current-head reporting,
consumer adoption, and rollout-switch retirement are tracked in issue #654.
