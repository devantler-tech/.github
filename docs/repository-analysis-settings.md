# Repository code scanning and Code Quality

The provider's `Repository` resource can manage Code Security and secret scanning
settings. GitHub keeps each repository's scanning and quality setup in separate
interfaces. The [v0.20.0 provider catalogue](https://marketplace.upbound.io/providers/crossplane-contrib/provider-upjet-github/v0.20.0)
and the [v0.24.0 provider catalogue](https://marketplace.upbound.io/providers/crossplane-contrib/provider-upjet-github/v0.24.0)
have the same coverage for these settings.

| Setting                                                                | Crossplane coverage                               | GitHub readback                 |
|------------------------------------------------------------------------|---------------------------------------------------|---------------------------------|
| Code scanning default setup state, query suite, schedule and languages | No managed resource                               | [Code scanning setup]           |
| Code Quality setup and languages                                       | No managed resource                               | [Code Quality setup]            |
| Code Security, secret scanning and push protection                     | `Repository.spec.forProvider.securityAndAnalysis` | [Repository provider reference] |

For a new repository, finish choosing its languages before checking setup in
GitHub. If the repository declares its own CodeQL workflow, verify that GitHub
reports default setup as `not-configured` and that the workflow supplies the required
results. Check Code Quality separately and keep paid AI findings off. The
[shared security configurations](../organization-security-configurations/README.md)
and [branch rules](../organization-rulesets/README.md) cover organization policy
and required results. The per-repository setup check is tracked in
[#1491](https://github.com/devantler-tech/.github/issues/1491).

A scheduled comparison needs successful reads from both setup endpoints before
it can record a baseline. Use the existing audit convention for an incomplete
read and report the setting as unknown. Compare the expected values with GitHub in
read-only mode once an approved reader is in place.

[Code scanning setup]: https://docs.github.com/en/rest/code-scanning/code-scanning#get-a-code-scanning-default-setup-configuration
[Code Quality setup]: https://docs.github.com/en/rest/code-quality/code-quality#get-a-code-quality-setup-configuration
[Repository provider reference]: https://registry.terraform.io/providers/integrations/github/latest/docs/resources/repository#security_and_analysis
