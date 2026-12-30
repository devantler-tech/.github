# Organization security configurations

Two settings that a repository gets from the organization: whether GitHub runs its default CodeQL scan, and
whether Dependabot alerts say if our code can reach the vulnerable function.

| File                   | Reachability | Default scan | For                                     |
|------------------------|--------------|--------------|-----------------------------------------|
| `github-strict.json`   | on           | not set here | Every other repository                  |
| `own-codeql-scan.json` | on           | off          | Repositories that run their own instead |

A file with `repositories` declares its whole configuration. Every other security feature stays as it is in
the repository. A file without `repositories` changes one setting in a configuration that exists already, and
leaves the rest of it and its repositories alone.

[`apply-workflow-execution-policies.yaml`](../.github/workflows/apply-workflow-execution-policies.yaml) runs
[`scripts/apply-security-configurations.sh`](../scripts/apply-security-configurations.sh) when a file changes
on `main`, every day, and on demand. It checks everything before it writes, and it reads a configuration back
before any repository gets it.

## Reachability of Dependabot alerts

GitHub scans once a day and gives each open alert a verdict: reachable, potentially reachable, unreachable or
unavailable. It covers JavaScript and TypeScript with a lockfile. A verdict orders the work and never closes
an alert. How agents use it is in the
[security and quality posture](https://github.com/devantler-tech/agent-plugins/blob/main/plugins/agentic-engineering/skills/portfolio-maintenance/references/security-and-quality-posture.md).

**It must stay free.** During
[the public preview](https://docs.github.com/en/code-security/concepts/supply-chain-security/about-reachability-analysis-for-dependabot-alerts#billing-and-usage-during-the-public-preview)
GitHub charges nothing and bills no Actions minutes. When the preview ends, read the price first. If it costs
anything, set `dependabot_reachability` to `disabled` in both files. The alerts themselves stay on.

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
2. Move its name to a second file here, with a name of its own and
   `"code_scanning_default_setup": "enabled"`.

Don't just delete the name. The default scan would stay off, so the run stops with `UNKNOWN` and changes
nothing until a file names the repository again.

## Later

Move this to `deploy/` once the
[GitHub provider](https://github.com/integrations/terraform-provider-github) has a resource for organization
security configurations. Version 6.13.0 has none.
