#!/usr/bin/env bash
# Runs inside the scan image, without a network, with the v8r it ships.
# Arguments: the folder with this script, then the wrapper to test.
set -euo pipefail

tests=$1
wrapper=$2
work=$(mktemp -d)
server=
trap '[[ -z "$server" ]] || kill "$server"; rm -rf -- "$work"' EXIT

# Point v8r at the local server instead of schemastore.org.
catalogs=/node-deps/node_modules/v8r/src/catalogs.js
sed -i 's#https://www.schemastore.org/#http://127.0.0.1:8977/#' "$catalogs"
[[ "$(grep -c 'http://127.0.0.1:8977/' "$catalogs")" == 2 ]]

# Record the waits instead of sitting them out.
mkdir "$work/bin" "$work/files"
cat >"$work/bin/sleep" <<'STUB'
#!/usr/bin/env bash
echo "$1" >>"$WAITS"
STUB
chmod 755 "$work/bin/sleep"
export WAITS="$work/waits"

cd "$work/files"
echo 'value: 1' | tee good.yml own.yml >lost.yml
echo 'value: text' | tee bad.yml >unknown.yml
cat >own.json <<'JSON'
{"$ref": "http://127.0.0.1:8977/lost.json"}
JSON
own='{"customCatalog": {"schemas": [{"name": "own", "fileMatch": ["own.yml"], "location": "own.json"}]}}'

# check <server> <command> <expected exit> <expected waits> <expected text> <file>...
check() {
  local mode=$1 command=$2 expected=$3 waits=$4 text=$5 status=0
  shift 5
  rm -rf -- /tmp/flat-cache
  : >"$WAITS"
  if [[ "$mode" != off ]]; then
    node "$tests/server.mjs" "$mode" &
    server=$!
    until (: </dev/tcp/127.0.0.1/8977) 2>/dev/null; do /bin/sleep 0.1; done
  fi
  PATH="$work/bin:$PATH" "$command" --ignore-errors "$@" >"$work/log" 2>&1 || status=$?
  if [[ -n "$server" ]]; then
    kill "$server"
    wait "$server" 2>/dev/null || true
    server=
  fi
  if [[ "$status" != "$expected" || "$(paste -sd' ' "$WAITS")" != "$waits" ]] ||
    ! grep -Fq -- "$text" "$work/log"; then
    echo "FAIL: server $mode, ${command##*/} $*: exit $status, waits '$(paste -sd' ' "$WAITS")'" >&2
    cat "$work/log" >&2
    exit 1
  fi
  echo "PASS: server $mode, ${command##*/} $*: exit $status"
}

lost='did not check every file'
list='Failed fetching http://127.0.0.1:8977/api/json/catalog.json'

# The fault itself: plain v8r passes an invalid file that it never checked.
check off v8r 0 '' "$list" bad.yml

check works "$wrapper" 99 '' 'bad.yml is invalid' bad.yml
check works "$wrapper" 0 '' 'good.yml is valid' good.yml
check works "$wrapper" 0 '' 'Could not find a schema' unknown.yml
check recovers "$wrapper" 99 '10' 'bad.yml is invalid' bad.yml
check recovers "$wrapper" 0 '10' 'good.yml is valid' good.yml

for mode in off cut short web-page unavailable; do
  check "$mode" "$wrapper" 1 '10 30' "$lost" bad.yml
  grep -Fq "$list" "$work/log"
done
check empty "$wrapper" 1 '10 30' 'Malformed catalog at' bad.yml
check unavailable "$wrapper" 1 '10 30' "$lost" good.yml

# One schema is missing. v8r then stops before it checks any file.
check works "$wrapper" 1 '10 30' 'Failed fetching http://127.0.0.1:8977/lost.json' lost.yml
check works "$wrapper" 1 '10 30' "$lost" lost.yml bad.yml

# A schema in the repository that points to a missing one.
printf '%s\n' "$own" >.v8rrc.json
check works "$wrapper" 1 '10 30' 'Failed fetching http://127.0.0.1:8977/lost.json' own.yml
