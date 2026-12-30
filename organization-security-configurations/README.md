# Organization security configurations

What GitHub's security features do in our repositories. Each file is one security configuration, in GitHub's
own field names, with every feature named. What someone changes by hand is set back within a day.

| File                   | What it is                                      | For                                     |
|------------------------|-------------------------------------------------|-----------------------------------------|
| `github-strict.json`   | Everything on, and the default for new ones     | Every other active public repository    |
| `own-codeql-scan.json` | GitHub's default CodeQL scan off, the rest kept | Repositories that run their own instead |
| `ai-scan.json`         | The organization's AI Scan setting              | The whole organization                  |

Two keys are ours: `repositories` lists names or says `others`, and `default_for_new_repos` says which new
repositories get the configuration. `not_set` leaves a feature as it is in the repository.

[`apply-workflow-execution-policies.yaml`](../.github/workflows/apply-workflow-execution-policies.yaml) runs
[`scripts/apply-security-configurations.sh`](../scripts/apply-security-configurations.sh) when a file changes
on `main`, every day, and on demand. It checks everything before it writes, sends only what differs, and reads
a configuration back before any repository gets it. When GitHub adds a feature, the run stops with `UNKNOWN`
until both files name it.

## Keep it free

- **AI checks stay off.** `pr_scan` in `ai-scan.json` and `secret_scanning_generic_secrets_push_protection`
  are billed for each run, also in public repositories. Only the maintainer turns them on.
- **Reachability of Dependabot alerts is on because it is free.** During
  [the public preview](https://docs.github.com/en/code-security/concepts/supply-chain-security/about-reachability-analysis-for-dependabot-alerts#billing-and-usage-during-the-public-preview)
  GitHub charges nothing and bills no Actions minutes. When the preview ends, read the price first. If it costs
  anything, set `dependabot_reachability` to `disabled` in both files. The alerts themselves stay on.
- **A private repository needs a license for Code Security and Secret Protection** for each person who commits
  to it. New private repositories get `GitHub strict` too, but this list never attaches one.

## Reachability of Dependabot alerts

GitHub scans once a day and gives each open alert a verdict: reachable, potentially reachable, unreachable or
unavailable. It covers JavaScript and TypeScript with a lockfile. A verdict orders the work and never closes
an alert. How agents use it is in the
[security and quality posture](https://github.com/devantler-tech/agent-plugins/blob/main/plugins/agentic-engineering/skills/portfolio-maintenance/references/security-and-quality-posture.md).

## Who runs the CodeQL scan

GitHub never starts its default CodeQL scan for a pull request from a fork, so a contributor's pull request
could never get the result that `main` requires. A repository's own `codeql.yaml` does run for forks, but
GitHub refuses its results while the default scan is on
([monorepo#5686](https://github.com/devantler-tech/monorepo/issues/5686)).

### Switch a repository to its own scan

1. It must be public, and its `codeql.yaml` must analyse every language it has with the `code-quality`
   queries. The one from the application template does both.
2. Add it to `own-codeql-scan.json`. After the merge, check that the run says `ATTACHED`.
3. Set its Actions variable `CODEQL_SETUP` to `advanced` in
   [`deploy/actions-variables/`](../deploy/actions-variables/kustomization.yaml). From step 2 until its scan has
   passed, no pull request there can merge, so have this change ready first.
4. When its scan has passed on `main`, leave it out of the
   [Code Quality rule](../organization-rulesets/README.md).

### Switch a repository back

1. Take it off the exceptions of the Code Quality rule, and take its `CODEQL_SETUP` away.
2. Take its name out of `own-codeql-scan.json`. It gets `GitHub strict` and the default scan again.

## What isn't here

- GitHub has no API for the rest of the organization's **Advanced Security > Global settings**, so the
  maintainer keeps them by hand. On: grouped security updates, the extended CodeQL queries, and scheduled scans
  of inactive repositories. Off: the scan for AI applications, which is billed for each run. We don't use
  Copilot Autofix or Agentic autofix.
- `GitHub recommended` is GitHub's own configuration. Nobody can change it, and no repository has it.
- GitHub answers with `reviewer_type: ORG_ADMIN`, but documents only `TEAM` and `ROLE` for sending it. If
  someone changes the reviewers by hand, the run may fail, and a person sets them back.

Move this to `deploy/` once the
[GitHub provider](https://github.com/integrations/terraform-provider-github) has a resource for organization
security configurations. Version 6.13.0 has none.
