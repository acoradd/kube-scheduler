#!/usr/bin/env bash
# Retargets src/go.mod onto a given Kubernetes release so the same code base
# can be built against several minors (see the k8s matrix in CI).
#
# Usage: hack/set-k8s-version.sh 1.35.9
set -euo pipefail

version="${1:?usage: $0 <kubernetes version, e.g. 1.35.9>}"
version="${version#v}"
staging="v0.${version#1.}" # k8s.io/kubernetes v1.X.Y <=> staging modules v0.X.Y

cd "$(dirname "$0")/../src"

# Indirect requirements are dropped so `go mod tidy` recomputes them from the
# target release's dependency graph instead of keeping newer versions around.
sed -E -i '/\/\/ indirect\r?$/d' go.mod

# The staging modules to pin are taken from the target release's own go.mod
# (where they are replaced by ./staging/src/...), so modules added or removed
# upstream are picked up without maintaining the list by hand.
upstream_dir="$(go mod download -json "k8s.io/kubernetes@v${version}" | sed -nE 's/^[[:space:]]*"Dir": "(.*)",?$/\1/p')"
upstream_mod="${upstream_dir}/go.mod"

drops=()
for mod in $(awk '/=> k8s\.io\// { print $1 }' go.mod); do
	drops+=(-dropreplace="${mod}")
done
[ ${#drops[@]} -eq 0 ] || go mod edit "${drops[@]}"
{
	echo
	echo "replace ("
	awk -v v="${staging}" '/=> \.\/staging\/src\// { printf "\t%s => %s %s\n", $1, $1, v }' "${upstream_mod}"
	echo ")"
} >> go.mod

edits=(-require="k8s.io/kubernetes@v${version}")
for mod in $(awk '/^[[:space:]]+k8s\.io\/[^ ]+ v0\./ && !/=>/ { print $1 }' go.mod); do
	edits+=(-require="${mod}@${staging}")
done
# Follow upstream's minimum Go version too: older releases are built with a Go
# release that may be older than the minimum of the one src/go.mod targets.
edits+=(-go="$(awk '$1 == "go" { print $2 }' "${upstream_mod}")")

# Build with the Go release upstream uses for this Kubernetes release.
if [ -f "${upstream_dir}/.go-version" ]; then
	edits+=(-toolchain="go$(tr -d '[:space:]' < "${upstream_dir}/.go-version")")
fi
go mod edit "${edits[@]}"
go mod tidy

# go only switches to a newer toolchain on its own, pin it explicitly in CI.
toolchain="$(awk '$1 == "toolchain" { print $2 }' go.mod)"
if [ -n "${GITHUB_ENV:-}" ] && [ -n "${toolchain}" ]; then
	echo "GOTOOLCHAIN=${toolchain}" >> "${GITHUB_ENV}"
fi
