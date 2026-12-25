#!/usr/bin/env bash
# Run a guard against fixtures it must refuse, for the named reason, and inputs it must accept.
# Sourced; the caller sets guard, fixtures (a directory) and status=0. A failure sets status=1.
# shellcheck disable=SC2034,SC2154 # guard, fixtures and status belong to the caller.

check() {
  local fixture="$1" expected="$2" out rc
  local path="$fixtures/$fixture"

  if [[ ! -f "$path" ]]; then
    echo "::error::fixture $path is missing — the negative test cannot prove the gate bites"
    status=1
    return
  fi

  out="$(bash "$guard" "$path" 2>&1)" && rc=0 || rc=$?

  if [[ "$rc" -eq 0 ]]; then
    echo "::error file=$path::the guard PASSED a deliberately-bad fixture — it has stopped biting. Expected it to report: $expected"
    status=1
  elif ! grep -qF "$expected" <<<"$out"; then
    echo "::error file=$path::the guard failed, but not for the expected reason. Expected a message containing: $expected"
    while IFS= read -r line; do echo "    got: $line"; done <<<"$out"
    status=1
  else
    echo "blocks $fixture ✅"
  fi
}

passes() {
  local label="$1" path="$2" out rc
  if [[ ! -f "$path" ]]; then
    echo "::error::$path is missing — the accept-side control cannot run"
    status=1
    return
  fi
  out="$(bash "$guard" "$path" 2>&1)" && rc=0 || rc=$?
  if [[ "$rc" -eq 0 ]]; then
    echo "passes $label ✅"
  else
    echo "::error file=$path::the guard REJECTS $label; the negative fixtures above prove nothing about a gate that fails everything"
    while IFS= read -r line; do echo "    got: $line"; done <<<"$out"
    status=1
  fi
}
