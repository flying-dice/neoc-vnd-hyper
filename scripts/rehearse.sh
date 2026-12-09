#!/usr/bin/env bash
# The release dress rehearsal for Linux x86-64 (RELEASING.md), end to end, without Docker or GitHub:
#
#   NEOC=/path/to/neoc-v0.3.3 [CONSUMER_NEOC=/path/to/another/neoc] scripts/rehearse.sh [out-dir]
#
# lint and unit tests, the archive (scripts/package.sh) into out-dir (default dist/), its acceptance checks
# (scripts/accept.py), the spec against the library unpacked from it, and a clean consumer (acceptance/consume.sh) run
# by NEOC and, when set, by CONSUMER_NEOC (projects under CONSUMER_WORK, default a new temporary folder). Stops at the first failure; exit status 0 only when everything passed.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
for tool in cargo rustc python3 git tar sha256sum readelf objdump file ldd curl od awk; do
  command -v "$tool" > /dev/null 2>&1 || { echo "rehearse.sh: needs '$tool' on PATH" >&2; exit 1; }
done
: "${NEOC:?NEOC must name the released neoc binary the module is pinned to}"
out=$(mkdir -p "${1:-dist}" && cd "${1:-dist}" && pwd)
version=$(sed -n 's/^version = "\(.*\)"/\1/p' Cargo.toml | head -1)
archive="neoc-hyper-$version-x86_64-unknown-linux-gnu.tar.gz"
step() { printf '\n==== %s\n' "$*"; }

step "format, lint and unit tests (Luau embedded; the declarations and every doc example included)"
cargo fmt --check
cargo clippy --locked --all-targets --no-default-features -- -D warnings
cargo test --locked --lib --no-default-features

step "package"
scripts/package.sh "$out"

step "acceptance of the archive"
python3 -B -I scripts/accept.py "$out/$archive"

step "the spec, against the library unpacked from the archive"
unpacked=$(mktemp -d)
trap 'rm -rf "$unpacked"' EXIT
tar xzf "$out/$archive" -C "$unpacked" neoc-hyper.so
SPEC_LIBRARY="$unpacked/neoc-hyper.so" cargo test --locked --test spec

work=${CONSUMER_WORK:-$(mktemp -d)}
n=0
for consumer in "$NEOC" ${CONSUMER_NEOC:+"$CONSUMER_NEOC"}; do
  n=$((n + 1))
  step "a clean consumer, running $consumer"
  RELEASE="$out" NAME=hyper VERSION="$version" WORK="$work/neoc-$n" NEOC="$consumer" acceptance/consume.sh
done
step "rehearsal passed: $out/$archive"
sha256sum "$out/$archive"
