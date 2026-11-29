#!/usr/bin/env bash
#
# Compares the GitHub Actions secrets that exist with the ones this repository declares in
# .github/actions-secrets.yaml (devantler-tech/monorepo ADR 0021). Names only: GitHub's API never
# returns a secret's value, and this never creates, changes or deletes one.
#
# Usage:
#   check-actions-secrets.sh              compare; print counts only (the scheduled workflow)
#   check-actions-secrets.sh --names      compare and print the names; run it locally, never in CI,
#                                         with a maintainer's login (`GH_TOKEN="$(gh auth token)"`).
#                                         It lists organization secrets through the repositories
#                                         that see them, and organization Dependabot secrets only
#                                         with an organization owner's token: without one it never
#                                         reports a match (exit 2).
#   check-actions-secrets.sh --validate   check the declared file's shape only; reads no API
#
# A finding is one of:
#   undeclared  a secret exists that the file does not declare
#   missing     the file declares a secret that does not exist
#   unread      a listed reader is gone, is a disabled workflow, or no longer reads the name
#   shared      an organization secret reaches other repositories than the file lists
#
# Environment:
#   GH_TOKEN                   lists repositories and secret names (the token broker's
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
ambiguous="$(yq '[.. | select((anchor != "") or (kind == "alias") or
  (tag == "!!map" and ((keys | length) != (keys | unique | length) or (keys | contains(["<<"])))))] | length' "$declared" 2>/dev/null)" ||
  abort 'the declared file is not valid YAML'
[[ "$ambiguous" == 0 ]] || abort 'the declared file uses anchors, aliases, merge keys or duplicate keys'
yq -o=json -I=0 '.' "$declared" >"$work/declared.json" 2>/dev/null || abort 'the declared file is not valid YAML'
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
    (.store | IN("actions", "dependabot")) and
    if .level == "organization" then
      keys == ["level", "name", "readers", "replace", "repositories", "store", "why"] and
      (.repositories | type == "array" and length > 1 and all(.[]; repo) and (unique | length) == length)
      or (keys == ["level", "name", "one_repository", "readers", "replace", "repositories", "store", "why"] and
        (.one_repository | text) and (.repositories | type == "array" and length == 1 and all(.[]; repo)))
    elif .level == "repository" then
      keys == ["level", "name", "readers", "replace", "repository", "store", "why"] and (.repository | repo)
    elif .level == "environment" then
      keys == ["environment", "level", "name", "readers", "replace", "repository", "store", "why"] and
      (.repository | repo) and .store == "actions" and
      (.environment | type == "string" and test("^[A-Za-z0-9._ -]+$"))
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
  echo "actions-secrets: the declared file is valid (${declared_count} secrets)"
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
# a name that is not public.
pages() {
  if ! gh api --method GET --paginate --slurp "$1" >"$work/pages.json" 2>"$work/pages.error"; then
    local kind status
    kind="$(sed -E 's|[?].*||; s|^(repos)/[^/]+/[^/]+|\1|; s|^(orgs)/[^/]+|\1|; s|environments/[^/]+|environments|; s|secrets/[^/]+|secrets|' <<<"$1")"
    status="$(grep -oE 'HTTP [0-9]{3}' "$work/pages.error" | head -n 1 || true)"
    abort "a listing could not be read: $kind (${status:-no HTTP status})"
  fi
  jq -e -s --arg field "$2" 'length == 1 and (.[0] | type == "array" and length > 0 and
    all(.[]; type == "object" and (.total_count | type == "number") and (.[$field] | type == "array")) and
    (map(.total_count) | unique | length == 1) and ([.[][$field][]] | length) == .[0].total_count and
    ([.[][$field][] | .name] | (unique | length) == length))' \
    "$work/pages.json" >/dev/null 2>&1 || abort 'a listing was incomplete'
  jq --arg field "$2" '[.[][$field][]]' "$work/pages.json" >"$3" || abort 'a listing could not be read'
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
for manifest in "${manifests[@]}"; do
  repository="$(yq -N 'select(.kind == "Repository") | .spec.forProvider.name' "$manifest" 2>/dev/null)" ||
    abort 'a repository manifest could not be read'
  [[ -n "$repository" && "$repository" != null ]] || continue
  jq -e --arg name "$repository" 'any(.[]; .name == $name)' "$work/repositories.json" >/dev/null ||
    abort 'the repository listing does not cover every declared repository'
done

: >"$work/live.jsonl"
# record <level> <store> <repository> <environment>: adds the secrets listed in $work/list.json.
record() {
  jq -e 'all(.[]; .name | type == "string" and test("^[A-Z0-9_]+$"))' "$work/list.json" >/dev/null 2>&1 ||
    abort 'a secret listing is not usable'
  jq -c --arg level "$1" --arg store "$2" --arg repository "$3" --arg environment "$4" \
    '.[] | {level: $level, store: $store, repository: $repository, environment: $environment, name: .name}' \
    "$work/list.json" >>"$work/live.jsonl" || abort 'a secret listing could not be read'
}

jq -r '.[] | select(.archived | not) | .name' "$work/repositories.json" >"$work/active"
while IFS= read -r repository; do
  for store in actions dependabot; do
    pages "repos/$owner/$repository/$store/secrets?per_page=100" secrets "$work/list.json"
    record repository "$store" "$repository" ''
  done
  pages "repos/$owner/$repository/environments?per_page=100" environments "$work/environments.json"
  jq -e 'all(.[]; .name | type == "string" and test("^[^\t\n]+$"))' "$work/environments.json" >/dev/null 2>&1 ||
    abort 'an environment listing is not usable'
  jq -r '.[] | [(.name | @uri), .name] | join("\t")' "$work/environments.json" >"$work/environment-names" ||
    abort 'an environment listing could not be read'
  while IFS=$'\t' read -r encoded environment; do
    pages "repos/$owner/$repository/environments/$encoded/secrets?per_page=100" secrets "$work/list.json"
    record environment actions "$repository" "$environment"
  done <"$work/environment-names"
  if [[ "$names" == true ]]; then
    pages "repos/$owner/$repository/actions/organization-secrets?per_page=100" secrets "$work/list.json"
    record organization actions '' ''
    jq -r '.[].name' "$work/list.json" | sed "s|^|$repository |" >>"$work/seen-by"
  fi
done <"$work/active"

organization_stores=(actions dependabot)
incomplete=false
if [[ "$names" == true ]]; then
  organization_stores=()
  touch "$work/seen-by"
  jq -nR '[inputs | split(" ") | {repository: .[0], name: .[1]}] | group_by(.name)[] |
    {store: "actions", name: .[0].name, repositories: (map(.repository) | sort)}' -c "$work/seen-by" >"$work/sharing.jsonl"
  if gh api --method GET "orgs/$owner/dependabot/secrets?per_page=100" >/dev/null 2>&1; then
    organization_stores=(dependabot)
  else
    incomplete=true
    echo "actions-secrets: organization Dependabot secrets were not listed; that needs an organization owner's token"
  fi
fi
for store in ${organization_stores[@]+"${organization_stores[@]}"}; do
  pages "orgs/$owner/$store/secrets?per_page=100" secrets "$work/organization.json"
  cp "$work/organization.json" "$work/list.json"
  record organization "$store" '' ''
  jq -c '.[] | {name, visibility}' "$work/organization.json" >"$work/organization.jsonl"
  while IFS= read -r secret; do
    name="$(jq -r .name <<<"$secret")"
    case "$(jq -r .visibility <<<"$secret")" in
    selected)
      pages "orgs/$owner/$store/secrets/$name/repositories?per_page=100" repositories "$work/shared.json"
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
    *) abort 'an organization secret has an unknown visibility' ;;
    esac
  done <"$work/organization.jsonl"
done

# --- Compare ------------------------------------------------------------------------
jq -c '.secrets[] | {level, store, repository: (.repository // ""), environment: (.environment // ""), name}' \
  "$work/declared.json" | sort -u >"$work/declared.keys"
jq -cS . "$work/live.jsonl" | sort -u >"$work/live.keys"
jq -cS . "$work/declared.keys" | sort -u >"$work/declared.sorted"
comm -13 "$work/declared.sorted" "$work/live.keys" >"$work/undeclared"
comm -23 "$work/declared.sorted" "$work/live.keys" >"$work/missing"

: >"$work/unread"
jq -c '.secrets[] | .name as $name | (.environment // "") as $environment | .readers[] | {name: $name, reader: ., environment: $environment}' "$work/declared.json" >"$work/readers.jsonl"
while IFS= read -r item; do
  name="$(jq -r .name <<<"$item")"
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
  # Only an expression reads a secret, never a comment or plain text. An environment secret is read by
  # a job that names the environment. A quoted name counts as an index (secrets['NAME']) only.
  : >"$work/expressions"
  if [[ -s "$copy" ]]; then
    yq -o=json -I=0 '.' "$copy" 2>/dev/null | jq -r --arg environment "$environment" '
      (if $environment == "" then . else
        [(.jobs // {})[] | select((.environment | if type == "object" then .name else . end | strings | ascii_downcase) ==
          ($environment | ascii_downcase))] end) |
      .. | strings | match("\\$\\{\\{((?:[^\u0027}]|\u0027[^\u0027]*\u0027|\\}(?!\\}))*)\\}\\}"; "g").captures[0].string |
      gsub("secrets\\s*\\[\\s*\u0027(?<index>[A-Za-z0-9_]+)\u0027\\s*\\]"; "secrets.\(.index)"; "i") |
      gsub("\u0027[^\u0027]*\u0027"; "") | gsub("\\s+"; "")' >"$work/expressions" 2>/dev/null ||
      abort 'a reader is not valid YAML'
  fi
  grep -Eiq "(^|[^a-z0-9_.-])secrets\\.${name}([^a-z0-9_-]|\$)" "$work/expressions" || echo "$item" >>"$work/unread"
done <"$work/readers.jsonl"

: >"$work/shared"
touch "$work/sharing.jsonl"
jq -c '.secrets[] | select(.level == "organization") | {store, name, repositories: (.repositories | sort)}' \
  "$work/declared.json" >"$work/declared-sharing.jsonl"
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
if ((total > 0)); then
  echo "actions-secrets: $total finding(s): $live_count live and $declared_count declared secrets in $active_count active repositories" >&2
  exit 1
fi
if [[ "$incomplete" == true ]]; then
  echo 'actions-secrets: UNKNOWN, the organization Dependabot secrets were not compared' >&2
  exit 2
fi
echo "actions-secrets: all $live_count secrets in $active_count active repositories are declared, exist and are read"
