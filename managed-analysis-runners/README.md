# Managed analysis runner trial

The KHoist trial compares GitHub-managed Code Scanning and Code Quality on
standard and Arm64 runners. The [trial declaration](khoist.json) pins the
repository identity, scanner coverage, organization configuration, and active
severity rules. Both services use the standard baseline. The trial changes
only the runner type and label to `labeled` and `ubuntu-24.04-arm`.
[Comparison evidence](https://github.com/devantler-tech/.github/issues/1207#issuecomment-7751341847)

Use the reviewed declaration with the expected current KHoist `main` SHA.

```bash
bash scripts/plan-managed-analysis-runner-trial.sh trial "$KHOIST_MAIN_SHA"
bash scripts/plan-managed-analysis-runner-trial.sh rollback "$KHOIST_MAIN_SHA"
```

The planner makes GET requests to GitHub. It reads the repository, exact base,
both analysis settings, the attached organization configuration, and the
active branch rules twice. It prints a plan only when those observations agree
with each other and with the declaration. `proposed_body` contains the two runner
fields for a service that needs a change. A null body means the observed runner
already matches the requested mode. An unavailable or inconsistent observation
exits with status 2 and publishes no plan.

The reconciler runs from the current protected catalogue `main` checkout.
Authenticate GitHub CLI with repository administration authority scoped to
KHoist. Each invocation applies the reviewed runner settings for one service.
Pass the KHoist base and `observation_sha256` from a fresh plan for that mode.

```bash
bash scripts/reconcile-managed-analysis-runner-trial.sh \
  trial code_scanning "$KHOIST_MAIN_SHA" "$OBSERVATION_SHA256"
```

The other service is `code_quality`. Use `rollback` and an observation from
the rollback plan to restore the standard runner. A stale base, local edit,
or drift in coverage, rules, or the other service stops verification. A
submitted validation with exit status 3 includes the native run ID. Follow it
to completion and rerun the read-only plan to verify the configured runner,
the unchanged analysis settings, and the active branch requirements. Compare
the same measurements on a real pull-request cohort after validation.
