#!/usr/bin/env bash
# A clean consumer of a native module's release: gets the library with the README's script (acceptance/get-library.sh,
# which verifies before it places anything) in a new project that has only the released archive and a neoc binary, then
# loads the library through its alias with the grant given and withheld, makes real HTTP requests to the repository's own
# loopback fixture (acceptance/fixture.py) with it, and puts bad releases through the same script:
# a changed archive, a changed checksum, another target, another architecture, another OS and another ABI. Each bad
# release must be refused by the script, with its reason, before a library is placed in the project.
#
#   NEOC=/path/to/neoc RELEASE=/dir/with/archive+.sha256 NAME=hyper VERSION=0.1.0 \
#     WORK=/empty/or/new/dir acceptance/consume.sh
#
# NEOC is the neoc the consumer runs (any release; it is not built here). RELEASE holds neoc-<NAME>-<VERSION>-<TARGET>
# .tar.gz and its .sha256, fetched with the script's own `curl` through a file:// URL. WORK gets one project per case.
# The consumer's environment is `env -i` with HOME in the project and PATH=/usr/bin:/bin (and NEOC): no cargo, no
# LUA_CPATH, no NEOC_ALLOW, no native module anywhere but the project's native/. The only network is 127.0.0.1: the fixture
# (started here, on a free port) and a loopback port nothing listens on. Prints one line per check, then a summary; the
# exit status is 0 only when every check had the outcome it should.
set -u
for tool in python3 file ldd tar sed grep cmp curl od awk tr; do
  command -v "$tool" > /dev/null 2>&1 || { echo "consume.sh needs '$tool' on PATH" >&2; exit 2; }
done
: "${NEOC:?}" "${RELEASE:?}" "${NAME:?}" "${VERSION:?}" "${WORK:?}"
TARGET=${TARGET:-x86_64-unknown-linux-gnu}
here=$(cd "$(dirname "$0")" && pwd)
ARCHIVE="neoc-$NAME-$VERSION-$TARGET.tar.gz"
mkdir -p "$WORK" && WORK=$(cd "$WORK" && pwd)
fixture=$(mktemp -d)
python3 -B -I "$here/fixture.py" "$fixture/port" "$fixture/log" > "$fixture/out" 2>&1 &
fixture_pid=$!
trap 'kill "$fixture_pid" 2> /dev/null; rm -rf "$fixture"' EXIT
for _ in $(seq 1 100); do [ -s "$fixture/port" ] && break; sleep 0.1; done
[ -s "$fixture/port" ] || { echo "consume.sh: the fixture did not start" >&2; cat "$fixture/out" >&2; exit 2; }
PORT=$(cat "$fixture/port")
CLOSED=$(python3 -B -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
fail=0
pass() { printf 'PASS  %s\n' "$1"; }
bad() { printf 'FAIL  %s\n' "$1"; fail=$((fail + 1)); }
expect() { if [ "$2" = 0 ]; then pass "$1"; else bad "$1"; fi; } # expect <description> <status of the condition>
note() { printf 'NOTE  %s\n' "$1"; }
show() { sed 's/^/        | /' "$1" | head -"${2:-8}"; }

# every command a consumer runs, in the consumer's own environment
consumer() { # consumer <project> <command...>
  local project=$1; shift
  (cd "$project" && env -i HOME="$project/.home" PATH=/usr/bin:/bin NEOC="$NEOC" "$@")
}

# the README's script, for a target and a release folder
get_library() { # get_library <project> <release dir> [target]
  consumer "$1" sh "$here/get-library.sh" "$NAME" "$VERSION" "${3:-$TARGET}" "file://$2"
}

new_project() { # new_project <case>: an empty project outside the build, with the alias
  local project="$WORK/$1"
  rm -rf "$project" && mkdir -p "$project/.home"
  printf '{ "aliases": { "%s": "./native/%s" } }\n' "$NAME" "$NAME" > "$project/.luaurc"
  sed -e "s/__PORT__/$PORT/g" -e "s/__CLOSED__/$CLOSED/g" "$here/consumer/$NAME/main.luau" > "$project/main.luau"
  echo "$project"
}

# a release folder holding a changed copy of the genuine release: MUT_LIBRARY and MUT_MANIFEST are Python that changes
# `b` (the library's bytes) and `manifest` (a dict); the checksum is made for the changed archive, so it verifies
mutate_release() { # mutate_release <name> <library edit> <manifest edit> -> prints the folder
  local dir="$WORK/releases/$1"
  rm -rf "$dir" && mkdir -p "$dir"
  MUT_LIBRARY=$2 MUT_MANIFEST=$3 python3 -B -I - "$RELEASE/$ARCHIVE" "$dir" "$here/../scripts" <<'PY'
import json, os, sys, tarfile
archive, out, scripts = sys.argv[1:]
sys.path.insert(0, scripts)
import package
with tarfile.open(archive) as tar:
    files = {m.name: tar.extractfile(m).read() for m in tar.getmembers()}
    epoch = tar.getmembers()[0].mtime
manifest = json.loads(files["manifest.json"])
b = bytearray(files[manifest["library"]])
abi = (manifest["abi"] + "\0").encode()
name_target = manifest["target"]   # the archive keeps its name, whatever the manifest comes to say
orig_name, orig_version = manifest["name"], manifest["version"]
exec(os.environ["MUT_LIBRARY"])
exec(os.environ["MUT_MANIFEST"])
open(out + "/library", "wb").write(b)
open(out + "/types", "wb").write(files[manifest["types"]])
package.build(out + "/library", out + "/types", orig_name, orig_version, name_target,
              manifest["abi"], manifest["neoc"], out, epoch, manifest_overrides=manifest)
os.remove(out + "/library")
os.remove(out + "/types")
PY
  echo "$dir"
}

# a bad release must be refused by the script with its reason, and leave nothing in the project
refused() { # refused <case> <release dir> <reason the message must hold> [target]
  [ -f "$2/$ARCHIVE" ] && [ -f "$2/$ARCHIVE.sha256" ] || { bad "$1: the bad release to test was not made ($2)"; return; }
  local p; p=$(new_project "$1")
  mkdir -p "$p/native" && echo keep > "$p/native/$NAME.so"   # what was there before must survive the refusal
  get_library "$p" "$2" "${4:-}" > "$p/fetch.out" 2> "$p/fetch.err"; local st=$?
  [ "$st" = 1 ]; expect "$1: refused, exit $st" $?
  grep -qF -- "$3" "$p/fetch.err"; expect "$1: the reason is given: ${3}" $?
  [ "$(cat "$p/native/$NAME.so")" = keep ] && [ "$(ls "$p/native" | wc -l)" = 1 ]; expect "$1: nothing placed, and the library that was there is untouched" $?
  sed -n '1s/^/        | /p' "$p/fetch.err" | cut -c1-260
}

echo "== consumer of $ARCHIVE with $("$NEOC" --version | head -1) (commit $("$NEOC" --version | sed -n 's/^commit: //p')), $(uname -m) Linux"
echo "== neoc: $NEOC"

# --- genuine release ---------------------------------------------------------------------------------------------
p=$(new_project genuine)
get_library "$p" "$RELEASE" > "$p/fetch.log" 2>&1; s=$?
expect "get-library.sh: checksum, target, manifest, ELF machine and ABI verified, then placed ($(tr '\n' ' ' < "$p/fetch.log" | sed 's/ *$//'))" $s
[ -f "$p/native/$NAME.so" ] && [ "$(ls "$p/native" | wc -l)" = 1 ]; expect "the project holds native/$NAME.so and nothing else of the release" $?
consumer "$p" "$NEOC" module check "native/$NAME.so" --name "$NAME" > "$p/check.log" 2>&1; expect "neoc module check accepts the placed library ($(cat "$p/check.log"))" $?
consumer "$p" sh -c '! command -v cargo rustc cc gcc >/dev/null 2>&1'; expect "the consumer's environment has no Rust toolchain or C compiler" $?
consumer "$p" sh -c '[ -z "${LUA_CPATH:-}${NEOC_ALLOW:-}" ]'; expect "no LUA_CPATH or NEOC_ALLOW, and no global native module" $?
ldd "$p/native/$NAME.so" > "$p/ldd.log" 2>&1; ! grep -q "not found" "$p/ldd.log"; expect "the library resolves against the system base only ($(awk '/=>/ {print $1}' "$p/ldd.log" | tr '\n' ' ' | sed 's/ *$//'))" $?

consumer "$p" "$NEOC" run --no-prompt --allow "$NAME" main.luau > "$p/granted.out" 2> "$p/granted.err"
expect "explicit grant: exit 0" $?
cmp -s "$p/granted.out" "$here/consumer/$NAME/expected.txt"; expect "explicit grant: prints the expected $(wc -l < "$here/consumer/$NAME/expected.txt") lines (a real GET, POST, request, redirects, limits, typed errors)" $?
[ -s "$p/granted.out" ] && ! cmp -s "$p/granted.out" "$here/consumer/$NAME/expected.txt" && diff "$p/granted.out" "$here/consumer/$NAME/expected.txt" | head -10
[ -s "$p/granted.err" ] && show "$p/granted.err"

consumer "$p" "$NEOC" run --no-prompt main.luau > "$p/withheld.out" 2> "$p/withheld.err"; st=$?
[ "$st" != 0 ] && [ ! -s "$p/withheld.out" ]; expect "withheld grant: refused (exit $st), nothing printed" $?
grep -q "permission denied" "$p/withheld.err"; expect "withheld grant: the refusal says 'permission denied' ($(grep -m1 'permission denied' "$p/withheld.err" | sed 's/^ *//'))" $?
tr -s '[:space:]' ' ' < "$p/withheld.err" | grep -q -- "--allow $NAME"; expect "withheld grant: the refusal names the grant to give ('--allow $NAME')" $?
consumer "$p" "$NEOC" run --no-prompt --allow "$NAME" -e "assert(require('@$NAME'))" > /dev/null 2>&1; expect "the alias loads the module by -e as well" $?
# the requests were real: the fixture answered them, and a denied run makes none
[ "$(grep -c '^GET /hello$' "$fixture/log")" = 2 ] && grep -q '^POST /echo$' "$fixture/log" && grep -q '^PUT /method$' "$fixture/log"
expect "the owned fixture recorded the loopback requests the script made (GET /hello twice, POST /echo, PUT /method)" $?
seen=$(wc -l < "$fixture/log")
consumer "$p" "$NEOC" run --no-prompt main.luau > /dev/null 2>&1
[ "$(wc -l < "$fixture/log")" = "$seen" ]; expect "the withheld run made no request to the fixture" $?

# the grant a project holds in its own neoc.json, and an empty one that withholds it
printf '{ "allow": ["%s"] }\n' "$NAME" > "$p/neoc.json"
consumer "$p" "$NEOC" run --no-prompt main.luau > "$p/neocjson.out" 2> "$p/neocjson.err"; st=$?
[ "$st" = 0 ] && cmp -s "$p/neocjson.out" "$here/consumer/$NAME/expected.txt"; expect "the project's own neoc.json grant ({ \"allow\": [\"$NAME\"] }): exit $st, same output" $?
printf '{ "allow": [] }\n' > "$p/neoc.json"
consumer "$p" "$NEOC" run --no-prompt main.luau > "$p/empty.out" 2> "$p/empty.err"; st=$?
[ "$st" != 0 ] && [ ! -s "$p/empty.out" ] && grep -q "permission denied" "$p/empty.err"; expect "an empty neoc.json allow list refuses it (exit $st, 'permission denied')" $?
rm -f "$p/neoc.json"

# a second project beside it, with no grant: denied although the first holds one
q=$(new_project sibling)
seen=$(wc -l < "$fixture/log")
get_library "$q" "$RELEASE" > "$q/fetch.log" 2>&1
consumer "$q" "$NEOC" run --no-prompt main.luau > "$q/out" 2> "$q/err"; st=$?
[ "$st" != 0 ] && [ ! -s "$q/out" ] && grep -q "permission denied" "$q/err"; expect "a second project with the library but no grant is refused (exit $st), whatever the first one was granted" $?
[ "$(wc -l < "$fixture/log")" = "$seen" ]; expect "...and it made no request to the fixture either" $?

# --- a changed archive, a changed checksum ----------------------------------------------------------------------
tampered="$WORK/releases/tampered-archive"; rm -rf "$tampered"; mkdir -p "$tampered"
python3 -B -I - "$RELEASE/$ARCHIVE" "$tampered/$ARCHIVE" <<'PY'
import sys
data = bytearray(open(sys.argv[1], "rb").read())
data[len(data) // 2] ^= 1
open(sys.argv[2], "wb").write(data)
PY
cp "$RELEASE/$ARCHIVE.sha256" "$tampered/"
refused changed-archive "$tampered" "checksum mismatch: $ARCHIVE does not match its .sha256"

wrongsum="$WORK/releases/changed-checksum"; rm -rf "$wrongsum"; mkdir -p "$wrongsum"
cp "$RELEASE/$ARCHIVE" "$wrongsum/"
python3 -B -I - "$RELEASE/$ARCHIVE.sha256" "$wrongsum/$ARCHIVE.sha256" <<'PY'
import sys
text = open(sys.argv[1]).read()
first = text[0]
open(sys.argv[2], "w").write(("1" if first == "0" else "0") + text[1:])   # always a different first digit
PY
[ "$(cut -c1 "$wrongsum/$ARCHIVE.sha256")" != "$(cut -c1 "$RELEASE/$ARCHIVE.sha256")" ]; expect "the changed checksum differs from the genuine one in its first digit" $?
refused changed-checksum "$wrongsum" "checksum mismatch: $ARCHIVE does not match its .sha256"

# --- another target ------------------------------------------------------------------------------------------------
refused wrong-row-target "$RELEASE" "target aarch64-unknown-linux-gnu is not this machine's target $TARGET: take the row for this machine" aarch64-unknown-linux-gnu

rel=$(mutate_release manifest-target 'pass' 'manifest["target"] = "aarch64-unknown-linux-gnu"')
refused manifest-target "$rel" "manifest.json of $ARCHIVE does not say \"target\": \"$TARGET\""

# --- another architecture: an arm64 library in an archive that is otherwise sound (its checksum verifies) -----------
rel=$(mutate_release wrong-architecture 'b[18:20] = (183).to_bytes(2, "little")' 'pass')
refused wrong-architecture "$rel" "wrong target: the library in $ARCHIVE is built for arm64 (ELF machine 183), but $TARGET needs x86-64 (machine 62)"
# what neoc itself does with that library, were it placed by hand: recorded, not relied on
p=$(new_project wrong-architecture-forced)
mkdir -p "$p/native" && tar xzf "$rel/$ARCHIVE" -O "neoc-$NAME.so" > "$p/native/$NAME.so"
consumer "$p" "$NEOC" module check "native/$NAME.so" --name "$NAME" > "$p/check.log" 2>&1; st=$?
note "forced into place, neoc module check exits $st ($(head -1 "$p/check.log")): it reads the ABI and entry symbols, not the machine, so the target is not its to refuse (design 009's 'built for arm64, linux_x64 needs x64' is future neoc packaging logic)"
consumer "$p" "$NEOC" run --no-prompt --allow "$NAME" main.luau > "$p/run.out" 2> "$p/run.err"; st=$?
[ "$st" != 0 ] && [ ! -s "$p/run.out" ]; expect "forced into place, neoc run fails before any script code runs, exit $st ($(sed -n '1s/^ *//p' "$p/run.err" | cut -c1-120))" $?

# --- another OS: not an ELF file at all ----------------------------------------------------------------------------
rel=$(mutate_release wrong-os 'b[0:4] = bytes([0xcf, 0xfa, 0xed, 0xfe])' 'pass')
refused wrong-os "$rel" "the library is not an ELF file (it starts cffaedfe): it was not built for Linux"

# --- another ABI: the library built for another mlua (the manifest agrees with the library) -------------------------
rel=$(mutate_release incompatible-abi 'at = bytes(b).find(abi); b[at + len(abi) - 2] = ord("9")' 'manifest["abi"] = manifest["abi"][:-1] + "9"')
want_abi=$(tar xzf "$RELEASE/$ARCHIVE" -O manifest.json | sed -n 's/.*"abi": "\(.*\)",/\1/p')
refused incompatible-abi "$rel" "neoc refuses the library: error: native module $NAME"
# the message names both ABIs: the library's and this neoc's
p="$WORK/incompatible-abi"
grep -qF "was built for \`${want_abi%?}9\`, but this neoc is \`$want_abi\`" "$p/fetch.err"; expect "incompatible-abi: the message names both ABIs (\`${want_abi%?}9\` and \`$want_abi\`)" $?

# --- a manifest that disagrees with the library --------------------------------------------------------------------
rel=$(mutate_release manifest-abi 'pass' 'manifest["abi"] = manifest["abi"][:-1] + "9"')
refused manifest-abi "$rel" "ABI mismatch: neoc reads '$want_abi' from the library, the manifest says ${want_abi%?}9"

# --- a sidecar that names another file, and a manifest whose decoy is a nested field -----------------------------------
# the digest is the genuine archive's, so a check that only compares digests (or `sha256sum -c`, which reads the name
# from the sidecar) would accept it: the name must be the expected archive's
other="$WORK/releases/sidecar-other-name"; rm -rf "$other"; mkdir -p "$other"
cp "$RELEASE/$ARCHIVE" "$other/"
printf '%s  %s\n' "$(cut -d' ' -f1 "$RELEASE/$ARCHIVE.sha256")" "neoc-$NAME-9.9.9-$TARGET.tar.gz" > "$other/$ARCHIVE.sha256"
refused sidecar-other-name "$other" "checksum file names 'neoc-$NAME-9.9.9-$TARGET.tar.gz', not the expected archive $ARCHIVE"
bare="$WORK/releases/sidecar-no-name"; rm -rf "$bare"; mkdir -p "$bare"
cp "$RELEASE/$ARCHIVE" "$bare/"
cut -d' ' -f1 "$RELEASE/$ARCHIVE.sha256" > "$bare/$ARCHIVE.sha256"
refused sidecar-no-name "$bare" "does not read '<64 hex digits>  $ARCHIVE'"

# a top-level value that is wrong while a nested decoy object says the right one: a substring search finds the decoy
rel=$(mutate_release decoy-target 'pass' 'manifest["decoy"] = {"name": manifest["name"], "version": manifest["version"], "target": manifest["target"], "abi": manifest["abi"]}; manifest["target"] = "aarch64-unknown-linux-gnu"')
refused decoy-target "$rel" "manifest.json of $ARCHIVE does not say \"target\": \"$TARGET\" at its top level"
rel=$(mutate_release decoy-extra-field 'pass' 'manifest["decoy"] = {"name": manifest["name"], "target": manifest["target"]}')
refused decoy-extra-field "$rel" "manifest.json of $ARCHIVE has the keys"
rel=$(mutate_release decoy-library 'pass' 'manifest["library"] = "types/" + manifest["name"] + ".d.luau"')
refused decoy-library "$rel" "does not say \"library\": \"neoc-$NAME.so\" at its top level"
rel=$(mutate_release decoy-abi 'pass' 'manifest["decoy"] = {"abi": manifest["abi"]}; manifest["abi"] = manifest["abi"][:-1] + "9"')
refused decoy-abi "$rel" "manifest.json of $ARCHIVE has the keys"

echo
if [ "$fail" = 0 ]; then echo "consumer: every check had the outcome it should"; else echo "consumer: $fail check(s) FAILED"; fi
exit $((fail > 0))
