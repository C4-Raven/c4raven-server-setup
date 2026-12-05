#!/usr/bin/env python3
"""Read one file out of a git checkout that root must not trust.

    git_verified_blob.py --tip TIP --commit COMMIT --path PATH --out OUT \
        [--max-walk N] -- GIT_CAT_FILE_BATCH_COMMAND...

The checkout belongs to the raven account; root installs files from it that
run as another account (raven-tak-helper runs as tak). Neither its working
tree nor its object store is trusted: the objects come from
GIT_CAT_FILE_BATCH_COMMAND (for example
`sudo -u raven git -C /crw/raven/c4raven-server cat-file --batch`), and every
object read is checked against its id, so a changed object is refused.

TIP is the commit the origin's branch is at, from `git ls-remote` of the
repository's fixed URL (not from the checkout). COMMIT must be TIP or one of
its ancestors within N commits (first-parent and merge parents alike); the
walk from TIP checks each commit's id, so the chain is the origin's. Then
PATH is read from COMMIT's tree, each tree and the file checked the same way,
and written to OUT (mode 0644). Exit status: 0 written, 1 refused, 2 usage.
"""
import argparse
import hashlib
import os
import re
import subprocess
import sys

HEX = re.compile(r"[0-9a-f]{40}|[0-9a-f]{64}")


class Refused(Exception):
    pass


class Store:
    def __init__(self, cmd):
        self.p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE)

    def get(self, oid, want_type):
        if not HEX.fullmatch(oid):
            raise Refused("not an object id: %r" % oid)
        self.p.stdin.write(oid.encode() + b"\n")
        self.p.stdin.flush()
        head = self.p.stdout.readline()
        parts = head.split()
        if len(parts) != 3 or parts[0].decode(errors="replace") != oid:
            raise Refused("object %s is not in the checkout" % oid)
        typ, size = parts[1].decode(), int(parts[2])
        if size > 64 << 20:
            raise Refused("object %s is too large" % oid)
        data = self.p.stdout.read(size)
        self.p.stdout.read(1)  # the newline after the content
        if len(data) != size:
            raise Refused("object %s was cut short" % oid)
        h = hashlib.sha1 if len(oid) == 40 else hashlib.sha256
        if typ != want_type or h(b"%s %d\0" % (typ.encode(), size) + data).hexdigest() != oid:
            raise Refused("object %s does not match its id (changed in the checkout?)" % oid)
        return data

    def close(self):
        try:
            self.p.stdin.close()
        except OSError:
            pass
        self.p.wait()


def commit_fields(data):
    tree, parents = None, []
    for line in data.split(b"\n"):
        if not line:
            break
        k, _, v = line.partition(b" ")
        if k == b"tree":
            tree = v.decode()
        elif k == b"parent":
            parents.append(v.decode())
    if tree is None:
        raise Refused("commit has no tree")
    return tree, parents


def tree_entry(data, name, oid_len):
    i = 0
    while i < len(data):
        sp = data.index(b" ", i)
        nul = data.index(b"\0", sp)
        mode, ename = data[i:sp], data[sp + 1:nul]
        oid = data[nul + 1:nul + 1 + oid_len].hex()
        i = nul + 1 + oid_len
        if ename == name.encode():
            return mode.decode(), oid
    raise Refused("%s is not in the tree" % name)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--tip", required=True)
    ap.add_argument("--commit", required=True)
    ap.add_argument("--path", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--max-walk", type=int, default=1000)
    ap.add_argument("cmd", nargs=argparse.REMAINDER)
    a = ap.parse_args()
    cmd = a.cmd[1:] if a.cmd[:1] == ["--"] else a.cmd
    if not cmd or not a.path or a.path.startswith("/") or ".." in a.path.split("/"):
        ap.print_usage(sys.stderr)
        return 2
    store = Store(cmd)
    try:
        # COMMIT must be reachable from TIP through checked commits.
        seen, todo, found = set(), [a.tip], False
        while todo and len(seen) < a.max_walk:
            c = todo.pop(0)
            if c in seen:
                continue
            seen.add(c)
            _, parents = commit_fields(store.get(c, "commit"))
            if c == a.commit:
                found = True
                break
            todo.extend(parents)
        if not found:
            raise Refused("%s is not %s or one of its last %d ancestors" % (a.commit, a.tip, a.max_walk))
        oid, _ = commit_fields(store.get(a.commit, "commit"))
        parts = a.path.split("/")
        for i, name in enumerate(parts):
            mode, oid = tree_entry(store.get(oid, "tree"), name, len(a.commit) // 2)
            last = i == len(parts) - 1
            if (not last and mode != "40000") or (last and mode not in ("100644", "100755")):
                raise Refused("%s is not a %s" % ("/".join(parts[:i + 1]), "file" if last else "folder"))
        data = store.get(oid, "blob")
    except Refused as e:
        print("git_verified_blob: refused: %s" % e, file=sys.stderr)
        return 1
    except (OSError, ValueError) as e:
        print("git_verified_blob: could not read the checkout: %s" % e, file=sys.stderr)
        return 1
    finally:
        store.close()
    tmp = a.out + ".part"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW, 0o644)
    with os.fdopen(fd, "wb") as fh:
        fh.write(data)
    os.replace(tmp, a.out)
    return 0


if __name__ == "__main__":
    sys.exit(main())
