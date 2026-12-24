#!/usr/bin/env bash
#
# Checks rendered manifests with `crossplane resource validate`, against the packages and CRDs that
# the schema sources declare. An unknown field, a wrong type and a kind no source covers all fail.
#
# Environment:
#   MANIFESTS         rendered manifests file
#   SCHEMAS           newline-separated local files or https:// addresses
#   CROSSPLANE_IMAGE  image with Crossplane's built-in schemas
#   CROSSPLANE_BIN    optional: use this crossplane binary instead of downloading the pinned one
#   CROSSPLANE_CACHE_DIR  optional: reuse downloaded schemas between runs
# Exit: 0 every resource is valid, 1 a resource is invalid or has no schema, 2 an input, a source
#       or the download is unusable, so nothing was checked.

set -euo pipefail

CLI_VERSION="v2.5.0"

unusable() {
  echo "::error::validate-crossplane-manifests: $1" >&2
  exit 2
}

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

manifests="${MANIFESTS:-}"
[ -n "${manifests}" ] && [ -f "${manifests}" ] || unusable "manifests file not found: '${manifests}'"
[ -n "${CROSSPLANE_IMAGE:-}" ] || unusable "crossplane-image is empty"

# has_kind <file>: whether any document in it has a kind. An empty file reads as one null document.
has_kind() {
  local kinds
  kinds="$(yq e -N '.kind' "$1")" && grep -qvE '^(null)?$' <<<"${kinds}"
}

yq e '.' "${manifests}" >/dev/null || unusable "manifests do not parse: ${manifests}"
has_kind "${manifests}" || unusable "manifests hold no resources: ${manifests}"
# The crossplane CLI accepts a List without looking at its items, so they would pass unchecked.
lists="$(yq e -N 'select(.kind == "*List" and has("items")) | .kind' "${manifests}")" || unusable "manifests do not parse: ${manifests}"
[ -z "${lists}" ] || unusable "manifests wrap resources in a List; give each resource its own document: ${manifests}"

# Collect the packages and definitions from every source. Other documents in a source, such as an
# ImageConfig beside a Provider, carry no schema and are left out.
declares='select(
  (.apiVersion == "pkg.crossplane.io/*" and (.kind == "Provider" or .kind == "Configuration" or .kind == "Function"))
  or (.apiVersion == "apiextensions.k8s.io/*" and .kind == "CustomResourceDefinition")
  or (.apiVersion == "apiextensions.crossplane.io/*" and .kind == "CompositeResourceDefinition"))'
sources=0
: >"${work}/schemas.yaml"
while IFS= read -r source; do
  source="${source#"${source%%[![:space:]]*}"}"
  source="${source%"${source##*[![:space:]]}"}"
  [ -n "${source}" ] || continue
  sources=$((sources + 1))
  file="${work}/source-${sources}.yaml"
  case "${source}" in
    https://*)
      curl -fsSL --proto '=https' --proto-redir '=https' --retry 3 --max-time 60 -o "${file}" -- "${source}" ||
        unusable "could not read the schema source ${source}"
      ;;
    *://*) unusable "a schema source must be a local file or an https:// address: ${source}" ;;
    *) cp -- "${source}" "${file}" 2>/dev/null || unusable "could not read the schema source ${source}" ;;
  esac
  yq e "${declares}" "${file}" >"${file}.schemas" || unusable "the schema source does not parse: ${source}"
  has_kind "${file}.schemas" || unusable "the schema source declares no package or definition: ${source}"
  # A moving tag or a missing version could pass today and fail in the cluster tomorrow.
  packages="$(yq e -N 'select(.apiVersion == "pkg.crossplane.io/*") | "package=" + (.spec.package // "")' "${file}.schemas")"
  while IFS= read -r package; do
    [ -n "${package}" ] || continue
    package="${package#package=}"
    [[ "${package}" =~ ^[^@[:space:]]+:v?[0-9]+\.[0-9]+\.[0-9]+[^@[:space:]]*(@sha256:[0123456789abcdef]{64})?$ ]] ||
      unusable "a package must name an exact version, such as example.org/provider:v1.2.3 (got '${package}' in ${source})"
    echo "Checking against ${package}"
  done <<<"${packages}"
  {
    printf -- '---\n'
    cat "${file}.schemas"
  } >>"${work}/schemas.yaml"
done <<<"${SCHEMAS:-}"
[ "${sources}" -gt 0 ] || unusable "schemas names no source"

crossplane="${CROSSPLANE_BIN:-}"
if [ -z "${crossplane}" ]; then
  case "$(uname -s)-$(uname -m)" in
    Linux-x86_64) platform=linux_amd64 checksum=065dd6b40c9ea5fc71e49900d5c924cc0bec7f58375922ddbde6b402f292347e ;;
    Linux-aarch64) platform=linux_arm64 checksum=2ae3bfe43206e47454c2634dace1427bd35794f616619e8f34ce23ce5b811dfd ;;
    Darwin-arm64) platform=darwin_arm64 checksum=6e0e00370fce82299b931fabee8559eed8a79446172ceb2c24c6d1d76f76fb8c ;;
    *) unusable "no pinned crossplane binary for $(uname -s) $(uname -m)" ;;
  esac
  crossplane="${work}/crossplane"
  curl -fsSL --proto '=https' --proto-redir '=https' --retry 3 -o "${crossplane}" \
    "https://cli.crossplane.io/stable/${CLI_VERSION}/bin/${platform}/crossplane" ||
    unusable "could not download the crossplane CLI ${CLI_VERSION}"
  echo "${checksum}  ${crossplane}" | shasum -a 256 --check --status ||
    unusable "the downloaded crossplane CLI does not match its pinned checksum"
  chmod +x "${crossplane}"
fi

"${crossplane}" resource validate "${work}/schemas.yaml" "${manifests}" \
  --error-on-missing-schemas \
  --crossplane-image "${CROSSPLANE_IMAGE}" \
  --cache-dir "${CROSSPLANE_CACHE_DIR:-${work}/cache}" || exit 1
