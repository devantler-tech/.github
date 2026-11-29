#!/usr/bin/env bash
#
# Applies what .github/actions-secrets.yaml says about GitHub Actions secrets and variables
# (devantler-tech/monorepo ADR 0021), so that the maintainer does not do it by hand:
#
#   1. it deletes each name the file lists under `remove`;
#   2. it takes an organization secret or variable away from every repository its entry does not list.
#
# It never creates, reads or changes a value, never shares a name with one more repository, and acts on
# no name that the file does not list. It looks at everything first: one refusal and nothing changes.
#
# It refuses
#   - a file that check-actions-secrets.sh --validate refuses, such as one that removes a name it still
#     declares, or one from the platform's production environment;
#   - a name that a workflow or an action on a default branch may still read in a repository that would
#     lose it, or a repository that hands every secret to another workflow (`secrets: inherit`);
#   - narrowing a secret that GitHub shares by visibility, because that needs the value again;
#   - more than five changes in one run.
#
# Environment:
#   GH_TOKEN                   the token broker's actions-secrets-apply policy
#   ACTIONS_SECRETS_DECLARED   the declared file (default .github/actions-secrets.yaml)
#   ACTIONS_SECRETS_OWNER      the organization (default devantler-tech)
#   ACTIONS_SECRETS_MANIFESTS  the repository manifests (default deploy/repositories)
#
# Exit codes: 0 applied or nothing to do, 1 refused and nothing changed, 2 not completed.
set +x
set -euo pipefail
umask 077
export LC_ALL=C

[[ $# == 0 ]] || { echo 'usage: apply-actions-secrets.sh' >&2; exit 2; }
owner="${ACTIONS_SECRETS_OWNER:-devantler-tech}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
declared="${ACTIONS_SECRETS_DECLARED:-$root/.github/actions-secrets.yaml}"
manifest_dir="${ACTIONS_SECRETS_MANIFESTS:-$root/deploy/repositories}"
limit=5

work="$(mktemp -d)"
finished=0
cleanup() {
  local status=$?
  trap - EXIT
  rm -rf "$work"
  if [[ "$finished" != 1 ]]; then
    echo 'apply-actions-secrets: NOT COMPLETED' >&2
    status=2
  fi
  exit "$status"
}
trap cleanup EXIT
abort() {
  echo "apply-actions-secrets: $*" >&2
  exit 2
}
refusals=0
refuse() {
  echo "apply-actions-secrets: REFUSED, $*" >&2
  refusals=$((refusals + 1))
}
for tool in gh jq yq tar; do
  command -v "$tool" >/dev/null || abort "required tool '$tool' not found"
done
[[ -n "${GH_TOKEN:-}" ]] || abort 'GH_TOKEN is required'

ACTIONS_SECRETS_DECLARED="$declared" ACTIONS_SECRETS_OWNER="$owner" "${BASH:-bash}" "$root/scripts/check-actions-secrets.sh" --validate >/dev/null 2>&1 ||
  abort 'the declared file is not valid'
yq -o=json -I=0 '.' "$declared" >"$work/file.json"

# list <path> <array field> <file>: every page as one array, proven complete by the total of each page.
list() {
  gh api --method GET --paginate --slurp "$1" 2>/dev/null | jq -c -e --arg field "$2" '
    if length > 0 and all(.[]; (.total_count | type == "number") and (.[$field] | type == "array")) and
      ([.[][$field][]] | length) == .[0].total_count and ([.[][$field][] | .name] | (unique | length) == length)
    then [.[][$field][] | {id, name, private, archived, owner: .owner.login}] else false end' >"$3" 2>/dev/null ||
    abort 'a list of repositories could not be read'
}
list 'installation/repositories?per_page=100' repositories "$work/installed.json"
jq -e --arg owner "$owner" 'length > 0 and all(.[]; .owner == $owner and (.id | type == "number") and
  (.name | test("^[A-Za-z0-9._-]+$")) and (.archived | type == "boolean") and (.private | type == "boolean"))' \
  "$work/installed.json" >/dev/null 2>&1 || abort 'the list of repositories is not usable'
jq '[.[] | select(.archived | not)]' "$work/installed.json" >"$work/active.json"
# A list that misses a repository would miss its readers too.
shopt -s nullglob
manifests=("$manifest_dir"/*.yaml)
shopt -u nullglob
[[ ${#manifests[@]} -ge 10 ]] || abort 'the repository manifests do not declare enough repositories to check the list'
yq -N 'select(.kind == "Repository") | .spec.forProvider.name' "${manifests[@]}" >"$work/repositories" 2>/dev/null ||
  abort 'a repository manifest could not be read'
jq -e -R -s --slurpfile live "$work/installed.json" 'split("\n") | map(select(. != "" and . != "null" and . != "---")) |
  length > 0 and (. - ($live[0] | map(.name)) | length) == 0' "$work/repositories" >/dev/null 2>&1 ||
  abort 'the list of repositories does not cover every declared repository'

# holder <level> <store> <repository> <environment>: the path that holds the names. A variable is in the
# store `variables`.
holder() {
  local store="$2" leaf=secrets
  if [[ "$2" == variables ]]; then
    store=actions
    leaf=variables
  fi
  case "$1" in
  organization) echo "orgs/$owner/$store/$leaf" ;;
  repository) echo "repos/$owner/$3/$store/$leaf" ;;
  environment) echo "repos/$owner/$3/environments/$(jq -rn --arg name "$4" '$name | @uri')/$leaf" ;;
  esac
}
# exists <path>: whether the name is there. It prints nothing, because the answer can hold a value.
exists() {
  if gh api --method GET "$1" --silent 2>"$work/error"; then
    return 0
  fi
  grep -q 'HTTP 404' "$work/error" || abort 'a name could not be looked up'
  return 1
}
# reach <path> <file>: the repositories that an organization secret or variable reaches.
visibility=''
reach() {
  visibility="$(gh api --method GET "$1" --jq .visibility 2>/dev/null)" || abort 'a name could not be looked up'
  case "$visibility" in
  selected) list "$1/repositories?per_page=100" repositories "$2" ;;
  private) jq '[.[] | select(.private)]' "$work/active.json" >"$2" ;;
  all) cp "$work/active.json" "$2" ;;
  *) abort 'an organization name has an unknown visibility' ;;
  esac
}

mkdir "$work/source"
# source_of <repository>: its workflows and actions on the default branch, as one line of text.
source_of() {
  local tree="$work/source/$1"
  [[ ! -e "$tree.text" ]] || return 0
  if ! gh api --method GET "repos/$owner/$1/tarball" >"$tree.tgz" 2>/dev/null; then
    # A repository without a commit has no files. Anything else is a repository that cannot be read.
    if gh api --method GET "repos/$owner/$1/commits?per_page=1" --silent 2>"$work/error" || ! grep -q 'HTTP 409' "$work/error"; then
      abort 'a repository could not be read'
    fi
    : >"$tree.text"
    return 0
  fi
  mkdir "$tree"
  tar -xzf "$tree.tgz" -C "$tree" --strip-components 1 2>/dev/null || abort 'a repository could not be read'
  find "$tree" -type f \( -path "$tree/.github/*.yml" -o -path "$tree/.github/*.yaml" -o -name action.yml -o -name action.yaml \) -print0 |
    while IFS= read -r -d '' file; do
      cat "$file" || exit 1
      echo
    done | tr '\n\000' '  ' >"$tree.text" || abort 'a repository could not be read'
}
# finds <repository> <pattern>: whether its text matches. A search that fails is never a search without a match.
finds() {
  local status=0
  grep -Eaiq "$2" "$work/source/$1.text" || status=$?
  ((status < 2)) || abort 'a repository could not be searched'
  return "$status"
}
# readers <label> <context> <name> <repositories, one a line>: refuses when one of them may still read the
# name. This repository is always searched too, because its shared workflows run in the others. The log is
# public, so it never says which private repository reads a name.
readers() {
  local repository shown context="$2" start="(^|[^a-z0-9_-])$2[[:space:]]*" quote="[\"']"
  while IFS= read -r repository; do
    source_of "$repository"
    shown="$(jq -r --arg name "$repository" 'if any(.[]; .name == $name and (.private | not)) then $name else "a private repository" end' "$work/active.json")"
    if finds "$repository" "${start}(\\.|\\[[[:space:]]*${quote})[[:space:]]*$3([^a-z0-9_-]|\$)"; then
      refuse "$1 is still read in $shown"
    elif finds "$repository" "${start}(\\[[[:space:]]*[^\"'[:space:]]|\\.[[:space:]]*\\*)|\\([[:space:]]*${context}[[:space:]]*\\)"; then
      refuse "$1 may be read in $shown, which reads names that only a run knows"
    elif [[ "$context" == secrets ]] && finds "$repository" "secrets${quote}?[[:space:]]*:[[:space:]]*${quote}?inherit"; then
      refuse "$1 may be read through $shown, which hands every secret to another workflow"
    fi
  done < <(printf '%s\n' "$4" .github | sed '/^$/d' | sort -u)
}

# --- Look at everything -----------------------------------------------------------
: >"$work/plan"
changes=0
jq -r '.remove[] | [.level, .store // "variables", .repository // "", .environment // "", .name] | join("|")' \
  "$work/file.json" >"$work/remove"
while IFS='|' read -r level store repository environment name; do
  label="the $level name $name"
  path="$(holder "$level" "$store" "$repository" "$environment")/$name"
  if ! exists "$path"; then
    echo "apply-actions-secrets: $label is already gone"
    continue
  fi
  changes=$((changes + 1))
  context=secrets
  [[ "$store" != variables ]] || context=vars
  losing="$repository"
  if [[ "$level" == organization ]]; then
    reach "$path" "$work/reached.json"
    losing="$(jq -r '.[].name' "$work/reached.json")"
  fi
  readers "$label" "$context" "$name" "$losing"
  echo "delete|$path|$label" >>"$work/plan"
done <"$work/remove"

jq -c '(.secrets + (.variables | map(.store = "variables")))[] | select(.level == "organization") |
  {name, store, repositories}' "$work/file.json" >"$work/organization"
while IFS= read -r entry; do
  name="$(jq -r .name <<<"$entry")"
  store="$(jq -r .store <<<"$entry")"
  label="the organization name $name"
  path="$(holder organization "$store" '' '')/$name"
  exists "$path" || continue
  reach "$path" "$work/reached.json"
  losing="$(jq -r --argjson entry "$entry" 'map(.name) - $entry.repositories | .[]' "$work/reached.json")"
  [[ -n "$losing" ]] || continue
  changes=$((changes + 1))
  keep="$(jq -c --argjson entry "$entry" '[.[] | select(.name | IN($entry.repositories[])) | .id] | sort' "$work/reached.json")"
  if [[ "$keep" == '[]' ]]; then
    refuse "$label would reach no repository at all"
  elif [[ "$visibility" != selected && "$store" != variables ]]; then
    refuse "$label is shared by visibility, and narrowing a secret needs its value again"
  fi
  context=secrets
  [[ "$store" != variables ]] || context=vars
  readers "$label" "$context" "$name" "$losing"
  echo "narrow|$path|$label|$visibility|$keep" >>"$work/plan"
done <"$work/organization"

if ((changes > limit)); then
  refuse "$changes changes are more than the $limit that one run may make"
fi
if ((refusals > 0)); then
  finished=1
  echo 'apply-actions-secrets: nothing was changed' >&2
  exit 1
fi

# --- Apply, and read each change back ----------------------------------------------
while IFS='|' read -r action path label from keep; do
  case "$action" in
  delete)
    gh api --method DELETE "$path" --silent 2>/dev/null || abort "$label could not be deleted"
    ! exists "$path" || abort "$label is still there"
    echo "apply-actions-secrets: deleted $label"
    ;;
  narrow)
    if [[ "$from" == selected ]]; then
      jq -n --argjson ids "$keep" '{selected_repository_ids: $ids}' |
        gh api --method PUT "$path/repositories" --input - --silent 2>/dev/null || abort "$label could not be narrowed"
    else
      jq -n --argjson ids "$keep" '{visibility: "selected", selected_repository_ids: $ids}' |
        gh api --method PATCH "$path" --input - --silent 2>/dev/null || abort "$label could not be narrowed"
    fi
    reach "$path" "$work/reached.json"
    [[ "$visibility" == selected && "$(jq -c 'map(.id) | sort' "$work/reached.json")" == "$keep" ]] ||
      abort "$label is not shared as asked"
    echo "apply-actions-secrets: narrowed $label"
    ;;
  esac
done <"$work/plan"
finished=1
echo "apply-actions-secrets: $changes change(s) applied"
