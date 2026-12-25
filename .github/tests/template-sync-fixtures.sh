#!/usr/bin/env bash
# Shared by the template sync tests: disposable repositories and the parts of the offline `gh` they
# all need. Sourced by the tests, and by their fake `gh` through TEMPLATE_SYNC_FIXTURES.
export TEMPLATE_SYNC_FIXTURES="${BASH_SOURCE[0]}"

# Create a Git repository at $1 on main that commits without the host's identity or signing.
init_repo() {
  git init -q -b main "$1"
  git -C "$1" config user.name "Test User"
  git -C "$1" config user.email "test@example.com"
  git -C "$1" config commit.gpgsign false
}

# Read one `gh api` call into method, endpoint and accept, log it, and exit on any other argument.
# shellcheck disable=SC2034 # The fake gh that sources this file reads all three.
parse_gh_api_call() {
  [[ "${1:-}" == "api" ]] || exit 91
  shift
  method=GET endpoint="" accept=""
  while (($#)); do
    case "$1" in
    -X | --method)
      method="$2"
      shift 2
      ;;
    --input)
      [[ "$2" == "-" ]] || exit 92
      shift 2
      ;;
    -H | --header)
      accept="$2"
      shift 2
      ;;
    --*) exit 90 ;;
    *)
      [[ -z "$endpoint" ]] || exit 93
      endpoint="$1"
      shift
      ;;
    esac
  done
  printf '%s %s\n' "$method" "$endpoint" >>"$FAKE_GH_LOG"
}

# Answer a tree request the way GitHub does: the base tree with each posted blob written over it.
create_posted_tree() {
  local payload index count entry blob i
  payload="$(cat)"
  index="$(mktemp)"
  GIT_INDEX_FILE="$index" git read-tree "$(jq -er '.base_tree' <<<"$payload")"
  count="$(jq '.tree | length' <<<"$payload")"
  for ((i = 0; i < count; i++)); do
    entry="$(jq -c ".tree[$i]" <<<"$payload")"
    [[ "$(jq -r '.type' <<<"$entry")" == "blob" ]] || exit 98
    blob="$(jq -j '.content' <<<"$entry" | git hash-object -w --stdin)"
    GIT_INDEX_FILE="$index" git update-index --add \
      --cacheinfo "$(jq -r '.mode' <<<"$entry"),$blob,$(jq -r '.path' <<<"$entry")"
  done
  jq -n --arg sha "$(GIT_INDEX_FILE="$index" git write-tree)" '{sha:$sha}'
  rm -f "$index"
}
