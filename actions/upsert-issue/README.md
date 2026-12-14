# Upsert Issue

Create, update, reopen, or close a GitHub issue by title. Finds an existing issue with the same title and updates it, or creates a new one. Supports controlling the issue state (`open` / `closed`) to manage issue lifecycle — e.g., auto-closing when a report has no violations and reopening when violations recur.

When several issues share the title, the newest open one is used, otherwise the newest closed one. With `open: "true"`, a closed match is reopened rather than duplicated, and the step fails if the reopen keeps failing, so a tracked problem is never left hidden behind a closed issue.

## Inputs

| Name            | Description                                                               | Required | Default                              |
|-----------------|---------------------------------------------------------------------------|----------|--------------------------------------|
| `title`         | Title of the issue to create or update                                    | Yes      | —                                    |
| `body`          | Body content of the issue                                                 | No       | —                                    |
| `body-file`     | Path to a file containing the body content (takes precedence over `body`) | No       | —                                    |
| `labels`        | Comma-separated list of labels to assign                                  | No       | —                                    |
| `open`          | Whether the issue should be open (`true`) or closed (`false`)             | No       | `true`                               |
| `close-comment` | Comment to post when closing the issue                                    | No       | `Yes Resolved — closing this issue.` |
| `repository`    | Target repository (`owner/repo`)                                          | No       | `${{ github.repository }}`           |
| `github-token`  | GitHub token with `issues: write` permission                              | No       | `${{ github.token }}`                |

## Outputs

| Name           | Description                                |
|----------------|--------------------------------------------|
| `issue-number` | The number of the created or updated issue |
| `issue-url`    | The URL of the created or updated issue    |

## Usage

The containing job needs `issues: write`.

### Create or update an issue

```yaml
steps:
  - uses: devantler-tech/.github/actions/upsert-issue@<full-commit-sha> # vX.Y.Z
    with:
      title: "[report] My Report"
      body-file: report.md
```

### Close an issue when resolved

```yaml
steps:
  - uses: devantler-tech/.github/actions/upsert-issue@<full-commit-sha> # vX.Y.Z
    with:
      title: "[report] My Report"
      body: "No violations found."
      open: "false"
      close-comment: "✅ All violations have been resolved."
```

### Conditional open/close based on a previous step

```yaml
steps:
  - id: report
    run: bun run report:my-report

  - uses: devantler-tech/.github/actions/upsert-issue@<full-commit-sha> # vX.Y.Z
    with:
      title: "[report] My Report"
      body-file: ${{ steps.report.outputs.report-path }}
      open: ${{ steps.report.outputs.has-violations }}
```

## Testing

Catalogue CI exercises the action's actual shell implementation against an offline GitHub CLI
fixture in a job with only contents-read permission. Tests cover issue lifecycle, payloads and
outputs, input validation, and API failures. They create no live smoke-test issue.

```bash
bash .github/tests/test-upsert-issue-reopen.sh
bash .github/tests/test-upsert-issue-ci.sh
```
