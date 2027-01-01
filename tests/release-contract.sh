#!/usr/bin/env bash

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
validator="$repo_root/scripts/validate-release-contract.sh"

fail() {
  echo "release-contract test: $*" >&2
  exit 1
}

run_validator() {
  local title="$1"
  shift
  printf '%s\0' "$@" | bash "$validator" "$title"
}

expect_success() {
  local title="$1"
  shift
  run_validator "$title" "$@" >/dev/null 2>&1 ||
    fail "expected success for '$title' with paths: $*"
}

expect_failure() {
  local title="$1"
  shift
  if run_validator "$title" "$@" >/dev/null 2>&1; then
    fail "expected failure for '$title' with paths: $*"
  fi
}

# run_validator_head <pr_title> <commit_count> <first_subject> <paths...> — the
# head-aware form checks the lone commit's subject as well as the PR title during rollout.
run_validator_head() {
  local title="$1" count="$2" subject="$3"
  shift 3
  printf '%s\0' "$@" | bash "$validator" "$title" "$count" "$subject"
}

expect_success_head() {
  local title="$1" count="$2" subject="$3"
  shift 3
  run_validator_head "$title" "$count" "$subject" "$@" >/dev/null 2>&1 ||
    fail "expected success for title '$title' / ${count} commit(s) / subject '$subject' with paths: $*"
}

expect_failure_head() {
  local title="$1" count="$2" subject="$3"
  shift 3
  if run_validator_head "$title" "$count" "$subject" "$@" >/dev/null 2>&1; then
    fail "expected failure for title '$title' / ${count} commit(s) / subject '$subject' with paths: $*"
  fi
}

# A behavior-changing deploy edit must not disappear behind a no-bump squash
# title. This reproduces the v1.21.4 -> main publication gap from issue #130.
expect_failure \
  'refactor(deploy): rename gitops-tenant-template to platform-tenant-template' \
  deploy/team-repositories/grant-admins-on-platform-tenant-template.yaml

expect_failure \
  'docs(deploy): explain the platform tenant rename' \
  deploy/team-repositories/grant-admins-on-platform-tenant-template.yaml

expect_failure \
  'refactor(deploy): rename a path containing a newline' \
  $'deploy/team-repositories/grant-admins-on-platform\ntenant-template.yaml'

# Every title shape semantic-release maps to a release remains valid.
expect_success \
  'fix(deploy): publish the platform tenant rename' \
  deploy/team-repositories/grant-admins-on-platform-tenant-template.yaml
expect_success \
  'feat(deploy): add a repository policy' \
  deploy/repositories/platform.yaml
expect_success \
  'perf(deploy): reduce reconciliation payloads' \
  deploy/repositories/platform.yaml
expect_success \
  'revert: restore the previous repository policy' \
  deploy/repositories/platform.yaml
expect_success \
  'refactor(deploy)!: replace repository ownership semantics' \
  deploy/repositories/platform.yaml

# Non-artifact changes keep their normal no-bump Conventional Commit types.
expect_success \
  'refactor(ci): simplify the validation workflow' \
  .github/workflows/ci.yaml

# Protect a deploy change before and after the repository setting reconciles.
#
# run_validator_head <pr_title> <commit_count> <first_subject> -- <paths...>

expect_failure_head \
  'feat: archive the doggy-countdown repository' 1 'chore(github): archive doggy-countdown' \
  deploy/archived-repositories/doggy-countdown.yaml

expect_failure_head \
  'chore: tidy the archived repository list' 1 'feat(deploy): archive doggy-countdown' \
  deploy/archived-repositories/doggy-countdown.yaml

expect_success_head \
  'feat: archive the doggy-countdown repository' 1 'fix(deploy): archive doggy-countdown' \
  deploy/archived-repositories/doggy-countdown.yaml

# Either squash mode uses the PR title for a branch with multiple commits.
expect_success_head \
  'feat: archive the doggy-countdown repository' 3 'chore(github): archive doggy-countdown' \
  deploy/archived-repositories/doggy-countdown.yaml
expect_failure_head \
  'chore(github): archive doggy-countdown' 3 'feat(deploy): archive doggy-countdown' \
  deploy/archived-repositories/doggy-countdown.yaml

# A single-commit branch whose subject could not be read fails CLOSED. Falling
# back to the title here would silently restore the hole this guard closes, and
# an unreadable subject is an infrastructure symptom (shallow checkout, empty
# base..head range), not a licence to trust a field GitHub will not use.
expect_failure_head \
  'feat: archive the doggy-countdown repository' 1 '' \
  deploy/archived-repositories/doggy-countdown.yaml

# ...but that fail-closed must not leak into the non-deploy exemption.
expect_success_head \
  'chore(ci): tidy a workflow' 1 '' \
  .github/workflows/ci.yaml

# The non-deploy exemption is unchanged whichever subject would land.
expect_success_head \
  'chore(ci): tidy a workflow' 1 'chore(ci): tidy a workflow' \
  .github/workflows/ci.yaml

echo "release-contract: OK"
