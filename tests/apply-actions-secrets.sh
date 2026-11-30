#!/usr/bin/env bash
# shellcheck disable=SC2016 # the expressions and jq programs are data
# Runs the real apply script against an offline stand-in for GitHub's API that keeps state: it deletes and
# narrows exactly what the declared file says, refuses everything its header says it refuses without one
# write, and stops at anything it cannot read. Also pins the workflow and the broker policy behind it.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fail() {
  echo "FAIL: $*" >&2
  exit 1
}
cases=0
mkdir -p "$work/bin"
cat >"$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
[[ "$1" == api && "$GH_TOKEN" == fixture ]] || exit 81
shift
method=''
silent=false
input=false
path=''
ref=''
name=''
while (($# > 0)); do
  case "$1" in
  --method) method="$2" && shift 2 ;;
  --jq) [[ "$2" == .visibility || "$2" == .sha ]] || exit 82; shift 2 ;;
  --input) [[ "$2" == - ]] && input=true || exit 83; shift 2 ;;
  -H) shift 2 ;;
  -f) [[ "$2" != name=* ]] || name="${2#name=}"; shift 2 ;;
  --paginate | --slurp) shift ;;
  --silent) silent=true && shift ;;
  *) path="${1%%\?*}" && ref="${1#*\?ref=}" && shift ;;
  esac
done
tilde='~'
file="$FIXTURES/api/${path//\//$tilde}"
refuse() { echo "gh: LEAKED_NAME ($1)" >&2; exit 1; }
[[ ! -e "$file.fail" ]] || refuse 'HTTP 403'
if [[ "$path" != graphql && "$method" != GET ]]; then
  echo "$method $path" >>"$FIXTURES/writes"
  if [[ -e "$FIXTURES/ignore-writes" ]]; then
    [[ "$input" == false ]] || cat >/dev/null
    exit 0
  fi
fi
case "$method $path" in
' graphql')
  tree="$FIXTURES/tree/$name"
  [[ ! -e "$tree.fail" ]] || refuse 'HTTP 502'
  if [[ -e "$tree.answer" ]]; then cat "$tree.answer" && exit 0; fi
  # entries <folder>: what GitHub answers for one folder of the default branch.
  entries() {
    [[ -d "$1" ]] || { echo null && return 0; }
    local entry
    for entry in "$1"/*; do
      if [[ -f "$entry" ]]; then
        jq -n --arg name "${entry##*/}" --rawfile text "$entry" '{name: $name, type: "blob", mode: 33188, object: {isBinary: false, isTruncated: false, text: $text}}'
      else
        jq -n --arg name "${entry##*/}" '{name: $name, type: "tree", mode: 16384, object: {}}'
      fi
    done | jq -s '{entries: .}'
  }
  id="$(jq --arg name "$name" '.[0].repositories[] | select(.name == $name) | .id' "$FIXTURES/api/installation~repositories")"
  if [[ -e "$tree" ]]; then
    jq -n --argjson id "$id" --argjson workflows "$(entries "$tree/.github/workflows")" --argjson configuration "$(entries "$tree/.github")" \
      '{data: {repository: {databaseId: $id, isEmpty: false, defaultBranchRef: {target: {oid: "a"}}, workflows: $workflows, configuration: $configuration}}}'
  else
    jq -n --argjson id "$id" '{data: {repository: {databaseId: $id, isEmpty: true, defaultBranchRef: null, workflows: null, configuration: null}}}'
  fi
  ;;
'GET repos/devantler-tech/.github/contents/.github/actions-secrets.yaml')
  [[ "$ref" == main ]] || refuse 'HTTP 404'
  if [[ -e "$FIXTURES/other-main" ]]; then echo 0; else git hash-object --no-filters "$ACTIONS_SECRETS_DECLARED"; fi
  # The file changes on main once the run has looked at it.
  if [[ -e "$FIXTURES/moving-main" ]]; then touch "$FIXTURES/other-main"; fi
  ;;
'GET repos/'*/contents/*)
  [[ -e "$FIXTURES/called/${path//\//$tilde}@$ref" ]] || refuse 'HTTP 404'
  cat "$FIXTURES/called/${path//\//$tilde}@$ref"
  ;;
'GET '*)
  [[ -e "$file" ]] || refuse 'HTTP 404'
  if [[ "$silent" == false ]]; then
    case "$(jq -r type "$file")" in
    object)
      jq -r .visibility "$file"
      # Somebody narrows the name once the run has looked at it.
      if [[ -e "$FIXTURES/narrowed-meanwhile" ]]; then
        jq '.visibility = "selected"' "$file" >"$file.new" && mv "$file.new" "$file"
      fi
      ;;
    *) cat "$file" ;;
    esac
  fi
  ;;
'DELETE orgs/'*/repositories/*)
  id="${path##*/}"
  jq -e --argjson id "$id" 'any(.[].repositories[]; .id == $id)' "${file%~*}" >/dev/null || refuse 'HTTP 404'
  jq --argjson id "$id" '[.[].repositories[] | select(.id != $id)] | [{total_count: length, repositories: .}]' "${file%~*}" >"$file.new"
  mv "$file.new" "${file%~*}"
  # The file changes on main after the first repository was taken off.
  if [[ -e "$FIXTURES/moving-after-write" ]]; then touch "$FIXTURES/other-main"; fi
  ;;
'DELETE '*)
  [[ -e "$file" ]] || refuse 'HTTP 404'
  rm "$file"
  ;;
'PATCH orgs/'*)
  jq -c . >"$FIXTURES/body"
  jq -e 'keys == ["selected_repository_ids", "visibility"] and .visibility == "selected"' "$FIXTURES/body" >/dev/null || refuse 'HTTP 422'
  jq -c . "$FIXTURES/body" >>"$FIXTURES/writes"
  target="$file"
  jq '.visibility = "selected"' "$target" >"$target.new" && mv "$target.new" "$target"
  jq -s '.[0].selected_repository_ids as $ids | [.[1][0].repositories[] | select(.id | IN($ids[]))] |
    [{total_count: length, repositories: .}]' "$FIXTURES/body" "$FIXTURES/api/installation~repositories" >"$target~repositories"
  ;;
*) exit 84 ;;
esac
STUB
# A search that breaks must never look like a search that found nothing.
cat >"$work/bin/grep" <<'STUB'
#!/usr/bin/env bash
[[ "$1" != -Fxq || ! -e "$FIXTURES/broken-search" ]] || exit 2
exec /usr/bin/grep "$@"
STUB
# Neither must a decoder that says nothing.
cat >"$work/bin/yq" <<'STUB'
#!/usr/bin/env bash
[[ "$*" != *'explode(.)'* || ! -e "$FIXTURES/silent-decoder" ]] || exit 0
PATH="${PATH#*:}" exec yq "$@"
STUB
chmod +x "$work/bin/gh" "$work/bin/grep" "$work/bin/yq"
put() { local tilde='~'; cat >"$work/api/${1//\//$tilde}"; }
file_of() { local tilde='~'; printf '%s/%s' "$work/api" "${1//\//$tilde}"; }
repositories=(.github cloudflare fleet-gitops homebrew-tap khoist ksail monorepo platform unifi wedding-app)
# shares <path> <repository>...: the repositories an organization name is shared with.
shares() {
  jq '[.[0].repositories[] | select(.name | IN($ARGS.positional[]))] | [{total_count: length, repositories: .}]' \
    "$work/api/installation~repositories" --args "${@:2}" | put "$1/repositories"
}
# workflow <repository> <text>: a workflow on that repository's default branch.
workflow() {
  mkdir -p "$work/tree/$1/.github/workflows"
  printf '%s\n' "$2" >"$work/tree/$1/.github/workflows/case.yaml"
}
# called <owner>/<repository> <workflow> <version> <text>: a workflow at a version that another one calls.
called() {
  local tilde='~' path="repos/$1/contents/.github/workflows/$2"
  printf '%s\n' "$4" >"$work/called/${path//\//$tilde}@$3"
}
mkdir -p "$work/api" "$work/tree" "$work/called" "$work/manifests"
printf '%s\n' "${repositories[@]}" | jq -R . | jq -s '[to_entries[] | {id: (.key + 100), name: .value, owner: {login: "devantler-tech"},
  archived: false, private: (.value == "fleet-gitops")}] + [{id: 99, name: "archived-fixture", owner: {login: "devantler-tech"},
  archived: true, private: false}] | [{total_count: length, repositories: .}]' | put installation/repositories
for repository in "${repositories[@]}"; do
  workflow "$repository" 'name: nothing'
  printf '%s\n' 'kind: Repository' 'spec:' '  forProvider:' "    name: $repository" >"$work/manifests/$repository.yaml"
done
mv "$work/manifests/.github.yaml" "$work/manifests/dot-github.yaml"
# One leftover of each kind, and two entries at organization level that stay.
for path in repos/devantler-tech/unifi/actions/secrets/OLD_REPOSITORY repos/devantler-tech/unifi/dependabot/secrets/OLD_DEPENDABOT \
  repos/devantler-tech/unifi/actions/variables/OLD_VARIABLE repos/devantler-tech/khoist/environments/pre%20view/secrets/OLD_ENVIRONMENT; do
  echo '{"value": "LEAKED_VALUE"}' | put "$path"
done
jq -n '[{total_count: 2, environments: [{name: "pre view"}, {name: "pages"}]}]' | put repos/devantler-tech/khoist/environments
echo '{"visibility": "selected"}' | put orgs/devantler-tech/actions/secrets/OLD_SHARED
shares orgs/devantler-tech/actions/secrets/OLD_SHARED ksail cloudflare
echo '{"visibility": "selected"}' | put orgs/devantler-tech/actions/secrets/KEPT_TOKEN
shares orgs/devantler-tech/actions/secrets/KEPT_TOKEN ksail platform
echo '{"visibility": "all", "value": "LEAKED_VALUE"}' | put orgs/devantler-tech/actions/variables/KEPT_USER
shares orgs/devantler-tech/actions/variables/KEPT_USER
cat >"$work/declared.yaml" <<'YAML'
secrets:
  - name: KEPT_TOKEN
    level: organization
    store: actions
    repositories: [ksail, platform]
    readers: [ksail/.github/workflows/case.yaml, platform/.github/workflows/case.yaml]
    why: Two repositories publish with it.
    replace: Create a new one.
variables:
  - name: KEPT_USER
    level: organization
    repositories: [ksail, platform]
    readers: [ksail/.github/workflows/case.yaml, platform/.github/workflows/case.yaml]
    why: Two repositories sign in with it.
    replace: Enter the name of the account.
remove: []
YAML
for name in api tree called; do mv "$work/$name" "$work/$name.base"; done
mv "$work/declared.yaml" "$work/declared.base"
reset() {
  local name
  rm -rf "$work/api" "$work/tree" "$work/called" "$work/writes" "$work/ignore-writes" "$work/broken-search" "$work/silent-decoder" "$work/other-main" "$work/moving-main" "$work/moving-after-write" "$work/narrowed-meanwhile"
  for name in api tree called; do cp -R "$work/$name.base" "$work/$name"; done
  cp "$work/declared.base" "$work/declared.yaml"
}
edit() { yq -i "$1" "$work/declared.yaml"; }
# remove <fields>: lists one more name to remove.
remove() { edit ".remove += [{$1, \"confirmed\": \"2026-11-29\", \"why\": \"Its last reader is gone.\"}]"; }
old_repository='"name": "OLD_REPOSITORY", "level": "repository", "store": "actions", "repository": "unifi"'
old_dependabot='"name": "OLD_DEPENDABOT", "level": "repository", "store": "dependabot", "repository": "unifi"'
old_variable='"name": "OLD_VARIABLE", "level": "repository", "repository": "unifi"'
old_environment='"name": "OLD_ENVIRONMENT", "level": "environment", "store": "actions", "repository": "khoist", "environment": "pre view"'
old_shared='"name": "OLD_SHARED", "level": "organization", "store": "actions"'
settled() { edit 'del(.variables[0])'; } # nothing left to narrow
# removing <fields>: a clean start with nothing to narrow and one name to remove.
removing() {
  reset
  settled
  remove "$1"
}
change() {
  jq "$2" "$(file_of "$1")" >"$work/change.json"
  mv "$work/change.json" "$(file_of "$1")"
}
# run <exit status> <line the output must have> <writes, separated by ;> <case>
run() {
  local status=0 writes=''
  PATH="$work/bin:$PATH" FIXTURES="$work" GH_TOKEN=fixture ACTIONS_SECRETS_DECLARED="$work/declared.yaml" \
    ACTIONS_SECRETS_MANIFESTS="$work/manifests" "${BASH:-bash}" "$root/scripts/apply-actions-secrets.sh" >"$work/out" 2>&1 || status=$?
  [[ "$status" == "$1" ]] || { cat "$work/out" >&2; fail "$4: expected exit $1, got $status"; }
  grep -Fxq -- "apply-actions-secrets: $2" "$work/out" || { cat "$work/out" >&2; fail "$4: missing '$2'"; }
  [[ ! -e "$work/writes" ]] || writes="$(paste -sd ';' "$work/writes")"
  [[ "$writes" == "$3" ]] || fail "$4: expected the writes '$3', got '$writes'"
  if grep -Eq 'LEAKED|fleet-gitops' "$work/out"; then cat "$work/out" >&2; fail "$4: printed a value, an error or a private repository"; fi
  cases=$((cases + 1))
}
refused() { run 1 "REFUSED, $1" '' "$2"; }
stopped() { run 2 "$1" '' "$2"; }
# deleted <path> <case>: one change, and it is that deletion.
deleted() { run 0 '1 change(s) applied' "DELETE $1" "$2"; }

# --- What it applies ---------------------------------------------------------------
old=repos/devantler-tech/unifi/actions/secrets/OLD_REPOSITORY
old_flag=repos/devantler-tech/unifi/actions/variables/OLD_VARIABLE
user=orgs/devantler-tech/actions/variables/KEPT_USER
kept=orgs/devantler-tech/actions/secrets/KEPT_TOKEN
narrowed="PATCH $user;{\"visibility\":\"selected\",\"selected_repository_ids\":[105,107]}"
reset
settled
run 0 '0 change(s) applied' '' 'nothing to do'
while IFS='|' read -r fields path; do
  removing "$fields"
  deleted "$path" "deletes $path"
  [[ ! -e "$(file_of "$path")" ]] || fail "$path is still there"
  run 0 '0 change(s) applied' "DELETE $path" "leaves $path alone once it is gone"
done <<CASES
$old_repository|$old
$old_dependabot|repos/devantler-tech/unifi/dependabot/secrets/OLD_DEPENDABOT
$old_variable|$old_flag
$old_environment|repos/devantler-tech/khoist/environments/pre%20view/secrets/OLD_ENVIRONMENT
$old_shared|orgs/devantler-tech/actions/secrets/OLD_SHARED
CASES
reset
run 0 'narrowed the organization name KEPT_USER' "$narrowed" 'narrows a variable that every repository sees'
run 0 '0 change(s) applied' "$narrowed" 'leaves a narrowed variable alone'
reset
change "$user" '.visibility = "selected"'
shares "$user" ksail platform unifi
run 0 '1 change(s) applied' "DELETE $user/repositories/108" 'narrows a selected variable'
reset
settled
shares orgs/devantler-tech/actions/secrets/KEPT_TOKEN ksail platform unifi
run 0 '1 change(s) applied' "DELETE $kept/repositories/108" 'narrows a secret'
reset
settled
shares orgs/devantler-tech/actions/secrets/KEPT_TOKEN ksail
run 0 '0 change(s) applied' '' 'never shares a secret with one more repository'
shares orgs/devantler-tech/actions/secrets/KEPT_TOKEN ksail unifi
run 0 '1 change(s) applied' "DELETE $kept/repositories/108" 'narrows without adding a repository'
reset
settled
shares "$kept" cloudflare ksail unifi platform
run 0 '1 change(s) applied' "DELETE $kept/repositories/101;DELETE $kept/repositories/108" 'narrows a secret by two repositories'
reset
settled
rm "$(file_of orgs/devantler-tech/actions/secrets/KEPT_TOKEN)"
run 0 '0 change(s) applied' '' 'a declared secret that does not exist'
removing "$old_repository"
remove "$old_variable"
run 0 '2 change(s) applied' "DELETE $old;DELETE $old_flag" 'two removals'
removing "$old_repository"
rm -rf "$work/tree/unifi"
deleted "$old" 'a repository without a commit reads nothing'
removing "$old_repository"
rm -rf "$work/tree/unifi/.github/workflows"
deleted "$old" 'a repository without a workflow reads nothing'

# --- What it refuses ---------------------------------------------------------------
still='the repository name OLD_REPOSITORY is still read in unifi'
some='the repository name OLD_REPOSITORY may be read in unifi, which reads names that only a run knows'
every='the repository name OLD_REPOSITORY may be read through unifi, which hands every secret to another workflow'
# A reader, in every form an expression can have.
while IFS= read -r text; do
  removing "$old_repository"
  remove "$old_variable"
  workflow unifi "$text"
  refused "$still" "a secret read as $text"
done <<'FORMS'
x: ${{ secrets.OLD_REPOSITORY }}
x: ${{secrets.old_repository}}
x: ${{ Secrets . OLD_REPOSITORY }}
x: ${{ secrets['OLD_REPOSITORY'] }}
x: '${{ secrets[ ''old_repository'' ] }}'
x: "${{ secrets.OLD\x5fREPOSITORY }}"
x: "a ${{ github.ref }} b ${{ secrets.OLD_REPOSITORY }}"
x: ${{ format('}}{0}', secrets.OLD_REPOSITORY) }}
x: ${{ format('it''s {0}', secrets.OLD_REPOSITORY) }}
x: [{y: ["${{ secrets.OLD_REPOSITORY }}"]}]
if: secrets.OLD_REPOSITORY != ''
post-if: secrets.OLD_REPOSITORY != ''
FORMS
removing "$old_repository"
workflow unifi $'x: |\n  # ${{ github.ref == \'x\' && secrets\n  .OLD_REPOSITORY }}'
refused "$still" 'a secret read over two lines of a script, behind a comment sign'
removing "$old_repository"
workflow unifi $'x: &a\n  y: ${{ secrets.OLD_REPOSITORY }}\nz: *a'
refused "$still" 'a secret read behind an anchor'
removing "$old_repository"
workflow unifi $'x: 1\n---\nx: ${{ secrets.OLD_REPOSITORY }}'
refused "$still" 'a secret read in a second document'
removing "$old_repository"
printf '%s' 'x: ${{ secrets.OLD_REPOSITORY }}' >"$work/tree/unifi/.github/workflows/other.yml"
refused "$still" 'a secret read in another workflow'
removing "$old_repository"
printf '%s\n' 'x: ${{ secrets.OLD_REPOSITORY }}' >"$work/tree/unifi/.github/workflows/OTHER.YML"
refused "$still" 'a secret read in a workflow whose name ends in capitals'
removing "$old_repository"
workflow unifi 'jobs: {a: {uses: devantler-tech/ksail/.github/workflows/shared.yaml@main, secrets: {old_repository: "${{ secrets.FALLBACK }}"}}}'
refused "$still" 'a name that another value is handed on under'
removing "$old_repository"
workflow unifi 'on: {workflow_call: {secrets: {OLD_REPOSITORY: {required: true}}}}'
deleted "$old" 'a name that a workflow only asks its caller for'
removing "$old_variable"
workflow unifi 'if: vars.OLD_VARIABLE'
refused 'the repository name OLD_VARIABLE is still read in unifi' 'a variable that is still read'
for extension in yml yaml; do
  removing "$old_dependabot"
  printf '%s\n' 'registries: {a: {password: "${{secrets.OLD_DEPENDABOT}}"}}' >"$work/tree/unifi/.github/dependabot.$extension"
  refused 'the repository name OLD_DEPENDABOT is still read in unifi' "a name that dependabot.$extension still reads"
done
# What is not a reader of it.
while IFS= read -r text; do
  removing "$old_repository"
  workflow unifi "$text"
  deleted "$old" "a workflow with $text"
done <<'FORMS'
x: ${{ secrets.OLD_REPOSITORY_2 }}
x: ${{ secrets.VERY_OLD_REPOSITORY }}
x: ${{ secrets.OLD_REPOSITORY-2 }}
x: ${{ my_secrets.OLD_REPOSITORY }}
x: ${{ inputs.secrets.OLD_REPOSITORY }}
x: ${{ vars.OLD_REPOSITORY }}
x: ${{ 'secrets.OLD_REPOSITORY' }}
x: secrets.OLD_REPOSITORY
x: no secrets, and nothing in (secrets) ${{ github.ref }}
run: echo "$OLD_REPOSITORY"
# x: ${{ secrets.OLD_REPOSITORY }}
FORMS
removing "$old_shared"
workflow cloudflare 'x: ${{ secrets.OLD_SHARED }}'
refused 'the organization name OLD_SHARED is still read in cloudflare' 'an organization name that one of its repositories reads'
removing "$old_shared"
workflow unifi 'x: ${{ secrets.OLD_SHARED }}'
deleted orgs/devantler-tech/actions/secrets/OLD_SHARED 'an organization name that another repository has its own of'
for visibility in all private; do
  removing "$old_shared"
  change orgs/devantler-tech/actions/secrets/OLD_SHARED ".visibility = \"$visibility\""
  workflow fleet-gitops 'x: ${{ secrets.OLD_SHARED }}'
  refused 'the organization name OLD_SHARED is still read in a private repository' "a private reader of a name shared with $visibility repositories"
done
removing "$old_repository"
workflow .github 'x: ${{ secrets.OLD_REPOSITORY }}'
refused 'the repository name OLD_REPOSITORY is still read in .github' 'a name that a workflow of this repository reads'
reset
workflow unifi 'x: ${{ vars.KEPT_USER }}'
refused 'the organization name KEPT_USER is still read in unifi' 'narrowing a name that a repository still reads'
reset
workflow ksail 'x: ${{ vars.KEPT_USER }}'
run 0 '1 change(s) applied' "$narrowed" 'narrowing a name that a kept repository reads'
# A repository that can read a name without saying it.
while IFS= read -r text; do
  removing "$old_repository"
  workflow unifi "$text"
  refused "$some" "a workflow with $text"
done <<'FORMS'
x: ${{ toJSON(secrets) }}
x: ${{ tojson( secrets ) }}
x: ${{ secrets }}
x: ${{ toJSON(secrets || github) }}
x: ${{ (github.ref && secrets).OLD_REPOSITORY }}
x: ${{ secrets[matrix.name] }}
x: ${{ secrets[format('OLD_{0}', matrix.name)] }}
x: ${{ secrets['OLD REPOSITORY'] }}
x: ${{ join(secrets.*, ',') }}
if: secrets
FORMS
while IFS= read -r text; do
  removing "$old_repository"
  workflow unifi "$text"
  refused "$every" "a workflow with $text"
done <<'FORMS'
secrets: inherit
"secrets": "inherit"
secrets: !!str inherit
secrets: &a inherit
jobs: {a: {secrets: ' Inherit '}}
FORMS
removing "$old_repository"
workflow unifi $'secrets: >-\n  inherit'
refused "$every" 'a workflow that hands every secret on in a folded text'
removing "$old_variable"
workflow unifi 'secrets: inherit'
deleted "$old_flag" 'a variable is not inherited with the secrets'

# A variable is read by the workflows that a workflow calls, at the version it calls.
flag='the repository name OLD_VARIABLE is still read in unifi'
calls() { workflow unifi "jobs: {a: {uses: \"$1\"}}"; }
removing "$old_variable"
calls devantler-tech/ksail/.github/workflows/shared.yaml@0123abc
called devantler-tech/ksail shared.yaml 0123abc 'x: ${{ vars.OLD_VARIABLE }}'
called devantler-tech/ksail shared.yaml main 'x: 1'
refused "$flag" 'a variable read by the called version of a workflow'
removing "$old_variable"
calls devantler-tech/ksail/.github/workflows/shared.yaml@main
called devantler-tech/ksail shared.yaml 0123abc 'x: ${{ vars.OLD_VARIABLE }}'
called devantler-tech/ksail shared.yaml main 'x: 1'
deleted "$old_flag" 'a variable that only an unused version reads'
removing "$old_variable"
calls outside/other/.github/workflows/shared.yml@v1
called outside/other shared.yml v1 'x: ${{ toJSON(vars) }}'
refused 'the repository name OLD_VARIABLE may be read in unifi, which reads names that only a run knows' 'a called workflow of another owner that takes every variable'
removing "$old_variable"
calls devantler-tech/ksail/.github/workflows/a.yaml@v10
called devantler-tech/ksail a.yaml v10 'jobs: {a: {uses: ./.github/workflows/b.yaml}, b: {uses: devantler-tech/ksail/.github/workflows/a.yaml@v1}}'
called devantler-tech/ksail a.yaml v1 'jobs: {a: {uses: $/.github/workflows/c.yaml}, b: {uses: devantler-tech/ksail/.github/workflows/a.yaml@v10}}'
called devantler-tech/ksail b.yaml v10 'x: 1'
called devantler-tech/ksail c.yaml v1 'x: ${{ vars.OLD_VARIABLE }}'
refused "$flag" 'a variable read three calls away, in versions whose names begin alike'
called devantler-tech/ksail c.yaml v1 'x: 1'
deleted "$old_flag" 'the same calls without the reader, which call each other in a circle'
removing "$old_variable"
workflow .github 'jobs: {a: {uses: devantler-tech/ksail/.github/workflows/shared.yaml@main}}'
called devantler-tech/ksail shared.yaml main 'x: ${{ vars.OLD_VARIABLE }}'
refused 'the repository name OLD_VARIABLE is still read in .github' 'a variable read by a workflow that this repository calls'
removing "$old_repository"
calls devantler-tech/ksail/.github/workflows/shared.yaml@main
deleted "$old" 'a called workflow has no secrets but those it is handed by name'
removing "$old_environment"
workflow khoist 'jobs: {a: {uses: devantler-tech/ksail/.github/workflows/shared.yaml@v1}}'
called devantler-tech/ksail shared.yaml v1 'x: ${{ secrets.OLD_ENVIRONMENT }}'
refused 'the environment name OLD_ENVIRONMENT is still read in khoist' 'a name in an environment that a called workflow reads'
called devantler-tech/ksail shared.yaml v1 'x: 1'
deleted repos/devantler-tech/khoist/environments/pre%20view/secrets/OLD_ENVIRONMENT 'the same call without the reader'
for use in ./.github/workflows/case.yaml '$/.github/workflows/case.yaml'; do
  removing "$old_variable"
  calls "$use"
  deleted "$old_flag" "a call of $use in the same repository"
done
removing "$old_variable"
calls devantler-tech/ksail/.github/workflows/gone.yaml@main
stopped 'a called workflow could not be read' 'a called workflow that cannot be read'
for use in 'docker://image' 'devantler-tech/ksail/.github/workflows/shared.yaml' './other/workflow.yaml'; do
  removing "$old_variable"
  calls "$use"
  stopped 'a workflow calls another one in an unknown way' "a call of $use"
  removing "$old_variable"
  calls devantler-tech/ksail/.github/workflows/shared.yaml@main
  called devantler-tech/ksail shared.yaml main "jobs: {a: {uses: \"$use\"}}"
  stopped 'a workflow calls another one in an unknown way' "a called workflow that calls $use"
done

# One refusal, and nothing at all changes.
reset
remove "$old_repository"
remove "$old_shared"
workflow ksail 'x: ${{ secrets.OLD_SHARED }}'
refused 'the organization name OLD_SHARED is still read in ksail' 'one refusal among several changes'
grep -Fxq 'apply-actions-secrets: nothing was changed' "$work/out" || fail 'a refusal must say that nothing was changed'
reset
settled
change orgs/devantler-tech/actions/secrets/KEPT_TOKEN '.visibility = "all"'
refused 'the organization name KEPT_TOKEN is shared by visibility, and narrowing a secret needs its value again' 'a secret shared with all repositories'
change orgs/devantler-tech/actions/secrets/KEPT_TOKEN '.visibility = "private"'
refused 'the organization name KEPT_TOKEN would reach no repository at all' 'a secret shared with private repositories'
reset
settled
shares orgs/devantler-tech/actions/secrets/KEPT_TOKEN unifi
refused 'the organization name KEPT_TOKEN would reach no repository at all' 'narrowing to nothing'
reset
settled
for number in 1 2 3 4 5; do
  echo '{}' | put "repos/devantler-tech/unifi/actions/secrets/OLD_$number"
  remove "\"name\": \"OLD_$number\", \"level\": \"repository\", \"store\": \"actions\", \"repository\": \"unifi\""
done
cp "$work/declared.yaml" "$work/five.yaml"
remove "$old_repository"
refused '6 changes are more than the 5 that one run may make' 'six changes'
cp "$work/five.yaml" "$work/declared.yaml"
five="$(for number in 1 2 3 4 5; do echo "DELETE repos/devantler-tech/unifi/actions/secrets/OLD_$number"; done | paste -sd ';' -)"
run 0 '5 change(s) applied' "$five" 'five changes'

# --- What stops it ------------------------------------------------------------------
shape() {
  reset
  remove "$old_repository"
  edit "$1"
  stopped 'the declared file is not valid' "$2"
}
prod='{"name": "SOPS_AGE_KEY", "level": "environment", "store": "actions", "repository": "platform", "environment": "prod", "confirmed": "2026-11-29", "why": "Its last reader is gone."}'
shape ".remove[0] = $prod" "a name in the platform's production environment"
shape ".remove[0] = ($prod | .environment = \"Prod\")" 'the production environment in another case'
shape ".remove[0] = ($prod | .environment = \"prod \")" 'the production environment with a space at the end'
shape ".remove[0] = ($prod | .environment = \" prod\")" 'the production environment with a space at the start'
shape ".remove[0] = ($prod | .environment = null)" 'an environment that is null'
shape ".remove[0] = ($prod | .repository = \"Platform\")" 'the platform in another case'
shape ".remove[0] = ($prod | del(.store))" 'a variable in the production environment'
shape '.remove[0].name = "KEPT_TOKEN" | .remove[0].level = "organization" | del(.remove[0].repository)' 'a name that is still declared'
shape '.remove[0] = {"name": "KEPT_TOKEN\n", "level": "organization", "store": "actions", "confirmed": "2026-11-29", "why": "Its last reader is gone."}' 'a declared name with a line end'
shape '.remove[0] = {"name": "KEPT_USER", "level": "organization", "confirmed": "2026-11-29", "why": "Its last reader is gone."}' 'a variable that is still declared'
shape '.secrets[0] = {"name": "OLD_REPOSITORY", "level": "repository", "store": "actions", "repository": "unifi", "readers": ["unifi/.github/workflows/case.yaml"], "why": "It is still needed.", "replace": "Create a new one."} | .remove[0].repository = "UNIFI"' 'a declared name in another case'
shape '.secrets[0] = {"name": "X_X", "level": "environment", "store": "actions", "repository": "unifi", "environment": "x ", "readers": ["unifi/.github/workflows/case.yaml"], "why": "It is still needed.", "replace": "Create a new one."}' 'a declared environment with a space at the end'
shape 'del(.remove)' 'no list'
shape '.remove = {}' 'a list that is not one'
shape '.remove[0] = "OLD_REPOSITORY"' 'an entry that is a name only'
shape 'del(.remove[0].confirmed)' 'a removal that nobody confirmed'
shape '.remove[0].confirmed = "yes"' 'a confirmation without a day'
shape '.remove[0].confirmed = "2026-02-30"' 'a confirmation on a day that does not exist'
shape '.remove[0].confirmed = "2026-11-29 "' 'a confirmation with more than a day'
shape 'del(.remove[0].why)' 'a removal without a reason'
shape '.remove[0].why = "x"' 'a removal with an empty reason'
shape '.remove[0].why = "Its last reader\tis gone."' 'a character that cannot be seen'
shape '.remove[0].store = "codespaces"' 'another store'
shape '.remove[0].store = "variables"' 'the store of the variables'
shape '.remove[0].level = "enterprise"' 'another level'
shape 'del(.remove[0].repository)' 'a repository name without its repository'
shape '.remove[0].repository = null' 'a repository that is null'
shape '.remove[0].environment = "prod"' 'a repository name with an environment'
shape '.remove[0].name = "old"' 'a lower-case name'
shape '.remove[0].name = "OLD/../X"' 'a path as a name'
shape '.remove[0].repository = ".."' 'a path as a repository'
shape '.remove[0].repository = "a/b"' 'a repository with a slash'
shape '.remove[0] = {"name": "X_X", "level": "environment", "store": "dependabot", "repository": "unifi", "environment": "x", "confirmed": "2026-11-29", "why": "Its last reader is gone."}' 'a Dependabot environment'
shape '.remove[0] = {"name": "X_X", "level": "environment", "store": "actions", "repository": "unifi", "environment": "a/b", "confirmed": "2026-11-29", "why": "Its last reader is gone."}' 'a path as an environment'
shape '.remove += [.remove[0]]' 'the same removal twice'
shape '.remove[0].value = "x"' 'a field that could hold a value'
reset
rm "$work/declared.yaml"
stopped 'the declared file is not valid' 'no declared file'
# One entry is written once, and in one place.
for text in $'remove:\n  - <<: {level: organization}\n    name: X_X\n    confirmed: "2026-11-29"\n    why: Its last reader is gone.' \
  $'remove:\n  - !foo {name: X_X, name: Y_Y, level: organization, confirmed: "2026-11-29", why: Its last reader is gone.}' \
  $'remove:\n  - {&k name: X_X, *k : Y_Y, level: organization, confirmed: "2026-11-29", why: Its last reader is gone.}' \
  $'remove:\n  - name: X_X\n    name: Y_Y\n    level: organization\n    confirmed: "2026-11-29"\n    why: Its last reader is gone.'; do
  reset
  { sed '/^remove:/,$d' "$work/declared.yaml"; printf '%s\n' "$text"; } >"$work/changed.yaml"
  mv "$work/changed.yaml" "$work/declared.yaml"
  stopped 'the declared file is not valid' "a declared file with $text"
done
# One place has one name, and one file says what to do.
for name in Unifi unifi-old unfi archived-fixture; do
  reset
  remove "${old_repository/unifi/$name}"
  stopped 'the declared file names a repository that has another name' "a removal from $name"
done
reset
edit '.variables[0].repositories = ["KSail", "platform"] | .variables[0].readers[0] = "KSail/.github/workflows/case.yaml"'
stopped 'the declared file names a repository that has another name' 'a shared name with a repository in another case'
for name in 'Pre View' preview; do
  removing "${old_environment/pre view/$name}"
  stopped 'the declared file names an environment that has another name or does not exist' "a removal from the environment $name"
done
removing "$old_repository"
touch "$work/other-main"
stopped 'the declared file is not the one on main' 'a run that is started again after the file changed'
removing "$old_repository"
touch "$work/moving-main"
stopped 'the declared file is not the one on main' 'a file that changes on main while the run looks'
# What cannot be read in full is never something that reads nothing.
while IFS='|' read -r path reason; do
  reset
  remove "$old_repository"
  remove "$old_environment"
  case "$path" in
  tree/*) touch "$work/$path.fail" ;;
  *) touch "$(file_of "$path").fail" ;;
  esac
  stopped "$reason" "an unreadable $path"
done <<CASES
installation/repositories|a list of repositories could not be read
repos/devantler-tech/.github/contents/.github/actions-secrets.yaml|the file on main could not be read
repos/devantler-tech/khoist/environments|a list of environments could not be read
$old|a name could not be looked up
$user|a name could not be looked up
orgs/devantler-tech/actions/secrets/KEPT_TOKEN/repositories|a list of repositories could not be read
tree/unifi|a repository could not be read
tree/.github|a repository could not be read
CASES
answer='{data: {repository: {databaseId: 108, isEmpty: false, defaultBranchRef: {target: {oid: "a"}}, configuration: {entries: []},
  workflows: {entries: [{name: "a.yaml", type: "blob", mode: 33188, object: {isBinary: false, isTruncated: false, text: "a: 1"}}]}}}}'
while IFS='@' read -r mutation case; do
  removing "$old_repository"
  jq -n "$answer | $mutation" >"$work/tree/unifi.answer"
  stopped 'a repository could not be read' "$case"
done <<'CASES'
.data.repository = null@no repository
.data.repository.databaseId = 107@another repository
.data.repository.databaseId = 107 | .data.repository.isEmpty = true@another repository that is empty
.data.repository.defaultBranchRef = null@a repository whose default branch is hidden
.data.repository.isEmpty = null@a repository that does not say whether it is empty
.data.repository.workflows.entries[0].object.isTruncated = true@a workflow that was cut short
.data.repository.workflows.entries[0].object.isBinary = true@a workflow that is not text
.data.repository.workflows.entries[0].object.text = null@a workflow without its text
.data.repository.workflows.entries[0].type = "tree"@a folder with the name of a workflow
.data.repository.workflows.entries[0].mode = 40960@a link in place of a workflow
.data.repository.configuration.entries = [.data.repository.workflows.entries[0] | .name = "dependabot.yml" | .object.text = null]@a Dependabot configuration without its text
CASES
removing "$old_repository"
jq -n "$answer" >"$work/tree/unifi.answer"
deleted "$old" 'the same answer unchanged'
removing "$old_repository"
jq -n "$answer | .data.repository.workflows.entries[0].object.text = \"x: \${{ secrets.OLD_REPOSITORY }}\" | .data.repository.workflows.entries[0].mode = 33261" >"$work/tree/unifi.answer"
refused "$still" 'a reader in a workflow that can be executed'
for text in 'a: [' 'x: ${{ secrets.A' "x: \${{ 'a }}" "if: \"\${{ 'vars.OLD_VARIABLE' }}\""; do
  removing "$old_repository"
  workflow unifi "$text"
  stopped 'a workflow could not be read' "a workflow with $text"
done
for text in 'env: !foo {a: "${{ secrets }}", a: b}' 'env: ! {a: "${{ secrets }}", a: b}' 'env: {&k a: "${{ secrets }}", *k : b}' \
  'env: {&k a: "${{ secrets }}", &l a: b}' $'x: &m "<<"\nenv: {*m : "${{ secrets.OLD_REPOSITORY }}"}' 'env: {? [a, b] : "${{ secrets }}"}' \
  $'${{ insert }}: ${{ secrets }}\n${{ insert }}: ${{ fromJSON(inputs.more) }}' $'x: 1\ny: {z: "${{ secrets.OLD_REPOSITORY }}", z: 1}' \
  $'a: &a {x: "${{ secrets.OLD_REPOSITORY }}"}\nb: {<<: *a}' $'b: {<<: {x: "${{ secrets.OLD_REPOSITORY }}"}, x: 1}' $'"<<": {x: "${{ secrets.OLD_REPOSITORY }}"}' $'x: 1\n---\ny: 1\ny: 2'; do
  removing "$old_repository"
  workflow unifi "$text"
  stopped 'a workflow has a key that hides another one' "a workflow with $text"
done
for text in '${{ insert }}: ${{ github }}' "x: {\"\${{ 'secrets' }}\": inherit}" "x: {\"\${{ 'if' }}\": secrets.OLD_REPOSITORY}" '"${{ secrets.OLD_REPOSITORY }}": x'; do
  removing "$old_repository"
  workflow unifi "$text"
  stopped 'a workflow could not be read' "a workflow with the key of $text"
done
removing "$old_repository"
workflow unifi "jobs: {a: {secrets: \"\${{ 'inherit' }}\"}}"
refused "$every" 'a job that hands every secret on with an expression'
removing "$old_repository"
touch "$work/silent-decoder"
stopped 'a workflow could not be read' 'a decoder that says nothing'
for path in installation/repositories orgs/devantler-tech/actions/secrets/KEPT_TOKEN/repositories; do
  reset
  change "$path" '.[0].total_count += 1'
  stopped 'a list of repositories could not be read' "an incomplete $path"
  reset
  echo '[]' | put "$path"
  stopped 'a list of repositories could not be read' "an empty answer for $path"
done
reset
change installation/repositories '.[0].repositories |= map(select(.name != "wedding-app")) | .[0].total_count -= 1'
stopped 'the list of repositories does not cover every declared repository' 'a list that misses a repository'
reset
change installation/repositories '.[0].repositories[0].owner.login = "outside"'
stopped 'the list of repositories is not usable' 'a repository of another owner'
reset
change "$user" '.visibility = "new"'
stopped 'an organization name has an unknown visibility' 'an unknown visibility'
reset
rm "$work/manifests/unifi.yaml"
stopped 'the repository manifests do not declare enough repositories to check the list' 'too few repository manifests'
printf '%s\n' 'kind: Repository' 'spec:' '  forProvider:' '    name: unifi' >"$work/manifests/unifi.yaml"
removing "$old_repository"
touch "$work/broken-search"
stopped 'a repository could not be searched' 'a search that breaks'
reset
settled
shares "$kept" cloudflare ksail unifi platform
touch "$work/moving-after-write"
run 2 'the declared file is not the one on main' "DELETE $kept/repositories/101" 'a file that changes on main between two repositories'
reset
touch "$work/narrowed-meanwhile"
stopped 'the organization name KEPT_USER changed while the run looked' 'a name that somebody narrows meanwhile'
# A change that did not happen is never reported as one.
removing "$old_repository"
touch "$work/ignore-writes"
run 2 'the repository name OLD_REPOSITORY is still there' "DELETE $old" 'a deletion that did nothing'
reset
touch "$work/ignore-writes"
run 2 'the organization name KEPT_USER is not shared as asked' "PATCH $user" 'a narrowing that did nothing'
reset
settled
shares "$kept" ksail platform unifi
touch "$work/ignore-writes"
run 2 'the organization name KEPT_TOKEN is not shared as asked' "DELETE $kept/repositories/108" 'a repository that was not taken off'

# --- The workflow and its token ------------------------------------------------------
yq -o=json '.' "$root/.github/workflows/actions-secrets-apply.yaml" >"$work/workflow.json"
verify() {
  jq -e '
    def normalized: gsub("\\s+";" ") | sub(" $";"");
    (.on | keys == ["push","workflow_dispatch"]) and .on.push.branches == ["main"] and
    (.on.push | keys == ["branches","paths"]) and (.on.push.paths | sort) ==
      [".github/actions-secrets.yaml",".github/workflows/actions-secrets-apply.yaml","scripts/apply-actions-secrets.sh"] and (.on.workflow_dispatch | IN(null, {})) and .permissions == {} and
    .concurrency == {group:"actions-secrets-apply","cancel-in-progress":false} and
    (.jobs | keys == ["actions-secrets-apply"]) and (.jobs["actions-secrets-apply"] |
    (.if | normalized) == "github.repository == '\''devantler-tech/.github'\'' && github.ref == '\''refs/heads/main'\'' && github.run_attempt == 1" and
    .permissions == {contents:"read","id-token":"write"} and (.steps | length) == 3 and
    .env == null and .container == null and .services == null and
    (.steps[0].uses | test("^actions/checkout@[0-9a-f]{40}$")) and
    .steps[0].with == {ref:"${{ github.workflow_sha }}","persist-credentials":false} and
    .steps[1].id == "app-token" and (.steps[1].uses | test("^octo-sts/action@[0-9a-f]{40}$")) and
    .steps[1].with == {domain:"sts.platform.devantler.tech",scope:"devantler-tech",identity:"actions-secrets-apply"} and
    .steps[2].env == {GH_TOKEN:"${{ steps.app-token.outputs.token }}"} and
    .steps[2].run == "bash scripts/apply-actions-secrets.sh" and
    all(.steps[]; .if == null and .["continue-on-error"] == null)) and
    ([.. | strings | select(test("\\{\\{[^}]*(secrets|inputs|event)[^}]*\\}\\}"; "i"))] | length) == 0
  ' "$1" >/dev/null 2>&1
}
verify "$work/workflow.json" || fail 'the workflow lost its reviewed boundary'
while IFS=$'\t' read -r name mutation; do
  jq "$mutation" "$work/workflow.json" >"$work/mutated.json"
  if verify "$work/mutated.json"; then fail "accepted $name"; fi
  cases=$((cases + 1))
done <<'CASES'
any branch	.jobs["actions-secrets-apply"].if="true"
a pull request trigger	.on.pull_request={}
a run that is started again	.jobs["actions-secrets-apply"].if |= sub(" && github.run_attempt == 1";"")
pushes that leave out the file	.on.push.paths -= [".github/actions-secrets.yaml"]
a token that nothing reads	del(.jobs["actions-secrets-apply"].steps[1].id)
a schedule	.on.schedule=[{"cron":"0 0 * * *"}]
pushes to any branch	.on.push={"paths":["x"]}
an input	.on.workflow_dispatch={"inputs":{"name":{"type":"string"}}}
mutable source	.jobs["actions-secrets-apply"].steps[0].with.ref="main"
persisted token	.jobs["actions-secrets-apply"].steps[0].with["persist-credentials"]=true
another checkout	.jobs["actions-secrets-apply"].steps[0].uses="actions/checkout@v7"
another identity	.jobs["actions-secrets-apply"].steps[1].with.identity="governance-audits"
another script	.jobs["actions-secrets-apply"].steps[2].run="bash scripts/other.sh"
another file	.jobs["actions-secrets-apply"].steps[2].env.ACTIONS_SECRETS_DECLARED="/tmp/x"
another owner	.jobs["actions-secrets-apply"].env={ACTIONS_SECRETS_OWNER:"x"}
an ignored result	.jobs["actions-secrets-apply"].steps[2]["continue-on-error"]=true
a wider job	.jobs["actions-secrets-apply"].permissions.actions="write"
one more step	.jobs["actions-secrets-apply"].steps += [{"run":"true"}]
one more job	.jobs.other={"runs-on":"ubuntu-latest"}
overlapping runs	.concurrency["cancel-in-progress"]=true
a stored secret	.jobs["actions-secrets-apply"].steps[2].name="${{ secrets.X }}"
CASES
yq -o=json '.' "$root/.github/chainguard/actions-secrets-apply.sts.yaml" | jq -e '. == {
  issuer:"https://token.actions.githubusercontent.com", subject:"repo:devantler-tech/.github:ref:refs/heads/main",
  claim_pattern:{repository_owner_id:"178524219",
    job_workflow_ref:"devantler-tech/\\.github/\\.github/workflows/actions-secrets-apply\\.yaml@refs/heads/main"},
  permissions:{actions_variables:"write",contents:"read",dependabot_secrets:"write",environments:"write",metadata:"read",
    organization_actions_variables:"write",organization_dependabot_secrets:"write",organization_secrets:"write",
    secrets:"write"}}' >/dev/null || fail 'the trust policy must stay exactly the reviewed grant'
echo "apply-actions-secrets: $cases cases passed"
