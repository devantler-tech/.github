#!/usr/bin/env bash

set -euo pipefail

# Usage: validate-release-contract.sh <pr_title> [<head_commit_count> <first_commit_subject>]
#
# Reads the changed paths as a NUL-separated list on stdin and refuses a deploy/
# change whose squash subject semantic-release would not release.
#
# During the squash-title rollout (#1386), GitHub can still use the lone commit
# subject until repository settings reconcile. Validate both possible subjects
# so a deploy/ change triggers a release in either mode.
#
# The commit count and subject are optional so an existing caller passing only a
# title keeps its previous behaviour.

title="${1:-}"
head_commit_count="${2:-}"
first_commit_subject="${3:-}"
release_title='^(feat|fix|perf|revert)(\([[:alnum:]_.-]+\))?!?: .+'
breaking_title='^[a-z]+(\([[:alnum:]_.-]+\))?!: .+'
deploy_changed=false

[[ -n "$title" ]] || {
  echo "release-contract: pull-request title is required" >&2
  exit 1
}
while IFS= read -r -d '' path; do
  if [[ "$path" == deploy/* ]]; then
    deploy_changed=true
  fi
done

if [[ "$deploy_changed" == false ]]; then
  echo "release-contract: OK — no deploy/ artifact change"
  exit 0
fi

require_release_subject() {
  local subject="$1" source="$2"

  if [[ ! "$subject" =~ $release_title && ! "$subject" =~ $breaking_title ]]; then
    echo "release-contract: deploy/ changes require a release-driving squash subject (fix, feat, perf, revert, or a breaking ! type); got '$subject' from the $source" >&2
    exit 1
  fi
}

require_release_subject "$title" "pull-request title"
if [[ "$head_commit_count" == 1 ]]; then
  [[ -n "$first_commit_subject" ]] || {
    echo "release-contract: the subject of the lone commit could not be read (check the checkout depth and the BASE_SHA..HEAD_SHA range)" >&2
    exit 1
  }
  require_release_subject "$first_commit_subject" "single-commit subject"
fi

echo "release-contract: OK — deploy/ change has release-driving squash subjects"
