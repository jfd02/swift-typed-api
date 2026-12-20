#!/bin/sh
set -eu

# Compile the fixtures against the runtime under test. Their published
# manifests point at the last release, which lacks newly generated APIs.
cd "$(dirname "$0")/.."
stage=$(mktemp -d)
trap 'rm -r "$stage"' EXIT
mkdir "$stage/AllPackages"
cp -R Tests/Support/AllPackages/Package.swift Tests/Support/AllPackages/Package.resolved Tests/Support/AllPackages/Sources "$stage/AllPackages/"
cp -R Tests/Support/Snapshots "$stage/"
ln -s "$PWD" "$stage/swift-typed-api"
for manifest in "$stage"/Snapshots/*/Package.swift; do
    sed 's|\.package(url: "https://github.com/jfd02/swift-typed-api", from: "[^"]*")|.package(path: "../../swift-typed-api")|' "$manifest" > "$stage/manifest"
    mv "$stage/manifest" "$manifest"
done
swift build --package-path "$stage/AllPackages" --scratch-path "$PWD/.build-allpackages"
