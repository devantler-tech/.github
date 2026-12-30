# Organization rulesets the provider can't express

Our other organization rulesets are Crossplane resources in
[`deploy/organization-rulesets/`](../deploy/organization-rulesets/README.md). The GitHub provider has no
`code_quality` rule yet
([integrations/terraform-provider-github#3664](https://github.com/integrations/terraform-provider-github/issues/3664)),
so a ruleset with that rule is declared here, one JSON file per ruleset. Move it to `deploy/` once the
provider knows the rule.

[`apply-workflow-execution-policies.yaml`](../.github/workflows/apply-workflow-execution-policies.yaml) runs
[`scripts/apply-organization-rulesets.sh`](../scripts/apply-organization-rulesets.sh) when a file here
changes on `main`, every day, and on demand. It finds the ruleset by its `id`, makes it match the file and
reads it back. It writes through GraphQL, because GitHub's REST API refuses this rule. It never creates or
deletes a ruleset. Who may bypass a ruleset is not declared here: the live list stays as it is, and the script
prints how long it is and fails when it changed. Before it changes anything it prints the live ruleset,
so the log holds what to go back to.

| File                                | Policy                                                                                                               |
|-------------------------------------|----------------------------------------------------------------------------------------------------------------------|
| `require-code-quality-results.json` | GitHub's Code Quality check must pass on the default branch of every repository, except the ones with their own scan |

## Which repositories are left out, and why

`bookkeeper`, `khoist`, `ksail` and `provider-cloudflare` are left out. GitHub never starts its Code Quality check for a
pull request from a fork, so a contributor's pull request could never merge there. These repositories run the same rules
in their own CodeQL scan, `.github/workflows/codeql.yaml`, which does run for forks, and the ruleset
*Require code scanning results* blocks on every new finding from it. Code quality is therefore still required
there.

Only leave out another repository when its own CodeQL scan runs `code-quality` for every language it has, and
that scan has passed on `main`. The background is in
[monorepo#5686](https://github.com/devantler-tech/monorepo/issues/5686).
