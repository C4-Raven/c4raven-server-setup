"""Stop clients forging X-Ssl-Cert through nginx blocks that do not verify certs.

    python3 nginx_clear_ssl_cert.py FILE [FILE ...]

Raven trusts the X-Ssl-Cert header as "this client presented a verified
certificate". Only the mTLS listeners (443/8443 in raven_https) set it, from
$ssl_client_escaped_cert. Any other server block that proxies to the backend
must clear it, or a client can simply send the header itself. The shipped
templates (raven_http, raven_certificate_enrollment[_domain]) now do; this
brings an existing install's copies -- possibly edited by certbot or the
admin, so not simply replaceable -- into line, in place.

For every `location { ... }` that proxies to 127.0.0.1:8081 and does not
mention X-Ssl-Cert at all, adds `proxy_set_header X-Ssl-Cert "";` just
before its closing brace, at the indentation of its proxy_pass. Idempotent:
a second run changes nothing. A location with nested blocks is left alone.

Also turns access logging off in every `location /oauth` block: TAKX and
CloudTAK send the username and password in the query string, so the default
access log would record passwords in plain text.

Also makes the MediaMTX TLS front ends (stream file "mediamtx": 8322 RTSPS,
1936 RTMPS) connect from 127.0.0.2 (`proxy_bind`). Raven lets 127.0.0.1
publish without a password (MediaMTX's own ffmpeg); without the bind, every
stream pushed through those ports looked local, so anyone could publish.

Prints one line per file; exit 0 on success (changed or not), 2 when a file
cannot be read or written.

Used by update.sh here and by c4raven-updater's update.sh.
"""

import os
import re
import sys


def patch(text):
    inserts = []
    for m in re.finditer(r"location[^{;]*\{", text):
        start = m.end()
        end = text.find("}", start)
        if end < 0:
            break
        body = text[start:end]
        if "{" in body or "127.0.0.1:8081" not in body or "X-Ssl-Cert" in body:
            continue
        indent = re.search(r"\n([ \t]+)proxy_pass", body)
        indent = indent.group(1) if indent else "        "
        inserts.append((end, f'{indent}proxy_set_header X-Ssl-Cert "";\n'))
    for pos, line in reversed(inserts):
        line_start = text.rfind("\n", 0, pos) + 1
        text = text[:line_start] + line + text[line_start:]
    return text, len(inserts)


def patch_oauth_log(text):
    """Add `access_log off;` to each `location /oauth {` block lacking one."""
    inserts = []
    for m in re.finditer(r"location\s+(?:\^~\s+)?/oauth\b[^{;]*\{[^\n]*\n", text):
        end = text.find("}", m.end())
        if end < 0:
            break
        if "access_log" in text[m.end():end]:
            continue
        indent = re.match(r"[ \t]*", text[m.end():]).group(0) or "        "
        inserts.append((m.end(), f"{indent}access_log off;\n"))
    for pos, line in reversed(inserts):
        text = text[:pos] + line + text[pos:]
    return text, len(inserts)


def patch_stream_bind(text):
    """Add `proxy_bind 127.0.0.2;` after each MediaMTX proxy_pass lacking one."""
    inserts = []
    for m in re.finditer(r"([ \t]*)proxy_pass\s+127\.0\.0\.1:(?:8554|1935)\s*;[^\n]*\n", text):
        end = text.find("}", m.end())
        if end < 0 or "proxy_bind" in text[m.end():end]:
            continue
        inserts.append((m.end(), f"{m.group(1) or '    '}proxy_bind 127.0.0.2;\n"))
    for pos, line in reversed(inserts):
        text = text[:pos] + line + text[pos:]
    return text, len(inserts)


def patch_all(text):
    """Every fix; returns (text, total changes). The updater dry-runs this."""
    text, n = patch(text)
    text, n_log = patch_oauth_log(text)
    text, n_bind = patch_stream_bind(text)
    return text, n + n_log + n_bind


def main(paths):
    rc = 0
    for path in map(os.path.realpath, paths):
        try:
            with open(path) as f:
                old = f.read()
            new, n = patch(old)
            new, n_log = patch_oauth_log(new)
            new, n_bind = patch_stream_bind(new)
            if n or n_log or n_bind:
                st = os.stat(path)
                tmp = path + ".c4raven-tmp"
                with open(tmp, "w") as f:
                    f.write(new)
                os.chmod(tmp, st.st_mode & 0o7777)
                os.replace(tmp, path)
            print(f"{path}: cleared X-Ssl-Cert in {n} location(s), "
                  f"stopped logging /oauth in {n_log}, "
                  f"bound {n_bind} video proxy(ies) to 127.0.0.2")
        except OSError as e:
            print(f"{path}: {e}", file=sys.stderr)
            rc = 2
    return rc


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
