#!/usr/bin/env bash
# Fetch the released neoc this module is pinned to (v0.3.3, Linux x86-64) and refuse it unless its bytes are the ones
# pinned here and the ones the release's own SHA256SUMS lists:
#
#   scripts/fetch-neoc.sh <folder>      # prints <folder>/neoc
#
# The pin is NeoC's tag and the binary's digest, both below; changing the NeoC version means changing both and
# Cargo.toml's two `tag`s (neoc-module, neoc-net) together.
set -euo pipefail
NEOC_TAG=v0.3.3
NEOC_ASSET=neoc-x86_64-unknown-linux-gnu
NEOC_SHA256=1ad06082fc65871654b18111d7e95c709dc206c50b445cc1953bdbaf4530c7b2
for tool in curl sha256sum grep mkdir chmod mv; do
  command -v "$tool" > /dev/null 2>&1 || { echo "fetch-neoc: needs '$tool' on PATH" >&2; exit 1; }
done
dest=${1:?usage: fetch-neoc.sh <folder>}
base=https://github.com/flying-dice/neoc/releases/download/$NEOC_TAG
mkdir -p "$dest" && cd "$dest"
curl --retry 3 -fsSL "$base/$NEOC_ASSET" -o "$NEOC_ASSET"
curl --retry 3 -fsSL "$base/SHA256SUMS" -o SHA256SUMS
grep " $NEOC_ASSET\$" SHA256SUMS | sha256sum -c - > /dev/null || { echo "fetch-neoc: $NEOC_ASSET does not match the release's SHA256SUMS" >&2; exit 1; }
echo "$NEOC_SHA256  $NEOC_ASSET" | sha256sum -c - > /dev/null || { echo "fetch-neoc: $NEOC_ASSET is not the pinned $NEOC_SHA256" >&2; exit 1; }
chmod +x "$NEOC_ASSET" && mv "$NEOC_ASSET" neoc
echo "$PWD/neoc"
