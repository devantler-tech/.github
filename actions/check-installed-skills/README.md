# Check installed skills

Use the [shared workflow](../../.github/workflows/check-installed-skills.yaml) to check pull requests
and squash merge groups. It checks out the consumer's history before running this action.

The action inspects `.agents/skills` and reports the source repository when an imported skill is
edited. In a merge group it reads the pull request that GitHub names in the queue branch, so that an
authorized update can pass. Give the job `contents: read` and `pull-requests: read`.
