#!/bin/bash
# Publishes the source of a Raven release to the public repository
# (C4-Raven/c4raven), without making the development repos public.
#
# Usage:
#   tools/publish-source.sh            # stage + check + commit, no push
#   tools/publish-source.sh --push     # ...and push the commit and tag
#
# Each run adds ONE commit to the public repo, "Raven vX.Y.Z source", holding
# the server and UI trees exactly as committed on their release branches, plus
# the top-level README / LICENSE / NOTICE from tools/public/. The commit is
# tagged with the server's version tag (vX.Y.Z).
#
# The public repo is for reading and auditing only. It deliberately carries no
# installer, packaging, build instructions or release downloads: this repo
# (setup) is never published, and nothing is ever uploaded as a GitHub
# release. GPL source obligations are met by the source inside every bundle
# (build-offline.sh), not by this repo.
#
# Refuses to publish unless:
#   - every source checkout is clean and level with its origin branch, so
#     the published source is exactly what the bundles were built from
#   - the server HEAD carries a version tag
#   - lib/check_no_secrets.py passes on the staged tree
#   - none of the literal strings in $RAVEN_PUBLISH_DENYLIST (default
#     ~/.config/raven/publish-denylist, one per line; kept OUTSIDE every repo
#     because it lists private addresses/names) appears anywhere in it
#
# Env: SERVER_DIR, UI_DIR (default: sibling checkouts of this repo),
#      PUBLIC_REPO (default C4-Raven/c4raven), PUBLIC_DIR (default
#      build/public-source, a clone of PUBLIC_REPO; created if missing).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SERVER_DIR="${SERVER_DIR:-$HERE/../c4raven-server}"
UI_DIR="${UI_DIR:-$HERE/../c4raven-ui}"
SETUP_DIR="$HERE"
PUBLIC_REPO="${PUBLIC_REPO:-C4-Raven/c4raven}"
PUBLIC_DIR="${PUBLIC_DIR:-$HERE/build/public-source}"
DENYLIST="${RAVEN_PUBLISH_DENYLIST:-$HOME/.config/raven/publish-denylist}"
PUSH=0 AMEND=0
for a in "$@"; do
  case $a in
    --push) PUSH=1 ;;
    --amend) AMEND=1 ;;   # republish the SAME version (e.g. a notice fix): replaces its commit
    *) echo "usage: $0 [--push] [--amend]" >&2; exit 2 ;;
  esac
done

die() { echo "error: $*" >&2; exit 1; }

check_release_tree() {
  local dir=$1 branch up
  [ -z "$(git -C "$dir" status --porcelain)" ] || die "$dir has uncommitted changes"
  branch=$(git -C "$dir" branch --show-current)
  git -C "$dir" fetch -q origin "$branch"
  up=$(git -C "$dir" rev-parse "origin/$branch")
  [ "$(git -C "$dir" rev-parse HEAD)" = "$up" ] || die "$dir HEAD is not origin/$branch (push it first)"
}
for d in "$SERVER_DIR" "$UI_DIR" "$SETUP_DIR"; do check_release_tree "$d"; done

VERSION=$(git -C "$SERVER_DIR" describe --tags --exact-match HEAD 2>/dev/null) \
  || die "server HEAD has no version tag (tag the release first)"
echo "Publishing Raven $VERSION source to $PUBLIC_REPO"

if [ ! -d "$PUBLIC_DIR/.git" ]; then
  mkdir -p "$PUBLIC_DIR"
  if gh repo view "$PUBLIC_REPO" >/dev/null 2>&1 && \
     [ -n "$(git ls-remote "https://github.com/$PUBLIC_REPO.git" 2>/dev/null)" ]; then
    git clone -q "https://github.com/$PUBLIC_REPO.git" "$PUBLIC_DIR"
  else
    git -C "$PUBLIC_DIR" init -q -b main
    git -C "$PUBLIC_DIR" remote add origin "https://github.com/$PUBLIC_REPO.git"
  fi
fi
if git -C "$PUBLIC_DIR" rev-parse -q --verify "refs/tags/$VERSION" >/dev/null; then
  [ "$AMEND" = 1 ] || die "$PUBLIC_REPO already has $VERSION (use --amend to replace it)"
  [ "$(git -C "$PUBLIC_DIR" rev-parse "$VERSION^{commit}")" = "$(git -C "$PUBLIC_DIR" rev-parse HEAD)" ] \
    || die "$VERSION is not the latest published commit; refusing to rewrite older history"
  git -C "$PUBLIC_DIR" tag -d "$VERSION" >/dev/null
  if git -C "$PUBLIC_DIR" rev-parse -q --verify HEAD~1 >/dev/null; then
    git -C "$PUBLIC_DIR" reset -q --soft HEAD~1
  else
    git -C "$PUBLIC_DIR" update-ref -d HEAD   # the version is the only commit
  fi
fi

# Replace the tree wholesale, so files deleted upstream disappear here too.
find "$PUBLIC_DIR" -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
for pair in "server:$SERVER_DIR" "ui:$UI_DIR"; do
  name=${pair%%:*}; dir=${pair#*:}
  mkdir -p "$PUBLIC_DIR/$name"
  git -C "$dir" archive HEAD | tar -x -C "$PUBLIC_DIR/$name"
  # CI and Dependabot config only work in the private repos.
  rm -rf "$PUBLIC_DIR/$name/.github"
done
# The public copy is for reading: drop the README sections that walk through
# installing, running or building (they stay in the development repos).
for readme in "$PUBLIC_DIR/server/README.md" "$PUBLIC_DIR/ui/README.md"; do
  [ -f "$readme" ] || continue
  python3 -I - "$readme" <<'PY'
import re, sys
p = sys.argv[1]
text = open(p).read()
parts = re.split(r"(?m)^(?=## )", text)
keep = [x for x in parts if not re.match(r"## +(Installation|Install|Update|Updating|Development|Building|Build|Quick ?start|Running)\b", x, re.I)]
open(p, "w").write("".join(keep))
PY
done
# Links to the development repos 404 for the public (they are private).
# Point server <-> UI links inside this repo, release news at Discord, and
# everything else (installer, updater, hub setup) at the website. Any
# C4-Raven link left over afterwards stops the publish.
python3 -I - "$PUBLIC_DIR" <<'PY'
import re, sys
root = sys.argv[1]
SITE = "https://c4raven.net"
DISCORD = "https://discord.gg/CxwzMQChP3"
GH = r"https://github\.com/C4-Raven/"
rules = {
    "server": [
        (GH + r"c4raven-server-setup/blob/master/CHANGELOG\.md", DISCORD),
        (GH + r"c4raven-ui/tree/main/(docs/[\w./-]+)", r"../ui/\1"),
        (GH + r"c4raven-ui\b", "../ui"),
        (GH + r"(c4raven-server-setup|c4raven-updater|federation-hub-setup)\b[^)\"\s]*", SITE),
    ],
    "ui": [
        (GH + r"c4raven-server(#[\w-]+)", r"../server\1"),
        (GH + r"c4raven-server\b(?!-)", "../server"),
        (GH + r"(c4raven-server-setup|c4raven-updater|federation-hub-setup)\b[^)\"\s]*", SITE),
    ],
}
for part, subs in rules.items():
    p = f"{root}/{part}/README.md"
    try:
        text = open(p).read()
    except FileNotFoundError:
        continue
    for pat, rep in subs:
        text = re.sub(pat, rep, text)
    # A link still named after a private repo now goes to the website.
    text = re.sub(r"\[(?:c4raven-server-setup|c4raven-updater|federation-hub-setup)[^\]]*\]\(" + re.escape(SITE) + r"\)",
                  f"[c4raven.net]({SITE})", text)
    left = re.findall(GH + r"[^)\"\s]*", text)
    if left:
        sys.exit(f"{part}/README.md still links to private repos: {left}")
    open(p, "w").write(text)
# Other docs: installer, updater and hub-setup links go to the website too.
import glob
for p in glob.glob(f"{root}/*/**/*.md", recursive=True):
    if p in (f"{root}/server/README.md", f"{root}/ui/README.md"):
        continue
    text = open(p).read()
    new = re.sub(GH + r"(c4raven-server-setup|c4raven-updater|federation-hub-setup)\b[^)\"\s]*", SITE, text)
    if new != text:
        open(p, "w").write(new)
PY
cp "$HERE/tools/public/README.md" "$HERE/tools/public/NOTICE" "$PUBLIC_DIR/"
cp "$SERVER_DIR/LICENSE" "$PUBLIC_DIR/LICENSE"
sed -i "s/@VERSION@/$VERSION/g" "$PUBLIC_DIR/README.md"
# The top-level NOTICE carries each part's "original C4 Raven work" list,
# taken from that part's own NOTICE so the two can never disagree.
python3 -I - "$PUBLIC_DIR" <<'PY'
import re, sys
root = sys.argv[1]
def original(part):
    text = open(f"{root}/{part}/NOTICE").read()
    m = re.search(r"ORIGINAL C4 RAVEN WORK\n.*?as part of this program:\n(.*?)\nEverything else", text, re.S)
    if not m:
        sys.exit(f"{part}/NOTICE has no ORIGINAL C4 RAVEN WORK section")
    return m.group(1).rstrip() + "\n"
p = f"{root}/NOTICE"
s = open(p).read()
s = s.replace("@SERVER_ORIGINAL@\n", original("server")).replace("@UI_ORIGINAL@\n", original("ui"))
assert "@" not in re.sub(r"\S+@\S+", "", s), "unfilled placeholder in NOTICE"
open(p, "w").write(s)
PY
{
  echo "Raven $VERSION"
  echo "server  $(git -C "$SERVER_DIR" rev-parse HEAD)"
  echo "ui      $(git -C "$UI_DIR" rev-parse HEAD)"
} > "$PUBLIC_DIR/SOURCE-VERSIONS"

python3 -I "$HERE/lib/check_no_secrets.py" "$PUBLIC_DIR/server" "$PUBLIC_DIR/ui" \
  || die "secrets check failed; nothing committed"
if [ -f "$DENYLIST" ]; then
  hits=0
  while IFS= read -r s; do
    [ -z "$s" ] || [ "${s:0:1}" = "#" ] && continue
    if grep -rIlF --exclude-dir=.git -- "$s" "$PUBLIC_DIR" >/dev/null; then
      echo "  denylisted string found in:" >&2
      grep -rIlF --exclude-dir=.git -- "$s" "$PUBLIC_DIR" | sed "s|^$PUBLIC_DIR/|    |" >&2
      hits=1
    fi
  done < "$DENYLIST"
  [ "$hits" = 0 ] || die "private strings in the source; nothing committed"
  echo "  denylist: clean ($(grep -cv '^\s*\(#\|$\)' "$DENYLIST") strings)"
else
  echo "  warning: no denylist at $DENYLIST; only the secrets check ran"
fi

git -C "$PUBLIC_DIR" add -A
if git -C "$PUBLIC_DIR" diff --cached --quiet; then
  echo "  nothing changed since the last published version"
else
  git -C "$PUBLIC_DIR" -c user.name="C4 Raven" -c user.email=support@c4raven.net \
    commit -q -m "Raven $VERSION source"
fi
git -C "$PUBLIC_DIR" -c user.name="C4 Raven" -c user.email=support@c4raven.net \
  tag -a "$VERSION" -m "Raven $VERSION source"
echo "  committed $(git -C "$PUBLIC_DIR" rev-parse --short HEAD), tagged $VERSION in $PUBLIC_DIR"

if [ "$PUSH" = 1 ]; then
  gh repo view "$PUBLIC_REPO" >/dev/null 2>&1 \
    || die "$PUBLIC_REPO does not exist; create it first (gh repo create $PUBLIC_REPO --public --disable-wiki)"
  if [ "$AMEND" = 1 ]; then
    git -C "$PUBLIC_DIR" push -q --force origin main "+refs/tags/$VERSION:refs/tags/$VERSION"
  else
    git -C "$PUBLIC_DIR" push -q origin main "$VERSION"
  fi
  echo "  pushed to https://github.com/$PUBLIC_REPO"
else
  echo "  not pushed (run with --push)"
fi
