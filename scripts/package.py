#!/usr/bin/env python3
"""Write a native module's release archive: the same three files, the same manifest and the same name as NeoC's
`native-module-release` workflow writes (`neoc-<name>-<version>-<target>.tar.gz` holding `neoc-<name>.so`,
`types/<name>.d.luau` and `manifest.json`), plus its `.sha256`.

Unlike the workflow's, the archive is deterministic for given inputs: members are in a fixed order with fixed owners,
modes and times, and the gzip header carries the same time (SOURCE_DATE_EPOCH). That holds for the same library bytes
within a matched Linux packaging environment only (the same Python and zlib: the compressed bytes are zlib's output, and
another zlib may compress the same tar differently); the tar's own bytes are identical anywhere. The library is
reproducible only from the same source, locked dependencies, toolchain and source path.

    package.py --library L.so --types T.d.luau --name N --version V --target TRIPLE --abi "ABI" --neoc 0.3.2 --out DIR

The ABI is not computed here: it is what `neoc module check` read from the library (scripts/package.sh passes it).
Standard library only; no third-party modules are imported.
"""

import argparse
import gzip
import hashlib
import io
import json
import os
import sys
import tarfile


def build(library, types, name, version, target, abi, neoc, out, epoch, ext="so", manifest_overrides=None):
    library_name = f"neoc-{name}.{ext}"
    types_name = f"types/{name}.d.luau"
    manifest = dict(
        name=name, version=version, target=target, abi=abi, neoc=neoc, library=library_name, types=types_name
    )
    if manifest_overrides:  # for the acceptance tests, which write releases that are wrong in one field
        manifest.update(manifest_overrides)
    members = [
        (library_name, open(library, "rb").read(), 0o755),
        (types_name, open(types, "rb").read(), 0o644),
        ("manifest.json", (json.dumps(manifest, indent=2) + "\n").encode(), 0o644),
    ]
    archive = f"neoc-{name}-{version}-{target}.tar.gz"
    raw = io.BytesIO()
    with gzip.GzipFile(filename="", mode="wb", fileobj=raw, mtime=epoch, compresslevel=9) as gz:
        with tarfile.open(fileobj=gz, mode="w", format=tarfile.PAX_FORMAT) as tar:
            for member, data, mode in members:
                info = tarfile.TarInfo(member)
                info.size, info.mode, info.mtime = len(data), mode, epoch
                info.uid = info.gid = 0
                info.uname = info.gname = ""
                tar.addfile(info, io.BytesIO(data))
    os.makedirs(out, exist_ok=True)
    data = raw.getvalue()
    with open(os.path.join(out, archive), "wb") as f:
        f.write(data)
    digest = hashlib.sha256(data).hexdigest()
    # the format `shasum -a 256 -c` and `sha256sum -c` read: "<hex>  <file>"
    with open(os.path.join(out, archive + ".sha256"), "w") as f:
        f.write(f"{digest}  {archive}\n")
    return archive, digest, manifest


def main():
    p = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    for flag in ("library", "types", "name", "version", "target", "abi", "neoc", "out"):
        p.add_argument(f"--{flag}", required=True)
    p.add_argument("--ext", default="so")
    p.add_argument("--epoch", type=int, default=int(os.environ.get("SOURCE_DATE_EPOCH", "0")))
    a = p.parse_args()
    archive, digest, manifest = build(
        a.library, a.types, a.name, a.version, a.target, a.abi, a.neoc, a.out, a.epoch, a.ext
    )
    print(json.dumps(manifest, indent=2))
    print(f"{digest}  {archive}")


if __name__ == "__main__":
    sys.exit(main())
