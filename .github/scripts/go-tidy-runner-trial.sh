#!/usr/bin/env bash
# Exercise go mod tidy on platform-specific imports and a separate nested module.
set -euo pipefail

scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
export GOPROXY=off GOWORK=off GOMODCACHE="$scratch/module-cache"
cd "$scratch"

mkdir -p nested armdep amddep retired
cat > go.mod <<'EOF'
module example.invalid/tidy-fixture

go 1.27.0

require example.invalid/retired v0.0.0

replace (
	example.invalid/amddep => ./amddep
	example.invalid/armdep => ./armdep
	example.invalid/retired => ./retired
)
EOF

cat > nested/go.mod <<'EOF'
module example.invalid/tidy-fixture/nested

go 1.27.0

replace example.invalid/armdep => ../armdep
EOF

for dependency in armdep amddep retired; do
  printf 'module example.invalid/%s\n\ngo 1.27.0\n' "$dependency" > "$dependency/go.mod"
  printf 'package %s\n' "$dependency" > "$dependency/package.go"
done

printf 'package fixture\n' > package.go
printf 'package fixture\n\nimport _ "example.invalid/armdep"\n' > package_linux_arm64.go
printf 'package fixture\n\nimport _ "example.invalid/amddep"\n' > package_linux_amd64.go
printf 'package nested\n\nimport _ "example.invalid/armdep"\n' > nested/package_linux_arm64.go

git init -q
git add -- go.mod nested/go.mod
go mod tidy
git diff --exit-code -- nested/go.mod
go mod edit -json | jq -e '([.Require[].Path] | sort) == ["example.invalid/amddep", "example.invalid/armdep"]' >/dev/null

go -C nested mod tidy
go -C nested mod edit -json | jq -e '[.Require[].Path] == ["example.invalid/armdep"]' >/dev/null

git diff --no-ext-diff --no-color --binary -- go.mod nested/go.mod > tidy.patch
test -s tidy.patch
awk '/^diff --git / {count++} END {exit (count != 2)}' tidy.patch
patch_hash=$(sha256sum tidy.patch)
printf 'Fixture patch SHA256 %s\n' "${patch_hash%% *}"
