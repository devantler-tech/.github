#!/usr/bin/env bash
#
# Self-test for validate.sh. Good manifests must pass, and
# each seeded defect must fail for its own reason, so an unrelated error never counts as a catch.
# The cases share one schema cache; only the first run downloads the Crossplane image.

set -euo pipefail

action="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fixtures="${action}/testdata"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
export CROSSPLANE_CACHE_DIR="${work}/cache"
export CROSSPLANE_IMAGE="xpkg.crossplane.io/crossplane/crossplane:v2.4.3"
failures=0

# expect <name> <exit> <reason> <manifests> <schemas>
expect() {
  local got=0
  MANIFESTS="$4" SCHEMAS="$5" bash "${action}/validate.sh" >"${work}/log" 2>&1 || got=$?
  if [ "${got}" = "$2" ] && grep -qF -- "$3" "${work}/log"; then
    echo "ok   $1 (exit $2)"
  else
    echo "FAIL $1: want exit $2 and '$3', got exit ${got}" >&2
    cat "${work}/log" >&2
    failures=$((failures + 1))
  fi
}

crd="${fixtures}/definition.yaml"
good="${fixtures}/good.yaml"
provider() { # <file> <package>
  printf 'apiVersion: pkg.crossplane.io/v1\nkind: Provider\nmetadata:\n  name: seeded\nspec:\n  package: "%s"\n' "$2" >"$1"
}

expect "good manifests pass" 0 "0 failure cases" "${good}" "${crd}"
expect "blank lines and indentation in the source list are ignored" 0 "0 failure cases" "${good}" $'\n  '"${crd}"$'  \n\n'

expect "an unknown field fails" 1 'unknown field: "extra"' "${fixtures}/unknown-field.yaml" "${crd}"
sed 's/size: 3/size: "3"/' "${good}" >"${work}/type.yaml"
expect "a wrong type fails" 1 "spec.size in body must be of type integer" "${work}/type.yaml" "${crd}"
sed '/size: 3/d; s/^spec:$/spec: {}/' "${good}" >"${work}/required.yaml"
expect "a missing required field fails" 1 "spec.size: Required value" "${work}/required.yaml" "${crd}"
{
  cat "${good}"
  printf -- '---\napiVersion: example.net/v1\nkind: Seeded\nmetadata:\n  name: seeded\n'
} >"${work}/kind.yaml"
expect "a kind without a schema fails" 1 "could not find CRD/XRD for: example.net/v1, Kind=Seeded" "${work}/kind.yaml" "${crd}"

expect "a missing manifests file is unusable" 2 "manifests file not found" "${work}/absent.yaml" "${crd}"
: >"${work}/empty.yaml"
expect "empty manifests are unusable, not a pass" 2 "manifests hold no resources" "${work}/empty.yaml" "${crd}"
{
  printf 'apiVersion: v1\nkind: List\nitems:\n  - '
  sed '1!s/^/    /' "${fixtures}/unknown-field.yaml"
} >"${work}/list.yaml"
expect "resources wrapped in a List are refused, not skipped" 2 "wrap resources in a List" "${work}/list.yaml" "${crd}"
expect "no source is unusable" 2 "schemas names no source" "${good}" $'\n  \n'
expect "a missing source is unusable" 2 "could not read the schema source" "${good}" "${work}/absent.yaml"
expect "one missing source beside a good one is unusable" 2 "could not read the schema source" "${good}" "${crd}"$'\n'"${work}/absent.yaml"
expect "a source without a schema is unusable" 2 "declares no provider or definition" "${good}" "${good}"
expect "plain http is refused" 2 "must be a local file or an https:// address" "${good}" "http://example.org/crd.yaml"

printf 'apiVersion: pkg.crossplane.io/v1\nkind: Configuration\nmetadata:\n  name: seeded\nspec:\n  package: example.org/configuration:v1.0.0\n' >"${work}/configuration.yaml"
expect "a Configuration alone is unusable" 2 "declares no provider or definition" "${good}" "${work}/configuration.yaml"

# Packages: an exact version is required. v1.0.0 is a published, immutable release.
package="ghcr.io/devantler-tech/provider-healthchecks"
provider "${work}/exact.yaml" "${package}:v1.0.0"
expect "a package with an exact version is used" 0 "Checking against ${package}:v1.0.0" "${good}" "${crd}"$'\n'"${work}/exact.yaml"
provider "${work}/digest.yaml" "${package}:v1.0.0@sha256:0000000000000000000000000000000000000000000000000000000000000000"
expect "a digest that is not the release's fails" 1 "MANIFEST_UNKNOWN" "${good}" "${crd}"$'\n'"${work}/digest.yaml"
for package_ref in "${package}" "${package}:latest" "${package}:v1" "${package}:v1.0.0@sha256:short" ""; do
  provider "${work}/moving.yaml" "${package_ref}"
  expect "package '${package_ref}' is unusable" 2 "must name an exact version" "${good}" "${work}/moving.yaml"
done
printf 'apiVersion: pkg.crossplane.io/v1\nkind: Provider\nmetadata:\n  name: seeded\nspec: {}\n' >"${work}/none.yaml"
expect "a provider without a package is unusable" 2 "must name an exact version" "${good}" "${work}/none.yaml"

[ "${failures}" -eq 0 ] || {
  echo "${failures} case(s) failed" >&2
  exit 1
}
echo "validate-crossplane-manifests: all cases passed"
