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

Applying the trial requires a reviewed reconciler. Use the same observation
checks before a write, and verify both services and the active branch rules
after GitHub finishes any validation run. Then compare a real pull-request
cohort for runner wait, analysis time, and coverage.
