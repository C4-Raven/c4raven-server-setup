#!/usr/bin/env python3
"""Write a seccomp filter that makes ownership changes succeed without happening.

    seccomp_fakeroot.py OUTFILE

For `bwrap --seccomp FD`. An unprivileged user namespace maps one uid, so
inside it chown() to any other uid fails, and rpm gives up on every package
that owns a file as someone else ("cpio: chown failed"). With this filter those
calls, the set*id ones rpm scriptlets make and file capabilities (setxattr)
return 0 and do nothing. Only
for build and test roots: file ownership in them is meaningless.
"""
import platform
import struct
import sys

# linux/audit.h arch token, then the syscall numbers to fake.
ARCHES = {
    "x86_64": (0xC000003E, {
        "chown": 92, "fchown": 93, "lchown": 94, "fchownat": 260,
        "mknod": 133, "mknodat": 259,
        "setuid": 105, "setgid": 106, "setreuid": 113, "setregid": 114,
        "setgroups": 116, "setresuid": 117, "setresgid": 119,
        "setfsuid": 122, "setfsgid": 123,
        "setxattr": 188, "lsetxattr": 189, "fsetxattr": 190,
    }),
    "aarch64": (0xC00000B7, {
        "fchown": 55, "fchownat": 54, "mknodat": 33,
        "setuid": 146, "setgid": 144, "setreuid": 145, "setregid": 143,
        "setgroups": 159, "setresuid": 147, "setresgid": 149,
        "setfsuid": 151, "setfsgid": 152,
        "setxattr": 5, "lsetxattr": 6, "fsetxattr": 7,
    }),
}

LD_W_ABS, JEQ_K, RET_K = 0x20, 0x15, 0x06
ALLOW, ERRNO_0 = 0x7FFF0000, 0x00050000   # SECCOMP_RET_ERRNO with errno 0


def program(machine):
    audit, calls = ARCHES[machine]
    numbers = sorted(calls.values())
    n = len(numbers)

    def op(code, k, jt=0, jf=0):
        return struct.pack("=HBBI", code, jt, jf, k)

    out = [
        op(LD_W_ABS, 4),                      # seccomp_data.arch
        op(JEQ_K, audit, 0, n + 1),           # another ABI: allow everything
        op(LD_W_ABS, 0),                      # seccomp_data.nr
    ]
    out += [op(JEQ_K, nr, n - i, 0) for i, nr in enumerate(numbers)]
    out += [op(RET_K, ALLOW), op(RET_K, ERRNO_0)]
    return b"".join(out)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    if platform.machine() not in ARCHES:
        sys.exit(f"no syscall table for {platform.machine()}")
    with open(sys.argv[1], "wb") as f:
        f.write(program(platform.machine()))
