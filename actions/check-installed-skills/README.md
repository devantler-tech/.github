# Check installed skills

Use the [shared workflow](../../.github/workflows/check-installed-skills.yaml) to check pull requests
and squash merge groups. It checks out the consumer's history before running this action.

The action inspects `.agents/skills` and reports the source repository when an imported skill is
edited. It reads each commit's queue entry to identify authorized updates in a merge group.
