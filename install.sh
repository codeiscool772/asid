#!/bin/bash
# install.sh - install ASID from this folder, in one step.
#
# ASID rides on agentroot's approval channel (the /w wrapper + polkit action),
# so this installer does both: it installs agentroot only if that channel is
# missing, then the ASID store, its root-side helpers and the asid CLI.
#
#   sudo ./install.sh                install or upgrade
#   curl -fsSL https://asid-site.vercel.app/install.sh | sudo bash   the same, over the network
#   ./install.sh --dry-run           check everything, change nothing (no root)
#   sudo ./install.sh --uninstall    remove the ASID code, keep stored values
#   sudo ./install.sh --purge        remove the ASID code AND every stored value
#
# Needs root deliberately: policy and privileged helpers stay a human step.
# If you already have agentroot, the shortest route is still no password:
#
#   agentroot ask --why "Install ASID: the root-only secret store, its helpers
#     and the asid command." --shell "/path/to/this/folder/install.sh"
#
# The bundled agentroot/ tree is vendored unchanged from the working install;
# its own comments still mention the original path it was written in.
set -euo pipefail

usage() {
  cat <<'USAGE'
ASID installer - install, upgrade or remove ASID in one step.

  sudo ./install.sh                install or upgrade
  ./install.sh --dry-run           check everything, change nothing (no root)
  sudo ./install.sh --uninstall    remove the ASID code, keep stored values
  sudo ./install.sh --purge        remove the ASID code AND every stored value
  ./install.sh --help              this text

Run it from the folder that holds bin/, lib/ and agentroot/. Piped from the
network it fetches that same folder as a bundle first:

  curl -fsSL https://asid-site.vercel.app/install.sh | sudo bash
  curl -fsSL https://asid-site.vercel.app/install.sh | sudo bash -s -- --dry-run

It needs root deliberately: policy and privileged helpers stay a human step.
If you already have agentroot, the shortest route is no password:

  agentroot ask --why "Install ASID: the root-only secret store, its helpers
    and the asid command." --shell "/path/to/this/folder/install.sh"

USAGE
}

# --help must never touch the network, so it is answered before anything else.
case "${1:-}" in
  -h|--help) usage; exit 0 ;;
esac

# Where the sources are. Run from a folder, use the files next to this script.
# Piped off the site (curl … | sudo bash) there are no files next to it, so it
# fetches the same bundle the download link points at and works from there.
SITE=${ASID_SITE:-https://asid-site.vercel.app}
SELF=$(readlink -f -- "${BASH_SOURCE[0]:-}" 2>/dev/null || true)
REMOTE=0
TMP=""
SRC=""
if [ -n "$SELF" ] && [ -f "$SELF" ]; then
  SRC=$(cd -- "$(dirname -- "$SELF")" && pwd)
fi
if [ -z "$SRC" ] || [ ! -f "$SRC/bin/asid" ] || [ ! -f "$SRC/agentroot/agentroot" ]; then
  command -v curl >/dev/null 2>&1 || {
    echo "install: need curl to fetch the bundle from $SITE" >&2; exit 1; }
  TMP=$(mktemp -d "${TMPDIR:-/tmp}/asid-install.XXXXXX")
  echo "fetching $SITE/asid.tar.gz"
  curl -fsSL --retry 2 "$SITE/asid.tar.gz" -o "$TMP/asid.tar.gz" || {
    echo "install: download failed" >&2; exit 1; }
  tar xzf "$TMP/asid.tar.gz" -C "$TMP" || {
    echo "install: bundle did not extract" >&2; exit 1; }
  SRC=$TMP/asid
  REMOTE=1
fi
LIB=/usr/local/lib/asid
BIN=/usr/local/bin/asid
STORE=/var/lib/asid
SEC=$STORE/secrets
META=$STORE/meta
APPROVER=/w

MODE=install
case "${1:-}" in
  --dry-run)   MODE=dry ;;
  --uninstall) MODE=uninstall ;;
  --purge)     MODE=purge ;;
  -h|--help)   usage; exit 0 ;;
  "") ;;
  *) printf 'install: unknown option: %s (try --help)\n' "$1" >&2; exit 2 ;;
esac

say() { printf '\n== %s ==\n' "$*"; }
die() { printf 'install: %s\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------- uninstall
if [ "$MODE" = uninstall ] || [ "$MODE" = purge ]; then
  [ "$(id -u)" -eq 0 ] || die "needs root: sudo $0 --$MODE"
  say "removing ASID"
  rm -f "$BIN" "$LIB/asid-run" "$LIB/run" "$LIB/store" "$LIB/rm" "$LIB/render.py"
  rmdir "$LIB" 2>/dev/null || true
  if [ "$MODE" = purge ]; then
    rm -rf "$STORE"
    echo "  code and stored values removed"
  else
    echo "  code removed; stored values kept in $STORE (use --purge to delete them)"
    echo "  they are root-only and unreadable until ASID is installed again"
  fi
  echo
  echo "  the approval channel ($APPROVER, polkit action, sudoers allowlist) is"
  echo "  left in place - other tools use it. To remove that too:"
  if [ "$REMOTE" = 1 ]; then
    echo "      re-download the bundle from $SITE and run agentroot/install.sh --uninstall"
  else
    echo "      sudo $SRC/agentroot/install.sh --uninstall"
  fi
  exit 0
fi

# ---------------------------------------------------------------- checks
say "checks"
for f in bin/asid lib/store lib/run lib/rm lib/render.py \
         agentroot/agentroot agentroot/lib/ask \
         agentroot/polkit/org.freebuff.agentroot.policy \
         agentroot/sudoers.d/90-agentroot agentroot/install.sh; do
  [ -f "$SRC/$f" ] || die "missing source file: $f"
done
command -v unshare >/dev/null || die "unshare missing (util-linux)"
command -v setpriv >/dev/null || die "setpriv missing (util-linux)"
command -v zenity  >/dev/null || die "zenity missing - it is the hidden paste prompt"
command -v pkexec  >/dev/null || die "pkexec missing (polkit) - it is the approval dialog"
command -v python3 >/dev/null || die "python3 missing (metadata + rendering)"

bash -n "$SRC/bin/asid"
bash -n "$SRC/lib/store"
bash -n "$SRC/lib/run"
bash -n "$SRC/lib/rm"
bash -n "$SRC/agentroot/agentroot"
bash -n "$SRC/agentroot/lib/ask"
python3 -m py_compile "$SRC/lib/render.py"
python3 -c 'import sys, xml.etree.ElementTree as E; E.parse(sys.argv[1])' \
  "$SRC/agentroot/polkit/org.freebuff.agentroot.policy"
echo "  sources parse OK, dependencies present"

if [ -L "$APPROVER" ]; then
  echo "  approval channel $APPROVER present - agentroot already installed"
  AGENTROOT_PRESENT=1
else
  echo "  approval channel $APPROVER missing - agentroot will be installed first"
  AGENTROOT_PRESENT=0
fi

if [ "$MODE" = dry ]; then
  say "dry run - nothing was changed"
  printf 'would install:\n'
  while read -r path perms owner what; do
    printf '  %-28s %-5s %-10s %s\n' "$path" "$perms" "$owner" "$what"
  done <<LIST
$BIN 0755 root:root (the asid command)
$LIB/store 0755 root:root (root-side writer, value on stdin)
$LIB/run 0755 root:root (namespace overlay, privileges dropped to the file owner)
$LIB/rm 0755 root:root (forget a key)
$LIB/render.py 0755 root:root (render one value into a copy of the target)
$STORE 0755 root:root (listable: names + metadata only)
$SEC 0700 root:root (the values)
$META 0755 root:root (descriptions)
LIST
  if [ "$AGENTROOT_PRESENT" = 0 ]; then
    printf '  plus agentroot: the polkit action, the %s wrapper, the sudoers allowlist\n' "$APPROVER"
    printf '  (from %s/agentroot/install.sh)\n' "$SRC"
  fi
  printf '\nthen run the self-test as %s with a fake value, and delete it.\n' "$(id -un)"
  exit 0
fi

[ "$(id -u)" -eq 0 ] || die "needs root: sudo $0   (or: pkexec $0)"

# ---------------------------------------------------------------- agentroot
if [ "$AGENTROOT_PRESENT" = 0 ]; then
  say "agentroot (the approval channel ASID asks through)"
  bash "$SRC/agentroot/install.sh"
fi

# ---------------------------------------------------------------- asid
say "install"
install -d -o root -g root -m 0755 "$STORE" "$META" "$LIB"
install -d -o root -g root -m 0700 "$SEC"
install -o root -g root -m 0755 "$SRC/bin/asid"       "$BIN"
install -o root -g root -m 0755 "$SRC/lib/store"      "$LIB/store"
install -o root -g root -m 0755 "$SRC/lib/run"        "$LIB/run"
install -o root -g root -m 0755 "$SRC/lib/rm"         "$LIB/rm"
install -o root -g root -m 0755 "$SRC/lib/render.py"  "$LIB/render.py"
printf '  %-24s %s\n' "$BIN" "0755 root:root"
printf '  %-24s %s\n' "$LIB/store" "0755 root:root"
printf '  %-24s %s\n' "$LIB/run" "0755 root:root"
printf '  %-24s %s\n' "$LIB/rm" "0755 root:root"
printf '  %-24s %s\n' "$LIB/render.py" "0755 root:root"
printf '  %-24s %s\n' "$STORE" "0755 root:root (names + metadata only)"
printf '  %-24s %s\n' "$SEC" "0700 root:root (values)"
printf '  %-24s %s\n' "$META" "0755 root:root (descriptions)"

# The human who invoked this, so the self-test runs the way a real use does.
TARGET_USER=${SUDO_USER:-}
if [ -z "$TARGET_USER" ] && [ -n "${PKEXEC_UID:-}" ]; then TARGET_USER=$(id -un "$PKEXEC_UID"); fi
if [ -z "$TARGET_USER" ]; then TARGET_USER=$(id -un 1000 2>/dev/null || echo root); fi
[ "$TARGET_USER" != root ] || die "run this as your own user, not as root"

say "self-test (as $TARGET_USER, a fake value, cleaned up after)"
tfile=$(runuser -u "$TARGET_USER" -- mktemp /tmp/asid-selftest.XXXXXX)
# The stub is written by the user, not by root: with fs.protected_regular=2 the
# kernel refuses a root-owned truncation of a file in a sticky directory owned
# by someone else ("Permission denied" on the redirect).
runuser -u "$TARGET_USER" -- /usr/bin/bash -c \
  'printf "# self-test stub\nASID_SELFTEST=\nOTHER=kept\n" > "$1"' _ "$tfile"
chmod 0644 "$tfile"
cleanup() {
  rm -f "$tfile" "$SEC/asid-selftest" "$META/asid-selftest.json"
  [ -n "$TMP" ] && rm -rf "$TMP"
  return 0
}
trap cleanup EXIT

printf 'selftest-value-123' | "$LIB/store" asid-selftest ASID_SELFTEST "$tfile" "install self-test" >/dev/null

pass=0; fail=0
ok() { printf '  %-46s PASS\n' "$1"; pass=$((pass+1)); }
no() { printf '  %-46s FAIL%s\n' "$1" "${2:+ ($2)}"; fail=$((fail+1)); }
asuser() { runuser -u "$TARGET_USER" -- "$@"; }

[ "$(stat -c '%a %U' "$SEC/asid-selftest")" = '600 root' ] \
  && ok "value stored root-only (0600 root)" || no "value stored root-only (0600 root)"

grep -q selftest-value-123 "$tfile" \
  && no "stub free of the value on disk" || ok "stub free of the value on disk"

# The two properties that make this worth anything, tested as the user:
asuser grep -q selftest-value-123 "$tfile" \
  && no "user cannot read the value from the stub" || ok "user cannot read the value from the stub"
asuser cat "$SEC/asid-selftest" >/dev/null 2>&1 \
  && no "user cannot read the stored value" || ok "user cannot read the stored value"

# The real thing: the overlay must present the value to the command, which runs
# as the target file's owner (the helper itself has to be root).
got=$("$LIB/run" asid-selftest -- /usr/bin/grep '^ASID_SELFTEST=' "$tfile" 2>&1) || true
[ "$got" = "ASID_SELFTEST=selftest-value-123" ] \
  && ok "overlay delivers the real value" || no "overlay delivers the real value" "got: ${got:-nothing}"

# ... and the ordinary file must still hold the empty stub afterwards.
if grep -q '^ASID_SELFTEST=$' "$tfile" && ! grep -q selftest-value-123 "$tfile"; then
  ok "stub untouched after the overlay"
else
  no "stub untouched after the overlay"
fi

[ -r "$META/asid-selftest.json" ] && ok "metadata written" || no "metadata written"
[ -x "$BIN" ] && ok "asid CLI installed" || no "asid CLI installed"
asuser "$BIN" ls 2>/dev/null | grep -q asid-selftest \
  && ok "asid ls works as the user" || no "asid ls works as the user"

echo
if [ "$fail" -ne 0 ]; then
  echo "$fail check(s) failed - ASID is installed but not working"
  exit 1
fi
echo "$pass checks passed"
echo
cat <<'EOF'
Next:

  1. Write the stub into the file the app reads - the value line stays empty:

       # <REDACTED — OpenAI API key for billing. Reason: only the app needs it
       #  at runtime; reading or editing code never requires it.>
       OPENAI_API_KEY=

  2. Store the real value (you paste it into a hidden dialog, twice):

       asid set openai --var OPENAI_API_KEY --target ./.env \
         --desc "OpenAI key for the project billing account"

  3. Run the app with it, one approval per use:

       asid use --why "Start the dev server to check the login flow; it needs
         the OpenAI key to answer requests." openai -- python app.py

  4. asid ls / asid why openai / asid rm openai / asid check
     journalctl -t asid          every approval, every use, no values

EOF
