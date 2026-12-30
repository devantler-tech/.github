#!/usr/bin/env bash
# Pins the organization ruleset reconciler against an offline stand-in for GitHub's rulesets API.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
apply="$repo_root/scripts/apply-organization-rulesets.sh"
file="$repo_root/organization-rulesets/require-code-quality-results.json"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fail() {
  echo "apply-organization-rulesets test: $*" >&2
  [ ! -f "$tmp/out" ] || cat "$tmp/out" >&2
  exit 1
}

# The stand-in keeps one live ruleset in $STATE and every write in $WRITES. Like GitHub, it takes the write
# through GraphQL, where names and values are spelt differently, and it keeps the bypass list. FAIL_READ and FAIL_WRITE make
# those calls fail; IGNORE_WRITE accepts a write without
# storing it, and DROP_BYPASS loses the bypass list.
mkdir "$tmp/bin" "$tmp/dir"
cat >"$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
case "$*" in
"api orgs/fix/rulesets/16885082")
  [ "${FAIL_READ-}" != 1 ] || { echo "HTTP 403: Resource not accessible" >&2; exit 1; }
  cat "$STATE"
  ;;
"api graphql --input "*)
  [ "${FAIL_WRITE-}" != 1 ] || { echo "HTTP 422: Validation Failed" >&2; exit 1; }
  jq -e '.query | startswith("mutation($input: UpdateRepositoryRulesetInput!)")' "$4" >/dev/null
  jq -c .variables.input "$4" >>"$WRITES"
  [ "${IGNORE_WRITE-}" != 1 ] || exit 0
  jq --slurpfile body "$4" '$body[0].variables.input as $input
    | if .node_id != $input.repositoryRulesetId then error("another ruleset") else . end
    | . + {name: $input.name, target: ($input.target | ascii_downcase),
        enforcement: ($input.enforcement | ascii_downcase),
        conditions: {ref_name: $input.conditions.refName, repository_name: $input.conditions.repositoryName},
        rules: ($input.rules | map({type: (.type | ascii_downcase),
          parameters: {severity: (.parameters.codeQuality.severity | ascii_downcase)}}))}
    | if env.DROP_BYPASS == "1" then .bypass_actors = [] else . end' "$STATE" >"$STATE.next"
  mv "$STATE.next" "$STATE"
  ;;
*)
  echo "fake gh: unexpected call: $*" >&2
  exit 9
  ;;
esac
STUB
chmod +x "$tmp/bin/gh"
export STATE="$tmp/state" WRITES="$tmp/writes" PATH="$tmp/bin:$PATH"

# reset [jq filter]: the ruleset as it is before this change, with every repository included.
reset() {
  jq '. + {source_type: "Organization", source: "fix", node_id: "RRS_x",
      bypass_actors: [{actor_id: 7, actor_type: "Team", bypass_mode: "always"}]}
    | .conditions.repository_name = {include: ["~ALL"], exclude: [], protected: true} | '"${1:-.}" "$file" >"$STATE"
  : >"$WRITES"
  cp "$file" "$tmp/dir/ruleset.json"
}
# expect <exit code> <text in the output>
expect() {
  local code=0
  bash "$apply" --org fix --dir "$tmp/dir" >"$tmp/out" 2>&1 || code=$?
  [ "$code" = "$1" ] || fail "expected exit $1, got $code"
  grep -qF -- "$2" "$tmp/out" || fail "the output does not contain: $2"
}
unwritten() { [ ! -s "$WRITES" ] || fail "$1, but something was written"; }

# The write leaves out the repositories with their own scan and keeps everything the file does not declare.
reset
expect 0 "UPDATED  ruleset.json (1 bypass actors, not declared)"
grep -qF 'was: {"conditions"' "$tmp/out" || fail "the previous ruleset is not in the log"
jq -e '. == {repositoryRulesetId: "RRS_x", name: "Require code quality results", target: "BRANCH",
  enforcement: "ACTIVE", conditions: {refName: {include: ["~DEFAULT_BRANCH"], exclude: []},
    repositoryName: {include: ["~ALL"], exclude: ["bookkeeper", "khoist", "ksail", "provider-cloudflare"], protected: true}},
  rules: [{type: "CODE_QUALITY", parameters: {codeQuality: {severity: "ALL"}}}]}' "$WRITES" >/dev/null ||
  fail "the write is not the declared ruleset"

# A second run changes nothing.
: >"$WRITES"
expect 0 "IN-SYNC  ruleset.json"
unwritten "the ruleset already matched"

# A ruleset someone switched off or emptied by hand is set back.
reset '.enforcement = "disabled"'
expect 0 "UPDATED"
reset '.rules = []'
expect 0 "UPDATED"

# A refused write, and one that GitHub accepts without storing it, are both failures.
reset
FAIL_WRITE=1 expect 1 "FAILED   ruleset.json: HTTP 422"
IGNORE_WRITE=1 expect 1 "MISMATCH ruleset.json"
reset
DROP_BYPASS=1 expect 1 "MISMATCH ruleset.json"

# Nothing is written when the live ruleset is unreadable or is not the declared one.
reset
FAIL_READ=1 expect 2 "could not be read: HTTP 403"
unwritten "the ruleset was unreadable"
for change in '.name = "Another ruleset"' '.source_type = "Enterprise"' 'del(.bypass_actors)' 'del(.node_id)' \
  '.conditions = {ref_name: .conditions.ref_name, repository_id: {repository_ids: [1]}}'; do
  reset "$change"
  expect 2 "is not the declared ruleset"
  unwritten "the live ruleset was changed with $change"
done

# Nothing is written when a file is incomplete, misspelt or declares a ruleset twice.
for change in 'del(.rules)' '.rules = []' '.enforcment = "active"' '.enforcement = "evaluate"' \
  '.rules[0].type = "code_coverage"' '.rules[0].parameters.severity = "some"' '.rules += .rules' \
  '.conditions.repository_name.include = []' '.conditions.repository_name.exclud = []'; do
  reset
  jq "$change" "$file" >"$tmp/dir/ruleset.json"
  expect 2 "is not a complete ruleset declaration"
  unwritten "the file was changed with $change"
done
reset
cp "$file" "$tmp/dir/second.json"
expect 2 "another file already declares ruleset"
unwritten "two files declared one ruleset"
rm "$tmp/dir/second.json" "$tmp/dir/ruleset.json"
expect 2 "no ruleset files"

echo "apply-organization-rulesets test: ok"
