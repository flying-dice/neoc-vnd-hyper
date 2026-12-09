# hyper for neoc

[![Live CI status](https://github.com/flying-dice/neoc-vnd-hyper/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/flying-dice/neoc-vnd-hyper/actions/workflows/ci.yml)

<a href="https://github.com/flying-dice/neoc-vnd-hyper/actions/workflows/ci.yml">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/flying-dice/neoc-vnd-hyper/metrics/dashboard.dark.svg">
    <img alt="Module health: independent feature and unit coverage, platform validation and module benchmark history. See CI for details." src="https://raw.githubusercontent.com/flying-dice/neoc-vnd-hyper/metrics/dashboard.light.svg" width="420">
  </picture>
</a>

Feature coverage measures source lines exercised by the Gherkin `.feature` files; unit coverage measures source lines exercised by Rust unit tests independently. Performance tracks the module's own timings per Linux architecture. The dashboard is read from the repository's dedicated `metrics` branch, which the shared native-module CI workflow updates after each push or manual run on `main`; a measurement that CI could not collect is shown as unavailable. The CI badge above is live.

An HTTP client as a native [neoc](https://github.com/flying-dice/neoc) module, required through a Luau alias and granted
by its library name, `hyper`. It ships as a shared library (`.so`, `.dylib` on macOS); nothing is linked into neoc. It
is the client half of the `vnd:hyper` module of earlier neoc releases, whose source is recoverable from this
repository's history (commit `549d3f4b3a602e0e3aec52e6a95be75910746d40`, see [Recovered from history](#recovered-from-history)):
the same three functions, options, response and typed errors, on the same transport,
[`neoc-net`](https://github.com/flying-dice/neoc/tree/v0.3.2/crates/neoc-net), which is also what `@neoc/http` is built on.

Hyper is the standalone HTTP native module exemplar for the
[native-module template](https://github.com/flying-dice/neoc-module-template): it follows the template's layout, pins and
CI, and keeps its own API and releases. The old `_legacy/` folder is gone from the current tree.

## Get the library

Each release has one archive per machine, with a `.sha256` next to it: the library, its types and a `manifest.json`
naming the target and the ABI. Nothing fetches it for you. Windows has no build, because native modules are not
supported there.

**Released: v0.1.0, Linux x86-64 only** (`x86_64-unknown-linux-gnu`, glibc 2.35 or later, like neoc's own binaries).
Save this script as `get-library.sh` (it is [`acceptance/get-library.sh`](acceptance/get-library.sh), which the
repository's consumer tests run) and run it once per machine, in your project:

```sh
NEOC=$(command -v neoc) sh get-library.sh hyper 0.1.0 x86_64-unknown-linux-gnu \
  https://github.com/flying-dice/neoc-vnd-hyper/releases/download/v0.1.0
```

<details>
<summary><code>get-library.sh</code> in full</summary>

```sh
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
```

</details>

It leaves the library at `native/hyper.so`, and only after every check has passed. The checksum file must name exactly
the archive the script asked for (`neoc-hyper-0.1.0-x86_64-unknown-linux-gnu.tar.gz`) and its digest must be that
archive's, before anything is opened; the manifest is parsed as JSON and its top-level `name`, `version`, `target`,
`library` and `types` must be the expected ones (a nested or extra field cannot stand in), the archive must hold exactly
the three members, and `neoc module check` must print exactly the manifest's `abi`. The repository's consumer receipt,
[`acceptance/consumer/hyper/expected.txt`](acceptance/consumer/hyper/expected.txt), is the output a clean project gets
from real requests to the loopback fixture once the library is in place.

**Future releases.** A new tag `v<version>` needs a new `version` in `Cargo.toml` (v0.1.0 stays as released). The shared
NeoC v0.3.2 reusable Release workflow then attaches `neoc-hyper-<version>-<target>.tar.gz` and its `.sha256` for these
four targets:

| machine | `<target>` | library |
|---|---|---|
| Linux x86-64 | `x86_64-unknown-linux-gnu` | `.so` |
| Linux arm64 | `aarch64-unknown-linux-gnu` | `.so` |
| macOS x86-64 | `x86_64-apple-darwin` | `.dylib` |
| macOS arm64 | `aarch64-apple-darwin` | `.dylib` |

**Installing a future archive.** `get-library.sh` above is Linux only: it refuses any other OS, looks only for a `.so`
and an ELF header, and it is not a macOS path. For a macOS archive (`.dylib`), follow the portable install in the
template's [Get the library](https://github.com/flying-dice/neoc-module-template#get-the-library-for-your-readme)
section with `<name>` = `hyper`, `<owner>/<repo>` = `flying-dice/neoc-vnd-hyper` and your machine's row; it checks the
`.sha256`, then puts the library at `native/hyper.dylib` and the declarations at `native/types/hyper.d.luau`. The
`./native/hyper` alias in [Use it](#use-it) finds either extension. A Linux archive of a later version can use
`get-library.sh` with that version (it installs the library only) or the same portable install. No macOS archive exists
yet.

Running Release by hand on `main` (workflow dispatch) only validates the packaging: it builds, checks and packages the
archives and publishes nothing; a release is published only by a tag. Until a new tag exists, v0.1.0 is the only
release.

## Use it

Make the library an alias in the project's `.luaurc`, and grant it by its name, either in the project's `neoc.json` or
on the command line:

```json
{ "aliases": { "hyper": "./native/hyper" } }
```

```json
{ "allow": ["hyper"] }
```

```sh
neoc run --allow hyper main.luau
```

```lua
local hyper = require("@hyper")
local resp, err = hyper.get("http://127.0.0.1:8080/health", { timeout = 5 })
if resp == nil then
    print(err.kind, err.message) -- "connect", "timed_out", "too_large", ...
    return
end
print(resp.status, resp.headers["content-type"], resp.body, resp.url)
```

**What the grant means.** A native library has the process's full power: a script that holds `hyper` can reach any host
the machine can, and the module has no allow-list of its own (neither had `vnd:hyper`: redirects may lead from `https`
to `http`, to the local network or to the machine itself). The grant is per app (its `neoc.json`, or `--allow`); give it
to the apps that need an HTTP client, and no others. Anyone who can replace `native/hyper.so` can run code with that
grant, so trust where the file came from: `get-library.sh` checks the archive against its `.sha256`, and a sealed app
(`neoc build --sha256 linux_x64:native/hyper.so=<digest>`) pins it by digest.

### The API

```
hyper.get(url, opts?)                   -> response | nil, error
hyper.post(url, body?, opts?)           -> response | nil, error
hyper.request(method, url, body?, opts?) -> response | nil, error
```

- **Response** `{ status, headers, body, url }`: `headers` has one value under each lower-case name (a header sent
  twice is joined with `", "`, `set-cookie` with `"\n"`), `body` is the bytes that came (never decompressed), `url` is
  the last URL of the redirect chain. A 4xx or 5xx is a response, not an error.
- **Error** `{ kind, message, op, <what the kind carries> }`, `tostring(err)` is `hyper.get: <kind>: <message>`. Kinds:
  `invalid_input`, `invalid_url`, `connect`, `tls`, `timed_out` (`limit`: `connect_timeout`, `idle_timeout`, `timeout`
  or `system`), `too_many_redirects` (`max_redirects`), `too_large` (`max_body`), `connection_lost`, `bad_response`,
  `other`. The kind is the same on every platform; the message is for a log.
- **Options** `headers`, `ca_pem`, `connect_timeout` (10 s), `idle_timeout` (60 s), `timeout` (none), `follow_redirects`
  (true), `max_redirects` (16), `max_body` (64 MiB). A misspelt or mistyped option raises (`hyper.get: argument #2
  'opts'`); what a type cannot say (a timeout of 0, PEM with no certificate, a bad header name) is `invalid_input`.
- **Body** a string or a buffer, sent byte for byte; `post` with none says `Content-Length: 0`. `request` takes any
  method (a standard one in any case is the standard one).
- **Bounded transport.** It does not hang (10 s to connect, 60 s without data, `timeout` for the whole request), does
  not follow more than 16 redirects, does not read more than 64 MiB, does not decompress. Credentials do not follow a
  redirect to another origin; idle connections are reused only for requests with no credentials of their own, and only
  within one Lua state.

[`types/hyper.d.luau`](types/hyper.d.luau) (also in the release archive) are the luau-lsp declarations, generated from
the API's Rust signatures and doc comments. They declare `require("hyper")` only, so luau-lsp rejects
`require("@hyper")` with them as they are. The generated file is not edited; make a project copy that also accepts the
alias, and give that copy to luau-lsp as its definitions file:

```sh
cd /path/to/this/repository   # or wherever types/hyper.d.luau is
sed 's|^declare require: ((path: "hyper") -> hyper)$|&\n\t\& ((path: "@hyper") -> hyper)|' types/hyper.d.luau > hyper.alias.d.luau
```

`scripts/accept.py` runs that command and checks that the copy holds every declaration plus the aliased `require`; it
has not been loaded into luau-lsp here. The declarations are not at `native/types/hyper.d.luau` after the v0.1.0
`get-library.sh` run: that script installs only `native/hyper.so`, and discards the archive it verified. Two ways to have
them there:

- **v0.1.0:** fetch the archive again, check it against its `.sha256`, and extract only the declarations (for a later
  Linux archive, change `v` and `t`):

  ```sh
  v=0.1.0 t=x86_64-unknown-linux-gnu
  a=neoc-hyper-$v-$t.tar.gz
  u=https://github.com/flying-dice/neoc-vnd-hyper/releases/download/v$v
  curl -fsSLO "$u/$a" && curl -fsSLO "$u/$a.sha256" && sha256sum -c "$a.sha256" &&
    mkdir -p native && tar xzf "$a" -C native types/hyper.d.luau && rm "$a" "$a.sha256"
  ```

  This checks the digest only (not the manifest and ABI checks of `get-library.sh`, which the first run already did for
  the same archive); nothing is extracted unless it prints `OK`. Or use the repository's `types/hyper.d.luau` at tag
  `v0.1.0`, the same file the archive holds.
- **Future standard archives:** the template's portable install (see "Installing a future archive" above) already puts
  them at `native/types/hyper.d.luau`.

For the file at `native/types/hyper.d.luau`, the template's equivalent of the `sed` above is:

```sh
awk '{ print } $0 == "declare require: ((path: \"hyper\") -> hyper)" { printf "\t& ((path: \"@hyper\") -> hyper)\n" }' \
  native/types/hyper.d.luau > hyper.alias.d.luau
```

### Native HTTP client boundaries

The client is the same code path with the same tests (see Develop). What a native module cannot have, it does not:

- **A call blocks.** Native module mode has no mlua `async` or `send`, so a call cannot yield the script's coroutine.
  `get`, `post` and `request` block the calling script until the response is complete or a limit passes: the limits
  above, so a call always ends, and `timeout` is what makes it end by a time. Other coroutines of the same script do not
  run meanwhile (in a NeoCloud app, the handler holds its worker for that long). The requests run on two worker
  threads (`neoc-hyper`) of a runtime the module starts at the first call and keeps for the life of the process.
- **A body can be a buffer.** `vnd:hyper` refused one; the current mlua-ir `Bytes` takes a string or a buffer.
- **Nothing hooks the engine's lifecycle.** Shutting a VM down closes its idle pooled connections (the pool lives in the
  VM's registry), but cannot abort a call that is waiting; the limits do.
- **`serve` is not here** (next section).

### Not ported

`vnd:hyper`'s **server** (`serve(listener, handler)`, `Server`, `Request`, `Reply`, `ServerError`: `src/server.rs` and
its tests in `src/tests.rs` at commit `549d3f4b3a602e0e3aec52e6a95be75910746d40`, see
[Recovered from history](#recovered-from-history)) is **not ported**. It takes a `std:net` `TcpListener` and runs the
handler on the engine's own scheduler and lifecycle (`Life`), both linked-crate interfaces that no longer exist and that
a native module, built without `async`, cannot reach. A server for the native form needs a design of its own (a
blocking `serve` that runs the handler in the caller, over a listener the module opens itself); nothing here pretends
otherwise. That port starts from the real code in history.

## Develop

Building needs Rust 1.100 or later, the minimum of the pinned `neoc-net` (the kit image has it). The official checks run
in the NeoC v0.3.2 module kit, from the repository root; CI runs them (doctor, the spec with the bench, both coverage
gates, the unit benches on Linux, and the spec on macOS). Release is narrower: it builds, checks and packages each
archive and runs the spec against the library unpacked from it, and it does not run the other CI gates (the bench,
coverage, the unit benches). Each command builds what it tests and writes reports to `bench/out/`. These are the
commands; this README does not report their results:

```sh
kit() { docker run --rm -v "$PWD:/work" -v neoc-kit-cache:/cache ghcr.io/flying-dice/neoc-module-kit:0.3.2 "$@"; }
kit doctor --strict             # the pins and the DRY rules; builds nothing
kit lint                        # rustfmt's default style and clippy -D warnings
kit spec --no-bench             # quick local path: build, then every feature; needs no Lute
kit spec --coverage --no-bench  # feature coverage: 100% of src/ lines, through the features alone
kit coverage-units              # unit coverage: 100% of src/ lines, through the unit tests alone
kit units                       # instructions per call (the unit benches)
```

**The bench needs a Lute.** Plain `kit spec` also benches against Lute v1.0.0's own HTTP client (`@lute/net`) on a
loopback server both sides share (`bench/kit.toml`), and fails without it: the kit image does not embed that Lute, and
the kit never looks for one on `PATH`. It wants the pinned release binary, named by `LUTE`. On Linux x86-64, fetch the
release asset into a new, empty folder, check both digests (the zip's and the binary's, the ones the hosted CI checks),
and mount the binary read-only:

```sh
d=$(mktemp -d)
curl -fsSL https://github.com/luau-lang/lute/releases/download/v1.0.0/lute-linux-x86_64.zip -o "$d/lute.zip" &&
  echo "de7a6dab06b21df572c49257ec24a4cf1ecd54fb854de856aa377a1188255c95  $d/lute.zip" | sha256sum -c - &&
  unzip -q -j "$d/lute.zip" lute -d "$d/bin" &&
  echo "93a37a76e9419079c65f2f5934537520041b201c934ad386eb4087311e32bf57  $d/bin/lute" | sha256sum -c - &&
  chmod +x "$d/bin/lute" &&
  docker run --rm -v "$PWD:/work" -v neoc-kit-cache:/cache -v "$d/bin/lute:/usr/local/bin/lute:ro"     -e LUTE=/usr/local/bin/lute ghcr.io/flying-dice/neoc-module-kit:0.3.2 spec
```

The hosted CI does the same: it pins Lute v1.0.0, fetches its linux-x86-64 release asset and checks its digest and the
binary's before mounting it (the path above is a sample from that pinned release asset). The reference is reported NOT
MEASURED on linux/arm64, where Lute's published binary is unoptimised and the kit refuses it. Without the kit,
`NEOC_REGENERATE=1 cargo test --lib --no-default-features` rewrites `types/` after an API change and `cargo fmt`
formats in the style `lint` checks. The only network any of this touches is 127.0.0.1 (the Lute download above aside).

**What the bench measures.** Four requests (`bench/workloads.lua`: a 512-byte GET, a 1 MiB GET, a 64 KiB POST echoed
back, and a redirect to the small GET), each timed through `require("hyper")` under neoc and through Lute's `@lute/net`
(libcurl, `bench/bench.lute.luau`) under Lute, against one loopback HTTP/1.1 keep-alive server both sides start
(`bench/server.py`, Python's standard library, so `python3` must be on `PATH`; it is in the kit image). Both sides run
pinned to one CPU with the server on it, so what is compared is the whole call, server included. Each side does what it
does by default: Hyper reuses an idle connection within a Lua state, so any difference in connection handling is part of
the result. The kit gates every operation at `max_ratio = 1.5` (warn over `1.1`) of Lute's time and requires both sides
to return the same status and body (`bench/workloads.lua`'s `verdict`). `benches/units.rs` counts instructions of the
module's own calls: two refusals that never open a socket, and loopback GETs and a POST against a server of its own.

**Historical package acceptance.** `scripts/` and `acceptance/` hold the manual rehearsal built for the v0.1.0 package
(Linux x86-64 only); CI and Release (above) are the primary path, and these remain for rehearsing an archive by hand:

```sh
neoc=$(scripts/fetch-neoc.sh tools)                    # neoc v0.3.2, by digest
NEOC=$neoc scripts/rehearse.sh dist                    # lint, tests, archive, acceptance, spec, clean consumer
```

`scripts/rehearse.sh` runs lint and the unit tests, `scripts/package.sh` (the archive and its checksum),
`scripts/accept.py` (the archive's checksum, layout, manifest, ABI, ELF target and refusals; its repeatable-bytes check
holds only in the matched Linux packaging environment), the spec against the library unpacked from the archive, and
`acceptance/consume.sh`: a fresh project that has only the archive and a `neoc`, gets the library through
`get-library.sh`, makes real requests to the owned loopback fixture (`acceptance/fixture.py`) with the grant given,
withheld, and set in `neoc.json`, and puts a changed archive, a changed checksum, another target, another architecture,
another OS and another ABI through the same script. It needs neoc v0.3.2 itself: that release's `neoc-module-spec`
finds the library on `LUA_CPATH`, which later neoc builds no longer read.

## NeoC version

This module builds against NeoC v0.3.2, pinned in four places that the kit refuses to see differ: `neoc-module`,
`neoc-net` and `neoc-module-spec` in `Cargo.toml` (`tag = "v0.3.2"`, locked in `Cargo.lock`), `ci.yml`
(`native-module-ci.yml@v0.3.2` with `neoc: 0.3.2`), `release.yml` (`native-module-release.yml@v0.3.2` with
`neoc: 0.3.2`) and the kit image (`:0.3.2`). `scripts/fetch-neoc.sh` fetches that tag's neoc binary and refuses it unless
it is the pinned digest. The ABI is `neoc-module/1 luau/740 mlua/0.12.2`. To move to a newer NeoC, change them all
together, run `cargo update -p neoc-module`, and rebuild.

## Recovered from history

The crate as the NeoC monorepo pinned it, commit
[`549d3f4b3a602e0e3aec52e6a95be75910746d40`](https://github.com/flying-dice/neoc-vnd-hyper/tree/549d3f4b3a602e0e3aec52e6a95be75910746d40)
("Initialize the HTTP pool without borrowing VM app data"), is in this repository's history (the `develop` branch ends
there; the released [v0.1.0](https://github.com/flying-dice/neoc-vnd-hyper/releases/tag/v0.1.0) is the client's first
native release and is unchanged). Commit `4f6b240` ("Move everything into `_legacy/`")
moved its files unchanged (`git diff -M --stat 549d3f4 4f6b240` shows eight renames and no content change); the current
tree no longer holds `_legacy/`, and every old file stays recoverable:

```sh
git show 549d3f4b3a602e0e3aec52e6a95be75910746d40:src/server.rs      # any path of that commit
git ls-tree -r --name-only 549d3f4b3a602e0e3aec52e6a95be75910746d40  # all of them
```

The port started from it: that commit's `src/client.rs` is [`src/client.rs`](src/client.rs), the API types of its
`src/lib.rs` are [`src/lib.rs`](src/lib.rs), and its `src/client/tests.rs` is [`src/client_tests.rs`](src/client_tests.rs).

## Licence

MIT or Apache-2.0, at your option, as NeoC: [LICENSE-MIT](LICENSE-MIT), [LICENSE-APACHE](LICENSE-APACHE).
