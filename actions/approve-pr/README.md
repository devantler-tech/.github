# Approve PR

Approve a pull request using a GitHub App identity. This is needed because `GITHUB_TOKEN` cannot provide independent approvals that satisfy branch protection rules requiring multiple reviewers.

## Inputs

| Name              | Description                                                   | Required                       | Default |
|-------------------|---------------------------------------------------------------|--------------------------------|---------|
| `client-id`       | GitHub App Client ID (preferred over the deprecated `app-id`) | No¹                            | -       |
| `app-id`          | GitHub App ID. **Deprecated** — use `client-id` instead       | No¹                            | -       |
| `app-private-key` | GitHub App Private Key                                        | Yes unless `dry-run` is `true` | -       |
| `pr-number`       | Pull request number to approve                                | Yes                            | -       |
| `dry-run`         | Validate only; do not approve the pull request                | -                              | `false` |

¹ Provide exactly one of `client-id` or `app-id`. Prefer `client-id`: `actions/create-github-app-token` has deprecated `app-id`, so passing it emits a `Input 'app-id' has been deprecated` warning.

Dry-run mode needs no GitHub App credentials and performs no mutation.

## Usage

The combined approval and auto-merge example needs `contents: write` and
`pull-requests: write` on its containing job.

Bring your own App. devantler-tech's workflows hold no App key: they get their tokens from the GitHub
token broker.

### Approve a PR from a trusted bot

```yaml
steps:
  - name: Approve PR
    uses: devantler-tech/.github/actions/approve-pr@<full-commit-sha> # vX.Y.Z
    with:
      client-id: ${{ vars.MY_APP_CLIENT_ID }}
      app-private-key: ${{ secrets.MY_APP_PRIVATE_KEY }}
      pr-number: ${{ github.event.pull_request.number }}
```

### Combined with auto-merge

```yaml
steps:
  - name: Approve PR
    uses: devantler-tech/.github/actions/approve-pr@<full-commit-sha> # vX.Y.Z
    with:
      client-id: ${{ vars.MY_APP_CLIENT_ID }}
      app-private-key: ${{ secrets.MY_APP_PRIVATE_KEY }}
      pr-number: ${{ github.event.pull_request.number }}

  - name: Enable auto-merge
    uses: devantler-tech/.github/actions/enable-auto-merge-on-pr@<full-commit-sha> # vX.Y.Z
    with:
      pr-number: ${{ github.event.pull_request.number }}
```
