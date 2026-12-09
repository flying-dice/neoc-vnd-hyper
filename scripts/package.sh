#!/usr/bin/env bash
# Build the release library and package it for this machine's target, as NeoC's native-module-release workflow does
# for each target (build, check with the release neoc, archive, checksum), without Docker or GitHub:
#
#   NEOC=/path/to/neoc-v0.3.3 scripts/package.sh [out-dir]
#
# NEOC must be the released neoc the module is pinned to (Cargo.toml's neoc-module tag, v0.3.3): `neoc module check`
# reads the ABI from the library and refuses a library that neoc would not load. out-dir defaults to dist/. Set
# SOURCE_DATE_EPOCH for a reproducible archive (default: the time of the last commit, as the workflow's).
# Build on Linux x86-64 with glibc 2.35 or older (ubuntu-22.04, as the workflow's runner) for the library to run on
# every machine that neoc v0.3.3's own binary runs on. Cargo's target directory is CARGO_TARGET_DIR when set.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
: "${NEOC:?NEOC must name the released neoc binary the module is pinned to}"
for tool in cargo rustc python3 git sha256sum sed; do
  command -v "$tool" > /dev/null 2>&1 || { echo "package.sh: needs '$tool' on PATH" >&2; exit 1; }
done
[ -x "$NEOC" ] || { echo "package.sh: NEOC=$NEOC is not an executable" >&2; exit 1; }
out=${1:-dist}
target=$(rustc -vV | sed -n 's/^host: //p')
[ "$target" = x86_64-unknown-linux-gnu ] || { echo "this packages x86_64-unknown-linux-gnu, not $target" >&2; exit 1; }

meta=$(cargo metadata --format-version 1 --no-deps --manifest-path Cargo.toml)
read -r name version < <(python3 -B -I -c '
import json, sys
m = json.load(sys.stdin)
p = m["packages"][0]
lib = next(t for t in p["targets"] if "cdylib" in t["kind"])
print(lib["name"], p["version"])' <<<"$meta")
tdir=$(python3 -B -I -c 'import json, sys; print(json.load(sys.stdin)["target_directory"])' <<<"$meta")
[ "$name" = hyper ] || { echo "unexpected module name $name" >&2; exit 1; }

# RUSTFLAGS would replace .cargo/config.toml's rustflags (the macOS link setting)
env -u RUSTFLAGS cargo build --release --locked --lib
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/types"
cp "$tdir/release/lib$name.so" "$stage/neoc-$name.so"
cp "types/$name.d.luau" "$stage/types/$name.d.luau"

# the ABI the library was built for, read from the file by the neoc that will load it; refuses a mismatch
abi=$("$NEOC" module check "$stage/neoc-$name.so" --name "$name")
neoc_version=$("$NEOC" --version | sed -n '1s/^neoc //p')
epoch=${SOURCE_DATE_EPOCH:-$(git log -1 --format=%ct)}

python3 -B -I scripts/package.py --library "$stage/neoc-$name.so" --types "$stage/types/$name.d.luau" \
  --name "$name" --version "$version" --target "$target" --abi "$abi" --neoc "$neoc_version" \
  --out "$out" --epoch "$epoch"
archive="neoc-$name-$version-$target.tar.gz"
(cd "$out" && sha256sum -c "$archive.sha256")
echo "packaged $out/$archive ($abi)"
