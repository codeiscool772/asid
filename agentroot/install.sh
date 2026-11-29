#!/usr/bin/env bash
# install.sh - install the agentroot privileged channel. Needs root ONCE.
#
#   sudo ~/Desktop/agent-root/install.sh
#   sudo ~/Desktop/agent-root/install.sh --uninstall     (revoke everything)
#
# Deliberately not passwordless: changing the policy is a human decision, so
# this is the one step that uses the password - typed by the human in their own
# terminal, never inside an agent's chat.
#
# What it does, in order:
#   1. renders the policy with the real username;
#   2. syntax-checks it (visudo -c -f) and refuses to install if it is invalid;
#   3. installs /etc/sudoers.d/90-agentroot (0440 root:root);
#   4. re-checks the WHOLE sudoers tree and rolls back if it broke - a bad
#      drop-in locks you out of sudo entirely, so this is not optional;
#   5. installs agentroot to /usr/local/bin (root-owned, 0755) and a readable
#      copy of the policy to /usr/local/share/agent-root/policy;
#   6. proves it by behaviour, as the real user: an allowlisted command must
#      work with no password, and `id -u` / a root shell must still be refused.

set -euo pipefail

DEST=/etc/sudoers.d/90-agentroot
BIN=/usr/local/bin/agentroot
SHARE=/usr/local/share/agent-root/policy
ASKD=/usr/local/lib/agentroot/ask
POLICYD=/usr/share/polkit-1/actions/org.freebuff.agentroot.policy

die() { printf 'install.sh: %s\n' "$*" >&2; exit 1; }

if [ "${1:-}" = "--uninstall" ]; then
  [ "$(id -u)" -eq 0 ] || die "needs root: sudo $0 --uninstall"
  rm -f "$DEST" "$BIN" "$SHARE" "$ASKD" "$POLICYD" /w
  rmdir /usr/local/share/agent-root /usr/local/lib/agentroot 2>/dev/null || true
  visudo -c >/dev/null || die "sudoers tree is broken after removal - fix it now"
  echo "removed. Agents no longer have any password-less root on this box,"
  echo "and 'agentroot ask' can no longer raise an approval dialog."
  exit 0
fi

[ "$(id -u)" -eq 0 ] || die "needs root: sudo $0   (or: pkexec $0)"

SRC=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
[ -f "$SRC/sudoers.d/90-agentroot" ] || die "cannot find $SRC/sudoers.d/90-agentroot"
[ -x "$SRC/agentroot" ] || die "$SRC/agentroot is not executable"

# The account agents run as = the account that invoked this.
TARGET=${SUDO_USER:-}
if [ -z "$TARGET" ] && [ -n "${PKEXEC_UID:-}" ]; then
  TARGET=$(getent passwd "$PKEXEC_UID" | cut -d: -f1)
fi
[ -n "$TARGET" ] || TARGET=$(getent passwd 1000 | cut -d: -f1)
[ -n "$TARGET" ] || die "cannot tell which user to grant: run this with sudo (SUDO_USER) or from your own account"
[ "$TARGET" != root ] || die "run this as your own user, not as root"
id "$TARGET" >/dev/null 2>&1 || die "no such user: $TARGET"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
RENDERED=$TMP/90-agentroot
sed "s|^User_Alias AGENTROOT = .*|User_Alias AGENTROOT = $TARGET|" \
  "$SRC/sudoers.d/90-agentroot" > "$RENDERED"
chmod 0440 "$RENDERED"

echo "== 1. syntax check =="
visudo -c -f "$RENDERED" || die "policy is invalid - nothing installed"

echo
echo "== 2. install =="
install -D -o root -g root -m 0440 "$RENDERED" "$DEST"
if ! visudo -c >/dev/null; then
  rm -f "$DEST"
  die "the full sudoers tree failed to parse - REMOVED $DEST again"
fi
# The polkit side: an action whose message is $(command_line), so the agent's
# reason - carried in the wrapper's argv - actually appears inside the password
# dialog instead of being elided away by pkexec's default message.
python3 -c 'import sys, xml.etree.ElementTree as E; E.parse(sys.argv[1])' \
  "$SRC/polkit/org.freebuff.agentroot.policy" || die "polkit action XML is invalid"
install -D -o root -g root -m 0755 "$SRC/lib/ask" "$ASKD"
install -D -o root -g root -m 0644 "$SRC/polkit/org.freebuff.agentroot.policy" "$POLICYD"
# /w is a symlink to the wrapper: the dialog's message is $(command_line),
# so a two-character program name is what puts the agent's reason first.
ln -sfn "$ASKD" /w
install -D -o root -g root -m 0755 "$SRC/agentroot" "$BIN"
install -D -o root -g root -m 0644 "$RENDERED" "$SHARE"
echo "  $DEST  0440 root:root"
echo "  $BIN  0755 root:root"
echo "  $ASKD  0755 root:root"
echo "  /w -> $ASKD  (short path so the dialog opens with the reason)"
echo "  $POLICYD  0644 root:root"
echo "  $SHARE  0644 root:root  (readable copy, for 'agentroot list')"

echo
echo "== 3. behaviour, as $TARGET =="
if runuser -u "$TARGET" -- /usr/bin/sudo -n /usr/bin/ss -ltnp >/dev/null 2>&1; then
  echo "  allowlisted command, no password .......... PASS"
else
  echo "  allowlisted command, no password .......... FAIL"
  cat <<EOF

  The NOPASSWD entries are being overridden. Almost always this is because a
  later rule also matches, e.g. '%wheel ALL=(ALL:ALL) ALL' in /etc/sudoers
  appearing AFTER '@includedir /etc/sudoers.d' - sudo applies the LAST match.
  Check the order and move '@includedir /etc/sudoers.d' to the end.
  The command still works with your password, so nothing is broken.
  Undo with: sudo $0 --uninstall
EOF
  exit 1
fi

if runuser -u "$TARGET" -- /usr/bin/sudo -n /usr/bin/id -u >/dev/null 2>&1; then
  echo "  arbitrary root, no password ............... FAIL (it should be denied)"
  exit 1
else
  echo "  arbitrary root, no password ............... PASS (denied)"
fi

if runuser -u "$TARGET" -- /usr/bin/sudo -n /usr/bin/bash -c true >/dev/null 2>&1; then
  echo "  root shell, no password ................... FAIL (it should be denied)"
  exit 1
else
  echo "  root shell, no password ................... PASS (denied)"
fi

# polkitd watches the actions directory, so a new .policy file is picked up
# without a restart. If this is empty, the dialog would fall back to pkexec's
# elided message and the reason would be invisible.
if [ -n "$(pkaction --action-id org.freebuff.agentroot.ask 2>/dev/null)" ]; then
  echo "  polkit action (reason in the dialog) ...... PASS"
else
  echo "  polkit action (reason in the dialog) ...... FAIL"
  echo "  polkitd did not load $POLICYD - check 'journalctl -u polkit'."
fi
pkaction --action-id org.freebuff.agentroot.ask --verbose 2>/dev/null | grep -E 'message|annotation' | sed 's/^/    /'
if [ "$(readlink -f /w 2>/dev/null)" = "$ASKD" ]; then
  echo "  /w -> wrapper (dialog opens with reason) .. PASS"
else
  echo "  /w -> wrapper (dialog opens with reason) .. FAIL"
fi

cat <<EOF

done. Two channels from here on:
  agentroot list              what is allowed with no password
  agentroot run CMD...        use it (never prompts)
  agentroot ask CMD...        anything else - a dialog names the command and you
                              approve it; the password never leaves the dialog
  agentroot check             re-run the self-test any time
  sudo $0 --uninstall         revoke everything

Background agents cannot use 'ask' (nobody is there to click). If one needs
something off the allowlist, add an entry to
$SRC/sudoers.d/90-agentroot after checking it against the three rules at the
top of that file, and re-run this installer.
EOF
