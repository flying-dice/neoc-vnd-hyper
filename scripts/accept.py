#!/usr/bin/env python3
"""Acceptance checks for a hyper release archive: what a publisher verifies before anything is published.

    NEOC=/path/to/neoc-v0.3.2 scripts/accept.py dist/neoc-hyper-0.1.0-x86_64-unknown-linux-gnu.tar.gz

The archive is the package (design 009, "A native package"): the library, its types and a manifest naming the target
and the ABI, with a `.sha256` beside it. Checked, in this order:

  checksum    the .sha256 verifies the archive's bytes; if it does not, nothing in the archive is opened and the
              acceptance stops there
  layout      exactly neoc-<name>.so, types/<name>.d.luau and manifest.json, owned by root, the library executable
  manifest    name, version (Cargo.toml's), target, neoc release, and the library's and types' paths
  abi         the manifest's ABI is what `neoc module check` reads from the library, is the neoc binary's own, and is
              the string compiled into the library
  types       the archive's declarations are the repository's, which the unit tests keep equal to the schema
  elf         the library is an x86-64 Linux shared object, links only its target's system base libraries, needs no
              glibc newer than 2.35 (the release runner's) and exports `luaopen_<name>` and `neoc_module_abi`
  refusals    the checks refuse what they exist to refuse: a library built for another architecture or OS, and one
              with another ABI (which `neoc module check` refuses too)
  repeatable  packaging the same library again, here, gives the same archive bytes (the compressed bytes are claimed
              only within this matched Linux packaging environment: same Python and zlib)

Also checked, from the repository: the README's consumer script is acceptance/get-library.sh, byte for byte, and its
alias declaration command gives the declarations an alias needs.

Standard library only, apart from `neoc` itself, `readelf` and `objdump`, each reported if missing. Exit status 0 only when every check passes.
"""

import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
import package  # noqa: E402  (the packager the archive was written with)

NAME = "hyper"
TARGET = "x86_64-unknown-linux-gnu"
# the system base of the target: what every x86-64 glibc Linux has, and nothing else
BASE = {"libc.so.6", "libm.so.6", "libgcc_s.so.1", "libdl.so.2", "libpthread.so.0", "librt.so.1", "ld-linux-x86-64.so.2"}
GLIBC_MAX = (2, 35)
failures = []


def check(name, ok, detail=""):
    print(f"{'PASS' if ok else 'FAIL'}  {name}" + (f": {detail}" if detail and not ok else ""))
    if not ok:
        failures.append(name)


def run(*cmd):
    return subprocess.run(cmd, capture_output=True, text=True)


def cargo_version():
    text = open(os.path.join(ROOT, "Cargo.toml")).read()
    return re.search(r'^version = "([^"]+)"', text, re.M).group(1)


def elf(path, target=TARGET):
    """The reasons a file is not a library for `target`; empty when it is one."""
    data = open(path, "rb").read()
    why = []
    if data[:4] != b"\x7fELF":
        return [f"not an ELF file (magic {data[:4].hex()}): a library for another OS"]
    if data[4] != 2 or data[5] != 1:
        why.append("not 64-bit little-endian")
    machine = int.from_bytes(data[18:20], "little")
    if machine != 62:
        why.append(f"built for machine {machine} ({'arm64' if machine == 183 else 'not x86-64'}), {target} needs x86-64")
    if int.from_bytes(data[16:18], "little") != 3:
        why.append("not a shared object")
    if why:
        return why
    needed = re.findall(r"\(NEEDED\)\s+Shared library: \[(.+?)\]", run("readelf", "-d", path).stdout)
    extra = sorted(set(needed) - BASE)
    if extra:
        why.append(f"not self-contained, links {', '.join(extra)}")
    symbols = run("objdump", "-T", path).stdout
    glibc = max((tuple(map(int, v.split("."))) for v in re.findall(r"GLIBC_(\d+(?:\.\d+)+)", symbols)), default=(0,))
    if glibc > GLIBC_MAX:
        why.append("needs glibc " + ".".join(map(str, glibc)) + ", newer than 2.35")
    for symbol in (f"luaopen_{NAME}", "neoc_module_abi"):
        if not re.search(rf"\b{symbol}\b", symbols):
            why.append(f"exports no {symbol}")
    return why


def repository_checks(types):
    """The README's consumer script is the one the consumer tests run, and its alias command does what it says."""
    readme = open(os.path.join(ROOT, "README.md"), encoding="utf-8").read()
    script = open(os.path.join(ROOT, "acceptance", "get-library.sh"), encoding="utf-8").read()
    check("the README's consumer script is acceptance/get-library.sh, byte for byte", script in readme)
    command = re.search(r"^(sed 's\|\^declare require.*)$", readme, re.M)
    check("the README gives a command that makes the declarations accept the alias", command is not None)
    if command:
        with tempfile.TemporaryDirectory() as scratch:
            os.makedirs(os.path.join(scratch, "types"))
            open(os.path.join(scratch, "types", f"{NAME}.d.luau"), "wb").write(types)
            done = subprocess.run(["sh", "-c", command.group(1)], cwd=scratch, capture_output=True, text=True)
            made = open(os.path.join(scratch, f"{NAME}.alias.d.luau"), encoding="utf-8").read() if done.returncode == 0 else ""
        plain = f'declare require: ((path: "{NAME}") -> {NAME})'
        aliased = plain + chr(10) + chr(9) + f'& ((path: "@{NAME}") -> {NAME})'
        check("...and it keeps every declaration and adds the aliased require", made == types.decode().replace(plain, aliased), made[-200:])


def main(archive):
    neoc = os.environ.get("NEOC") or sys.exit("NEOC must name the released neoc binary")
    for tool in (neoc, "readelf", "objdump", "sh", "sed"):
        if shutil.which(tool) is None:
            sys.exit(f"accept.py needs '{tool}' on PATH" + (" (NEOC)" if tool == neoc else ""))
    directory, basename = os.path.split(os.path.abspath(archive))
    version = cargo_version()
    check("archive is named neoc-<name>-<version>-<target>.tar.gz", basename == f"neoc-{NAME}-{version}-{TARGET}.tar.gz", basename)
    raw = open(archive, "rb").read()

    # checksum
    line = open(archive + ".sha256").read()
    digest, _, listed = line.strip().partition("  ")
    check("checksum file is '<sha256>  <archive>'", listed == basename and re.fullmatch(r"[0-9a-f]{64}", digest) is not None, line)
    check("checksum verifies the archive", digest == hashlib.sha256(raw).hexdigest())
    if failures:
        print()
        print("acceptance: FAILED: " + ", ".join(failures) + " (stopped: an archive that fails its checksum is not opened)")
        return 1

    # layout
    with tarfile.open(archive) as tar:
        members = tar.getmembers()
        files = {m.name: tar.extractfile(m).read() for m in members}
    check("exactly the library, the types and the manifest, in that order",
          [m.name for m in members] == [f"neoc-{NAME}.so", f"types/{NAME}.d.luau", "manifest.json"], str([m.name for m in members]))
    check("owned by root, the library executable, the rest not",
          all(m.uid == m.gid == 0 and m.uname == m.gname == "" for m in members)
          and [m.mode for m in members] == [0o755, 0o644, 0o644])
    check("every member has one time", len({m.mtime for m in members}) == 1)

    # manifest
    manifest = json.loads(files["manifest.json"])
    check("manifest keys", list(manifest) == ["name", "version", "target", "abi", "neoc", "library", "types"], str(list(manifest)))
    check("manifest names the module and Cargo.toml's version", (manifest["name"], manifest["version"]) == (NAME, version), str(manifest))
    check("manifest target is the archive's", manifest["target"] == TARGET)
    neoc_version = run(neoc, "--version").stdout.splitlines()[0].removeprefix("neoc ")
    check("manifest neoc is the release that checked the library", manifest["neoc"] == neoc_version, f"{manifest['neoc']} vs {neoc_version}")
    check("manifest paths are members", manifest["library"] in files and manifest["types"] in files)

    with tempfile.TemporaryDirectory() as scratch:
        library = os.path.join(scratch, manifest["library"])
        open(library, "wb").write(files[manifest["library"]])

        # abi
        checked = run(neoc, "module", "check", library, "--name", NAME)
        check("neoc module check accepts the library", checked.returncode == 0, checked.stderr)
        check("manifest abi is what neoc module check read from the library", manifest["abi"] == checked.stdout.strip(), checked.stdout)
        own = run(neoc, "module", "abi").stdout.strip()
        check("manifest abi is the neoc binary's own", manifest["abi"] == own, own)
        check("the library carries that abi string", (manifest["abi"] + "\0").encode() in files[manifest["library"]])

        # types
        check("types are the repository's", files[manifest["types"]] == open(os.path.join(ROOT, "types", f"{NAME}.d.luau"), "rb").read())

        # elf
        problems = elf(library)
        check("library is an x86-64 Linux shared object with a system base only, exporting the entry and the abi", not problems, "; ".join(problems))

        # refusals
        for label, edit, expect in [
            ("another architecture", lambda b: b[:18] + (183).to_bytes(2, "little") + b[20:], "arm64"),
            ("another OS", lambda b: b"\xcf\xfa\xed\xfe" + b[4:], "another OS"),
        ]:
            bad = os.path.join(scratch, "bad.so")
            open(bad, "wb").write(edit(files[manifest["library"]]))
            problems = elf(bad)
            check(f"the ELF check refuses a library built for {label}", bool(problems) and expect in problems[0], str(problems))
        stale = bytearray(files[manifest["library"]])
        marker = (manifest["abi"] + "\0").encode()
        at = bytes(stale).find(marker)
        stale[at + len(marker) - 2] = ord("9") if stale[at + len(marker) - 2] != ord("9") else ord("8")
        bad = os.path.join(scratch, "stale.so")
        open(bad, "wb").write(stale)
        refused = run(neoc, "module", "check", bad, "--name", NAME)
        check("neoc module check refuses a library built for another ABI, naming both",
              refused.returncode == 1 and "was built for" in refused.stderr and own in refused.stderr, refused.stderr)
        # repeatable
        types = os.path.join(scratch, "types.d.luau")
        open(types, "wb").write(files[manifest["types"]])
        again = package.build(library, types, NAME, version, TARGET, manifest["abi"], manifest["neoc"], scratch,
                              members[0].mtime)[1]
        check("packaging the same library again in this environment gives the same archive bytes", again == digest, again)

    repository_checks(files[manifest["types"]])

    print()
    print("acceptance: " + ("FAILED: " + ", ".join(failures) if failures else "all checks passed"))
    return 1 if failures else 0


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    sys.exit(main(sys.argv[1]))
