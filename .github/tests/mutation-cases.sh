#!/usr/bin/env bash
# Prove that a boundary check refuses every listed mutation, and each for its own reason.
# Sourced. Cases arrive on standard input as tab-separated rows; count grows by one per refusal.

# refuse_mutations <document.json>: rows are label, jq mutation and expected diagnostic. The caller's
# guard() must reject each mutated document and print the diagnostic.
refuse_mutations() {
  local document="$1" label mutation diagnostic rows=0
  local mutated="$1.mutated" result="$1.result"
  while IFS=$'\t' read -r label mutation diagnostic || [[ -n "$label" ]]; do
    [[ -n "$diagnostic" ]] || {
      echo "FAIL: a case needs its expected diagnostic" >&2
      exit 1
    }
    jq "$mutation" "$document" >"$mutated"
    if guard "$mutated" >"$result" 2>&1; then
      echo "FAIL: $label was accepted" >&2
      exit 1
    fi
    grep -qF "$diagnostic" "$result" || {
      echo "FAIL: $label failed for the wrong reason" >&2
      cat "$result" >&2
      exit 1
    }
    echo "PASS: rejects $label"
    count=$((${count:-0} + 1))
    rows=$((rows + 1))
  done
  ((rows > 0)) || {
    echo "FAIL: no mutation was listed" >&2
    exit 1
  }
}

# refuse_declared_secrets <bundle.json>: a reusable workflow that declares no secrets must refuse any
# declaration of one. The bundle holds that workflow under "workflow".
refuse_declared_secrets() {
  refuse_mutations "$1" <<'CASES'
required secret	.workflow.on.workflow_call.secrets.APP_PRIVATE_KEY.required=true	declare no secrets
optional App key restored	.workflow.on.workflow_call.secrets.APP_PRIVATE_KEY={required:false}	declare no secrets
another optional secret	.workflow.on.workflow_call.secrets.OTHER_KEY={required:false}	declare no secrets
empty secret declaration	.workflow.on.workflow_call.secrets={}	declare no secrets
CASES
}

# refuse_projection_mutations <directory>: rows are the document to change (production, projection or
# ci, each <directory>/<name>.json), jq mutation and expected diagnostic. The caller's check() takes
# the three documents and prints why it refuses them; its fail() stops the test.
refuse_projection_mutations() {
  local dir="$1" scope mutation diagnostic name result rows=0
  while IFS=$'\t' read -r scope mutation diagnostic || [[ -n "$scope" ]]; do
    [[ -n "$diagnostic" ]] || {
      echo "FAIL: a case needs its expected diagnostic" >&2
      exit 1
    }
    for name in production projection ci; do cp "$dir/$name.json" "$dir/m-$name.json"; done
    jq "$mutation" "$dir/$scope.json" >"$dir/m-$scope.json"
    jq -e --slurp '.[0] != .[1]' "$dir/$scope.json" "$dir/m-$scope.json" >/dev/null || fail "mutation changed nothing: $mutation"
    if result="$(check "$dir/m-production.json" "$dir/m-projection.json" "$dir/m-ci.json")"; then fail "accepted: $mutation"; fi
    grep -qF "$diagnostic" <<<"$result" || fail "wrong reason for $mutation: $result"
    count=$((${count:-0} + 1))
    rows=$((rows + 1))
  done
  ((rows > 0)) || {
    echo "FAIL: no mutation was listed" >&2
    exit 1
  }
}
