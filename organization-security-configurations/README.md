# Which CodeQL scan a repository runs

GitHub never starts its default CodeQL scan for a pull request from a fork, so a contributor's pull request
could never get the result that `main` requires. A repository's own `codeql.yaml` does run for forks, but
GitHub refuses its results while the default scan is on
([monorepo#5686](https://github.com/devantler-tech/monorepo/issues/5686)).

Each file here is one organization security configuration. It says whether the default scan is on, and which
repositories that holds for. Every other security feature stays as it is in the repository. A repository in
no file isn't managed here and keeps the scan it has.

| File                   | Default scan | For                                     |
|------------------------|--------------|-----------------------------------------|
| `own-codeql-scan.json` | off          | Repositories that run their own instead |

[`apply-workflow-execution-policies.yaml`](../.github/workflows/apply-workflow-execution-policies.yaml) runs
[`scripts/apply-security-configurations.sh`](../scripts/apply-security-configurations.sh) when a file changes
on `main`, every day, and on demand. It checks everything before it writes, and it reads a configuration back
before any repository gets it.

## Switch a repository to its own scan

1. It must be public, and its `codeql.yaml` must analyse every language it has with the `code-quality`
   queries. The one from the application template does both.
2. Add it to `own-codeql-scan.json`. After the merge, check that the run says `ATTACHED`.
3. Set its Actions variable `CODEQL_SETUP` to `advanced` in
   [`deploy/actions-variables/`](../deploy/actions-variables/kustomization.yaml). From step 2 until its scan has
   passed, no pull request there can merge, so have this change ready first.
4. When its scan has passed on `main`, leave it out of the
   [Code Quality rule](../organization-rulesets/README.md).

## Switch a repository back

1. Take it off the exceptions of the Code Quality rule, and take its `CODEQL_SETUP` away.
2. Move its name to a second file here, with a name of its own and
   `"code_scanning_default_setup": "enabled"`.

Don't just delete the name. The default scan would stay off, so the run stops with `UNKNOWN` and changes
nothing until a file names the repository again.

Move this to `deploy/` once the
[GitHub provider](https://github.com/integrations/terraform-provider-github) has a resource for organization
security configurations. Version 6.13.0 has none.
