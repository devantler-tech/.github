#!/usr/bin/env bash
# apply-security-configurations.sh — make the organization security configurations match the files.
#
# Usage:
#   apply-security-configurations.sh --org <org> [--dir <configurations-dir>]
#
# Each *.json file in organization-security-configurations/ is one configuration in GitHub's own field names,
# with every feature named, and two keys of ours: `repositories` lists the repositories that have it, or says
# "others" for every active public repository that no file lists, and `default_for_new_repos` says which new
# repositories get it. ai-scan.json holds the organization's AI Scan setting instead, which can cost money.
# Everything is read and checked before anything is written. A configuration is then created or corrected,
# read back, and only after that attached. A correction sends only what differs. Output:
#   CREATED, UPDATED or IN-SYNC   a configuration, or the AI Scan setting
#   DEFAULT <value>               the new repositories that get it were changed
#   ATTACHED <repository>         newly attached; `was:` names the configuration it had before
#   FAILED or MISMATCH            GitHub refused a write, or didn't store what was sent
#
# GH_TOKEN must be able to manage the organization's security configurations.
#
# Exit codes: 0 everything matches · 1 a write failed or a read-back mismatched · 2 UNKNOWN: invalid usage
# or file, something that could not be read, a repository that has one of these configurations and is in no
# file, or a feature that GitHub has and the file doesn't name; nothing is written.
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
ai_scan="orgs/$org/code-scanning/ai-scan"

shopt -s nullglob
files=()
for file in "$dir"/*.json; do
  [ "${file##*/}" = ai-scan.json ] || files+=("$file")
done
[ "${#files[@]}" -gt 0 ] || unknown "no configuration files in $dir"
# A feature that is left out of a new configuration is switched off, so a file names each one. The paid
# products are one key or two: `advanced_security` for both, or `code_security` and `secret_protection`.
for file in "${files[@]}"; do
  jq -e '
    ["code_scanning_default_setup", "code_scanning_delegated_alert_dismissal", "dependabot_alerts",
      "dependabot_delegated_alert_dismissal", "dependabot_reachability", "dependabot_security_updates",
      "dependency_graph", "dependency_graph_autosubmit_action", "private_vulnerability_reporting",
      "secret_scanning", "secret_scanning_delegated_alert_dismissal", "secret_scanning_delegated_bypass",
      "secret_scanning_extended_metadata", "secret_scanning_generic_secrets",
      "secret_scanning_generic_secrets_push_protection", "secret_scanning_non_provider_patterns",
      "secret_scanning_push_protection", "secret_scanning_validity_checks"] as $features
    | (if has("advanced_security") then ["advanced_security"] else ["code_security", "secret_protection"] end) as $paid
    | (with_entries(select(.key | endswith("_options") | not)) | keys)
      == ($features + $paid + ["default_for_new_repos", "description", "enforcement", "name", "repositories"] | sort)
    and all(.[$features[], $paid[]]; IN("enabled", "disabled", "not_set"))
    and all(.name, .description; type == "string" and . != "")
    and (.enforcement | IN("enforced", "unenforced"))
    and (.default_for_new_repos | IN("all", "none", "public", "private_and_internal"))
    and (.repositories | . == "others" or (type == "array" and length > 0 and . == unique
      and all(.[]; type == "string" and test("^[A-Za-z0-9._-]+$"))))
  ' "$file" >/dev/null 2>&1 || unknown "${file##*/} is not a complete declaration (its repositories are sorted)"
done
jq -e -s '(map(.name) | length == (unique | length))
  and (map(.repositories | arrays[]) | length == (unique | length))
  and (map(select(.repositories == "others")) | length <= 1)' "${files[@]}" >/dev/null ||
  unknown "two files declare the same configuration or the same repository"
jq -r '.repositories | arrays[]' "${files[@]}" | sort >"$tmp/declared"
if [ -f "$dir/ai-scan.json" ]; then
  jq -e 'keys == ["pr_scan", "repository_scan"] and all(.[]; IN("enabled", "disabled"))' "$dir/ai-scan.json" \
    >/dev/null 2>&1 || unknown "ai-scan.json is not a complete declaration"
  api "$ai_scan" >"$tmp/ai-scan" || unknown "the AI Scan setting could not be read: $(why)"
fi

# Private repositories also have paid features, which GitHub sets together with these. Refuse them.
api --paginate "orgs/$org/repos?type=public&per_page=100" >"$tmp/pages" ||
  unknown "the repositories could not be read: $(why)"
jq -r '.[] | select(.private == false and .archived == false) | [.name, .id] | @tsv' "$tmp/pages" >"$tmp/ids"
cut -f 1 "$tmp/ids" | sort >"$tmp/public"
[ -s "$tmp/public" ] || unknown "no active public repository was found"
refused="$(comm -23 "$tmp/declared" "$tmp/public")"
[ -z "$refused" ] || unknown "$(tr '\n' ' ' <<<"$refused")is not an active public repository"

# wanted <file>: the repositories that get this configuration, one name per line.
wanted() {
  if jq -e '.repositories == "others"' "$1" >/dev/null; then
    comm -23 "$tmp/public" "$tmp/declared"
  else
    jq -r '.repositories[]' "$1" | sort
  fi
}

# Every repository that some file gives a configuration.
for file in "${files[@]}"; do wanted "$file"; done | sort >"$tmp/managed"

# attached <configuration id>: the repositories that have it, one name per line.
attached() {
  api --paginate "$configurations/$1/repositories?per_page=100" >"$tmp/pages" ||
    unknown "the repositories of configuration $1 could not be read: $(why)"
  jq -r '.[] | select(.status | IN("attached", "attaching", "enforced", "updating")) | .repository.name' \
    "$tmp/pages" | sort
}

# default_of <configuration id>: the new repositories that get it.
default_of() {
  api "$configurations/defaults" >"$tmp/defaults" || return 1
  jq -r --argjson id "$1" '[.[] | select(.configuration.id == $id) | .default_for_new_repos] | join(",")
    | if . == "" then "none" else . end' "$tmp/defaults"
}

# GitHub repeats the configuration's own id for each reviewer, and doesn't accept it back.
readable='del(.secret_scanning_delegated_bypass_options.reviewers[]?.security_configuration_id)'
api --paginate "$configurations?per_page=100" >"$tmp/pages" ||
  unknown "the security configurations could not be read: $(why)"
jq -s "add // [] | map($readable)" "$tmp/pages" >"$tmp/all"
: >"$tmp/before"
while IFS=$'\t' read -r id name; do
  attached "$id" >"$tmp/names"
  while read -r repository; do
    printf '%s\t%s\t%s\n' "$repository" "$id" "$name" >>"$tmp/before"
  done <"$tmp/names"
done < <(jq -r '.[] | [.id, .name] | @tsv' "$tmp/all")

# unnamed <file>: features in $tmp/live that are on or off and that the file doesn't name. GitHub answers
# `advanced_security: disabled` for a configuration that doesn't set it.
unnamed() {
  jq -r --slurpfile want "$1" 'to_entries[] | select(.value | IN("enabled", "disabled"))
    | select(.key | in($want[0]) | not) | select(. != {key: "advanced_security", value: "disabled"}) | .key' "$tmp/live"
}

# A correction reaches every repository that has the configuration, so one that no file names stops the run.
for file in "${files[@]}"; do
  name="$(jq -r .name "$file")"
  jq --arg name "$name" 'map(select(.name == $name))' "$tmp/all" >"$tmp/found"
  [ "$(jq length "$tmp/found")" -le 1 ] || unknown "more than one configuration is called $name"
  jq '.[0] // {}' "$tmp/found" >"$tmp/live"
  new="$(unnamed "$file")"
  [ -z "$new" ] || unknown "GitHub has a feature that ${file##*/} doesn't name: $(tr '\n' ' ' <<<"$new")"
  id="$(jq -r '.id // empty' "$tmp/live")"
  extra="$(awk -F '\t' -v id="$id" '$2 == id {print $1}' "$tmp/before" | sort | comm -23 - "$tmp/managed")"
  if jq -e '.repositories == "others"' "$file" >/dev/null; then
    # New repositories get it by themselves, also private ones, whose names stay out of this public log.
    [ -z "$extra" ] || echo "         ${file##*/} also reaches $(wc -l <<<"$extra" | tr -d ' ') that this list leaves out"
  else
    [ -z "$extra" ] || unknown "$name is attached to a repository that is in no file: $(tr '\n' ' ' <<<"$extra")"
  fi
done

# matches: $tmp/live has every value in $tmp/want, and no other feature is switched on or off. GitHub accepts
# `code_security` and `secret_protection`, but answers with `advanced_security` instead.
matches() {
  [ -z "$(unnamed "$tmp/want")" ] && jq -e --slurpfile want "$tmp/want" '. as $live
    | all($want[0] | to_entries[]; .value == $live[.key]
        or (.key | IN("code_security", "secret_protection") and (in($live) | not)) and $live.advanced_security == "disabled")' \
    "$tmp/live" >/dev/null 2>&1
}

if [ -f "$dir/ai-scan.json" ]; then
  if jq -e --slurpfile want "$dir/ai-scan.json" '. == . + $want[0]' "$tmp/ai-scan" >/dev/null; then
    echo "IN-SYNC  ai-scan.json"
  else
    echo "         was: $(jq -c . "$tmp/ai-scan")"
    api -X PATCH "$ai_scan" --input "$dir/ai-scan.json" >/dev/null || failed "FAILED   ai-scan.json: $(why)"
    api "$ai_scan" >"$tmp/ai-scan" || failed "MISMATCH ai-scan.json could not be read back: $(why)"
    jq -e --slurpfile want "$dir/ai-scan.json" '. == . + $want[0]' "$tmp/ai-scan" >/dev/null ||
      failed "MISMATCH ai-scan.json did not read back as sent: $(jq -c . "$tmp/ai-scan")"
    echo "UPDATED  ai-scan.json"
  fi
fi

for file in "${files[@]}"; do
  base="${file##*/}"
  jq 'del(.repositories, .default_for_new_repos)' "$file" >"$tmp/want"
  jq --arg name "$(jq -r .name "$file")" 'map(select(.name == $name))[0] // {}' "$tmp/all" >"$tmp/live"
  id="$(jq -r '.id // empty' "$tmp/live")"
  if [ -n "$id" ] && matches; then
    echo "IN-SYNC  $base (configuration $id)"
  else
    verb=CREATED
    if [ -n "$id" ]; then
      verb=UPDATED
      echo "         was: $(jq -c . "$tmp/live")"
      # GitHub keeps what a correction leaves out.
      jq --slurpfile live "$tmp/live" 'with_entries(select(.value != $live[0][.key]))' "$tmp/want" >"$tmp/change"
      api -X PATCH "$configurations/$id" --input "$tmp/change" >/dev/null || failed "FAILED   $base: $(why)"
    else
      api -X POST "$configurations" --input "$tmp/want" >"$tmp/created" || failed "FAILED   $base: $(why)"
      id="$(jq -r '.id // empty' "$tmp/created")"
      [ -n "$id" ] || failed "MISMATCH $base: the new configuration has no id"
    fi
    # Read it back before any repository gets it.
    api "$configurations/$id" >"$tmp/pages" || failed "MISMATCH $base: configuration $id could not be read back: $(why)"
    jq "$readable" "$tmp/pages" >"$tmp/live"
    matches ||
      failed "MISMATCH $base: configuration $id did not read back as sent, so nothing was attached: $(jq -c . "$tmp/live")"
    echo "$verb  $base (configuration $id)"
  fi

  default="$(jq -r .default_for_new_repos "$file")"
  current="$(default_of "$id")" || failed "FAILED   $base: the default for new repositories could not be read: $(why)"
  if [ "$current" != "$default" ]; then
    echo "         default for new repositories was: $current"
    jq '{default_for_new_repos}' "$file" >"$tmp/request"
    api -X PUT "$configurations/$id/defaults" --input "$tmp/request" >/dev/null || failed "FAILED   $base: default: $(why)"
    current="$(default_of "$id")" || failed "MISMATCH $base: the default could not be read back: $(why)"
    [ "$current" = "$default" ] || failed "MISMATCH $base: the default for new repositories is still $current"
    echo "DEFAULT  $default"
  fi

  attached "$id" >"$tmp/names"
  wanted "$file" >"$tmp/wanted"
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
