#!/bin/sh
set -eu

# Compile the generated packages exactly as shipped, including the runtime
# revision a standalone consumer resolves.
cd "$(dirname "$0")/.."
swift build --package-path Tests/Support/AllPackages --scratch-path "$PWD/.build-allpackages"
