#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "template-sync signing: $*" >&2
  exit 1
}

usage() {
  echo "usage: $0 --base-sha <sha> --branch-prefix <prefix> [--pre-sync-sha <sha> --pre-sync-path <path>] [--preview]" >&2
  exit 2
}

base_sha=""
branch_prefix=""
pre_sync_sha=""
pre_sync_path=""
preview=false
while (($#)); do
  case "$1" in
  --base-sha)
    [[ $# -ge 2 ]] || usage
    base_sha="$2"
    shift 2
    ;;
  --branch-prefix)
    [[ $# -ge 2 ]] || usage
    branch_prefix="$2"
    shift 2
    ;;
  --pre-sync-sha)
    [[ $# -ge 2 ]] || usage
    pre_sync_sha="$2"
    shift 2
    ;;
  --pre-sync-path)
    [[ $# -ge 2 ]] || usage
    pre_sync_path="$2"
    shift 2
    ;;
  --preview)
    preview=true
    shift
    ;;
  *)
    usage
    ;;
  esac
done

[[ "$base_sha" =~ ^[0-9a-f]{40}$ ]] || fail "base sha is not a full commit oid"
[[ "$branch_prefix" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*$ ]] || fail "branch prefix is unsafe"
if [[ -n "$pre_sync_sha" || -n "$pre_sync_path" ]]; then
  [[ "$pre_sync_sha" =~ ^[0-9a-f]{40}$ ]] || fail "pre-sync sha is not a full commit oid"
  [[ -n "$pre_sync_path" ]] || fail "--pre-sync-sha needs --pre-sync-path"
fi
[[ "${GITHUB_REPOSITORY:-}" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || fail "GITHUB_REPOSITORY is unsafe"
command -v gh >/dev/null || fail "gh is unavailable"
command -v jq >/dev/null || fail "jq is unavailable"

current_sha="$(git rev-parse HEAD)" || fail "could not read the caller checkout head"
if [[ "$current_sha" == "$base_sha" || (-n "$pre_sync_sha" && "$current_sha" == "$pre_sync_sha") ]]; then
  if "$preview"; then
    echo "Template sync preview found no changes."
  else
    echo "No template-sync commit was created; signature replacement is unnecessary."
  fi
  exit 0
fi

branch="$(git branch --show-current)" || fail "could not read the generated branch"
[[ "$branch" == "${branch_prefix}_"* ]] ||
  fail "refusing to replace unexpected branch '$branch' (expected '${branch_prefix}_*')"

# single_parent <commit>: the commit's only parent, or fail.
single_parent() {
  local line
  local -a list
  line="$(git show -s --format=%P "$1")" || fail "could not read the parent of $1"
  read -r -a list <<<"$line"
  [[ ${#list[@]} -eq 1 ]] || fail "$2 must have exactly one parent"
  printf '%s\n' "${list[0]}"
}

# With --pre-sync-sha, the workflow committed the merged ignore file locally before the action ran
# (merge-template-sync-ignore.sh), so the action's sync commit sits on top of it. That local
# commit is folded into the one signed commit, whose parent stays the workflow base sha. It is
# accepted only when it is a direct child of the base that changes exactly the ignore file.
sync_parent="$(single_parent HEAD "sync commit")"
if [[ -n "$pre_sync_sha" ]]; then
  [[ "$sync_parent" == "$pre_sync_sha" ]] || fail "sync commit parent does not match the pre-sync commit"
  [[ "$(single_parent "$pre_sync_sha" "pre-sync commit")" == "$base_sha" ]] ||
    fail "pre-sync commit parent does not match the workflow base sha"
  pre_sync_changes="$(git diff --name-only --no-renames "$base_sha" "$pre_sync_sha")" ||
    fail "could not list the pre-sync commit's changes"
  [[ "$pre_sync_changes" == "$pre_sync_path" ]] ||
    fail "pre-sync commit changed more than $pre_sync_path; refusing to sign"
else
  [[ "$sync_parent" == "$base_sha" ]] || fail "sync commit parent does not match the workflow base sha"
fi
parents=("$base_sha")

tree_sha="$(git show -s --format=%T HEAD)" || fail "could not read the sync commit tree"
message="$(git show -s --format=%B HEAD)" || fail "could not read the sync commit message"
[[ -n "$message" ]] || fail "sync commit message is empty"

ref_endpoint="repos/${GITHUB_REPOSITORY}/git/ref/heads/${branch}"
if ! "$preview"; then
  remote_ref="$(gh api "$ref_endpoint")" || fail "could not read the generated remote branch"
  remote_sha="$(jq -er '.object.sha' <<<"$remote_ref")" || fail "generated remote branch response has no sha"
  [[ "$remote_sha" == "$current_sha" ]] ||
    fail "generated remote branch moved after the sync action (expected $current_sha, found $remote_sha)"
fi

# Catalogue pins never move backwards (#1239, #256). Template sync copies the TEMPLATE's
# pins over the target's, so a template that lags its consumer would
# downgrade it: devantler-tech/wedding-app#332 replaced three v13.6.0 pins with v13.5.1 while every
# check stayed green, because both pins were approved. Each changed pin is therefore ordered against
# the target's pin for the same path with GitHub's compare API (commit ancestry, never the mutable
# `# vX.Y.Z` comment). Where the template's pin is behind or diverged, the target's whole line is
# kept; only that corrected tree is signed. An ordering the API cannot answer, a regressive line
# the template also reshaped, or a line moved onto the older of two pins the target keeps for one
# path fails closed before anything is signed. Comparisons stay within each catalogue's history.
# Moving from the retired actions catalogue to .github is allowed; moving back is refused.
pin_pattern='devantler-tech/(actions|\.github)(/[^@[:space:]]*)?@[0-9a-f]{40}'
work="$(mktemp -d)" || fail "could not create a work directory"
trap 'rm -rf "$work"' EXIT

pins_at() {
  # pins_at <rev> <path>: every distinct pin in that revision of the file, one per line.
  local content
  git cat-file -e "$1:$2" 2>/dev/null || return 0
  content="$(git show "$1:$2")" || fail "could not read $2 at $1"
  { grep -oE "$pin_pattern" <<<"$content" || true; } | sort -u
}

ref_count() {
  # ref_count <rev> <path> <ref>: how many times <ref> occurs in that revision of the file.
  local content
  content="$(git show "$1:$2")" || fail "could not read $2 at $1"
  { grep -oF -- "$3" <<<"$content" || true; } | wc -l
}

# Return the owning repository of a matched, immutable catalogue reference.
pin_repository() {
  local path="${1%@*}"
  path="${path#devantler-tech/}"
  printf 'devantler-tech/%s\n' "${path%%/*}"
}

# Pair only catalogue paths that moved. Reusable workflows keep their path; public composite
# actions move from the old root into .github's actions/.
pin_component() {
  local path="${1%@*}"
  case "$path" in
  devantler-tech/actions/.github/workflows/*) printf 'workflow:%s\n' "${path#devantler-tech/actions/.github/workflows/}" ;;
  devantler-tech/.github/.github/workflows/*) printf 'workflow:%s\n' "${path#devantler-tech/.github/.github/workflows/}" ;;
  devantler-tech/actions/.github/*) printf '%s\n' "$path" ;;
  devantler-tech/actions/*) printf 'action:%s\n' "${path#devantler-tech/actions/}" ;;
  devantler-tech/.github/actions/*) printf 'action:%s\n' "${path#devantler-tech/.github/actions/}" ;;
  *) printf '%s\n' "$path" ;;
  esac
}

# order_pins <target-ref> <template-ref>: order within one history, or allow the explicit
# forward catalogue migration. Never compare commits across unrelated repositories.
order_pins() {
  local comparison status target_repo template_repo cache
  target_repo="$(pin_repository "$1")"
  template_repo="$(pin_repository "$2")"
  if [[ "$target_repo" != "$template_repo" ]]; then
    [[ "$target_repo" == devantler-tech/actions && "$template_repo" == devantler-tech/.github ]] ||
      fail "refusing to move ${1} back to the retired catalogue at ${2}; refusing to sign"
    printf 'migrated\n'
    return
  fi
  # The final-tree guard can revisit a pair already ordered by the per-file repair. Reuse that
  # immutable, repository-scoped result instead of spending another API request.
  cache="$work/order-${target_repo##*/}-${1##*@}-${2##*@}"
  if [[ -f "$cache" ]]; then
    status="$(cat "$cache")" || fail "could not read the verified pin ordering"
  elif ! comparison="$(gh api "repos/${target_repo}/compare/${1##*@}...${2##*@}" </dev/null)" ||
    ! status="$(jq -er '.status' <<<"$comparison")"; then
    fail "could not order ${2} against the target's ${1}; refusing to sign an unverified pin change"
  fi
  case "$status" in
  ahead | identical | behind | diverged)
    printf '%s\n' "$status" >"$cache" || fail "could not retain the verified pin ordering"
    printf '%s\n' "$status"
    ;;
  *) fail "unexpected compare status '$status' for ${2}; refusing to sign" ;;
  esac
}

annotation_property() {
  # Escape a workflow-command property value (file=…), so a path cannot end or split the command.
  local value="$1"
  value="${value//'%'/%25}"
  value="${value//$'\r'/%0D}"
  value="${value//$'\n'/%0A}"
  value="${value//:/%3A}"
  value="${value//,/%2C}"
  printf '%s' "$value"
}

corrected=()
restore_pin() {
  # restore_pin <path> <template-ref> <target-ref>: in the corrected copy of <path>, put the
  # target's line back wherever the template's pin sits, provided nothing else on it changed.
  local path="$1" new_ref="$2" old_ref="$3" copy base_content old_line
  copy="$work/files/$path"
  if [[ ! -f "$copy" ]]; then
    mkdir -p "$(dirname "$copy")"
    git show "HEAD:$path" >"$copy" || fail "could not read $path"
    corrected+=("$path")
  fi
  base_content="$(git show "$base_sha:$path")" || fail "could not read $path at the target head"
  old_line="$(grep -F -m1 -- "$old_ref" <<<"$base_content")" ||
    fail "could not find the target's $old_ref line in $path"
  NEW_REF="$new_ref" OLD_REF="$old_ref" OLD_LINE="$old_line" awk '
    BEGIN { old_prefix = substr(ENVIRON["OLD_LINE"], 1, index(ENVIRON["OLD_LINE"], ENVIRON["OLD_REF"]) - 1) }
    {
      i = index($0, ENVIRON["NEW_REF"])
      if (i == 0) { print; next }
      if (substr($0, 1, i - 1) != old_prefix) { reshaped = 1; print; next }
      print ENVIRON["OLD_LINE"]
    }
    END { exit reshaped ? 3 : 0 }
  ' "$copy" >"$copy.next" ||
    fail "cannot restore the target's $old_ref in $path: the template also changed the rest of that line; refusing to sign a downgrade"
  mv "$copy.next" "$copy"
}

git diff -z --name-only --no-renames "$base_sha" HEAD >"$work/changed" ||
  fail "could not list the files the sync commit changed"

# Emit revision, component, complete reference and occurrence count across changed paths. Unchanged
# paths cancel out of the deltas; counting occurrences also covers consolidated duplicate calls.
catalogue_counts() {
  local revision="$1" label="$2" path refs ref count
  while IFS= read -r -d '' path; do
    refs="$(pins_at "$revision" "$path")"
    [[ -n "$refs" ]] || continue
    while IFS= read -r ref; do
      count="$(ref_count "$revision" "$path" "$ref")" || fail "could not count $ref in $path"
      printf '%s\t%s\t%s\t%s\n' "$label" "$(pin_component "$ref")" \
        "$ref" "$count"
    done <<<"$refs"
  done <"$work/changed"
}

# Compare lost and gained occurrences in the final local tree. Per-file repairs have already
# restored safe lines; any remaining replacement across paths must itself be forward-only.
guard_cross_file_pins() {
  local candidate="$1" old_ref new_ref status
  catalogue_counts "$base_sha" base >"$work/catalogue-counts"
  catalogue_counts "$candidate" head >>"$work/catalogue-counts"
  awk -F '\t' '
    { counts[$1, $3] += $4; components[$3] = $2 }
    END {
      for (old_ref in components) {
        if (counts["base", old_ref] <= counts["head", old_ref]) continue
        for (new_ref in components) {
          if (components[old_ref] == components[new_ref] &&
              counts["head", new_ref] > counts["base", new_ref]) {
            print old_ref "\t" new_ref
          }
        }
      }
    }
  ' "$work/catalogue-counts" >"$work/replacements" || fail "could not compare catalogue counts"
  while IFS=$'\t' read -r old_ref new_ref; do
    status="$(order_pins "$old_ref" "$new_ref")"
    case "$status" in
    ahead | identical | migrated) continue ;;
    *) fail "sync replaced ${old_ref} across files with ${new_ref}, which is ${status}; refusing to sign" ;;
    esac
  done <"$work/replacements"
}

while IFS= read -r -d '' path; do
  new_pins="$(pins_at HEAD "$path")"
  [[ -n "$new_pins" ]] || continue
  old_pins="$(pins_at "$base_sha" "$path")"
  [[ -n "$old_pins" ]] || continue
  while IFS= read -r new_ref; do
    new_pin="${new_ref##*@}"
    component="$(pin_component "$new_ref")"
    # How many distinct pins the target keeps for this path. With more than one, a restore cannot
    # know which of them each line had, so any downgrade there fails closed instead of guessing.
    same_path=0
    while IFS= read -r old_ref; do
      if [[ "$(pin_component "$old_ref")" == "$component" ]]; then same_path=$((same_path + 1)); fi
    done <<<"$old_pins"
    if grep -qxF -- "$new_ref" <<<"$old_pins"; then
      # The target already carries this pin, so it is not new to the file. But where the target
      # pins the same path at more than one commit, the sync can move one of its lines onto this
      # older pin without adding a new one. Set membership cannot see that, so a pin that gained
      # lines is ordered against the target's other pins for the path.
      ((same_path > 1)) || continue
      head_count="$(ref_count HEAD "$path" "$new_ref")"
      base_count="$(ref_count "$base_sha" "$path" "$new_ref")"
      ((head_count > base_count)) || continue
      while IFS= read -r old_ref; do
        [[ "$(pin_component "$old_ref")" == "$component" && "$old_ref" != "$new_ref" ]] || continue
        status="$(order_pins "$old_ref" "$new_ref")"
        [[ "$status" == ahead || "$status" == identical || "$status" == migrated ]] ||
          fail "${path} pins ${new_ref%@*} at more than one commit and the sync moved a line onto ${new_pin}, which is ${status} the target's ${old_ref##*@}; refusing to sign a downgrade it cannot isolate"
      done <<<"$old_pins"
      continue
    fi
    while IFS= read -r old_ref; do
      [[ "$(pin_component "$old_ref")" == "$component" ]] || continue
      status="$(order_pins "$old_ref" "$new_ref")"
      case "$status" in
      ahead | identical | migrated) continue ;;
      esac
      ((same_path == 1)) ||
        fail "${path} pins ${new_ref%@*} at more than one commit and the template's ${new_pin} is ${status} the target's ${old_ref##*@}; refusing to sign a downgrade it cannot isolate"
      restore_pin "$path" "$new_ref" "$old_ref"
      # stderr, not stdout: the workflow captures stdout as the signing result, which would turn
      # the first warning into plain log text instead of an annotation.
      echo "::warning file=$(annotation_property "$path")::Template sync kept ${old_ref}: the template's ${new_pin} is ${status} it, so that downgrade was left out." >&2
      break
    done <<<"$old_pins"
  done <<<"$new_pins"
done <"$work/changed"

candidate_tree="$tree_sha"
if ((${#corrected[@]} > 0)); then
  # Build the corrected tree locally, then have GitHub build it from the posted content, and sign
  # only if both agree byte for byte.
  index="$work/index"
  GIT_INDEX_FILE="$index" git read-tree HEAD || fail "could not stage the sync tree"
  entries='[]'
  for path in "${corrected[@]}"; do
    mode="$(git ls-tree HEAD -- "$path" | cut -d' ' -f1)"
    [[ "$mode" == "100644" || "$mode" == "100755" ]] || fail "unexpected file mode '$mode' for $path"
    blob="$(git hash-object -w -- "$work/files/$path")" || fail "could not hash the corrected $path"
    GIT_INDEX_FILE="$index" git update-index --cacheinfo "$mode,$blob,$path" ||
      fail "could not stage the corrected $path"
    entries="$(jq --arg path "$path" --arg mode "$mode" --rawfile content "$work/files/$path" \
      '. + [{path:$path,mode:$mode,type:"blob",content:$content}]' <<<"$entries")" ||
      fail "could not encode the corrected $path"
  done
  local_tree="$(GIT_INDEX_FILE="$index" git write-tree)" || fail "could not write the corrected tree"
  candidate_tree="$local_tree"
fi

# Check the actual proposed result, including restored pin lines, before GitHub receives any write.
# This also catches a deleted current pin hidden by a migration elsewhere, and ordinary renamed
# files whose replacement version is older even though their catalogue did not change.
guard_cross_file_pins "$candidate_tree"

base_tree="$(git rev-parse "${base_sha}^{tree}")" || fail "could not read the base tree"
if "$preview"; then
  if [[ "$candidate_tree" == "$base_tree" ]]; then
    echo "Template sync preview found no changes."
  else
    git diff --stat "$base_tree" "$candidate_tree"
  fi
  exit 0
fi

# A proposal that equals the base would be a pull request with no changed files: the template
# lagged this repository and every pin it touched was restored, or the commit was empty. Close
# that pull request instead of signing it (#467).
if [[ "$candidate_tree" == "$base_tree" ]]; then
  bash "$(dirname "${BASH_SOURCE[0]}")/discard-empty-template-sync.sh" \
    --base-sha "$base_sha" --branch-prefix "$branch_prefix" --tree "$candidate_tree" ||
    fail "could not discard the empty sync"
  exit 0
fi

if ((${#corrected[@]} > 0)); then
  tree_payload="$(jq -n --arg base "$tree_sha" --argjson tree "$entries" '{base_tree:$base,tree:$tree}')" ||
    fail "could not build the corrected tree payload"
  tree_response="$(gh api -X POST "repos/${GITHUB_REPOSITORY}/git/trees" --input - <<<"$tree_payload")" ||
    fail "GitHub did not create the corrected tree"
  remote_tree="$(jq -er '.sha' <<<"$tree_response")" || fail "corrected tree response has no sha"
  [[ "$remote_tree" == "$local_tree" ]] ||
    fail "GitHub built the corrected tree as $remote_tree, not the expected $local_tree; refusing to sign"
  tree_sha="$local_tree"
fi

# GitHub verifies bot signatures when an authenticated App creates a commit and
# the request omits custom author, committer, and signature fields:
# https://docs.github.com/en/authentication/managing-commit-signature-verification/about-commit-signature-verification#signature-verification-for-bots
commit_payload="$(
  jq -n \
    --arg message "$message" \
    --arg tree "$tree_sha" \
    --arg parent "${parents[0]}" \
    '{message:$message,tree:$tree,parents:[$parent]}'
)" || fail "could not build the replacement commit payload"

commit_response="$(
  gh api -X POST "repos/${GITHUB_REPOSITORY}/git/commits" --input - <<<"$commit_payload"
)" || fail "GitHub did not create the replacement commit"

signed_sha="$(jq -er '.sha' <<<"$commit_response")" || fail "replacement commit response has no sha"
verified="$(jq -r 'if (.verification | has("verified")) then .verification.verified else empty end' <<<"$commit_response")" ||
  fail "replacement commit response has no verification verdict"
[[ "$verified" == "true" || "$verified" == "false" ]] ||
  fail "replacement commit response has no verification verdict"
verification_reason="$(jq -r '.verification.reason // "unknown"' <<<"$commit_response")"
[[ "$verified" == "true" ]] ||
  fail "GitHub did not verify the App commit (reason=$verification_reason); branch remains unchanged"

update_payload="$(jq -n --arg sha "$signed_sha" '{sha:$sha,force:true}')" ||
  fail "could not build the branch update payload"
gh api -X PATCH "repos/${GITHUB_REPOSITORY}/git/refs/heads/${branch}" --input - \
  <<<"$update_payload" >/dev/null || fail "could not move the generated branch to the verified commit"

verified_commit="$(gh api "repos/${GITHUB_REPOSITORY}/commits/${signed_sha}")" ||
  fail "could not read back the replacement commit"
jq -e \
  --arg sha "$signed_sha" \
  --arg tree "$tree_sha" \
  --arg parent "${parents[0]}" \
  --arg message "$message" \
  '.sha == $sha
   and .commit.tree.sha == $tree
   and [.parents[].sha] == [$parent]
   and .commit.message == $message
   and .commit.verification.verified == true' \
  <<<"$verified_commit" >/dev/null || fail "replacement commit readback changed content or lost verification"

# GitHub can serve a branch's previous commit for a moment after an update. Read it back a few
# times before failing, and still fail closed when it keeps pointing elsewhere (#897).
readback_attempts=5
readback_pause_seconds=2
updated_sha=""
for ((readback = 1; readback <= readback_attempts; readback++)); do
  updated_ref="$(gh api "$ref_endpoint")" || fail "could not read back the generated branch"
  updated_sha="$(jq -er '.object.sha' <<<"$updated_ref")" || fail "updated branch response has no sha"
  if [[ "$updated_sha" == "$signed_sha" ]]; then
    break
  fi
  if ((readback < readback_attempts)); then
    sleep "$readback_pause_seconds"
  fi
done
[[ "$updated_sha" == "$signed_sha" ]] || fail "generated branch does not point to the verified replacement"

printf '%s\n' "$signed_sha"
