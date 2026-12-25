#!/usr/bin/env bash
# Check actual production wiring, including both independent disposable services.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
workflow="${2:-$root/.github/workflows/validate-go-project.yaml}"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}
export FIXTURE_GUARD="\${{ needs.changes.outputs.fixture-enabled == 'true' }}"
export FIXTURE_IMAGE_BINDING="\${{ needs.changes.outputs.fixture-enabled == 'true' && 'postgres:17.11-bookworm@sha256:3645570cccdfa447589da9f57dd740faa29b30938e861289a5574b6ca6b03826' || '' }}"
export FIXTURE_OWNER_BINDING="\${{ needs.changes.outputs.fixture-owner }}"
export FIXTURE_NAMESPACE_BINDING="\${{ needs.changes.outputs.fixture-namespace }}"
export FIXTURE_DATABASE_BINDING="\${{ needs.changes.outputs.fixture-database }}"
export FIXTURE_SERVICE_BINDING="\${{ job.services.postgres.id }}"
export FIXTURE_REPOSITORY="\${{ job.workflow_repository }}" FIXTURE_REF="\${{ job.workflow_sha }}"
export FIXTURE_READER_GUARD="\${{ steps.fixture-mode.outputs.mode != 'disabled' }}"
export FIXTURE_MODULE_BINDING="\${{ steps.module-directory.outputs.module-directory }}"
[[ "$(yq '.on.workflow_call.inputs | has("enable-postgresql-fixture")' "$workflow")" == false ]] || fail 'retired fixture input returned'
yq -e '[.jobs.changes.steps[] | select(.name == "Checkout immutable PostgreSQL fixture reader") | select(.if == strenv(FIXTURE_READER_GUARD) and .with.repository == strenv(FIXTURE_REPOSITORY) and .with.ref == strenv(FIXTURE_REF) and .with["persist-credentials"] == false and .with.path == ".devantler-tech-go-fixture" and .with["sparse-checkout"] == ".github/scripts/go-postgresql-fixture.sh")] | length == 1' "$workflow" >/dev/null || fail 'declaration reader origin is not immutable'
yq -e '[.jobs.changes.steps[] | select(.name == "Select PostgreSQL fixture mode") | select((.env | keys | join(",")) == "FIXTURE_MODULE" and .env.FIXTURE_MODULE == strenv(FIXTURE_MODULE_BINDING) and .if == null and .["continue-on-error"] != true)] | length == 1' "$workflow" >/dev/null || fail 'declaration-only admission binding changed'
yq -e '[.jobs.changes.steps[] | select(.name == "Resolve PostgreSQL fixture declaration") | select(.id == "fixture" and .if == strenv(FIXTURE_READER_GUARD) and .["continue-on-error"] != true)] | length == 1' "$workflow" >/dev/null || fail 'declaration resolution can be skipped or ignored'
for field in enabled owner namespace database; do
  fallback=''
  [[ "$field" != enabled ]] || fallback=" || 'false'"
  FIELD="fixture-$field" EXPECTED="\${{ steps.fixture.outputs.$field$fallback }}" yq -e '.jobs.changes.outputs[strenv(FIELD)] == strenv(EXPECTED)' "$workflow" >/dev/null || fail "resolved $field does not reach consumer jobs"
done
for job in test coverage; do
  JOB="$job" yq -e '.jobs[strenv(JOB)].services.postgres.image == strenv(FIXTURE_IMAGE_BINDING)' "$workflow" >/dev/null || fail "$job has no normalized conditional fixture image"
  JOB="$job" yq -e '.jobs[strenv(JOB)].services.postgres.env.POSTGRES_USER == strenv(FIXTURE_OWNER_BINDING) and .jobs[strenv(JOB)].services.postgres.env.POSTGRES_PASSWORD == "fixture-only" and .jobs[strenv(JOB)].services.postgres.env.POSTGRES_DB == "postgres"' "$workflow" >/dev/null || fail "$job fixture identity is not bound"
  JOB="$job" yq -e '[.jobs[strenv(JOB)].steps[] | select(.name == "Prepare disposable PostgreSQL fixture") | select(.env.FIXTURE_SERVICE_ID == strenv(FIXTURE_SERVICE_BINDING) and .env.FIXTURE_NAMESPACE == strenv(FIXTURE_NAMESPACE_BINDING) and .env.FIXTURE_DATABASE == strenv(FIXTURE_DATABASE_BINDING) and .if == strenv(FIXTURE_GUARD) and .["working-directory"] == ".")] | length == 1' "$workflow" >/dev/null || fail "$job cannot bind provisioning to its own service"
  JOB="$job" yq -e '[.jobs[strenv(JOB)].steps[] | select(.name == "Prepare disposable PostgreSQL fixture") | select(.["continue-on-error"] == true)] | length == 0' "$workflow" >/dev/null || fail 'provision failure can be ignored'
  JOB="$job" yq -e '[.jobs[strenv(JOB)].steps[] | select(.name == "Checkout immutable PostgreSQL fixture provisioner") | select(.if == strenv(FIXTURE_GUARD) and .with.repository == strenv(FIXTURE_REPOSITORY) and .with.ref == strenv(FIXTURE_REF) and .with["persist-credentials"] == false and .with.path == ".devantler-tech-go-fixture" and .with["sparse-checkout"] == ".github/scripts/go-postgresql-fixture.sh")] | length == 1' "$workflow" >/dev/null || fail 'fixture helper origin is not immutable'
  JOB="$job" yq -o=json '.jobs[strenv(JOB)].services.postgres' "$workflow" | jq -e 'keys == ["env","image","options","ports"] and (.env | keys == ["POSTGRES_DB","POSTGRES_PASSWORD","POSTGRES_USER"]) and .ports == ["5432:5432"] and .options == "--restart unless-stopped --health-cmd \"pg_isready -h 127.0.0.1 -p 5432 -U $POSTGRES_USER -d postgres\" --health-interval 10s --health-timeout 5s --health-retries 5"' >/dev/null || fail 'service authority or restart/TCP-readiness contract changed'
done
[[ "${1:-}" != --inspect ]] || exit 0
step() { JOB="$1" STEP="$2" yq -r '.jobs[strenv(JOB)].steps[] | select(.name == strenv(STEP)) | .run' "$workflow"; }
step changes 'Select PostgreSQL fixture mode' >"$scratch/mode.sh"
git -C "$scratch" init -q
mkdir "$scratch/server"
declaration="$scratch/server/.go-test-fixture.json"
for state in absent valid malformed untracked linked removed; do
  git -C "$scratch" rm --cached -q --ignore-unmatch -- server/.go-test-fixture.json
  rm -f "$declaration"
  case "$state" in
  valid | untracked | removed) printf '%s\n' '{"kind":"postgresql17","namespace":"fixture","database":"fixture_workflow_test"}' >"$declaration" ;;
  malformed) printf 'not-json\n' >"$declaration" ;;
  linked) ln -s "$scratch/nonexistent" "$declaration" ;;
  esac
  if [[ "$state" == valid || "$state" == malformed || "$state" == removed ]]; then git -C "$scratch" add -- server/.go-test-fixture.json; fi
  [[ "$state" != removed ]] || rm "$declaration"
  export FIXTURE_MODULE=server GITHUB_OUTPUT="$scratch/output"
  : >"$GITHUB_OUTPUT"
  (cd "$scratch" && bash "$scratch/mode.sh")
  expected=declared
  [[ "$state" != absent ]] || expected=disabled
  [[ "$(<"$GITHUB_OUTPUT")" == "mode=$expected" ]] || fail "actual fixture admission changed: $state"
  rc=0
  (cd "$scratch" && bash "$root/.github/scripts/go-postgresql-fixture.sh" resolve server "$expected") >"$scratch/result" 2>"$scratch/error" || rc=$?
  if [[ "$state" == absent ]]; then
    [[ "$rc" == 0 && "$(<"$scratch/result")" == '{"enabled":false}' ]] || fail 'module without a declaration is not disabled'
  elif [[ "$state" == valid ]]; then
    [[ "$rc" == 0 ]] || fail 'valid tracked declaration failed'
  else [[ "$rc" != 0 && ! -s "$scratch/result" ]] || fail 'invalid admitted data published fixture outputs'; fi
done
# With no selected module, even a tracked root declaration is ignored.
printf '%s\n' '{"kind":"postgresql17","namespace":"fixture","database":"fixture_workflow_test"}' >"$scratch/.go-test-fixture.json"
git -C "$scratch" add -- .go-test-fixture.json
export FIXTURE_MODULE='' GITHUB_OUTPUT="$scratch/output"
: >"$GITHUB_OUTPUT"
(cd "$scratch" && bash "$scratch/mode.sh")
[[ "$(<"$GITHUB_OUTPUT")" == mode=disabled ]] || fail 'no selected module was admitted'

# Execute the declaration-to-output wrapper, including a partial failed helper.
step changes 'Resolve PostgreSQL fixture declaration' >"$scratch/resolve.sh"
export GITHUB_WORKSPACE="$scratch/reader-workspace" FIXTURE_MODULE=server FIXTURE_MODE=declared
for failure in 0 23; do
  mkdir -p "$GITHUB_WORKSPACE/.devantler-tech-go-fixture/.github/scripts"
  cat >"$GITHUB_WORKSPACE/.devantler-tech-go-fixture/.github/scripts/go-postgresql-fixture.sh" <<'READER'
#!/usr/bin/env bash
set -euo pipefail
[[ "$*" == 'resolve server declared' ]] || exit 98
printf '%s\n' '{"enabled":true,"owner":"fixture_fixture_owner","namespace":"fixture","database":"fixture_workflow_test"}'
exit "$FIXTURE_FAIL"
READER
  export FIXTURE_FAIL="$failure" GITHUB_OUTPUT="$scratch/reader-output"
  : >"$GITHUB_OUTPUT"
  rc=0
  bash "$scratch/resolve.sh" >"$scratch/out" 2>"$scratch/error" || rc=$?
  [[ ! -e "$GITHUB_WORKSPACE/.devantler-tech-go-fixture" ]] || fail 'reader checkout survived into consumer jobs'
  if [[ "$failure" == 0 ]]; then
    [[ "$rc" == 0 && "$(<"$GITHUB_OUTPUT")" == "$(printf 'enabled=true\nowner=fixture_fixture_owner\nnamespace=fixture\ndatabase=fixture_workflow_test')" ]] || fail 'resolved identities did not reach job outputs'
  else [[ "$rc" == 23 && ! -s "$GITHUB_OUTPUT" ]] || fail 'partial failed reader published outputs'; fi
done

# Run the actual reservation and provision blocks; failures cannot export partial URLs.
for job in test coverage; do
  step "$job" 'Reserve PostgreSQL fixture helper path' >"$scratch/reserve.sh"
  step "$job" 'Prepare disposable PostgreSQL fixture' >"$scratch/provision.sh"
  export GITHUB_WORKSPACE="$scratch/workspace" GITHUB_ENV="$scratch/env"
  mkdir -p "$GITHUB_WORKSPACE"
  helper_dir="$GITHUB_WORKSPACE/.devantler-tech-go-fixture"
  for occupied in file link directory; do
    case "$occupied" in file) : >"$helper_dir" ;; link) ln -s "$scratch/nonexistent" "$helper_dir" ;; directory) mkdir "$helper_dir" ;; esac
    if bash "$scratch/reserve.sh"; then fail 'occupied helper path was admitted'; fi
    if [[ "$occupied" == directory ]]; then rmdir "$helper_dir"; else rm "$helper_dir"; fi
  done
  bash "$scratch/reserve.sh"
  for failure in 0 23; do
    mkdir -p "$helper_dir/.github/scripts"
    cat >"$helper_dir/.github/scripts/go-postgresql-fixture.sh" <<'HELPER'
#!/usr/bin/env bash
set -euo pipefail
[[ "$*" == "provision fixture fixture_workflow_test ${FIXTURE_SERVICE_ID}" ]] || exit 98
printf 'FIXTURE_TEST_DATABASE_URL=fictional\n'
exit "$FIXTURE_FAIL"
HELPER
    export FIXTURE_NAMESPACE=fixture FIXTURE_DATABASE=fixture_workflow_test FIXTURE_SERVICE_ID=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa FIXTURE_FAIL="$failure"
    : >"$GITHUB_ENV"
    rc=0
    bash "$scratch/provision.sh" >"$scratch/out" 2>"$scratch/error" || rc=$?
    [[ ! -e "$helper_dir" ]] || fail 'provisioner checkout survived into consumer tests'
    if [[ "$failure" == 0 ]]; then
      [[ "$rc" == 0 && "$(<"$GITHUB_ENV")" == FIXTURE_TEST_DATABASE_URL=fictional ]] || fail 'successful provision outputs absent'
    else [[ "$rc" == 23 && ! -s "$GITHUB_ENV" ]] || fail 'partial failed provisioning published environment'; fi
  done
done

# Execute both shipped test-command branches, including measurement and failure propagation.
mkdir -p "$scratch/bin" "$scratch/runner"
cat >"$scratch/bin/go" <<'GO'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FIXTURE_COMMAND_LOG"
exit "$FIXTURE_COMMAND_RC"
GO
chmod +x "$scratch/bin/go"
cat >"$scratch/runner/measure-go-disk.sh" <<'MEASURE'
#!/usr/bin/env bash
printf 'measure=%s\n' "$1" >>"$FIXTURE_COMMAND_LOG"
shift
exec "$@"
MEASURE
export PATH="$scratch/bin:$PATH" RUNNER_TEMP="$scratch/runner" FIXTURE_COMMAND_LOG="$scratch/commands"
for job in test coverage; do
  if [[ "$job" == test ]]; then
    name='🧪 Test'
    base='test -timeout 20m ./...'
    measured='test'
  else
    name='📄 Generate coverage'
    base='test -timeout 20m -race -coverprofile=coverage.txt -covermode=atomic ./...'
    measured=coverage
  fi
  step "$job" "$name" >"$scratch/command.sh"
  for enabled in '' false true; do
    for measurement in false true; do
      for failure in 0 7; do
        export FIXTURE_ENABLED="$enabled" MEASURE_DISK_USAGE="$measurement" FIXTURE_COMMAND_RC="$failure"
        : >"$FIXTURE_COMMAND_LOG"
        rc=0
        bash "$scratch/command.sh" || rc=$?
        expected="$base"
        [[ "$enabled" != true ]] || expected="test -count=1 ${base#test }"
        [[ "$measurement" != true ]] || expected="$(printf 'measure=%s\n%s' "$measured" "$expected")"
        [[ "$rc" == "$failure" && "$(<"$FIXTURE_COMMAND_LOG")" == "$expected" ]] || fail 'test scope/cache/measurement/failure routing changed'
      done
    done
  done
done
for mutation in \
  '.on.workflow_call.inputs.enable-postgresql-fixture = {"required": false, "type": "boolean", "default": false}' \
  '(.jobs.changes.steps[] | select(.name == "Resolve PostgreSQL fixture declaration").continue-on-error) = true' \
  '(.jobs.changes.steps[] | select(.name == "Resolve PostgreSQL fixture declaration").if) = false' \
  '.jobs.changes.outputs.fixture-enabled = "false"' \
  '.jobs.test.services.postgres.image = "postgres:latest"' \
  '.jobs.coverage.services.postgres.volumes = ["/:/host"]' \
  '.jobs.test.services.postgres.options |= sub("--restart unless-stopped "; "")' \
  '.jobs.coverage.services.postgres.options |= sub("unless-stopped"; "on-failure")' \
  '.jobs.test.services.postgres.options |= sub("-h 127.0.0.1 "; "")' \
  '.jobs.coverage.services.postgres.options |= sub("-p 5432"; "-p 5433")' \
  '(.jobs.changes.steps[] | select(.name == "Checkout immutable PostgreSQL fixture reader").with.ref) = "main"' \
  '(.jobs.changes.steps[] | select(.name == "Checkout immutable PostgreSQL fixture reader").with.repository) = "untrusted/fixture"' \
  '(.jobs.changes.steps[] | select(.name == "Checkout immutable PostgreSQL fixture reader").with.persist-credentials) = true' \
  '(.jobs.changes.steps[] | select(.name == "Checkout immutable PostgreSQL fixture reader").with.path) = "server"' \
  '(.jobs.test.steps[] | select(.name == "Checkout immutable PostgreSQL fixture provisioner").with.ref) = "main"' \
  '(.jobs.coverage.steps[] | select(.name == "Checkout immutable PostgreSQL fixture provisioner").with.persist-credentials) = true' \
  '(.jobs.test.steps[] | select(.name == "Prepare disposable PostgreSQL fixture").if) = "always()"' \
  '(.jobs.coverage.steps[] | select(.name == "Prepare disposable PostgreSQL fixture").continue-on-error) = true'; do
  yq "$mutation" "$workflow" >"$scratch/mutated.yaml"
  if bash "$0" --inspect "$scratch/mutated.yaml" >"$scratch/out" 2>"$scratch/error"; then fail "mutated workflow was admitted: $mutation"; fi
done
printf 'PASS: actual admission, recovering TCP services, reader/provision cleanup, uncached test routing and eighteen workflow refusals\n'
