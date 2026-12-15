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

The catalogue action is opt-in and default-off. Whole-PR aggregation, race-safe
current-head reporting, managed required enforcement, consumer adoption and
rollout-switch retirement remain distinct delivery gates under issue #654.
