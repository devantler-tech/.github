#!/usr/bin/env bash
# May this trusted bot's pull request be armed on its author alone? A botantler App opens both
# programmed updates and agents' work, because the GitHub token broker mints from either App for
# every caller (devantler-tech/monorepo ADR 0020, #5182). So a botantler pull request qualifies only
# from the repository's own copy of a branch a programmed updater uses. An agent's branch (kagent/*,
# claude/*, codex/*) never does: its work merges through the green-review gate. Every other trusted
# author keeps its existing rule.
#
# Skill updates are left out on purpose: they change what every agent is told to do, so each one is
# read before it merges (devantler-tech/monorepo#2614).
# Agent Plugins release PRs also need a review before they can publish a marketplace version (#1527).
#
# This separates the two kinds of work. It is not a boundary against a writer who picks a
# programmed branch name on purpose: such a writer can already merge with the same token.
#
# Usage: is-armable-bot-branch.sh <owner/repository> <author> <head-branch> <is-cross-repository>
#   author               `app/botantler-1` (gh pr view) or `botantler-1[bot]` (REST, events)
#   is-cross-repository  `true` or `false`
# Exit 0: may be armed. 1: may not. 2: invalid input, which callers must treat as a failure.
set -euo pipefail
if [[ $# -ne 4 || "$1" != */* || -z "$2" || -z "$3" || ! "$4" =~ ^(true|false)$ ]]; then
  echo "usage: $0 <owner/repository> <author> <head-branch> <true|false>" >&2
  exit 2
fi
repository="$1" author="$2" branch="$3" cross_repository="$4"
[[ "$author" =~ ^(app/botantler-[12]|botantler-[12]\[bot\])$ ]] || exit 0
[[ "$cross_repository" == false ]] || exit 1
case "$repository:$branch" in
devantler-tech/homebrew-tap:bump-?*) exit 0 ;;                         # Cask bumps
esac
case "$branch" in
chore/template-sync_?*) exit 0 ;; # template sync
chore/website-news) exit 0 ;;     # posts a customer wrote for their website
esac
exit 1
