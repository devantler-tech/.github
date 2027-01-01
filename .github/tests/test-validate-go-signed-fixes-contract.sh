#!/usr/bin/env bash
# shellcheck disable=SC2016 # Match literal GitHub expressions and shell source.

# Verify the triggering head regardless of patch production. Eligible patches use unique
# artifacts and run through isolated writers in sequence. Any failed writer blocks its
# successors. Go lint fixes in scope must compile before export. Read-only validation rejects a dirty tree.

set -euo pipefail

workflow="${1:-.github/workflows/validate-go-project.yaml}"
ci_workflow="${2:-.github/workflows/ci.yaml}"
readme="${3:-README.md}"
apply_workflow="${4:-.github/workflows/apply-signed-fixes.yaml}"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

[[ -f "$workflow" ]] || fail "workflow not found: $workflow"
[[ -f "$ci_workflow" ]] || fail "CI workflow not found: $ci_workflow"
[[ -f "$readme" ]] || fail "README not found: $readme"
[[ -f "$apply_workflow" ]] || fail "apply-signed-fixes workflow not found: $apply_workflow"

bash .github/tests/test-required-workflow-no-local-calls.sh "$workflow"

input='.["on"].workflow_call.inputs."apply-signed-fixes"'
[[ "$(yq -r "${input}.type // \"\"" "$workflow")" == "boolean" ]] ||
  fail "apply-signed-fixes must be a boolean workflow_call input"
[[ "$(yq -r "${input}.default" "$workflow")" == "true" ]] ||
  fail "apply-signed-fixes must default to true; signed auto-fix commits are the shipped state (#1075)"

validation_input='.["on"].workflow_call.inputs."validate-applied-go-fixes"'
[[ "$(yq -r "${validation_input}.type" "$workflow")" == boolean ]] ||
  fail 'validate-applied-go-fixes must be a boolean workflow_call input'
[[ "$(yq -o=json -I=0 "${validation_input}.default" "$workflow")" == false ]] ||
  fail 'validate-applied-go-fixes must default to boolean false'

# The one decision every gate below reads. The org-required direct run has no `inputs` context at
# all, so a gate written on the input alone can never enable that run; it is recognised by its own
# workflow ref instead (a called workflow inherits the CALLER's ref -- measured on
# devantler-tech/actions#1129: direct run `.../validate-go-project.yaml@refs/pull/1129/merge`,
# called run `.../ci.yaml@refs/pull/1129/merge`).
expected_decision="\${{ inputs.apply-signed-fixes == true || (toJSON(inputs) == '{}' && contains(github.workflow_ref, '/.github/workflows/validate-go-project.yaml@')) }}"
[[ "$(yq -r '.jobs.changes.outputs."signed-fixes" // ""' "$workflow")" == "$expected_decision" ]] ||
  fail "changes must expose signed-fixes as exactly the opt-in-or-direct-run decision; the direct org-required run has no inputs context"

flag_on='.jobs."test-validate-go-project-apply-signed-fixes"'
[[ "$(yq -r "${flag_on}.with.\"apply-signed-fixes\"" "$ci_workflow")" == "true" ]] ||
  fail "CI must instantiate apply-signed-fixes=true against the clean Go fixture"
[[ "$(yq -r "${flag_on}.with.\"working-directory\" // \"\"" "$ci_workflow")" == ".github/tests/go-valid-fixture" ]] ||
  fail "the apply-signed-fixes=true self-test must target the clean Go fixture"

# Both states, now that the default is on: the read-only path is no longer what a caller gets by
# omitting the input, so the OFF arm must be instantiated by passing false explicitly.
flag_off_go='.jobs."test-validate-go-project"'
[[ "$(yq -r "${flag_off_go}.with.\"apply-signed-fixes\"" "$ci_workflow")" == "false" ]] ||
  fail "CI must instantiate apply-signed-fixes=false against the clean Go fixture; with the default on, the read-only arm only exists if a self-test opts out"

[[ "$(yq -o=json -I=0 "${flag_on}.with.\"validate-applied-go-fixes\"" "$ci_workflow")" == true ]] ||
  fail 'the hosted signed-fixes self-test must opt in to validation with boolean true'
[[ "$(yq -r "${flag_off_go}.with | has(\"validate-applied-go-fixes\")" "$ci_workflow")" == false ]] ||
  fail 'the hosted read-only self-test must exercise the default by omitting validate-applied-go-fixes'

grep -Eq '^\|[[:blank:]]+`apply-signed-fixes`[[:blank:]]+\|[[:blank:]]+Input \(boolean\)[[:blank:]]+\|[[:blank:]]+`true`[[:blank:]]+\|' "$readme" ||
  fail "README Validate Go Project inputs must document apply-signed-fixes default true"

dependency_bots='["dependabot[bot]","dependabot","renovate[bot]","renovatebot","renovate"]'
recovery="!cancelled() && (success() || inputs.manual-workflow-fixes == true || inputs.manual-workflow-fixes == 'true')"

for job in tidy golangci-lint lint; do
  case "$job" in
  tidy) artifact_prefix=tidy-fixes ;;
  golangci-lint) artifact_prefix=golangci-lint-fixes ;;
  lint) artifact_prefix=megalinter-fixes ;;
  esac
  prepare="$(yq -r ".jobs.\"${job}\".steps[] | select(.id == \"fixes\")" "$workflow")"
  expected_prepare_if=""
  [[ "$job" != lint ]] || expected_prepare_if="\${{ ${recovery} }}"
  [[ "$(yq -r '.if // ""' <<<"$prepare")" == "$expected_prepare_if" ]] ||
    fail "${job}'s fix detector must run in read-only mode too"

  [[ "$(yq -r '.uses // ""' <<<"$prepare")" == '$/.github/actions/prepare-fixes' ]] ||
    fail "${job} must call the shared exact-commit exporter"
  [[ "$(yq -r '.with."artifact-name" // ""' <<<"$prepare")" == "${artifact_prefix}-\${{ job.check_run_id }}" ]] ||
    fail "${job} must pass its job.check_run_id-qualified artifact name"
  action=.github/actions/prepare-fixes/action.yaml
  run_block="$(yq -r '.runs.steps[] | select(.id == "prepare") | .run' "$action")"
  grep -qF 'artifact-name=${FIXES_ARTIFACT}' <<<"$run_block" ||
    fail "${job} must emit the environment-qualified artifact name"
  grep -qF '${RUNNER_TEMP}/${FIXES_ARTIFACT}.patch' <<<"$run_block" ||
    fail "${job} must write the patch filename expected by its unique artifact name"

  artifact_output="$(yq -r ".jobs.\"${job}\".outputs.\"fixes-artifact\" // \"\"" "$workflow")"
  [[ "$artifact_output" == '${{ steps.fixes.outputs.artifact-name }}' ]] ||
    fail "${job} must expose the unique artifact name produced by its fixes step"

  upload="$(yq -r '.runs.steps[] | select((.uses // "") | contains("actions/upload-artifact@"))' "$action")"
  [[ "$(yq -r '.with.name // ""' <<<"$upload")" == '${{ steps.prepare.outputs.artifact-name }}' ]] ||
    fail "${job}'s upload must use its invocation-unique artifact name"
  [[ "$(yq -r '.with.path // ""' <<<"$upload")" == '${{ runner.temp }}/${{ steps.prepare.outputs.artifact-name }}.patch' ]] ||
    fail "${job}'s patch filename must match its invocation-unique artifact name"
  upload_if="$(yq -r '.if // ""' <<<"$upload")"
  expected_eligibility="\${{ needs.changes.outputs.signed-fixes == 'true' && github.event_name == 'pull_request' && github.event.pull_request.head.repo.fork != true && !contains(fromJSON('${dependency_bots}'), github.event.pull_request.user.login) && !contains(fromJSON('${dependency_bots}'), inputs.pr-owner) }}"
  [[ "$(yq -r '.with."upload-enabled" // ""' <<<"$prepare")" == "$expected_eligibility" ]] ||
    fail "${job}'s artifact export must preserve the audited opt-in, same-repository PR eligibility"
  expected_upload_if="\${{ !cancelled() && (success() || inputs.manual-workflow-fixes == 'true') && inputs.upload-enabled == 'true' && steps.prepare.outputs.changed == 'true' }}"
  [[ "$upload_if" == "$expected_upload_if" ]] ||
    fail "${job}'s artifact export must use the audited opt-in, same-repository PR gate"

  read_only="$(yq -r ".jobs.\"${job}\".steps[] | select(.name == \"❌ Fail if uncommitted changes remain (read-only mode)\")" "$workflow")"
  read_only_if="$(yq -r '.if // ""' <<<"$read_only")"
  [[ "$(yq -r '.outputs."upload-enabled".value' "$action")" == '${{ inputs.upload-enabled }}' ]] ||
    fail 'shared exporter must return the caller eligibility unchanged'
  expected_read_only_if="\${{ steps.fixes.outputs.changed == 'true' && steps.fixes.outputs.upload-enabled != 'true' }}"
  [[ "$read_only_if" == "$expected_read_only_if" ]] ||
    fail "${job}'s dirty-tree gate must be the exact complement of the eligible write context"

  # Exercise the workflow's own dirty-tree block against a real repository. A clean tree must
  # pass and the same tree after a fixer edit must fail; this catches the previous silent pass.
  read_only_run="$(yq -r '.run // ""' <<<"$read_only")"
  fixture="$(mktemp -d)"
  git -C "$fixture" init -q
  git -C "$fixture" config user.email test@example.invalid
  git -C "$fixture" config user.name test
  git -C "$fixture" config commit.gpgsign false
  printf 'clean\n' >"$fixture/value.txt"
  git -C "$fixture" add value.txt
  git -C "$fixture" commit -qm base
  (cd "$fixture" && bash -euo pipefail -c "$read_only_run") ||
    fail "${job}'s read-only dirty-tree block rejects a clean tree"
  printf 'dirty\n' >"$fixture/value.txt"
  if (cd "$fixture" && bash -euo pipefail -c "$read_only_run") >/dev/null 2>&1; then
    fail "${job}'s read-only path silently accepts fixer changes"
  fi
  rm -rf "$fixture"
done

# A fixer can introduce a compiler error after the linter has checked the original source.
lint_steps='.jobs."golangci-lint".steps'
lint_order="$(yq -r "${lint_steps}[] | select(.id == \"golangci-lint\" or .id == \"gosec-by-package\" or .id == \"validate-go-fixes\" or .id == \"fixes\") | .id" "$workflow")"
[[ "$lint_order" == $'golangci-lint\ngosec-by-package\nvalidate-go-fixes\nfixes' ]] ||
  fail 'Go fix validation must run after both lint steps and before fix export'
validate_step="$(yq -r "${lint_steps}[] | select(.id == \"validate-go-fixes\")" "$workflow")"
[[ "$(yq -r '.shell' <<<"$validate_step")" == bash &&
"$(yq -r '.working-directory' <<<"$validate_step")" == . ]] ||
  fail 'Go fix validation must run in Bash from the repository root'
expected_validation_if="$(
  cat <<'EXPRESSION'
${{ inputs.validate-applied-go-fixes == true
|| (github.repository == 'devantler-tech/ksail'
&& github.event_name == 'pull_request'
&& toJSON(inputs) == '{}'
&& contains(github.workflow_ref, '/.github/workflows/validate-go-project.yaml@')) }}
EXPRESSION
)"
validation_if="$(yq -r '.if' <<<"$validate_step")"
[[ "${validation_if//$'\n'/ }" == "${expected_validation_if//$'\n'/ }" ]] ||
  fail 'Go fix validation must require explicit opt-in or an input-free KSail pull request using the required workflow, with implicit success checking'
[[ "$(yq -o=json -I=0 '."continue-on-error" // false' <<<"$validate_step")" == false ]] ||
  fail 'Go fix validation must block export on failure'
validate_run="$(yq -r '.run // ""' <<<"$validate_step")"
[[ -n "$validate_run" ]] || fail 'Go fix validation must have an inline run block'

(
  fixture="$(mktemp -d)"
  trap 'rm -rf "$fixture"' EXIT
  repository="$fixture/repository"
  calls="$fixture/go-calls"
  output="$fixture/validation.log"
  mkdir -p "$fixture/bin" "$repository/module/alpha" "$repository/module/beta"
  real_go="$(command -v go)" || fail 'Go is required to exercise fix validation'
  cat >"$fixture/bin/go" <<'GO_WRAPPER'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\t%s\n' "$PWD" "$*" >>"$GO_VALIDATION_CALLS"
exec "$GO_VALIDATION_REAL_GO" "$@"
GO_WRAPPER
  chmod +x "$fixture/bin/go"

  printf 'module example.invalid/fixes\n\ngo 1.22\n' >"$repository/module/go.mod"
  printf 'package alpha\n\nconst value=1\n' >"$repository/module/alpha/alpha.go"
  printf 'package beta\n\nconst value=2\n' >"$repository/module/beta/beta.go"
  printf 'package alpha\n\nfunc fixtureValue() int {return 1}\n' >"$repository/module/alpha/alpha_test.go"
  git -C "$repository" init -q
  git -C "$repository" config user.email test@example.invalid
  git -C "$repository" config user.name test
  git -C "$repository" config commit.gpgsign false
  git -C "$repository" add module
  git -C "$repository" commit -qm base

  run_validation() {
    (
      cd "$repository" || exit 1
      PATH="$fixture/bin:$PATH" GO_VALIDATION_CALLS="$calls" GO_VALIDATION_REAL_GO="$real_go" \
        GOENV=off GOFLAGS='' GOPROXY=off GOSUMDB=off GOTOOLCHAIN=local GOWORK=off \
        bash -euo pipefail -c "$validate_run"
    ) >"$output" 2>&1
  }

  : >"$calls"
  run_validation || {
    cat "$output" >&2
    fail 'Go fix validation rejected a clean repository'
  }
  [[ ! -s "$calls" ]] || fail 'Go fix validation must skip the compiler when there are no Go changes'

  gofmt -w "$repository/module/alpha/alpha.go" "$repository/module/alpha/alpha_test.go" \
    "$repository/module/beta/beta.go"
  run_validation || {
    cat "$output" >&2
    fail 'Go fix validation rejected valid formatting changes'
  }
  expected_command='list -mod=readonly -test -export .'
  printf '%s\t%s\n' "$repository/module/alpha" "$expected_command" "$repository/module/beta" "$expected_command" |
    diff -u - <(sort "$calls") || fail 'Go fix validation must compile each changed package once'

  git -C "$repository" restore -- module/alpha/alpha.go module/alpha/alpha_test.go module/beta/beta.go
  cat >"$repository/module/alpha/alpha_test.go" <<'BROKEN_GO'
package alpha

func fixtureValue() int {
	value := 1
	value := 2
	return value
}
BROKEN_GO
  : >"$calls"
  if run_validation; then
    fail 'Go fix validation accepted a duplicate short declaration in a changed test file'
  fi
  [[ "$(cat "$calls")" == "$repository/module/alpha"$'\t'"$expected_command" ]] ||
    fail 'Go fix validation must compile the package even when only a test file changed'
  grep -Eq 'alpha_test\.go:[0-9]+:[0-9]+: no new variables on left side of :=' "$output" || {
    cat "$output" >&2
    fail 'Go fix validation must surface the duplicate short declaration compiler error'
  }
)
echo 'PASS: Go fix validation skips clean trees, compiles changed packages, and blocks invalid fixes before export'

# Replacement runs must verify the head even when every producer reports no patch.
verify='.jobs."verify-fix-head"'
[[ "$(yq -o=json -I=0 "${verify}.needs" "$workflow")" == '["changes"]' ]] ||
  fail "the verifier must run alongside the fix producers"
[[ "$(yq -o=json -I=0 "${verify}.permissions" "$workflow")" == '{"contents":"read"}' ]] ||
  fail "the verifier must have only contents read permission"
expected_verify_runner="\${{ github.event.repository.visibility == 'public' && 'ubuntu-24.04-arm' || 'ubuntu-latest' }}"
[[ "$(yq -r "${verify}.runs-on" "$workflow")" == "$expected_verify_runner" ]] ||
  fail "the verifier must use Arm64 for public repositories and keep the standard runner elsewhere"
signer_if="$(yq -r '.jobs."apply-fixes".if' "$apply_workflow")"
signer_if="${signer_if//$'\n'/ }"
expected_verify_if="needs.changes.outputs.signed-fixes == 'true' && ${signer_if}"
[[ "$(yq -r "${verify}.if" "$workflow")" == "$expected_verify_if" ]] ||
  fail "the verifier must cover every signer-eligible head even when path filters skip all fixers"
[[ "$(yq -r "${verify}.steps | length" "$workflow")" == "2" ]] ||
  fail "the verifier must only harden the runner and verify the head"
[[ "$(yq -r "${verify}.steps[0].uses" "$workflow")" =~ ^step-security/harden-runner@[a-f0-9]{40}$ ]] ||
  fail "the verifier must start with a pinned harden-runner action"
[[ "$(yq -r "${verify}.steps[0].with.egress-policy" "$workflow")" == "audit" ]] ||
  fail "the verifier must audit runner egress"
verify_step="${verify}.steps[1]"
[[ "$(yq -r "${verify_step} | has(\"uses\")" "$workflow")" == "false" ]] ||
  fail "head verification must run inline without checkout"
[[ "$(yq -r "${verify_step}.env.HEAD_SHA" "$workflow")" == '${{ github.event.pull_request.head.sha }}' ]] ||
  fail "the verifier must read the triggering pull request head"
[[ "$(yq -r "${verify_step}.env.REPO" "$workflow")" == '${{ github.repository }}' ]] ||
  fail "the verifier must use the current repository"
[[ "$(yq -r "${verify_step}.env.GH_TOKEN" "$workflow")" == '${{ github.token }}' ]] ||
  fail "the verifier must use the job's read-only token"

earlier_writers=()
for apply_job in apply-tidy-fixes apply-golangci-lint-fixes apply-fixes; do
  case "$apply_job" in
  apply-tidy-fixes)
    source_job=tidy
    label=tidy
    subject="chore: tidy go modules"
    ;;
  apply-golangci-lint-fixes)
    source_job=golangci-lint
    label=golangci
    subject="chore: apply golangci-lint fixes"
    ;;
  apply-fixes)
    source_job=lint
    label=megalinter
    subject="chore: Apply megalinter fixes"
    ;;
  esac
  apply=".jobs.\"${apply_job}\""
  [[ "$(yq -r "${apply}.with.\"artifact-name\" // \"\"" "$workflow")" == "\${{ needs.${source_job}.outputs.fixes-artifact }}" ]] ||
    fail "${apply_job} must consume the unique artifact name exposed by ${source_job}"
  expected_needs="$(jq -cn '$ARGS.positional' --args changes "$source_job" verify-fix-head "${earlier_writers[@]+"${earlier_writers[@]}"}")"
  [[ "$(yq -o=json -I=0 "${apply}.needs" "$workflow")" == "$expected_needs" ]] ||
    fail "${apply_job} must depend on changes, its producer, verification and every earlier writer"
  expected_apply_if="\${{ !cancelled() && needs.changes.outputs.signed-fixes == 'true' && needs.verify-fix-head.result == 'success' && needs.${source_job}.result == 'success' && needs.${source_job}.outputs.fixes-created == 'true'"
  for writer in "${earlier_writers[@]+"${earlier_writers[@]}"}"; do
    expected_apply_if+=" && (needs.${writer}.result == 'success' || needs.${writer}.result == 'skipped')"
  done
  [[ "$(yq -r "${apply}.if" "$workflow")" == "$expected_apply_if }}" ]] ||
    fail "${apply_job} must require verification, a successful producer with a patch and no failed earlier writer"
  earlier_writers+=("$apply_job")

  subject_output="\${{ needs.changes.outputs.${label}-fix-subject }}"
  [[ "$(yq -r ".jobs.changes.outputs.\"${label}-fix-subject\"" "$workflow")" == "$subject" ]] ||
    fail "${apply_job} must retain its established automation commit subject"
  [[ "$(yq -r "${apply}.with.\"commit-message\"" "$workflow")" == "$subject_output" ]] ||
    fail "${apply_job} must use the subject shared with the verifier"
  subject_env="$(printf '%s' "$label" | tr '[:lower:]' '[:upper:]')_SUBJECT"
  [[ "$(yq -r "${verify_step}.env.${subject_env}" "$workflow")" == "$subject_output" ]] ||
    fail "the verifier must recognise ${apply_job}'s commit subject"
  export "$subject_env=$subject"

  [[ "$(yq -r "${apply}.with.\"fixes-created\" // \"\"" "$workflow")" == "\${{ needs.${source_job}.outputs.fixes-created == 'true' }}" ]] ||
    fail "${apply_job} must pass ${source_job}'s fixes-created through as an input"
done

verify_run="$(yq -r "${verify_step}.run" "$workflow")"
export REPO="fixture/repo" HEAD_SHA="0123456789abcdef0123456789abcdef01234567"
fixture="$(mktemp -d)"
trap 'rm -rf "$fixture"' EXIT
export GH_CALLS="$fixture/calls"
gh() {
  printf '%s\n' "$*" >>"$GH_CALLS"
  [[ "$#" == 2 && "$1" == api && "$2" == "repos/${REPO}/commits/${HEAD_SHA}" ]] || return 1
  [[ "$GH_RESPONSE" != api-error ]] || return 1
  printf '%s\n' "$GH_RESPONSE"
}
export -f gh

check_head() {
  local name="$1" response="$2" diagnostic="${3:-}" actual=success expected=success
  local sha="${4:-$HEAD_SHA}" expected_call="api repos/${REPO}/commits/${HEAD_SHA}"
  [[ -z "$diagnostic" ]] || expected=failure
  : >"$GH_CALLS"
  HEAD_SHA="$sha" GH_RESPONSE="$response" bash -c "$verify_run" >"$fixture/log" 2>&1 || actual=failure
  [[ "$actual" == "$expected" ]] || fail "${name} expected ${expected}, got ${actual}"
  if [[ -n "$diagnostic" ]]; then
    grep -qF "$diagnostic" "$fixture/log" || fail "${name} did not report ${diagnostic}"
  fi
  [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || expected_call=""
  [[ "$(cat "$GH_CALLS")" == "$expected_call" ]] ||
    fail "${name} must read the exact valid head once and make no read for an invalid SHA"
}

head_commit() {
  jq -cn --arg sha "${3:-$HEAD_SHA}" --arg message "$1" --argjson verified "$2" \
    '{sha:$sha,commit:{message:$message,verification:{verified:$verified}}}'
}

for subject in "$TIDY_SUBJECT" "$GOLANGCI_SUBJECT" "$MEGALINTER_SUBJECT"; do
  check_head "signed automation commit" "$(head_commit "$subject"$'\n\nBody' true)"
  check_head "unsigned automation commit" "$(head_commit "$subject" false)" "lacks a verified signature"
done
check_head "ordinary head" "$(head_commit "fix: change output" false)"
check_head "subject in commit body" "$(head_commit "chore: ordinary head"$'\n\n'"$TIDY_SUBJECT" false)"
check_head "similar subject" "$(head_commit "$TIDY_SUBJECT locally" false)"
check_head "wrong returned SHA" "$(head_commit "$TIDY_SUBJECT" true 1111111111111111111111111111111111111111)" "did not return valid commit data"
check_head "missing commit message" "$(jq -cn --arg sha "$HEAD_SHA" '{sha:$sha,commit:{}}')" "did not return valid commit data"
check_head "missing signature" "$(jq -cn --arg sha "$HEAD_SHA" --arg message "$TIDY_SUBJECT" '{sha:$sha,commit:{message:$message}}')" "lacks a verified signature"
check_head "string verification result" "$(head_commit "$TIDY_SUBJECT" '"true"')" "lacks a verified signature"
check_head "malformed response" '{incomplete' "did not return valid commit data"
check_head "API failure" api-error "Could not read head commit"
check_head "invalid triggering SHA" '{}' "did not contain a valid head commit" refs/heads/main
echo "PASS: the read-only verifier accepts signed automation and ordinary heads and rejects invalid verification evidence"

# The called workflow's half of the same contract: the tip check must be reachable whatever the
# caller reports, and everything that needs the write-scoped App token must not be.
asf_input='.["on"].workflow_call.inputs."fixes-created"'
[[ "$(yq -r "${asf_input}.type // \"\"" "$apply_workflow")" == "boolean" ]] ||
  fail "apply-signed-fixes must expose fixes-created as a boolean workflow_call input"
[[ "$(yq -r "${asf_input}.default" "$apply_workflow")" == "true" ]] ||
  fail "fixes-created must default to true so an existing caller keeps its signing behaviour"

verify_step='.jobs."apply-fixes".steps[] | select(.name == "🔏 Verify an applied-fixes head is signed")'
[[ -n "$(yq -r "${verify_step}" "$apply_workflow")" ]] ||
  fail "apply-signed-fixes must carry the branch-tip signature check"
[[ "$(yq -r "${verify_step} | .if // \"\"" "$apply_workflow")" == "" ]] ||
  fail "the branch-tip signature check must be ungated; gating it recreates the unreachable-fallback defect"

for privileged_step in "🔑 Generate GitHub App Token" "📄 Checkout" "📥 Download applied fixes" "Apply fixes" "📤 Commit the applied fixes"; do
  step_if="$(yq -r ".jobs.\"apply-fixes\".steps[] | select(.name == \"${privileged_step}\") | .if // \"\"" "$apply_workflow")"
  [[ "$step_if" == "\${{ inputs.fixes-created == true }}" ]] ||
    fail "step '${privileged_step}' must be gated exactly '\${{ inputs.fixes-created == true }}': ungated, an absent artifact fails every clean pull request; written bare, a string-valued input would be truthy and run the privileged path anyway"
done

# Both states of `fixes-created` must be instantiated in CI, not merely declared. The false arm is
# the one that regresses silently: it is the only path on which the tip check runs alone, and a
# static assertion cannot tell whether the step actually executed. That job passes no App key, so
# it also fails if the gating regresses and the token step runs.
flag_off='.jobs."test-apply-signed-fixes-verifies-without-a-patch"'
[[ "$(yq -r "${flag_off}.with.\"fixes-created\"" "$ci_workflow")" == "false" ]] ||
  fail "CI must instantiate apply-signed-fixes with fixes-created=false, the arm where the tip check runs alone"
[[ "$(yq -r "${flag_off}.secrets // \"none\"" "$ci_workflow")" == "none" ]] ||
  fail "the fixes-created=false self-test must pass no App key; that absence is what makes a gating regression fail it"

echo "PASS: validate-go signed fixes are on by default and for the org-required direct run, opt-out per caller, collision-free, strict when read-only, and fail-closed in sequence"
