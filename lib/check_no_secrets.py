#!/usr/bin/env python3
"""Refuse to ship a package that carries keys or a server's secrets.

    python3 -I lib/check_no_secrets.py PATH...

PATH is a staged directory or a single archive. Looks inside wheels, zips,
APKs and tar archives (recursively) and fails (exit 1) on:

  - a PEM private key with key material (a bare "BEGIN PRIVATE KEY" string in
    library code, as in cryptography's ssh.py, is not a key and is ignored)
  - keystores: *.key *.p12 *.pfx *.jks *.keystore *.bks
  - a server's config.yml, a .env file, SSH private keys
  - a filled-in MediaMTX webhook token (the templates carry MTX_TOKEN)

Third-party test fixtures (paths under a tests/ or test/ directory) are
skipped. Every installer and offline build calls this just before it packs,
so a key left in a working tree or a payload directory never leaves the
build host.
"""
import io
import os
import re
import sys
import tarfile
import zipfile

PEM_KEY = re.compile(
    rb"-----BEGIN (?:RSA |EC |DSA |OPENSSH |ENCRYPTED )?PRIVATE KEY-----\r?\n"
    rb"(?:[A-Za-z0-9-]+: [^\r\n]*\r?\n)*\r?\n?[A-Za-z0-9+/=]{40,}"
)
BAD_NAME = re.compile(
    r"(\.(key|p12|pfx|jks|keystore|bks)$)|(^|/)(config\.yml|\.env|id_rsa|id_ecdsa|id_ed25519)$",
    re.I,
)
FIXTURE = re.compile(r"(^|/|!)tests?/", re.I)
MTX_TOKEN = re.compile(rb"[?&]token=(?!MTX_TOKEN\b)[A-Za-z0-9_-]{16,}")
ARCHIVE = re.compile(r"\.(whl|zip|apk|jar|aar|tar|tgz|tar\.gz|tar\.xz|tar\.bz2|txz)$", re.I)

problems = []


def check(path, data):
    if FIXTURE.search(path):
        return
    if BAD_NAME.search(path):
        problems.append(f"key/secret file: {path}")
    if PEM_KEY.search(data):
        problems.append(f"PEM private key: {path}")
    if path.endswith((".yml", ".yaml", ".conf")) and MTX_TOKEN.search(data):
        problems.append(f"MediaMTX token filled in: {path}")
    if ARCHIVE.search(path):
        walk_archive(path, data)


def walk_archive(path, data):
    try:
        if re.search(r"\.(whl|zip|apk|jar|aar)$", path, re.I):
            with zipfile.ZipFile(io.BytesIO(data)) as z:
                for info in z.infolist():
                    if not info.is_dir():
                        check(f"{path}!{info.filename}", z.read(info))
        else:
            with tarfile.open(fileobj=io.BytesIO(data)) as tf:
                for m in tf:
                    if m.isfile():
                        f = tf.extractfile(m)
                        if f:
                            check(f"{path}!{m.name}", f.read())
    except (zipfile.BadZipFile, tarfile.TarError, EOFError, OSError) as e:
        problems.append(f"could not open {path} to check it: {e.__class__.__name__}")


def main(paths):
    for top in paths:
        if os.path.isdir(top):
            for root, _dirs, files in os.walk(top):
                for name in files:
                    full = os.path.join(root, name)
                    if os.path.islink(full):
                        continue
                    with open(full, "rb") as fh:
                        check(os.path.relpath(full, top), fh.read())
        else:
            with open(top, "rb") as fh:
                check(os.path.basename(top), fh.read())
    if problems:
        print("Refusing to package: secrets or keys found:", file=sys.stderr)
        for p in problems:
            print(f"  {p}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    sys.exit(main(sys.argv[1:]))
