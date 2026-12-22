#!/usr/bin/env bash
#
# Reports every declared repository setting in deploy/ that disagrees with the
# live repository on GitHub.
#
# A Repository managed resource only issues an update PATCH when it has a
# pending diff, so one whose writes are rejected still reports
# Synced=ReconcileSuccess once the provider stops retrying. A declaration that
# never landed is therefore indistinguishable from one that did, by reading
# cluster state alone. This compares the two ends directly instead.
#
# Read-only. It never writes GitHub state, so it is safe to run against the
# managed org (deploy/ stays the only way to change configuration).
#
# Environment:
#   REPOSITORY_DRIFT_OWNER      org to read live state from (default devantler-tech)
#   REPOSITORY_DRIFT_RENDER     pre-rendered deploy/ manifest; default renders deploy/
#   REPOSITORY_DRIFT_LIVE_DIR   directory of <repo>.json live fixtures; default reads
#                               the GitHub API. Used by tests to stay hermetic.
#
# Exit codes:
#   0  every declared field matches live
#   1  at least one declared field diverges from live
#   2  the check could not be completed (fail closed)

set -euo pipefail

owner="${REPOSITORY_DRIFT_OWNER:-devantler-tech}"
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
render="${REPOSITORY_DRIFT_RENDER:-}"
live_dir="${REPOSITORY_DRIFT_LIVE_DIR:-}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

abort() {
  echo "repository-drift: $*" >&2
  exit 2
}

for tool in yq jq; do
  command -v "$tool" >/dev/null || abort "required tool '$tool' not found"
done

if [[ -z "$live_dir" ]]; then
  command -v gh >/dev/null || abort "required tool 'gh' not found"
fi

if [[ -z "$render" ]]; then
  command -v kubectl >/dev/null || abort "required tool 'kubectl' not found"
  render="$work/render.yaml"
  kubectl kustomize "$repo_root/deploy" >"$render" ||
    abort "kubectl kustomize deploy/ failed"
fi
[[ -s "$render" ]] || abort "rendered manifest is empty"

# One JSON object per declared Repository: the repository it points at, the
# resource that declares it, and the settings block deploy/ claims authority
# over.
#
# crossplane.io/external-name is what identifies the repository on GitHub, and
# it is not always the resource name — an adoption after a rename carries the
# new name there while the resource keeps its own. Reading live state by the
# resource name would then compare against the wrong repository, or against
# none at all.
yq -N -o=json -I=0 '
  select(.kind == "Repository") |
  {
    "repo": (.metadata.annotations["crossplane.io/external-name"] // .metadata.name),
    "resource": .metadata.name,
    "declared": .spec.forProvider,
    "bootstrapPages": .spec.initProvider.pages
  }
' "$render" | jq -c '
  if .bootstrapPages != null then
    if .declared | has("pages") then
      error("Pages must have one declaration owner")
    else .declared.pages = .bootstrapPages end
  else . end | del(.bootstrapPages)
' >"$work/declared.jsonl" || abort "failed to read Repository resources from the render"

declared_count="$(grep -c . "$work/declared.jsonl" || true)"
# deploy/ manages the whole org; a render that yields almost nothing means the
# read broke rather than that the org shrank, and reporting "no drift" from it
# would be a fail-open.
[[ "$declared_count" -ge 10 ]] ||
  abort "declared Repository set collapsed to $declared_count entries"

# forProvider is camelCase; the REST repository object is snake_case. Only
# homepageUrl is not a pure case change.
readonly KEY_PROGRAM='
  def to_snake: gsub("(?<c>[A-Z])"; "_" + (.c | ascii_downcase));
  def api_key: {"homepageUrl": "homepage"}[.] // to_snake;
'

# GraphQL exposes these settings even when the REST repository object omits
# them. Only fill missing declared settings; a present, valid REST value
# remains authoritative for this read.
SETTINGS_PROGRAM="$(
  cat <<'JQ'
  def setting_types: {
    allow_auto_merge: "boolean",
    allow_squash_merge: "boolean",
    allow_merge_commit: "boolean",
    allow_rebase_merge: "boolean",
    allow_update_branch: "boolean",
    delete_branch_on_merge: "boolean",
    web_commit_signoff_required: "boolean",
    merge_commit_title: ["MERGE_MESSAGE", "PR_TITLE"],
    merge_commit_message: ["BLANK", "PR_BODY", "PR_TITLE"],
    squash_merge_commit_title: ["COMMIT_OR_PR_TITLE", "PR_TITLE"],
    squash_merge_commit_message: ["BLANK", "COMMIT_MESSAGES", "PR_BODY"]
  };
  def valid_setting($key):
    . as $value | setting_types[$key] as $expected
    | if $expected == "boolean" then type == "boolean"
      else ($value | type == "string") and ($expected | index($value)) != null end;
JQ
)"
readonly SETTINGS_PROGRAM
SETTINGS_QUERY=$(
  cat <<'GRAPHQL'
query RepositorySettings($owner: String!, $name: String!) {
  repository(owner: $owner, name: $name) {
    id nameWithOwner isPrivate
    allow_auto_merge: autoMergeAllowed
    allow_squash_merge: squashMergeAllowed
    allow_merge_commit: mergeCommitAllowed
    allow_rebase_merge: rebaseMergeAllowed
    allow_update_branch: allowUpdateBranch
    delete_branch_on_merge: deleteBranchOnMerge
    web_commit_signoff_required: webCommitSignoffRequired
    merge_commit_title: mergeCommitTitle
    merge_commit_message: mergeCommitMessage
    squash_merge_commit_title: squashMergeCommitTitle
    squash_merge_commit_message: squashMergeCommitMessage
  }
}
GRAPHQL
)
readonly SETTINGS_QUERY

complete_repository_settings() {
  local entry="$1" live="$2" repo="$3" declared_settings missing settings
  declared_settings="$(jq -c "$KEY_PROGRAM$SETTINGS_PROGRAM"'
    (setting_types | keys) as $keys |
    [.declared | keys[] | api_key | select(. as $key | $keys | index($key))]
  ' <<<"$entry")" || abort "failed to identify declared settings for '$repo'"

  jq -e --argjson keys "$declared_settings" "$SETTINGS_PROGRAM"'
    . as $live | all($keys[]; . as $key |
      ($live | has($key) | not) or ($live[$key] | valid_setting($key)))
  ' >/dev/null <<<"$live" || abort "live repository settings for '$repo' contain an invalid value"
  missing="$(jq -c --argjson keys "$declared_settings" '
    . as $live | [$keys[] | select(. as $key | $live | has($key) | not)]
  ' <<<"$live")" || abort "failed to identify missing settings for '$repo'"

  # Fixture mode stays offline. Missing fixture fields still reach the ordinary
  # unmapped-field rejection below; transport tests use a fake gh executable.
  if [[ "$missing" == '[]' || -n "$live_dir" ]]; then
    printf '%s\n' "$live"
    return
  fi

  jq -e '
    (.node_id | type == "string" and length > 0) and
    (.full_name | type == "string" and length > 0) and
    (.private | type == "boolean")
  ' >/dev/null <<<"$live" || abort "REST repository identity for '$repo' is incomplete"
  settings="$(gh api graphql -f query="$SETTINGS_QUERY" -f owner="$owner" -f name="$repo")" ||
    abort "failed to read GraphQL repository settings for '$repo'"
  # Bind both reads to the same immutable repository and canonical name, also
  # rejecting a visibility change before any values could enter public logs.
  # Partial GraphQL data must never conceal an API error or a missing setting.
  jq -e --argjson live "$live" "$SETTINGS_PROGRAM"'
    (setting_types | keys) as $keys |
    ((has("errors") | not) or .errors == null or .errors == []) and
    (.data.repository | type == "object") and
    (.data.repository.id == $live.node_id) and
    (.data.repository.nameWithOwner == $live.full_name) and
    (.data.repository.isPrivate == $live.private) and
    (.data.repository as $settings | all($keys[]; . as $key | $settings[$key] | valid_setting($key)))
  ' >/dev/null <<<"$settings" || abort "GraphQL repository settings for '$repo' are incomplete or mismatched"
  jq -c --argjson settings "$settings" --argjson missing "$missing" '
    reduce $missing[] as $key (. ; .[$key] = $settings.data.repository[$key])
  ' <<<"$live" || abort "failed to combine repository settings for '$repo'"
}

drift_found=0

while IFS= read -r entry; do
  [[ -n "$entry" ]] || continue
  repo="$(jq -r '.repo' <<<"$entry")"
  # Only worth saying when the two differ; otherwise it is noise on every line.
  where="$(jq -r 'if .resource == .repo then "" else " [declared by \(.resource)]" end' <<<"$entry")"
  is_private=false

  if [[ -n "$live_dir" ]]; then
    live_file="$live_dir/$repo.json"
    [[ -f "$live_file" ]] || abort "no live fixture for '$repo' at $live_file"
    live="$(cat "$live_file")"
  else
    live="$(gh api "repos/$owner/$repo")" ||
      abort "failed to read live state for '$owner/$repo'"
  fi
  jq -e 'type == "object"' >/dev/null <<<"$live" ||
    abort "live state for '$repo' is not a JSON object"

  # This repository is public, so its Actions logs are public. A private
  # repository's description, homepage or topics must not be printed into them,
  # so a finding on one names the field and withholds both values. Absent the
  # flag the sensitivity cannot be judged, so it aborts rather than guessing.
  jq -e 'has("private")' >/dev/null <<<"$live" ||
    abort "live state for '$repo' has no 'private' flag, so its findings cannot be safely printed"
  jq -e '.private | type == "boolean"' >/dev/null <<<"$live" ||
    abort "live state for '$repo' has a non-boolean 'private' flag, so its findings cannot be safely printed"
  is_private="$(jq -r '.private' <<<"$live")"

  live="$(complete_repository_settings "$entry" "$live" "$repo")" ||
    abort "could not complete repository settings for '$repo'"

  # Pages settings are not on the repository object; they come from the
  # repository's Pages site. Only a resource that declares `pages` reads it, and
  # the live value takes the provider's shape with exactly the keys this check
  # can compare. A declared key outside those is refused rather than skipped.
  if jq -e '.declared | has("pages")' >/dev/null <<<"$entry"; then
    unreadable="$(jq -r '[.declared.pages[] | keys[] | select(. != "buildType" and . != "cname")] | unique | join(", ")' <<<"$entry")" ||
      abort "failed to read the declared Pages settings for '$repo'"
    [[ -z "$unreadable" ]] ||
      abort "$repo$where declares pages.$unreadable, which this check cannot compare"
    if [[ -n "$live_dir" ]]; then
      pages_file="$live_dir/$repo.pages.json"
      [[ -f "$pages_file" ]] || abort "no live Pages fixture for '$repo' at $pages_file"
      pages="$(cat "$pages_file")"
    else
      pages="$(gh api "repos/$owner/$repo/pages")" ||
        abort "failed to read the live Pages site for '$owner/$repo'"
    fi
    live="$(jq -c --argjson pages "$pages" '
      if ($pages.build_type | type) != "string" then error("the live Pages site has no build_type") else . end
      | .pages = [{buildType: $pages.build_type} + (if ($pages.cname // "") != "" then {cname: $pages.cname} else {} end)]
    ' <<<"$live")" || abort "could not read the live Pages settings for '$repo'"
  fi

  # A declared field with no counterpart on the live object means the mapping
  # is wrong or the API changed shape. Silently skipping it would let a whole
  # class of settings go unchecked while the run still reported success, so it
  # aborts instead of passing.
  findings="$(
    jq -c --argjson live "$live" "$KEY_PROGRAM"'
      .declared
      | to_entries
      | map(
          (.key | api_key) as $k
          | if ($live | has($k)) | not then
              {field: .key, api: $k, status: "unmapped"}
            else
              (if $k == "topics" then (.value | unique) else .value end) as $want
              | (if $k == "topics" then ($live[$k] | unique) else $live[$k] end) as $got
              | if $want == $got then empty
                else {field: .key, api: $k, declared: $want, live: $got, status: "drift"}
                end
            end
        )
      | .[]
    ' <<<"$entry"
  )" || abort "failed to compare declared and live state for '$repo'"

  while IFS= read -r finding; do
    [[ -n "$finding" ]] || continue
    if [[ "$(jq -r '.status' <<<"$finding")" == "unmapped" ]]; then
      abort "$(jq -r --arg repo "$repo" --arg where "$where" '
        "\($repo)\($where) declares \(.field) but the live repository object has no \(.api|tojson) field"
      ' <<<"$finding")"
    fi
    drift_found=1
    jq -r --arg repo "$repo" --arg where "$where" --argjson private "$is_private" '
      "DRIFT \($repo).\(.field)\($where): " +
      (if $private then "values withheld — private repository"
       else "declared=\(.declared | tojson) live=\(.live | tojson)" end)
    ' <<<"$finding"
  done <<<"$findings"
done <"$work/declared.jsonl"

if [[ "$drift_found" -ne 0 ]]; then
  echo "repository-drift: declared and live GitHub state disagree (see DRIFT lines above)" >&2
  exit 1
fi

echo "repository-drift: OK — $declared_count declared repositories match live GitHub state"
