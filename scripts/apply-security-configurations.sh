#!/usr/bin/env bash
# apply-security-configurations.sh — make the organization security configurations match the files.
#
# Usage:
#   apply-security-configurations.sh --org <org> [--dir <configurations-dir>]
#
# Each *.json file in organization-security-configurations/ names one configuration and says whether
# reachability analysis for Dependabot alerts is on there. A file with `repositories` declares all of its
# configuration: also whether GitHub's default CodeQL scan is on, and the repositories that have it. Every
# other feature is left as it is (`not_set`). A repository has one configuration at a time, so moving its name
# to another file moves the repository. A file without `repositories` changes that one setting in a
# configuration that exists already, and nothing else. Everything is read and checked before anything is written. A configuration is
# then created or corrected, read back, and only after that attached. Output:
#   CREATED, UPDATED or IN-SYNC   a configuration
#   ATTACHED <repository>         newly attached; `was:` names the configuration it had before
#   FAILED or MISMATCH            GitHub refused a write, or didn't store what was sent
#
# GH_TOKEN must be able to manage the organization's security configurations.
#
# Exit codes: 0 everything matches · 1 a write failed or a read-back mismatched · 2 UNKNOWN: invalid usage
# or file, something that could not be read, or a repository that has one of these configurations and is in
# no file; nothing is written.
set -euo pipefail

unknown() {
  echo "UNKNOWN  $*" >&2
  exit 2
}
failed() {
  echo "$*" >&2
  exit 1
}
usage="usage: apply-security-configurations.sh --org <org> [--dir <configurations-dir>]"

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
org=""
dir="$repo_root/organization-security-configurations"
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] || unknown "$usage"
  case "$1" in
  --org) org="$2" ;;
  --dir) dir="$2" ;;
  *) unknown "$usage" ;;
  esac
  shift 2
done
[ -n "$org" ] || unknown "--org is required"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
api() { gh api "$@" </dev/null 2>"$tmp/err"; }
why() { tr '\n' ' ' <"$tmp/err"; }
configurations="orgs/$org/code-security/configurations"

shopt -s nullglob
files=("$dir"/*.json)
[ "${#files[@]}" -gt 0 ] || unknown "no configuration files in $dir"
for file in "${files[@]}"; do
  jq -e '
    (.name | type == "string" and . != "")
    and (.dependabot_reachability | IN("enabled", "disabled"))
    and (keys == ["dependabot_reachability", "name"] or (
      (keys == ["code_scanning_default_setup", "dependabot_reachability", "description", "name", "repositories"])
      and (.description | type == "string" and . != "")
      and (.code_scanning_default_setup | IN("enabled", "disabled"))
      and (.repositories | type == "array" and length > 0 and . == unique
        and all(.[]; type == "string" and test("^[A-Za-z0-9._-]+$")))))
  ' "$file" >/dev/null 2>&1 || unknown "${file##*/} is not a complete declaration (its repositories are sorted)"
done
jq -e -s '(map(.name) | length == (unique | length))
  and (map(.repositories // [] | .[]) | length == (unique | length))' "${files[@]}" >/dev/null ||
  unknown "two files declare the same configuration or the same repository"
jq -r '.repositories // [] | .[]' "${files[@]}" | sort >"$tmp/declared"

# one_setting <file>: the file changes one setting in a configuration that exists already.
one_setting() { jq -e 'has("repositories") | not' "$1" >/dev/null; }

# Private repositories also have paid features, which GitHub sets together with these. Refuse them.
while read -r repository; do
  api "repos/$org/$repository" >"$tmp/repository" || unknown "$repository could not be read: $(why)"
  jq -e '.private == false and .archived == false' "$tmp/repository" >/dev/null ||
    unknown "$repository is not an active public repository"
  jq -r --arg name "$repository" '[$name, .id] | @tsv' "$tmp/repository"
done <"$tmp/declared" >"$tmp/ids"

# attached <configuration id>: the repositories that have it, one name per line.
attached() {
  api --paginate "$configurations/$1/repositories?per_page=100" >"$tmp/pages" ||
    unknown "the repositories of configuration $1 could not be read: $(why)"
  jq -r '.[] | select(.status | IN("attached", "attaching", "enforced", "updating")) | .repository.name' \
    "$tmp/pages" | sort
}

api --paginate "$configurations?per_page=100" >"$tmp/pages" ||
  unknown "the security configurations could not be read: $(why)"
jq -s 'add // []' "$tmp/pages" >"$tmp/all"
: >"$tmp/before"
while IFS=$'\t' read -r id name; do
  attached "$id" >"$tmp/names"
  while read -r repository; do
    printf '%s\t%s\t%s\n' "$repository" "$id" "$name" >>"$tmp/before"
  done <"$tmp/names"
done < <(jq -r '.[] | [.id, .name] | @tsv' "$tmp/all")

# A correction reaches every repository that has the configuration, so one that no file names stops the run.
for file in "${files[@]}"; do
  name="$(jq -r .name "$file")"
  jq --arg name "$name" 'map(select(.name == $name))' "$tmp/all" >"$tmp/found"
  [ "$(jq length "$tmp/found")" -le 1 ] || unknown "more than one configuration is called $name"
  id="$(jq -r '.[0].id // empty' "$tmp/found")"
  if one_setting "$file"; then
    [ -n "$id" ] || unknown "$name doesn't exist, and ${file##*/} doesn't declare a whole configuration"
    continue
  fi
  extra="$(awk -F '\t' -v id="$id" '$2 == id {print $1}' "$tmp/before" | sort | comm -13 "$tmp/declared" -)"
  [ -z "$extra" ] || unknown "$name is attached to a repository that is in no file: $(tr '\n' ' ' <<<"$extra")"
done

# matches <file>: the configuration has every declared value, and no other feature is switched on or off.
# GitHub answers `advanced_security: disabled` for one that doesn't set it. That is about private repositories,
# and it covers the two features that GitHub accepts but doesn't answer with.
matches() {
  jq -e --slurpfile want "$tmp/want" '. as $live
    | all($want[0] | to_entries[]; .value == $live[.key]
        or (.key | IN("code_security", "secret_protection") and (in($live) | not)) and $live.advanced_security == "disabled")
    and all(to_entries[] | select(.key | in($want[0]) | not)
        | select(. != {key: "advanced_security", value: "disabled"}); .value | IN("enabled", "disabled") | not)' \
    "$1" >/dev/null 2>&1
}

for file in "${files[@]}"; do
  base="${file##*/}"
  jq --arg name "$(jq -r .name "$file")" 'map(select(.name == $name))[0] // {}' "$tmp/all" >"$tmp/live"
  id="$(jq -r '.id // empty' "$tmp/live")"
  if one_setting "$file"; then
    jq 'del(.name)' "$file" >"$tmp/want"
    if jq -e --slurpfile want "$tmp/want" '. == . + $want[0]' "$tmp/live" >/dev/null; then
      echo "IN-SYNC  $base (configuration $id)"
      continue
    fi
    echo "         was: $(jq -c . "$tmp/live")"
    # GitHub keeps every setting that the request leaves out. Read it back, because this reaches every
    # repository that has the configuration.
    api -X PATCH "$configurations/$id" --input "$tmp/want" >/dev/null || failed "FAILED   $base: $(why)"
    api "$configurations/$id" >"$tmp/after" || failed "MISMATCH $base: configuration $id could not be read back: $(why)"
    jq -e -s '(.[0] + .[1] | del(.updated_at)) == (.[2] | del(.updated_at))' "$tmp/live" "$tmp/want" "$tmp/after" >/dev/null ||
      failed "MISMATCH $base: configuration $id did not read back with only this change: $(jq -c . "$tmp/after")"
    echo "UPDATED  $base (configuration $id)"
    continue
  fi
  # A feature that is left out of a new configuration is switched off, so each one is named.
  jq '{name, description, enforcement: "unenforced", code_scanning_default_setup} + ([
      "code_security", "secret_protection", "dependency_graph", "dependency_graph_autosubmit_action",
      "dependabot_alerts", "dependabot_reachability", "dependabot_security_updates",
      "dependabot_delegated_alert_dismissal", "code_scanning_delegated_alert_dismissal", "secret_scanning",
      "secret_scanning_push_protection", "secret_scanning_delegated_bypass", "secret_scanning_validity_checks",
      "secret_scanning_non_provider_patterns", "secret_scanning_generic_secrets",
      "secret_scanning_generic_secrets_push_protection", "secret_scanning_delegated_alert_dismissal",
      "secret_scanning_extended_metadata", "private_vulnerability_reporting"
    ] | map({(.): "not_set"}) | add) + {dependabot_reachability}
    # GitHub refuses reachability analysis without the two features it reads.
    + (if .dependabot_reachability == "enabled" then {dependency_graph: "enabled", dependabot_alerts: "enabled"}
      else {} end)' "$file" >"$tmp/want"
  if [ -n "$id" ] && matches "$tmp/live"; then
    echo "IN-SYNC  $base (configuration $id)"
  else
    verb=CREATED
    if [ -n "$id" ]; then
      verb=UPDATED
      echo "         was: $(jq -c . "$tmp/live")"
      api -X PATCH "$configurations/$id" --input "$tmp/want" >/dev/null || failed "FAILED   $base: $(why)"
    else
      api -X POST "$configurations" --input "$tmp/want" >"$tmp/created" || failed "FAILED   $base: $(why)"
      id="$(jq -r '.id // empty' "$tmp/created")"
      [ -n "$id" ] || failed "MISMATCH $base: the new configuration has no id"
    fi
    # Read it back before any repository gets it.
    api "$configurations/$id" >"$tmp/live" || failed "MISMATCH $base: configuration $id could not be read back: $(why)"
    matches "$tmp/live" ||
      failed "MISMATCH $base: configuration $id did not read back as sent, so nothing was attached: $(jq -c . "$tmp/live")"
    echo "$verb  $base (configuration $id)"
  fi

  attached "$id" >"$tmp/names"
  jq -r '.repositories[]' "$file" | sort >"$tmp/wanted"
  comm -23 "$tmp/wanted" "$tmp/names" >"$tmp/missing"
  while read -r repository; do
    was="$(awk -F '\t' -v r="$repository" '$1 == r {print $3}' "$tmp/before")"
    echo "         $repository was: ${was:-no configuration}"
  done <"$tmp/missing"
  if [ -s "$tmp/missing" ]; then
    awk -F '\t' 'NR == FNR {missing[$1]; next} $1 in missing {print $2}' "$tmp/missing" "$tmp/ids" |
      jq -s '{scope: "selected", selected_repository_ids: .}' >"$tmp/request"
    api -X POST "$configurations/$id/attach" --input "$tmp/request" >/dev/null || failed "FAILED   $base: attach: $(why)"
  fi
  # GitHub attaches and updates in the background, also what an earlier run stopped waiting for.
  for attempt in $(seq "${ATTEMPTS:-24}"); do
    api --paginate "$configurations/$id/repositories?per_page=100&status=attached,enforced" >"$tmp/pages" ||
      failed "MISMATCH $base: the attached repositories could not be read back: $(why)"
    jq -r '.[] | select(.status | IN("attached", "enforced")) | .repository.name' "$tmp/pages" | sort |
      comm -23 "$tmp/wanted" - >"$tmp/waiting"
    [ -s "$tmp/waiting" ] || break
    [ "$attempt" = "${ATTEMPTS:-24}" ] || sleep "${INTERVAL:-5}"
  done
  [ ! -s "$tmp/waiting" ] || failed "MISMATCH $base: not attached after the wait: $(tr '\n' ' ' <"$tmp/waiting")"
  sed 's/^/ATTACHED /' "$tmp/missing"
done
