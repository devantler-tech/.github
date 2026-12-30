#!/usr/bin/env bash
#
# Compares the GitHub Actions secrets and variables that exist with the ones this repository declares
# in .github/actions-secrets.yaml (devantler-tech/monorepo ADR 0021). Names only: GitHub's API never
# returns a secret's value, a variable's value is dropped as it arrives, and this never creates, changes
# or deletes one.
#
# Usage:
#   check-actions-secrets.sh              compare; print counts only (the scheduled workflow)
#   check-actions-secrets.sh --names      compare and print the names; run it locally, never in CI,
#                                         with a maintainer's login (`GH_TOKEN="$(gh auth token)"`).
#                                         It lists organization secrets and variables through the
#                                         repositories that see them, and organization Dependabot
#                                         secrets only with an organization owner's token: without
#                                         one it never reports a match (exit 2).
#   check-actions-secrets.sh --validate   check the declared file's shape only; reads no API
#
# A finding is one of:
#   undeclared  a secret or variable exists that the file does not declare
#   missing     the file requires one that does not exist
#   unread      a listed reader is gone, is a disabled workflow, or no longer reads the name
#   shared      one at organization level reaches other repositories than the file lists
#
# Environment:
#   GH_TOKEN                   lists repositories and names (the token broker's
#                              actions-secrets-check policy in the workflow)
#   READ_TOKEN                 reads the readers, which are public (default GH_TOKEN)
#   ACTIONS_SECRETS_DECLARED   the declared file (default .github/actions-secrets.yaml)
#   ACTIONS_SECRETS_OWNER      the organization (default devantler-tech)
#   ACTIONS_SECRETS_MANIFESTS  the repository manifests (default deploy/repositories)
#
# Exit codes: 0 everything matches, 1 at least one finding, 2 the check could not be completed.
set +x
set -euo pipefail
umask 077

owner="${ACTIONS_SECRETS_OWNER:-devantler-tech}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
manifest_dir="${ACTIONS_SECRETS_MANIFESTS:-$root/deploy/repositories}"
declared="${ACTIONS_SECRETS_DECLARED:-$root/.github/actions-secrets.yaml}"
names=false
validate_only=false
case "${1:-}" in
'') ;;
--names) names=true ;;
--validate) validate_only=true ;;
*)
  echo 'usage: check-actions-secrets.sh [--names|--validate]' >&2
  exit 2
  ;;
esac

work="$(mktemp -d)"
finished=0
cleanup() {
  local status=$?
  trap - EXIT
  rm -rf "$work"
  if [[ "$finished" != 1 ]]; then
    echo 'actions-secrets: UNKNOWN, the check did not finish' >&2
    status=2
  fi
  exit "$status"
}
trap cleanup EXIT
abort() {
  echo "actions-secrets: $*" >&2
  exit 2
}

# The names an API error repeats are not public, so CI never sees what a request said.
[[ "$names" == false || "${GITHUB_ACTIONS:-}" != true ]] || abort '--names prints names and never runs in GitHub Actions'
for tool in jq yq; do
  command -v "$tool" >/dev/null || abort "required tool '$tool' not found"
done

# --- The declared file ------------------------------------------------------------
[[ -s "$declared" ]] || abort 'the declared file is missing or empty'
[[ "$(yq ea '[.] | length' "$declared" 2>/dev/null)" == 1 ]] || abort 'the declared file is not one YAML document'
ambiguous="$(yq '[... | select((anchor != "") or (kind == "alias") or (kind == "map" and (keys | length) != (keys | unique | length)) or
  (is_key and (kind != "scalar" or tag == "!!merge" or . == "<<")))] | length' "$declared" 2>/dev/null)" ||
  abort 'the declared file is not valid YAML'
[[ "$ambiguous" == 0 ]] || abort 'the declared file uses anchors, aliases, merge keys or duplicate keys'
yq -o=json -I=0 '.' "$declared" >"$work/file.json" 2>/dev/null || abort 'the declared file is not valid YAML'
# A line end or another character that cannot be seen would make one name look like two.
jq -e '[.. | (strings, (objects | keys_unsorted[]))] | all(.[]; explode | all(.[]; . >= 32 and . != 127))' "$work/file.json" >/dev/null 2>&1 ||
  abort 'the declared file has a character that cannot be seen'
# A variable is an entry without a store. From here on it has one of its own, so both kinds share every rule.
jq -e 'keys == ["remove", "secrets", "variables"] and (.secrets | type == "array" and all(.[]; type == "object" and .store != "variables")) and
  (.variables | type == "array" and all(.[]; type == "object" and (has("store") | not)))' "$work/file.json" >/dev/null 2>&1 ||
  abort 'the declared file does not have the shape its header describes'
# What is to be removed names one place exactly: never one that is still declared, and never the platform's
# production environment, whose secrets deploys and recovery need. GitHub ignores case in all of these.
jq -e '
  def place: [.level, (.store // "variables"), (.repository // "" | ascii_downcase), (.environment // "" | ascii_downcase), .name];
  def removal:
    type == "object" and (.name | type == "string" and test("^[A-Z_][A-Z0-9_]*$")) and
    (.why | type == "string" and test("^[^\\s].{9,}")) and
    (.confirmed | type == "string" and test("^20[0-9]{2}-[0-9]{2}-[0-9]{2}$") and . == ("\(.)T00:00:00Z" | fromdateiso8601 | todate[0:10])) and
    ((has("store") | not) or (.store | IN("actions", "dependabot"))) and
    ((has("repository") | not) or (.repository | type == "string" and test("^[A-Za-z0-9._-]+$") and . != "." and . != "..")) and
    ((has("environment") | not) or (.environment | type == "string" and test("^[A-Za-z0-9._-]([A-Za-z0-9._ -]*[A-Za-z0-9._-])?$"))) and
    ((keys - ["store"]) as $keys | if .level == "organization" then $keys == ["confirmed", "level", "name", "why"]
    elif .level == "repository" then $keys == ["confirmed", "level", "name", "repository", "why"]
    elif .level == "environment" then
      $keys == ["confirmed", "environment", "level", "name", "repository", "why"] and .store != "dependabot" and
      ([.repository, .environment] | map(ascii_downcase)) != ["platform", "prod"]
    else false end);
  ((.secrets + .variables) | map(select(type == "object") | place)) as $declared |
  .remove | type == "array" and all(.[]; removal) and (map(place) | (unique | length) == length and (. - $declared) == .)
' "$work/file.json" >/dev/null 2>&1 || abort 'the list of what to remove does not have the shape its header describes'
jq '{secrets: (.secrets + (.variables | map(.store = "variables")))}' "$work/file.json" >"$work/declared.json" ||
  abort 'the declared file could not be read'
if ! jq -e --arg owner "$owner" '
  def text: type == "string" and test("^[^\\s].{9,}");
  def repo: type == "string" and test("^[A-Za-z0-9._-]+$") and . != "." and . != "..";
  def reader: type == "string" and
    test("^[A-Za-z0-9._-]+/\\.github/(workflows/[A-Za-z0-9._-]+\\.ya?ml|dependabot\\.ya?ml)$");
  def entry:
    type == "object" and
    (.name | type == "string" and test("^[A-Z_][A-Z0-9_]*$") and (startswith("GITHUB_") | not)) and
    (.why | text) and (.replace | text) and
    (.readers | type == "array" and length > 0 and all(.[]; reader) and (unique | length) == length) and
    (.store | IN("actions", "dependabot", "variables")) and
    (.store != "variables" or (.readers | all(.[]; contains("/workflows/")))) and
    if .level == "organization" then
      keys == ["level", "name", "readers", "replace", "repositories", "store", "why"] and
      (.repositories | type == "array" and length > 1 and all(.[]; repo) and (unique | length) == length)
      or (keys == ["level", "name", "one_repository", "readers", "replace", "repositories", "store", "why"] and
        (.one_repository | text) and (.repositories | type == "array" and length == 1 and all(.[]; repo)))
    elif .level == "repository" then
      keys == ["level", "name", "readers", "replace", "repository", "store", "why"] and (.repository | repo)
    elif .level == "environment" then
      (keys - ["lifecycle"]) == ["environment", "level", "name", "readers", "replace", "repository", "store", "why"] and
      (.repository | repo) and .store != "dependabot" and
      (if has("lifecycle") then .store == "actions" and .lifecycle == "temporary" else true end) and
      (.environment | type == "string" and test("^[A-Za-z0-9._-]([A-Za-z0-9._ -]*[A-Za-z0-9._-])?$"))
    else false end;
  keys == ["secrets"] and (.secrets | type == "array" and length > 0 and all(.[]; entry) and
    (map([.level, .store, (.repository // ""), (.environment // ""), .name]) | (unique | length) == length)) and
  (.secrets | all(.[]; . as $e | $e.readers | all(.[]; split("/")[0] as $r |
    if $e.level == "organization" then $e.repositories | index([$r]) != null else $e.repository == $r end))) and
  # Every repository that an organization secret is shared with has a reader of its own.
  (.secrets | all(.[]; . as $e | $e.level != "organization" or
    ($e.repositories - ($e.readers | map(split("/")[0])) | length) == 0)) and
  # A repository holds a name at one level only: a lower level would hide a higher one from its reader.
  ([.secrets[] | .store as $store | .name as $name | .level as $level |
    (.repositories // [.repository])[] | {store: $store, name: $name, repository: ., level: $level}] |
    group_by([.store, .name, .repository]) | all(.[]; (map(.level) | unique | length) == 1))
' "$work/declared.json" >/dev/null 2>&1; then
  abort "the declared file does not have the shape its header describes"
fi
declared_count="$(jq '.secrets | length' "$work/declared.json")"
if [[ "$validate_only" == true ]]; then
  echo "actions-secrets: the declared file is valid (${declared_count} secrets and variables)"
  finished=1
  exit 0
fi

# --- What exists ------------------------------------------------------------------
command -v gh >/dev/null || abort "required tool 'gh' not found"
[[ -n "${GH_TOKEN:-}" ]] || abort 'GH_TOKEN is required'
export GH_TOKEN
read_token="${READ_TOKEN:-$GH_TOKEN}"

# pages <path> <array field> <file>: every page as one array, proven complete by the total that each
# page reports. A refusal names the kind of listing and the HTTP status, never the path, which can hold
# a name that is not public. A variable's value never reaches a file.
pages() {
  local kind status answers=()
  gh api --method GET --paginate --slurp "$1" 2>"$work/pages.error" |
    jq -c -e -s --arg field "$2" 'if length == 1 and (.[0] | type == "array" and length > 0 and
      all(.[]; type == "object" and (.total_count | type == "number") and (.[$field] | type == "array")) and
      (map(.total_count) | unique | length == 1) and ([.[][$field][]] | length) == .[0].total_count and
      ([.[][$field][] | .name] | (unique | length) == length)) then [.[0][][$field][] | del(.value)] else false end' \
      >"$3" 2>/dev/null || answers=("${PIPESTATUS[@]}")
  if [[ "${answers[0]:-0}" != 0 ]]; then
    kind="$(sed -E 's|[?].*||; s|^(repos)/[^/]+/[^/]+|\1|; s|^(orgs)/[^/]+|\1|; s|environments/[^/]+|environments|; s|secrets/[^/]+|secrets|; s|variables/[^/]+|variables|' <<<"$1")"
    status="$(grep -oE 'HTTP [0-9]{3}' "$work/pages.error" | head -n 1 || true)"
    abort "a listing could not be read: $kind (${status:-no HTTP status})"
  fi
  [[ ${#answers[@]} == 0 ]] || abort 'a listing was incomplete'
}

if [[ "$names" == true ]]; then
  gh api --method GET --paginate --slurp "orgs/$owner/repos?type=all&per_page=100" >"$work/pages.json" 2>/dev/null ||
    abort 'the repository listing could not be read'
  jq '[.[][]]' "$work/pages.json" >"$work/repositories.json" || abort 'the repository listing could not be read'
else
  pages 'installation/repositories?per_page=100' repositories "$work/repositories.json"
fi
jq -e --arg owner "$owner" 'length > 0 and all(.[]; .owner.login == $owner and
  (.name | type == "string" and test("^[A-Za-z0-9._-]+$")) and (.archived | type == "boolean") and
  (.private | type == "boolean")) and (map(.name) | (unique | length) == length)' \
  "$work/repositories.json" >/dev/null 2>&1 || abort 'the repository listing is not usable'

# The listing must see every repository deploy/ declares, or it could miss a secret's repository
# too. That no repository exists outside deploy/ is the repository coverage check's proof.
shopt -s nullglob
manifests=("$manifest_dir"/*.yaml)
shopt -u nullglob
[[ ${#manifests[@]} -ge 10 ]] || abort 'the repository manifests do not declare enough repositories to check the listing'
yq -N 'select(.kind == "Repository") | .spec.forProvider.name' "${manifests[@]}" >"$work/declared-repositories" 2>/dev/null ||
  abort 'a repository manifest could not be read'
jq -e -R -s --slurpfile live "$work/repositories.json" 'split("\n") | map(select(. != "" and . != "null" and . != "---")) |
  length > 0 and (. - ($live[0] | map(.name)) | length) == 0' "$work/declared-repositories" >/dev/null 2>&1 ||
  abort 'the repository listing does not cover every declared repository'

# Where a store's names are listed. The last part is also the field that holds them.
names_path() {
  case "$1" in
  variables) echo actions/variables ;;
  *) echo "$1/secrets" ;;
  esac
}
: >"$work/live.jsonl"
# record <level> <store> <repository> <environment>: adds the names listed in $work/list.json.
record() {
  jq -c --arg level "$1" --arg store "$2" --arg repository "$3" --arg environment "$4" \
    'if all(.[]; .name | type == "string" and test("^[A-Z0-9_]+$")) then .[] else error end |
    {level: $level, store: $store, repository: $repository, environment: $environment, name: .name}' \
    "$work/list.json" >>"$work/live.jsonl" 2>/dev/null || abort 'a listing of names is not usable'
}

jq -r '.[] | select(.archived | not) | .name' "$work/repositories.json" >"$work/active"
while IFS= read -r repository; do
  for store in actions dependabot variables; do
    path="$(names_path "$store")"
    pages "repos/$owner/$repository/$path?per_page=30" "${path##*/}" "$work/list.json"
    record repository "$store" "$repository" ''
  done
  pages "repos/$owner/$repository/environments?per_page=100" environments "$work/environments.json"
  jq -e 'all(.[]; .name | type == "string" and test("^[^\t\n]+$"))' "$work/environments.json" >/dev/null 2>&1 ||
    abort 'an environment listing is not usable'
  jq -r '.[] | [(.name | @uri), .name] | join("\t")' "$work/environments.json" >"$work/environment-names" ||
    abort 'an environment listing could not be read'
  while IFS=$'\t' read -r encoded environment; do
    for store in actions variables; do
      path="$(names_path "$store")"
      pages "repos/$owner/$repository/environments/$encoded/${path##*/}?per_page=30" "${path##*/}" "$work/list.json"
      record environment "$store" "$repository" "$environment"
    done
  done <"$work/environment-names"
  if [[ "$names" == true ]]; then
    for store in actions variables; do
      path="$(names_path "$store")"
      pages "repos/$owner/$repository/actions/organization-${path##*/}?per_page=30" "${path##*/}" "$work/list.json"
      record organization "$store" '' ''
      jq -r '.[].name' "$work/list.json" | sed "s|^|$store $repository |" >>"$work/seen-by"
    done
  fi
done <"$work/active"

organization_stores=(actions dependabot variables)
incomplete=false
if [[ "$names" == true ]]; then
  organization_stores=()
  touch "$work/seen-by"
  jq -nR '[inputs | split(" ") | {store: .[0], repository: .[1], name: .[2]}] | group_by([.store, .name])[] |
    {store: .[0].store, name: .[0].name, repositories: (map(.repository) | sort)}' -c "$work/seen-by" >"$work/sharing.jsonl"
  if gh api --method GET "orgs/$owner/dependabot/secrets?per_page=100" >/dev/null 2>&1; then
    organization_stores=(dependabot)
  else
    incomplete=true
    echo "actions-secrets: organization Dependabot secrets were not listed; that needs an organization owner's token"
  fi
fi
for store in ${organization_stores[@]+"${organization_stores[@]}"}; do
  path="$(names_path "$store")"
  pages "orgs/$owner/$path?per_page=30" "${path##*/}" "$work/organization.json"
  cp "$work/organization.json" "$work/list.json"
  record organization "$store" '' ''
  jq -c '.[] | {name, visibility}' "$work/organization.json" >"$work/organization.jsonl"
  while IFS= read -r item; do
    name="$(jq -r .name <<<"$item")"
    case "$(jq -r .visibility <<<"$item")" in
    selected)
      pages "orgs/$owner/$path/$name/repositories?per_page=100" repositories "$work/shared.json"
      jq -c --arg store "$store" --arg name "$name" '{store: $store, name: $name, repositories: (map(.name) | sort)}' \
        "$work/shared.json" >>"$work/sharing.jsonl"
      ;;
    private)
      jq -c --arg store "$store" --arg name "$name" \
        '{store: $store, name: $name, repositories: (map(select(.private) | .name) | sort)}' \
        "$work/repositories.json" >>"$work/sharing.jsonl"
      ;;
    all)
      jq -c --arg store "$store" --arg name "$name" '{store: $store, name: $name, repositories: (map(.name) | sort)}' \
        "$work/repositories.json" >>"$work/sharing.jsonl"
      ;;
    *) abort 'a name at organization level has an unknown visibility' ;;
    esac
  done <"$work/organization.jsonl"
done

# --- Compare ------------------------------------------------------------------------
compared="$work/declared.json"
if [[ "$incomplete" == true ]]; then
  compared="$work/compared.json"
  jq 'del(.secrets[] | select(.level == "organization" and .store == "dependabot"))' \
    "$work/declared.json" >"$compared"
fi
jq -cS '.secrets[] | {
  key: {level, store, repository: (.repository // ""), environment: (.environment // ""), name},
  required: (.lifecycle != "temporary")
}' "$compared" >"$work/declared.entries"
jq -cS '.key' "$work/declared.entries" | sort -u >"$work/declared.keys"
jq -cS 'select(.required) | .key' "$work/declared.entries" | sort -u >"$work/required.keys"
jq -cS . "$work/live.jsonl" | sort -u >"$work/live.keys"
comm -13 "$work/declared.keys" "$work/live.keys" >"$work/undeclared"
comm -23 "$work/required.keys" "$work/live.keys" >"$work/missing"

: >"$work/unread"
jq -c '.secrets[] | .name as $name | (if .store == "variables" then "vars" else "secrets" end) as $context |
  (.environment // "") as $environment | .readers[] | {name: $name, reader: ., environment: $environment, context: $context}' \
  "$compared" >"$work/readers.jsonl"
while IFS= read -r item; do
  name="$(jq -r .name <<<"$item")"
  context="$(jq -r .context <<<"$item")"
  reader="$(jq -r .reader <<<"$item")"
  environment="$(jq -r .environment <<<"$item")"
  repository="${reader%%/*}"
  path="${reader#*/}"
  [[ "$(jq -r --arg name "$repository" '.[] | select(.name == $name) | "\(.archived) \(.private)"' "$work/repositories.json")" == 'false false' ]] || {
    echo "$item" >>"$work/unread"
    continue
  }
  copy="$work/reader-$(printf '%s' "$reader" | tr '/' '_')"
  if [[ ! -e "$copy" ]]; then
    if ! GH_TOKEN="$read_token" gh api "repos/$owner/$repository/contents/$path" \
      -H 'Accept: application/vnd.github.raw+json' >"$copy" 2>"$copy.error"; then
      grep -q 'HTTP 404' "$copy.error" || abort 'a reader could not be read'
      : >"$copy"
    fi
    if [[ "$path" == .github/workflows/* && -s "$copy" ]]; then
      if ! GH_TOKEN="$read_token" gh api "repos/$owner/$repository/actions/workflows/${path##*/}" --jq .state >"$copy.state" 2>"$copy.error"; then
        grep -q 'HTTP 404' "$copy.error" || abort "a reader's state could not be read"
        : >"$copy"
      elif [[ "$(<"$copy.state")" != active ]]; then
        : >"$copy"
      fi
    fi
  fi
  # Only an expression reads a name, never a comment or plain text. One in an environment is read by a
  # job that names the environment. A quoted name counts as an index (secrets['NAME']) only. The condition
  # of a job or a step is an expression without the braces. A job's own condition runs before the job has
  # its environment.
  : >"$work/expressions"
  if [[ -s "$copy" ]]; then
    yq -o=json -I=0 '.' "$copy" 2>/dev/null | jq -r --arg environment "$environment" '
      (if $environment == "" then . else
        [(.jobs // {})[] | select((.environment | if type == "object" then .name else . end | strings | ascii_downcase) ==
          ($environment | ascii_downcase))] end) |
      ((if $environment == "" then .jobs[]? | .if, .steps[]?.if else .[].steps[]?.if end) |
        strings | select(contains("${{") | not)),
      (.. | strings | match("\\$\\{\\{((?:[^\u0027}]|\u0027[^\u0027]*\u0027|\\}(?!\\}))*)\\}\\}"; "g").captures[0].string) |
      gsub("(?<context>secrets|vars)\\s*\\[\\s*\u0027(?<index>[A-Za-z0-9_]+)\u0027\\s*\\]"; "\(.context).\(.index)"; "i") |
      gsub("\u0027[^\u0027]*\u0027"; "") | gsub("\\s+"; "")' >"$work/expressions" 2>/dev/null ||
      abort 'a reader is not valid YAML'
  fi
  grep -Eiq "(^|[^a-z0-9_.-])${context}\\.${name}([^a-z0-9_-]|\$)" "$work/expressions" || echo "$item" >>"$work/unread"
done <"$work/readers.jsonl"

: >"$work/shared"
touch "$work/sharing.jsonl"
jq -c '.secrets[] | select(.level == "organization") | {store, name, repositories: (.repositories | sort)}' \
  "$compared" >"$work/declared-sharing.jsonl"
while IFS= read -r item; do
  jq -e -s --argjson want "$item" 'map(select(.store == $want.store and .name == $want.name)) |
    length == 0 or .[0].repositories == $want.repositories' "$work/sharing.jsonl" >/dev/null ||
    jq -c '{store, name}' <<<"$item" >>"$work/shared"
done <"$work/declared-sharing.jsonl"

total=0
for kind in undeclared missing unread shared; do
  count="$(wc -l <"$work/$kind" | tr -d ' ')"
  total=$((total + count))
  echo "actions-secrets: $kind $count"
  if [[ "$names" == true ]]; then
    sed 's/^/  /' "$work/$kind"
  fi
done
live_count="$(wc -l <"$work/live.keys" | tr -d ' ')"
active_count="$(wc -l <"$work/active" | tr -d ' ')"
finished=1
if [[ "$incomplete" == true ]]; then
  echo 'actions-secrets: UNKNOWN, the organization Dependabot secrets were not compared' >&2
  exit 2
fi
if ((total > 0)); then
  echo "actions-secrets: $total finding(s): $live_count live and $declared_count declared secrets and variables in $active_count active repositories" >&2
  exit 1
fi
echo "actions-secrets: the inventory and declared workflow readers match across $active_count active repositories ($live_count live secrets and variables)"
