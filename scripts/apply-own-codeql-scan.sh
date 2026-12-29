#!/usr/bin/env bash
# apply-own-codeql-scan.sh — turn GitHub's default CodeQL scan off where a repository runs its own.
#
# Usage:
#   apply-own-codeql-scan.sh --org <org> [--file <own-codeql-scan.json>]
#
# The file names one organization security configuration and the repositories it is attached to. The
# configuration turns the default scan off and leaves every other feature as it is (`not_set`). It is
# created or corrected first and read back, and only then attached. Output:
#   CREATED, UPDATED or IN-SYNC   the configuration
#   ATTACHED <repository>         newly attached; `was:` names the configuration it had before
#   IN-SYNC  <repository>         already attached
#   EXTRA    <repository>         attached, but not in the file; nothing is detached
#   FAILED or MISMATCH            GitHub refused a write, or didn't store what was sent
#
# GH_TOKEN must be able to manage the organization's security configurations.
#
# Exit codes: 0 everything matches · 1 a write failed, a read-back mismatched or a repository is extra ·
# 2 UNKNOWN: invalid usage or file, or something that could not be read; nothing is written.
set -euo pipefail

unknown() {
  echo "UNKNOWN  $*" >&2
  exit 2
}
failed() {
  echo "$*" >&2
  exit 1
}
usage="usage: apply-own-codeql-scan.sh --org <org> [--file <own-codeql-scan.json>]"

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
org=""
file="$repo_root/organization-security-configurations/own-codeql-scan.json"
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] || unknown "$usage"
  case "$1" in
  --org) org="$2" ;;
  --file) file="$2" ;;
  *) unknown "$usage" ;;
  esac
  shift 2
done
[ -n "$org" ] || unknown "--org is required"

jq -e '
  (keys == ["description", "name", "repositories"])
  and all(.name, .description; type == "string" and . != "")
  and (.repositories | type == "array" and length > 0 and . == unique
    and all(.[]; type == "string" and test("^[A-Za-z0-9._-]+$")))
' "$file" >/dev/null 2>&1 || unknown "${file##*/} is not a complete declaration (its repositories are sorted)"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
api() { gh api "$@" </dev/null 2>"$tmp/err"; }
why() { tr '\n' ' ' <"$tmp/err"; }
configurations="orgs/$org/code-security/configurations"

# A feature that is left out of a new configuration is switched off, so each one is named.
jq '{name, description, enforcement: "unenforced", code_scanning_default_setup: "disabled"} + ([
    "code_security", "secret_protection", "dependency_graph", "dependency_graph_autosubmit_action",
    "dependabot_alerts", "dependabot_reachability", "dependabot_security_updates",
    "dependabot_delegated_alert_dismissal", "code_scanning_delegated_alert_dismissal", "secret_scanning",
    "secret_scanning_push_protection", "secret_scanning_delegated_bypass", "secret_scanning_validity_checks",
    "secret_scanning_non_provider_patterns", "secret_scanning_generic_secrets",
    "secret_scanning_generic_secrets_push_protection", "secret_scanning_delegated_alert_dismissal",
    "secret_scanning_extended_metadata", "private_vulnerability_reporting"
  ] | map({(.): "not_set"}) | add)' "$file" >"$tmp/want"

# matches <file>: the configuration has every declared value, and no other feature is switched on or off.
# GitHub answers `advanced_security: disabled` for one that doesn't set it. That is about private repositories.
matches() {
  jq -e --slurpfile want "$tmp/want" '. as $live
    | all($want[0] | to_entries[]; .value == $live[.key])
    and all(to_entries[] | select(.key | in($want[0]) | not)
        | select(. != {key: "advanced_security", value: "disabled"}); .value | IN("enabled", "disabled") | not)' \
    "$1" >/dev/null 2>&1
}

name="$(jq -r .name "$file")"
api --paginate "$configurations?per_page=100" | jq -s 'add // []' >"$tmp/all" ||
  unknown "the security configurations could not be read: $(why)"
jq --arg name "$name" 'map(select(.name == $name))' "$tmp/all" >"$tmp/found"
[ "$(jq length "$tmp/found")" -le 1 ] || unknown "more than one configuration is called $name"

# Private repositories also have paid features, which GitHub sets together with these. Refuse them.
while read -r repository; do
  api "repos/$org/$repository" >"$tmp/repository" || unknown "$repository could not be read: $(why)"
  jq -e '.private == false and .archived == false' "$tmp/repository" >/dev/null ||
    unknown "$repository is not an active public repository"
  jq -r --arg name "$repository" '[$name, .id] | @tsv' "$tmp/repository"
done < <(jq -r '.repositories[]' "$file") >"$tmp/ids"

# attached <configuration id>: the repositories that have it, one name per line.
attached() {
  api --paginate "$configurations/$1/repositories?per_page=100" >"$tmp/pages" ||
    unknown "the repositories of configuration $1 could not be read: $(why)"
  jq -r '.[] | select(.status | IN("attached", "enforced")) | .repository.name' "$tmp/pages" | sort
}

: >"$tmp/before"
while IFS=$'\t' read -r other label; do
  attached "$other" >"$tmp/names"
  while read -r repository; do
    printf '%s\t%s\n' "$repository" "$label" >>"$tmp/before"
  done <"$tmp/names"
done < <(jq -r '.[] | [.id, .name] | @tsv' "$tmp/all")

id="$(jq -r '.[0].id // empty' "$tmp/found")"
jq '.[0] // {}' "$tmp/found" >"$tmp/live"
if [ -n "$id" ] && matches "$tmp/live"; then
  echo "IN-SYNC  configuration $id"
else
  verb=CREATED
  if [ -n "$id" ]; then
    verb=UPDATED
    echo "         was: $(jq -c . "$tmp/live")"
    api -X PATCH "$configurations/$id" --input "$tmp/want" >/dev/null || failed "FAILED   configuration $id: $(why)"
  else
    api -X POST "$configurations" --input "$tmp/want" >"$tmp/created" || failed "FAILED   configuration: $(why)"
    id="$(jq -r '.id // empty' "$tmp/created")"
    [ -n "$id" ] || failed "MISMATCH the new configuration has no id"
  fi
  # Read it back before any repository gets it.
  if ! api "$configurations/$id" >"$tmp/live" || ! matches "$tmp/live"; then
    failed "MISMATCH configuration $id did not read back as sent; no repository was attached: $(jq -c . "$tmp/live" || true) $(why)"
  fi
  echo "$verb  configuration $id"
fi

attached "$id" >"$tmp/names"
while IFS=$'\t' read -r repository number; do
  if grep -qxF -- "$repository" "$tmp/names"; then
    echo "IN-SYNC  $repository"
  else
    printf '%s\t%s\n' "$repository" "$number"
  fi >>"$tmp/plan"
done <"$tmp/ids"
grep '^IN-SYNC' "$tmp/plan" || true
{ grep -v '^IN-SYNC' "$tmp/plan" || true; } >"$tmp/missing"

if [ -s "$tmp/missing" ]; then
  while IFS=$'\t' read -r repository _; do
    echo "         $repository was: $(awk -F '\t' -v r="$repository" '$1 == r {print $2}' "$tmp/before" | grep . || echo "no configuration")"
  done <"$tmp/missing"
  jq -Rs '{scope: "selected", selected_repository_ids: (split("\n") | map(select(. != "") | split("\t")[1] | tonumber))}' \
    "$tmp/missing" >"$tmp/request"
  api -X POST "$configurations/$id/attach" --input "$tmp/request" >/dev/null || failed "FAILED   attach: $(why)"
  # GitHub attaches in the background.
  for attempt in $(seq "${ATTEMPTS:-24}"); do
    attached "$id" >"$tmp/names"
    cut -f1 "$tmp/missing" | sort | comm -23 - "$tmp/names" >"$tmp/waiting"
    [ -s "$tmp/waiting" ] || break
    [ "$attempt" = "${ATTEMPTS:-24}" ] || sleep "${INTERVAL:-5}"
  done
  [ ! -s "$tmp/waiting" ] || failed "MISMATCH not attached after the wait: $(tr '\n' ' ' <"$tmp/waiting")"
  cut -f1 "$tmp/missing" | sed 's/^/ATTACHED /'
fi

extra="$(jq -r '.repositories[]' "$file" | sort | comm -13 - "$tmp/names")"
[ -z "$extra" ] || failed "EXTRA    $(tr '\n' ' ' <<<"$extra")has the configuration but is not in the file"
