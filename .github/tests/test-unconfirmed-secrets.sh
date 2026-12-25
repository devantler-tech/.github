#!/usr/bin/env bash
# Prove that the shared lint reports a secret nobody could check. The SHA-pinned
# MegaLinter steps earlier in this job load the scan image.
set -euo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
image=ghcr.io/oxsecurity/megalinter-go:v10.2.0

settings() {
  yq -o=json -I=0 "$1 | pick([\"REPOSITORY_TRUFFLEHOG_COMMAND_REMOVE_ARGUMENTS\", \"REPOSITORY_TRUFFLEHOG_ARGUMENTS\"])" \
    "$root/.github/workflows/$2"
}
shared=$(settings '.jobs["scan-go"].env' validate-megalinter.yaml)
for other in "$(settings '.jobs["scan-cupcake"].env' validate-megalinter.yaml)" \
  "$(settings '.jobs.lint.steps[] | select(.id == "ml") | .env' validate-go-project.yaml)" \
  "$(settings '.jobs.lint.steps[] | select(.id == "ml") | .env' validate-go-project-readonly.yaml)"; do
  if [[ "$other" != "$shared" ]]; then
    echo 'Every shared lint must use the same TruffleHog settings.' >&2
    exit 1
  fi
done
removed=$(jq -er .REPOSITORY_TRUFFLEHOG_COMMAND_REMOVE_ARGUMENTS <<<"$shared")
added=$(jq -er .REPOSITORY_TRUFFLEHOG_ARGUMENTS <<<"$shared")

# Take MegaLinter's own options from the image, without the "filesystem" command.
default=$(docker run --rm --platform linux/amd64 --pull never --network none --entrypoint cat "$image" \
  /megalinter-descriptors/repository.megalinter-descriptor.yml |
  yq -r '.linters[] | select(.linter_name == "trufflehog") | .cli_lint_extra_args - ["filesystem"] | join(" ")')
[[ " $default " == *" $removed "* ]]
combined=" $default "
combined="${combined/ $removed / } $added"

docker run --rm --platform linux/amd64 --pull never --network none \
  -v "$root/.github/tests/unconfirmed-secrets:/tests:ro" \
  --entrypoint bash "$image" /tests/cases.sh "$default" "$combined"
