#!/usr/bin/env bash
# apply-organization-rulesets.sh — make the organization rulesets in organization-rulesets/ match the files.
#
# Usage:
#   apply-organization-rulesets.sh --org <org> [--dir <rulesets-dir>]
#
# Each *.json file names one existing organization ruleset by its id and declares its name, target,
# enforcement, conditions and rules. Every ruleset is read in full before anything is written. Each
# file reports one of:
#   IN-SYNC    the live ruleset already matched
#   UPDATED    the live ruleset differed, was replaced, and read back as declared
#   FAILED     GitHub refused the write
#   MISMATCH   after a write, GitHub returned something other than what was sent
# The live bypass list is not declared: it is not part of the write, the read-back must still show it
# unchanged, and its length is printed. Nothing here creates or deletes a ruleset.
#
# Rulesets are read through REST and written through GraphQL: GitHub's REST API returns a code_quality
# rule but refuses it in a write.
#
# GH_TOKEN must be able to manage the organization's rulesets.
#
# Exit codes: 0 every ruleset matches · 1 a write failed or a read-back mismatched · 2 UNKNOWN: invalid
# usage or file, or a live ruleset that could not be read or is not the declared one; nothing is written.
set -euo pipefail

unknown() {
  echo "UNKNOWN  $*" >&2
  exit 2
}

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
org=""
dir="$repo_root/organization-rulesets"
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] || unknown "usage: apply-organization-rulesets.sh --org <org> [--dir <rulesets-dir>]"
  case "$1" in
  --org) org="$2" ;;
  --dir) dir="$2" ;;
  *) unknown "usage: apply-organization-rulesets.sh --org <org> [--dir <rulesets-dir>]" ;;
  esac
  shift 2
done
[ -n "$org" ] || unknown "--org is required"

shopt -s nullglob
files=("$dir"/*.json)
[ "${#files[@]}" -gt 0 ] || unknown "no ruleset files in $dir"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# The parts of a ruleset that a write sets, in one comparable order.
# shellcheck disable=SC2016 # jq variables, not shell
writable='{name, target, enforcement, bypass_actors, conditions, rules}
  | .conditions |= map_values(if type == "object" then map_values(if type == "array" then sort else . end) else . end)
  | .rules |= sort_by(.type)'

# shellcheck disable=SC2016 # jq and GraphQL variables, not shell
mutation='{
  query: "mutation($input: UpdateRepositoryRulesetInput!) { updateRepositoryRuleset(input: $input) { ruleset { id } } }",
  variables: {input: {
    repositoryRulesetId: $live[0].node_id,
    name,
    target: (.target | ascii_upcase),
    enforcement: (.enforcement | ascii_upcase),
    conditions: {refName: .conditions.ref_name, repositoryName: .conditions.repository_name},
    rules: (.rules | map({type: "CODE_QUALITY",
      parameters: {codeQuality: {severity: (.parameters.severity | ascii_upcase)}}}))
  }}
}'

for file in "${files[@]}"; do
  base="${file##*/}"
  # The key list is exact, so a misspelt field is refused instead of silently not applied.
  jq -e '
    (keys == ["conditions", "enforcement", "id", "name", "rules", "target"])
    and (.id | type == "number") and (.name | type == "string" and . != "")
    and (.target | IN("branch", "tag")) and (.enforcement | IN("active", "disabled"))
    and (.conditions | keys == ["ref_name", "repository_name"])
    and all(.conditions[]; keys == ["exclude", "include"]
      and all(.[]; type == "array" and all(.[]; type == "string" and . != "")))
    and all(.conditions[]; .include | length > 0)
    and (.rules | length == 1 and (.[0] | keys == ["parameters", "type"] and .type == "code_quality"
      and (.parameters | keys == ["severity"] and (.severity | IN("errors", "warnings", "notes", "all")))))
  ' "$file" >/dev/null 2>&1 || unknown "$base is not a complete ruleset declaration"

  id="$(jq -r .id "$file")"
  [ ! -e "$tmp/$id" ] || unknown "$base: another file already declares ruleset $id"
  : >"$tmp/$id"
  gh api "orgs/$org/rulesets/$id" </dev/null >"$tmp/$base.read" 2>"$tmp/err" ||
    unknown "$base: ruleset $id could not be read: $(tr '\n' ' ' <"$tmp/err")"
  # The name ties the id to the ruleset the file means. A ruleset that picks its repositories some
  # other way would be sent both selectors, so it is refused here. GitHub hides the bypass list from
  # a token that may not write, and without it the read-back could not show that the list is unchanged.
  jq -e --slurpfile want "$file" '
    .id == $want[0].id and .name == $want[0].name and .source_type == "Organization"
    and (.node_id | type == "string" and . != "")
    and (.bypass_actors | type == "array") and (.rules | type == "array")
    and (.conditions | keys == ["ref_name", "repository_name"])
  ' "$tmp/$base.read" >/dev/null 2>&1 ||
    unknown "$base: live ruleset $id is not the declared ruleset, or was not returned in full"
  jq -S "$writable" "$tmp/$base.read" >"$tmp/$base.live"
  # Conditions are merged, so a setting the file does not name (protected) keeps its live value.
  jq -S --slurpfile want "$file" "(. * (\$want[0] | del(.id))) | $writable" "$tmp/$base.live" >"$tmp/$base.want"
  jq --slurpfile live "$tmp/$base.read" "$mutation" "$tmp/$base.want" >"$tmp/$base.request"
done

failed=0
for file in "${files[@]}"; do
  base="${file##*/}"
  id="$(jq -r .id "$file")"
  bypass="$(jq '.bypass_actors | length' "$tmp/$base.live") bypass actors, not declared"
  if cmp -s "$tmp/$base.live" "$tmp/$base.want"; then
    echo "IN-SYNC  $base ($bypass)"
    continue
  fi
  # Printed first, so the log shows what to go back to even when the write goes wrong.
  echo "         was: $(jq -c 'del(.bypass_actors)' "$tmp/$base.live")"
  if ! gh api graphql --input "$tmp/$base.request" </dev/null >/dev/null 2>"$tmp/err"; then
    echo "FAILED   $base: $(tr '\n' ' ' <"$tmp/err")"
    failed=1
    continue
  fi
  # Read it back rather than trusting the write's response.
  if ! gh api "orgs/$org/rulesets/$id" </dev/null 2>"$tmp/err" | jq -S "$writable" >"$tmp/$base.stored" 2>>"$tmp/err" ||
    ! cmp -s "$tmp/$base.want" "$tmp/$base.stored"; then
    echo "MISMATCH $base: ruleset $id did not read back as sent"
    echo "         sent:   $(jq -c 'del(.bypass_actors)' "$tmp/$base.want")"
    echo "         stored: $(jq -c 'del(.bypass_actors)' "$tmp/$base.stored" 2>/dev/null || echo unreadable)"
    failed=1
    continue
  fi
  echo "UPDATED  $base ($bypass)"
done
exit "$failed"
