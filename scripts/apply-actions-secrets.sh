#!/usr/bin/env bash
#
# Applies what .github/actions-secrets.yaml says about GitHub Actions secrets and variables
# (devantler-tech/monorepo ADR 0021), so that the maintainer does not do it by hand:
#
#   1. it deletes each name the file lists under `remove`;
#   2. it takes an organization secret or variable away from every repository its entry does not list.
#
# It never creates or changes a value, never shares a name with one more repository, and acts on no name
# that the file does not list. GitHub never returns a secret's value; a variable's value comes with its name
# and is dropped unread. It looks at everything first: one refusal and nothing changes.
#
# It refuses
#   - a file that check-actions-secrets.sh --validate refuses, such as one that removes a name it still
#     declares, or one from the platform's production environment;
#   - a file that is not the one on main, or that names a repository or environment in another way than
#     GitHub does: an old name, another case or a stray space can reach the same place;
#   - a name that a workflow or the Dependabot configuration of a repository that would lose it reads, or
#     may read: one that takes a whole context (toJSON(secrets), secrets[matrix.name]), or that hands every
#     secret to another workflow (`secrets: inherit`). For a variable, and for a name in an environment, it
#     follows the workflows that those call, at the version they call: a called workflow reads those without
#     being handed them. Composite actions are not searched, because they can read neither;
#   - narrowing a secret that GitHub shares by visibility, because that needs the value again;
#   - more than five changes in one run.
#
# It cannot see a reader on another branch, one that asks GitHub's API for a name, or one that lands while it
# runs. It stops at an environment of a private repository, which its token cannot list.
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
for tool in gh git jq yq; do
  command -v "$tool" >/dev/null || abort "required tool '$tool' not found"
done
[[ -n "${GH_TOKEN:-}" ]] || abort 'GH_TOKEN is required'

# --- The declared file -------------------------------------------------------------
ACTIONS_SECRETS_DECLARED="$declared" ACTIONS_SECRETS_OWNER="$owner" "${BASH:-bash}" "$root/scripts/check-actions-secrets.sh" --validate >/dev/null 2>&1 ||
  abort 'the declared file is not valid'
yq -o=json -I=0 '.' "$declared" >"$work/file.json" 2>/dev/null || abort 'the declared file is not valid'
# Only what main says now counts: a run can wait, or start long after its commit. Each write asks again.
is_current() {
  local current
  current="$(gh api --method GET "repos/$owner/.github/contents/.github/actions-secrets.yaml?ref=main" --jq .sha 2>/dev/null)" ||
    abort 'the file on main could not be read'
  [[ "$(git hash-object --no-filters "$declared")" == "$current" ]] || abort 'the declared file is not the one on main'
}
is_current

# list <path> <array field> <file>: every page as one array, proven complete by the total of each page.
list() {
  gh api --method GET --paginate --slurp "$1" 2>/dev/null | jq -c -e --arg field "$2" '
    if length > 0 and all(.[]; (.total_count | type == "number") and (.[$field] | type == "array")) and
      ([.[][$field][]] | length) == .[0].total_count and ([.[][$field][] | .name] | (unique | length) == length)
    then [.[][$field][] | {id, name, private, archived, owner: .owner.login}] else false end' >"$3" 2>/dev/null ||
    abort "a list of $2 could not be read"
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
# GitHub also answers to a repository's former names and to any case.
jq -e --slurpfile active "$work/active.json" '([.secrets[], .variables[], .remove[]] | map(.repository, .repositories[]?) |
  map(select(. != null)) | unique) - ($active[0] | map(.name)) | length == 0' "$work/file.json" >/dev/null 2>&1 ||
  abort 'the declared file names a repository that has another name'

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

# --- Who reads a name --------------------------------------------------------------
mkdir "$work/source"
# read_workflow <file> <names file> <calls file>: adds what it reads and the workflows it calls.
read_workflow() {
  # JSON keeps one of two equal keys, a merge key hides what it merges, and a key that is an alias is equal to
  # another one unseen.
  yq '[... | select((kind == "map" and (keys | length) != (keys | unique | length)) or
    (is_key and (kind != "scalar" or tag == "!!merge" or . == "<<")))] | length' "$1" 2>/dev/null | sort -u >"$work/ambiguous" ||
    abort 'a workflow could not be read'
  [[ "$(<"$work/ambiguous")" == 0 ]] || abort 'a workflow has a key that hides another one'
  yq -o=json -I=0 'explode(.)' "$1" >"$work/workflow.json" 2>/dev/null || abort 'a workflow could not be read'
  [[ -s "$work/workflow.json" ]] || abort 'a workflow could not be read'
  jq -r -f "$root/scripts/actions-secrets-reads.jq" "$work/workflow.json" >>"$2" 2>/dev/null || abort 'a workflow could not be read'
  jq -r 'objects | .jobs | objects | .[] | objects | .uses | strings' "$work/workflow.json" >>"$3" 2>/dev/null ||
    abort 'a workflow could not be read'
}
# shellcheck disable=SC2016 # a GraphQL query
files_query='query($owner: String!, $name: String!) { repository(owner: $owner, name: $name) { databaseId isEmpty
  defaultBranchRef { target { oid } }
  workflows: object(expression: "HEAD:.github/workflows") { ...files }
  configuration: object(expression: "HEAD:.github") { ...files } } }
  fragment files on Tree { entries { name type mode object { ... on Blob { isBinary isTruncated text } } } }'
# source_of <repository> <id>: reads its workflows and Dependabot configuration on the default branch, once.
source_of() {
  local folder="$work/source/$2" count index=0
  [[ ! -e "$folder" ]] || return 0
  mkdir "$folder" "$folder/files"
  : >"$folder/names"
  : >"$folder/calls"
  gh api graphql -f owner="$owner" -f name="$1" -f query="$files_query" 2>/dev/null |
    jq -c -e --argjson id "$2" '.data.repository |
      if .databaseId == $id and .isEmpty == true then []
      elif .databaseId == $id and .isEmpty == false and (.defaultBranchRef.target.oid | type == "string") then
        [(.workflows.entries // [] | .[] | select(.name | test("\\.ya?ml$"; "i"))),
         (.configuration.entries // [] | .[] | select(.name | test("^dependabot\\.ya?ml$"; "i")))] |
        if all(.[]; .type == "blob" and (.mode | IN(33188, 33261)) and .object.isBinary == false and
          .object.isTruncated == false and (.object.text | type == "string")) then map(.object.text) else false end
      else false end' >"$folder/texts.json" 2>/dev/null || abort 'a repository could not be read'
  count="$(jq length "$folder/texts.json")"
  while ((index < count)); do
    jq -j --argjson index "$index" '.[$index]' "$folder/texts.json" >"$folder/files/$index"
    read_workflow "$folder/files/$index" "$folder/names" "$folder/calls"
    index=$((index + 1))
  done
}
# calls_of <id>: adds what the workflows that a repository calls read, at the version it calls, and so on.
calls_of() {
  local folder="$work/source/$1" queue=() at=0 call other known repository path ref local_path
  local remote='^([A-Za-z0-9._-]+/[A-Za-z0-9._-]+)/(\.github/workflows/[A-Za-z0-9._-]+\.ya?ml)@([^[:space:]|]+)$'
  local same='^(\.|\$)/(\.github/workflows/[A-Za-z0-9._-]+\.ya?ml)$'
  [[ ! -e "$folder/called" ]] || return 0
  : >"$folder/called"
  while IFS= read -r call; do
    if [[ "$call" =~ $remote ]]; then
      queue+=("${BASH_REMATCH[1]}|${BASH_REMATCH[2]}|${BASH_REMATCH[3]}")
    elif [[ ! "$call" =~ $same ]]; then
      abort 'a workflow calls another one in an unknown way'
    fi
  done <"$folder/calls"
  while ((at < ${#queue[@]})); do
    call="${queue[$at]}"
    at=$((at + 1))
    # Each version of a workflow is read once, whoever calls it.
    local_path="$work/source/call-$(printf '%s' "$call" | git hash-object --stdin)"
    IFS='|' read -r repository path ref <<<"$call"
    if [[ ! -e "$local_path" ]]; then
      gh api --method GET "repos/$repository/contents/$path?ref=$(jq -rn --arg ref "$ref" '$ref | @uri')" \
        -H 'Accept: application/vnd.github.raw+json' >"$local_path.yaml" 2>/dev/null || abort 'a called workflow could not be read'
      : >"$local_path.names"
      : >"$local_path.calls"
      read_workflow "$local_path.yaml" "$local_path.names" "$local_path.calls"
      : >"$local_path"
    fi
    cat "$local_path.names" >>"$folder/called"
    while IFS= read -r call; do
      if [[ "$call" =~ $remote ]]; then
        call="${BASH_REMATCH[1]}|${BASH_REMATCH[2]}|${BASH_REMATCH[3]}"
      elif [[ "$call" =~ $same ]]; then
        call="$repository|${BASH_REMATCH[2]}|$ref"
      else
        abort 'a workflow calls another one in an unknown way'
      fi
      known=false
      for other in "${queue[@]}"; do
        [[ "$other" != "$call" ]] || known=true
      done
      [[ "$known" == true ]] || queue+=("$call")
    done <"$local_path.calls"
  done
}
# has <line> <file>...: whether one of the files has the line. A search that fails is never one without a match.
has() {
  local status=0
  grep -Fxq -- "$1" "${@:2}" || status=$?
  ((status < 2)) || abort 'a repository could not be searched'
  return "$status"
}
# readers <label> <context> <name> <file of repositories, one a line> <level>: refuses when one of them may
# read the name. This repository is always searched too, because rulesets run its workflows in the others. The
# log is public, so it never says which private repository reads a name.
readers() {
  local repository id shown files
  printf '%s\n' .github | sort -u - "$4" >"$work/searched" || abort 'a list of repositories could not be read'
  while IFS= read -r repository; do
    id="$(jq -e --arg name "$repository" '.[] | select(.name == $name) | .id' "$work/installed.json")" || abort 'a repository is not listed'
    shown="$(jq -r --arg name "$repository" 'if any(.[]; .name == $name and (.private | not)) then $name else "a private repository" end' "$work/installed.json")"
    source_of "$repository" "$id"
    files=("$work/source/$id/names")
    if [[ "$2" == vars || "$5" == environment ]]; then
      calls_of "$id"
      files+=("$work/source/$id/called")
    fi
    if has "$2 $3" "${files[@]}"; then
      refuse "$1 is still read in $shown"
    elif has "$2 *" "${files[@]}"; then
      refuse "$1 may be read in $shown, which reads names that only a run knows"
    elif [[ "$2" == secrets ]] && has inherit "${files[@]}"; then
      refuse "$1 may be read through $shown, which hands every secret to another workflow"
    fi
  done <"$work/searched"
}

# --- Look at everything --------------------------------------------------------------
: >"$work/plan"
changes=0
jq -r '.remove[] | [.level, .store // "variables", .repository // "", .environment // "", .name] | join("|")' \
  "$work/file.json" >"$work/remove"
while IFS='|' read -r level store repository environment name; do
  label="the $level name $name"
  if [[ "$level" == environment ]]; then
    list "repos/$owner/$repository/environments?per_page=100" environments "$work/environments.json"
    jq -e --arg name "$environment" 'any(.[]; .name == $name)' "$work/environments.json" >/dev/null ||
      abort 'the declared file names an environment that has another name or does not exist'
  fi
  path="$(holder "$level" "$store" "$repository" "$environment")/$name"
  if ! exists "$path"; then
    echo "apply-actions-secrets: $label is already gone"
    continue
  fi
  changes=$((changes + 1))
  context=secrets
  [[ "$store" != variables ]] || context=vars
  if [[ "$level" == organization ]]; then
    reach "$path" "$work/reached.json"
    jq -r '.[].name' "$work/reached.json" >"$work/losing"
  else
    printf '%s\n' "$repository" >"$work/losing"
  fi
  readers "$label" "$context" "$name" "$work/losing" "$level"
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
  jq -r --argjson entry "$entry" 'map(.name) - $entry.repositories | .[]' "$work/reached.json" >"$work/losing"
  [[ -s "$work/losing" ]] || continue
  changes=$((changes + 1))
  keep="$(jq -c --argjson entry "$entry" '[.[] | select(.name | IN($entry.repositories[])) | .id] | sort' "$work/reached.json")"
  if [[ "$keep" == '[]' ]]; then
    refuse "$label would reach no repository at all"
  elif [[ "$visibility" != selected && "$store" != variables ]]; then
    refuse "$label is shared by visibility, and narrowing a secret needs its value again"
  fi
  context=secrets
  [[ "$store" != variables ]] || context=vars
  readers "$label" "$context" "$name" "$work/losing" organization
  lose="$(jq -r --argjson entry "$entry" 'map(select(.name | IN($entry.repositories[]) | not) | .id) | join(" ")' "$work/reached.json")"
  echo "narrow|$path|$label|$visibility|$keep|$lose" >>"$work/plan"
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
while IFS='|' read -r action path label from keep lose; do
  is_current
  case "$action" in
  delete)
    gh api --method DELETE "$path" --silent 2>/dev/null || abort "$label could not be deleted"
    ! exists "$path" || abort "$label is still there"
    echo "apply-actions-secrets: deleted $label"
    ;;
  narrow)
    if [[ "$from" == selected ]]; then
      # One repository at a time: a list written back could share the name again with one taken off meanwhile.
      for id in $lose; do
        is_current
        gh api --method DELETE "$path/repositories/$id" --silent 2>/dev/null || abort "$label could not be narrowed"
      done
    else
      # Writing the list can only take away while the name is still shared as widely as the run saw it.
      [[ "$(gh api --method GET "$path" --jq .visibility 2>/dev/null)" == "$from" ]] || abort "$label changed while the run looked"
      jq -n --argjson ids "$keep" '{visibility: "selected", selected_repository_ids: $ids}' |
        gh api --method PATCH "$path" --input - --silent 2>/dev/null || abort "$label could not be narrowed"
    fi
    reach "$path" "$work/reached.json"
    if [[ "$visibility" != selected ]] || ! jq -e --argjson keep "$keep" '(map(.id) - $keep | length) == 0' "$work/reached.json" >/dev/null; then
      abort "$label is not shared as asked"
    fi
    echo "apply-actions-secrets: narrowed $label"
    ;;
  esac
done <"$work/plan"
finished=1
echo "apply-actions-secrets: $changes change(s) applied"
