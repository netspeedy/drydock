#!/usr/bin/env bash
# Build drydock-<version>.tar.gz from a git ref, with the version stamped into
# the script. The tarball is byte-for-byte reproducible, because the formula pins
# its sha256 and Release Assets may be re-run with --clobber.
#
# Usage: bash scripts/release/build-tarball.sh <version> <ref> <output-dir>
set -euo pipefail

if [ "$#" -ne 3 ]; then
  echo "usage: $0 <version> <ref> <output-dir>" >&2
  exit 2
fi
version="$1"
ref="$2"
output_dir="$3"

if [[ ! "${version}" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-rc\.[0-9]+)?$ ]]; then
  echo "unsupported version: ${version}" >&2
  exit 1
fi

name="drydock-${version}"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

git archive --format=tar --prefix="${name}/" "${ref}" drydock LICENSE README.md | tar -x -C "${work}"
sed -i.orig "s/^VERSION=\"dev\"\$/VERSION=\"${version}\"/" "${work}/${name}/drydock"
rm -f "${work}/${name}/drydock.orig"
if ! grep -qx "VERSION=\"${version}\"" "${work}/${name}/drydock"; then
  echo "couldn't stamp the version into drydock" >&2
  exit 1
fi

mkdir -p "${output_dir}"
python3 - "${work}" "${name}" "${output_dir}/${name}.tar.gz" "$(git log -1 --format=%ct "${ref}")" <<'PY'
import gzip
import os
import sys
import tarfile

work, name, dest, mtime = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
with open(dest, "wb") as raw, gzip.GzipFile(filename="", mode="wb", fileobj=raw, mtime=0) as gz:
    with tarfile.open(fileobj=gz, mode="w", format=tarfile.USTAR_FORMAT) as tar:
        for rel in [name] + sorted(os.path.join(name, f) for f in os.listdir(os.path.join(work, name))):
            path = os.path.join(work, rel)
            info = tar.gettarinfo(path, arcname=rel)
            info.mtime = mtime
            info.uid = info.gid = 0
            info.uname = info.gname = ""
            if info.isdir():
                info.mode = 0o755
                tar.addfile(info)
            else:
                info.mode = 0o755 if os.access(path, os.X_OK) else 0o644
                with open(path, "rb") as fh:
                    tar.addfile(info, fh)
PY
printf '%s\n' "${output_dir}/${name}.tar.gz"
