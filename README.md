# ASID — Agentic Secure Information Delivery

**Give an AI agent a key it can use, and never one it can read.**

[**Source**](https://github.com/codeiscool772/asid) · [**Landing page**](https://asid-site.vercel.app) · [**Docs**](https://asid-site.vercel.app/docs.html) — Linux, `bash` + polkit, no daemon.

The landing page is also in this repo as [`index.html`](index.html) (single file, no build step);
the hosted copy at the link above adds `docs.html` (this README rendered) and the published
checksums.

ASID is a small Linux tool for the awkward case where a coding agent needs a real credential —
an API key, a token, a database password — but must never *see* it, because everything the agent
reads, prints or pastes is sent to a model provider and written to a transcript you cannot take
back.

You paste the value once into a hidden dialog. It goes into a root-only store. The file in your
project stays a stub with an empty value and a plain-English `<REDACTED — reason>` comment. When
the app needs the real value, one approval mounts it into that process alone, in a private
namespace, and nobody else can reach it.

```
$ cat .env                             # what the agent sees, always
# <REDACTED — OpenAI API key for billing. Reason: only the app needs it at
#  runtime; reading or editing code never requires it.>
OPENAI_API_KEY=

$ asid use --why "Start the dev server to check the login flow." openai -- python app.py
   [ password dialog: "<reason> /usr/local/lib/asid/run openai -- python app.py" ]
   app.py sees OPENAI_API_KEY=sk-live-…
```

- **No daemon. No setuid binary. No keyring. No stored password.**
- **No filter.** A filter can be bypassed by any reader the agent brings; ASID never puts the
  value in the file at all.
- **One approval per use**, with the agent's plain-language reason at the top of the dialog.
  The human is the gate, not the code.

---

## Install

Requires Linux, `bash`, `python3`, `util-linux` (`unshare`, `setpriv`), `zenity`, `pkexec`
(polkit), and `sudo`.

Live site: **https://asid-site.vercel.app** — the same installer, the bundle and the published
checksums. Either fetch and run it there, or download the folder and install offline:

```sh
curl -fsSL https://asid-site.vercel.app/install.sh | sudo bash   # fetches the bundle itself
curl -fsSLO https://asid-site.vercel.app/asid.tar.gz && tar xzf asid.tar.gz   # or: offline
```

```sh
cd /path/to/this/folder
sudo ./install.sh                 # installs the approval channel too, if it is missing
./install.sh --dry-run            # what it would do, changing nothing (no root needed)
asid check                        # 10 checks, no approval needed
agentroot check                   # the approval channel, 10 checks
```

From source:

```sh
git clone https://github.com/codeiscool772/asid && cd asid
sudo ./install.sh
```

`sudo ./install.sh` runs a self-test with a fake value as your own user and deletes it after.
If you already have `agentroot`, the password-free route is:

```sh
agentroot ask --why "Install ASID: the root-only secret store, its root-side helpers and the
  asid command." --shell "/path/to/this/folder/install.sh"
```

**Install weight:** a couple of shell scripts and one Python file. The installer refuses to guess
if a dependency is missing rather than half-installing.

## Quickstart

```sh
# 1. the stub — write it into the file your app reads
cat > .env <<'EOF'
# <REDACTED — OpenAI API key for billing. Reason: only the app needs it at
#  runtime; reading or editing code never requires it.>
OPENAI_API_KEY=
EOF

# 2. store the real value — pasted twice into a hidden dialog, never printed
asid set openai --var OPENAI_API_KEY --target ./.env \
  --desc "OpenAI key for the project billing account"

# 3. use it — one approval, the value exists only inside that process
asid use --why "Start the dev server to check the login flow; it needs the OpenAI
  key to answer requests." openai -- python app.py
```

The agent's half of the deal is one command, `asid why openai`, which prints the description it
should quote when it asks you to unlock something.

## Commands

| Command | What it does |
|---|---|
| `asid set NAME --var VAR --target PATH [--desc TEXT] [--why TEXT]` | Paste a value into a hidden dialog; write it root-only. `VAR` is the name inside the file, `PATH` the file to overlay. |
| `asid ls` | Stored keys: name, variable, target, last change. Never a value. |
| `asid why NAME` | The description, for an agent to quote. |
| `asid use --why "…" NAME [-- CMD…]` | One approval: overlay the value, drop to your uid, exec `CMD`. No command = your shell, with the overlay in place. |
| `asid rm NAME` | Delete a value and its metadata. |
| `asid check` | Self-test. No approval needed. |

`--why` on `use` is mandatory (15–400 characters, plain words) because it becomes the first text
in the password dialog. `asid use` does not re-implement that rule; it calls `agentroot ask`, so
there is exactly one place where reason rules live.

## How it works

The constraint that decides the whole design:

> **If a process can open a file, redaction is theatre.**

Your agent sessions run as your uid — the same uid you use. There is no permission boundary
between you and them: anything you can read, every session can read, through `cat`, an editor, a
`read_files` call or a Python one-liner. So a file that really contains the key, with a filter
that hides it on read, only works while the reader goes through the filter. Agents bring their own
readers.

Therefore the value lives where your uid cannot go, and the redacted view is a **render**, never
a filter over real bytes.

1. **The file on disk is the stub** — empty value, `<REDACTED — reason>` comment. It is the only
   version that exists. Copy it, grep it, diff it, read it out of git history: same text.
2. **`asid use` asks a human.** The dialog names the agent's reason and the exact command. Nothing
   proceeds without a click and the polkit password, typed by the human, which never returns to
   the caller.
3. **Root stages a rendered copy** in `/run/asid-<rand>/` (mode 0700 root), containing the real
   value, **owned by you at mode 0600**.
4. **A private mount namespace does the hiding:**

   ```sh
   unshare -m --propagation private
     mount --bind /run/asid-<rand>/rendered  /path/to/.env   # inside this namespace only
     setpriv --reuid 1000 --regid 1000 --init-groups  python app.py
   ```

   Both halves of step 3 matter: *your uid at 0600* lets the app read it after privileges are
   dropped, and *the 0700 parent* is what makes it unreachable from any ordinary process. The
   namespace dies with the process, so the stub on disk is untouched and no rendered file
   survives.

### Why not a redacting FUSE mount?

Because the real path is still there. A mount that filters on read helps only if the mount is the
only way to the bytes, and an agent with `open()` skips it — plus it needs a long-running root
daemon, which is a far bigger privileged surface than this problem deserves. Encryption at rest
moves the problem rather than solving it: the decrypting key has to sit somewhere readable, or the
human has to be present at decrypt time — and if the human is present anyway, ask them.

| Mechanism | Where the real value lives | Verdict |
|---|---|---|
| Stub file with a placeholder | root-only store | **used** — the file you read is never secret |
| Private mount-namespace overlay | staged in a 0700 root dir, bind-mounted into the approved process only | **used** — this is the blackbox |
| Redacting FUSE / on-read filter | the real file, still reachable by other paths | **rejected** — bypassable, and needs a root daemon |

## What ASID does not fix — read this before trusting it

- **A program that prints a secret hands it to the agent.** Nothing generic prevents that: the
  process legitimately has the value. Mitigate with per-key scoping and revocation, and keep
  secrets away from chatty tools (`--verbose`, debug dumps, `pip install` logs).
- **Anything that persists the value leaks it** — a cache file, a log, a `.pyc`, a shell history.
  The overlay is read-only from the caller's side; that is a convention, not a guarantee.
- **Root reads everything.** If a session gets approval to `cat /var/lib/asid/secrets/*`, the human
  sees that exact command in the dialog and can refuse. The gate is the human, not the code.
- **A leaked key is still leaked.** ASID protects the delivery, not the key's power: prefer
  per-agent keys with spend limits and expiry, and rotate on any suspicion.
- **Writable files.** The overlay is a read-only bind from the caller's perspective; an app that
  rewrites its `.env` at runtime will fail. Same-filesystem targets only.
- **Not defended:** a root compromise, a keylogger in your session, a malicious `asid` binary in
  your `PATH`. Keep `/usr/local/bin/asid` root-owned — `asid check` verifies it.

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `asid use` says the reason is required | `--why` is mandatory, 15–400 characters, plain words. It is the dialog's first line. |
| The dialog shows the command but not your reason | The `org.freebuff.agentroot.ask` polkit action is not installed. Check `pkaction --action-id org.freebuff.agentroot.ask`; re-run `agentroot/install.sh`. |
| `bind mount failed` | The target moved or was replaced by a different inode since `asid set`. Re-run `asid set` against the current path. |
| App can't read its own `.env` under the overlay | The staged file must be owned by the target's owner. `stat -c '%u %g' .env` should match `id -u`/`id -g`. |
| Nothing stored, dialog cancelled twice | Values are compared twice on purpose; a single typo would be unrecoverable because nobody can read it back. |
| `fs.protected_regular=2` and "Permission denied" on a stub | That kernel setting refuses a root truncation of a file in a sticky directory owned by someone else. Write the stub as its owner (the installer uses `runuser -u`). |

Logs never contain values: `journalctl -t asid` shows `store name=… len=… uid=…` and
`use name=… var=… target=… cmd=…`. `journalctl -t agentroot` shows every approval with its reason.

## What is in this folder

```
.                   this repo (the same tree the asid.tar.gz bundle unpacks to)
  install.sh          the whole install: agentroot if needed, then ASID, then the self-test
  bin/asid            the user-side CLI
  lib/store           root side: write one value from stdin (never argv, never stdout)
  lib/run             root side: render, bind-mount in a private namespace, drop privileges
  lib/rm              root side: forget one key
  lib/render.py       root side: put the value into a copy of a dotenv-style file
  agentroot/          vendored unchanged: the approval channel (polkit action, /w wrapper,
                      sudoers allowlist, agentroot command). Its own comments name the
                      original path it was written in.
  index.html          the landing page (open it in a browser, no build step; hosted at
                      https://asid-site.vercel.app)
  .gitignore          bytecode and OS noise, nothing else
```

Installed afterwards: `/usr/local/bin/asid`, `/usr/local/lib/asid/{store,run,rm,render.py}`,
`/var/lib/asid/{secrets 0700, meta 0755}`.

## Verification (measured, 2026-11-28)

Installer self-test, run as root against a file owned by the invoking user:

```
value stored root-only (0600 root)             PASS
stub free of the value on disk                 PASS
user cannot read the value from the stub       PASS
user cannot read the stored value              PASS
overlay delivers the real value                PASS
stub untouched after the overlay               PASS
metadata written                               PASS
asid CLI installed                             PASS
asid ls works as the user                      PASS
9 checks passed
```

`asid check` as the user: 10/10 PASS. `agentroot check`: 10/10 PASS. Error paths verified: `use`
without `--why`, unknown key name, malformed name, empty value, mismatched confirmation.

Also measured, because the design depends on it: **`pkexec` preserves stdin**, which is what lets
the pasted value reach the root writer without passing through argv, a file or stdout.

Not verified in this folder: an end-to-end install run from this location. The bundled sources are
byte-identical to the install whose numbers are above, which you can check with
`diff -r lib /usr/local/lib/asid`.

## How this relates to `agentroot`

`agentroot` is the general privileged channel on this machine: a short sudoers allowlist for
commands that cannot be turned into arbitrary root, and `agentroot ask` for everything else, which
raises a polkit dialog naming the exact command and the agent's reason. ASID is the secret
specialisation of the same idea, and it deliberately reuses `agentroot ask` rather than adding a
second polkit action: two approval paths drift on the reason rules, and the dialog already prints
the reason first.

---

## What went well / what to keep

- **The blackbox is a mount namespace, not a filter.** Proven end-to-end through a real polkit
  approval: stub clean on disk, real value inside, `EACCES` from an ordinary process, stub
  untouched afterwards.
- **The ownership pair on the staged file** — the target's uid, mode 0600, inside a 0700 root
  directory — is the non-obvious part. Either half alone yields either a permission failure for
  the app or a file the agent can read.
- **Reusing the existing approval channel** cost one line and added no new privileged surface: no
  daemon, no second polkit action, no setuid binary.
- **`pkexec` preserves stdin** (measured, not assumed) — the reason an un-echoable paste is
  possible at all.

## What to learn from / what went wrong

- The first instinct — "redact the file when the agent reads it" — cannot work when agent and
  human share a uid. The cause is the missing permission boundary, not a missing feature. Every
  design here should start from *who can open the bytes*, not from *what the reader displays*.
- A redacted copy is only as safe as its staging directory: a 0600 file in a world-readable
  directory is readable by anyone who knows the path. The 0700 parent is the load-bearing part,
  and it was worth an explicit test rather than an assumption.
- **`fs.protected_regular=2` broke the first installer**: root's redirect into the user's `mktemp`
  file in `/tmp` failed with `Permission denied`. Cause, not symptom: the stub must be written by
  its owner, so the installer now writes it with `runuser -u`. Any script that creates files *as*
  a user and then rewrites them *as* root will hit this.
- Packaged onto the NTFS drive, files were written and then vanished: the USB disk dropped its
  mount mid-write (this machine's Drive 2 does that on its own) and the copy was never flushed.
  Cause: writing straight onto a removable filesystem as the only copy. Keep the source of truth
  on internal disk and copy out, never `mv` onto the removable one.
- Leaving privileged scripts behind is a habit to keep short. An earlier proof script was
  installed at `/usr/local/lib/asid-proof` and is now dead weight in the installed system; the
  proof belongs in the source folder, not on `/`.
