# Repositories that run their own CodeQL scan

GitHub never starts its default CodeQL scan for a pull request from a fork, so a contributor's pull request
could never get the result that `main` requires. A repository's own `codeql.yaml` does run for forks, but
GitHub refuses its results while the default scan is on
([monorepo#5686](https://github.com/devantler-tech/monorepo/issues/5686)).

[`own-codeql-scan.json`](own-codeql-scan.json) names the repositories whose default scan is turned off. It is
one organization security configuration, and it leaves every other security feature as it is.

[`apply-workflow-execution-policies.yaml`](../.github/workflows/apply-workflow-execution-policies.yaml) runs
[`scripts/apply-own-codeql-scan.sh`](../scripts/apply-own-codeql-scan.sh) when the file changes on `main`,
every day, and on demand. It creates or corrects the configuration, reads it back before any repository gets
it, and then attaches the repositories.

## Add a repository

1. It must be public, and its `codeql.yaml` must analyse every language it has with the `code-quality`
   queries. The one from the application template does both.
2. Add it here. After the merge, check that the run says `ATTACHED`.
3. Set its Actions variable `CODEQL_SETUP` to `advanced` in
   [`deploy/actions-variables/`](../deploy/actions-variables/kustomization.yaml). From step 2 until its scan has
   passed, no pull request there can merge, so have this change ready first.
4. When its scan has passed on `main`, leave it out of the
   [Code Quality rule](../organization-rulesets/README.md).

## Take a repository out

Removing its name isn't enough, because the default scan stays off: the run then says `EXTRA` and fails. Set
`CODEQL_SETUP` back, turn the default scan on in the repository's settings and detach it from the
configuration there.

Move this to `deploy/` once the
[GitHub provider](https://github.com/integrations/terraform-provider-github) has a resource for organization
security configurations. Version 6.13.0 has none.
