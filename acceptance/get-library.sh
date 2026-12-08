#!/bin/sh
# Fetch and verify one release of a native neoc module for this machine, and only then place its library:
#
#   NEOC=/path/to/neoc sh get-library.sh <name> <version> <target> <release-url> [folder]
#
# For example `sh get-library.sh hyper 0.1.0 x86_64-unknown-linux-gnu https://github.com/.../releases/download/v0.1.0`.
# The library ends as <folder>/<name>.so (default native/). Nothing is placed unless every check passes, and a
# library already there is left as it was. Checked, in this order, each with its own message and exit status 1:
#   tools      each program the script uses is on PATH (reported one at a time)
#   machine    this is Linux, and <target> is this machine's target: x86_64-unknown-linux-gnu on x86-64, and so on
#   checksum   the .sha256 is one line, "<sha256>  neoc-<name>-<version>-<target>.tar.gz", naming exactly the archive
#              expected here, and its digest is the digest of the archive's bytes (nothing is opened otherwise)
#   archive    the archive holds exactly neoc-<name>.so, types/<name>.d.luau and manifest.json, as regular files
#   manifest   manifest.json is JSON whose top level (not a nested field) has "name", "version" and "target" equal to
#              the ones asked for, "library" and "types" naming those two members, and no repeated or extra key
#   library    the library's ELF header says the architecture of this machine and of <target>
#   abi        `neoc module check` accepts the library, and prints exactly the "abi" the manifest holds
# NEOC names the neoc binary that will run the library (default `neoc` on PATH); it is not run on the library until
# the checks before the last one have passed, and it only reads the file. The library is read out of the verified
# archive by the checker, never extracted by `tar`.
set -eu
die() { echo "get-library: $*" >&2; exit 1; }
[ "$#" -ge 4 ] || die "usage: get-library.sh <name> <version> <target> <release-url> [folder]"
n=$1 v=$2 t=$3 u=$4 dest=${5:-native}
neoc=${NEOC:-neoc}

for tool in curl python3 uname od awk mktemp sed grep tr wc; do
  command -v "$tool" > /dev/null 2>&1 || die "needs '$tool' on PATH"
done
command -v "$neoc" > /dev/null 2>&1 || die "needs neoc (NEOC=$neoc): it reads the library's ABI"
if command -v sha256sum > /dev/null 2>&1; then sum="sha256sum"
elif command -v shasum > /dev/null 2>&1; then sum="shasum -a 256"
else die "needs 'sha256sum' or 'shasum' on PATH"; fi

# machine: ELF machine number (2 bytes, little-endian) of an x86-64 or arm64 library
[ "$(uname -s)" = Linux ] || die "this is $(uname -s): native neoc modules are for Linux here (Windows has none)"
case "$(uname -m)" in
  x86_64 | amd64) here=x86_64-unknown-linux-gnu machine=62 ;;
  aarch64 | arm64) here=aarch64-unknown-linux-gnu machine=183 ;;
  *) die "unsupported machine $(uname -m)" ;;
esac
[ "$t" = "$here" ] || die "target $t is not this machine's target $here: take the row for this machine"

a=neoc-$n-$v-$t.tar.gz
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT HUP INT TERM
(cd "$work" && curl -fsSLO "$u/$a" && curl -fsSLO "$u/$a.sha256") || die "cannot download $u/$a and $a.sha256"

# checksum: bound to the archive expected here, by name and by bytes, before anything is opened
[ "$(wc -l < "$work/$a.sha256" | tr -d ' ')" = 1 ] || die "$a.sha256 is not one line: '<sha256>  $a'; nothing was unpacked"
line=$(cat "$work/$a.sha256")
listed=${line%%  *} named=${line#*  }
printf '%s' "$listed" | grep -Eq '^[0-9a-f]{64}$' && [ "$line" = "$listed  $named" ] ||
  die "$a.sha256 does not read '<64 hex digits>  $a' (it reads '$line'); nothing was unpacked"
[ "$named" = "$a" ] || die "checksum file names '$named', not the expected archive $a; nothing was unpacked"
have=$($sum "$work/$a" | awk '{ print $1 }')
[ "$have" = "$listed" ] ||
  die "checksum mismatch: $a does not match its .sha256 (the archive is $have, the file says $listed); nothing was unpacked"

# archive and manifest: read by the checker from the verified bytes; the library is written out under its own name
mkdir "$work/x"
python3 -B -I - "$work/$a" "$a" "$n" "$v" "$t" "$work/x" > "$work/abi" 2> "$work/check.err" <<'PY' || die "$(cat "$work/check.err")"
import json, sys, tarfile

path, archive, name, version, target, out = sys.argv[1:]
library, types = f"neoc-{name}.so", f"types/{name}.d.luau"


def fail(message):
    sys.exit(message)


def unique(pairs):
    keys = [k for k, _ in pairs]
    if len(keys) != len(set(keys)):
        fail(f"manifest.json of {archive} repeats a key")
    return dict(pairs)


try:
    with tarfile.open(path, "r:gz") as tar:
        members = tar.getmembers()
        names = sorted(m.name for m in members)
        if names != sorted([library, types, "manifest.json"]) or not all(m.isfile() for m in members):
            fail(f"{archive} does not hold exactly {library}, {types} and manifest.json as regular files (it holds {names})")
        if any(m.size > 512 << 20 for m in members):
            fail(f"a member of {archive} is over 512 MiB")
        read = {m.name: tar.extractfile(m).read() for m in members}
except (tarfile.TarError, OSError, EOFError) as error:
    fail(f"{archive} is not a readable .tar.gz: {error}")
try:
    manifest = json.loads(read["manifest.json"].decode("utf-8"), object_pairs_hook=unique)
except ValueError as error:
    fail(f"manifest.json of {archive} is not JSON: {error}")
if not isinstance(manifest, dict):
    fail(f"manifest.json of {archive} is not a JSON object")
for key, want in (("name", name), ("version", version), ("target", target), ("library", library), ("types", types)):
    if manifest.get(key) != want:
        fail(f'manifest.json of {archive} does not say "{key}": "{want}" at its top level (it says {json.dumps(manifest.get(key))})')
expected = {"name", "version", "target", "abi", "neoc", "library", "types"}
if set(manifest) != expected:
    fail(f"manifest.json of {archive} has the keys {sorted(manifest)}, not exactly {sorted(expected)}")
for key in ("abi", "neoc"):
    if not isinstance(manifest[key], str) or not manifest[key] or "\n" in manifest[key]:
        fail(f'manifest.json of {archive} has no usable "{key}" string')
with open(f"{out}/{library}", "wb") as f:
    f.write(read[library])
print(manifest["abi"])
PY
mabi=$(cat "$work/abi")

lib=$work/x/neoc-$n.so
magic=$(od -An -tx1 -N4 "$lib" | tr -d ' \n')
[ "$magic" = 7f454c46 ] || die "the library is not an ELF file (it starts $magic): it was not built for Linux"
built=$(od -An -tu1 -j18 -N2 "$lib" | awk '{ print $1 + 256 * $2 }')
if [ "$built" != "$machine" ]; then
  case "$built" in 183) of="arm64" ;; 62) of="x86-64" ;; *) of="machine $built" ;; esac
  case "$machine" in 183) want="arm64" ;; *) want="x86-64" ;; esac
  die "wrong target: the library in $a is built for $of (ELF machine $built), but $t needs $want (machine $machine)"
fi
abi=$("$neoc" module check "$lib" --name "$n" 2>&1) || die "neoc refuses the library: $abi"
[ "$abi" = "$mabi" ] || die "ABI mismatch: neoc reads '$abi' from the library, the manifest says $mabi"

mkdir -p "$dest" && mv "$lib" "$dest/$n.so"
echo "$a: checksum OK, target $t, $abi: $dest/$n.so"
