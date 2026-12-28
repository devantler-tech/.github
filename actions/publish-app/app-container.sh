#!/usr/bin/env bash
# Return a fixed yq selector for the named container in a workload manifest.
app_container_selector() {
  local kind
  kind="$(yq '.kind' "$1")" || return 1
  if [[ "$kind" == CronJob ]]; then
    printf '%s\n' '.spec.jobTemplate.spec.template.spec.containers[] | select(.name == strenv(APP_NAME))'
  else
    printf '%s\n' '.spec.template.spec.containers[] | select(.name == strenv(APP_NAME))'
  fi
}
