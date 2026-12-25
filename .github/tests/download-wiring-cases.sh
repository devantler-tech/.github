#!/usr/bin/env bash
# Prove that a module download test refuses broken wiring. Sourced by a test that takes the action
# file as its first argument and then checks only its wiring; the caller defines fail().

# refuse_wiring <action> <directory> <label> <yq mutation>: rerun the calling test on a mutated copy.
refuse_wiring() {
  local mutated="$2/action.yaml" label="$3" out
  cp "$1" "$mutated"
  yq -i "$4" "$mutated"
  if out="$(bash "$0" "$mutated" 2>&1)"; then
    fail "$label: accepted broken wiring"
  fi
  [[ "$out" == *'3-attempt retried module download'* ]] || fail "$label: wrong refusal: $out"
  echo "PASS: rejects $label"
}
