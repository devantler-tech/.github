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

# The stand-in keeps one live ruleset in $STATE and every write in $WRITES. FAIL_READ and FAIL_WRITE make
# those calls fail; IGNORE_WRITE accepts a write without storing it.
mkdir "$tmp/bin" "$tmp/dir"
cat >"$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
case "$*" in
"api orgs/fix/rulesets/16885082")
  [ "${FAIL_READ-}" != 1 ] || { echo "HTTP 403: Resource not accessible" >&2; exit 1; }
  cat "$STATE"
  ;;
"api --method PUT orgs/fix/rulesets/16885082 --input "*)
  [ "${FAIL_WRITE-}" != 1 ] || { echo "HTTP 422: Validation Failed" >&2; exit 1; }
  jq -c . "$6" >>"$WRITES"
  [ "${IGNORE_WRITE-}" = 1 ] || { jq --slurpfile body "$6" '. + $body[0]' "$STATE" >"$STATE.next"; mv "$STATE.next" "$STATE"; }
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
  jq '. + {source_type: "Organization", source: "fix", node_id: "x",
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

# The write leaves out KSail and keeps everything the file does not declare.
reset
expect 0 "UPDATED  ruleset.json (1 bypass actors, not declared)"
grep -qF 'was: {"conditions"' "$tmp/out" || fail "the previous ruleset is not in the log"
jq -e '.conditions.repository_name == {include: ["~ALL"], exclude: ["ksail"], protected: true}
  and .conditions.ref_name.include == ["~DEFAULT_BRANCH"] and .enforcement == "active"
  and .rules == [{type: "code_quality", parameters: {severity: "all"}}]
  and .bypass_actors == [{actor_id: 7, actor_type: "Team", bypass_mode: "always"}]
  and (has("id") or has("source") | not)' "$WRITES" >/dev/null || fail "the write is not the declared ruleset"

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

# Nothing is written when the live ruleset is unreadable or is not the declared one.
reset
FAIL_READ=1 expect 2 "could not be read: HTTP 403"
unwritten "the ruleset was unreadable"
for change in '.name = "Another ruleset"' '.source_type = "Enterprise"' 'del(.bypass_actors)' \
  '.conditions = {ref_name: .conditions.ref_name, repository_id: {repository_ids: [1]}}'; do
  reset "$change"
  expect 2 "is not the declared ruleset"
  unwritten "the live ruleset was changed with $change"
done

# Nothing is written when a file is incomplete, misspelt or declares a ruleset twice.
for change in 'del(.rules)' '.rules = []' '.enforcment = "active"' '.enforcement = "evaluate"' \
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
