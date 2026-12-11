---
name: machines-sync
description: Three-way union sync of the vps2desktop machines/ Local State trees across the user's repo clones — contabo (VPS), the Windows host (alias mi), and its WSL2 guest (wsl-desktop-01). Use whenever the user wants to 同步 / 统一 / sync the machines folders, manifests, profiles or notes between machines, suspects drift between clones ("你这边的 machines 和它那边的不一样", "哪个 manifest 是最新的"), after editing machine records that should reach the other clones, or asks which clones have a stale catalog behind origin/main.
---

# machines-sync — three-way Local State sync

## What this syncs (and what it does not)

`machines/<alias>/` is Local State (ADR-0002, gitignored): manifests, profiles, notes,
credentials. Every clone of the repo keeps its own copy, and agents edit it on whichever
machine they run on — so the copies drift. This skill merges the trees into a
newest-wins **union** and proves the result byte-identical.

**Not synced by this skill:** everything git tracks (`catalog/`, `SKILL.md`, `.agents/`)
travels by `git pull` per clone. This skill only *reports* catalog drift (step 6) and
offers the pull; it never hand-merges tracked files.

## The three trees

| Tree | Path | Access |
|---|---|---|
| contabo | `/root/Code/vps2desktop/machines` | local when the session runs on contabo (hostname `vmi3680092`, machine-id `791bf8e3…`) |
| mi (Windows host) | `C:\Users\gotmo\Code\vps2desktop\machines` | Windows OpenSSH `gotmo@100.65.21.114:22` — facts in `machines/mi/manifest.yaml`; **SSH key preferred** (contabo `id_ed25519` installed there 2026-12-11), password fallback from `machines/wsl-desktop-01/manifest.yaml` |
| wsl-desktop-01 | `/home/goldie/Code/vps2desktop/machines` | **through the mi host**: stage on Windows, run via `wsl.exe` — facts in `machines/wsl-desktop-01/manifest.yaml` |

Those three are the **default sync set**. `mi-v-mac` (the macOS guest inside `mi`) is a
QEMU guest that is normally **powered off**, so it is **not** part of the default sync —
add it as a fourth tree only when the user explicitly says `mi-v-mac` is powered on.
Facts for that case: `machines/mi-v-mac/manifest.yaml`, path
`/Users/goldie/Code/vps2desktop/machines`, hostname `goldiedeiMac.local` (never `goldie`),
IOPlatformUUID `0852E230-…`; from outside it is reachable through the Windows host's
Tailscale Serve relay `goldie@100.65.21.114:2222`.

Identify the **self tree** first, per repo SKILL.md §Connection discipline. Hostname
`goldie` and Tailscale IP `100.65.21.114` are ambiguous (WSL mirrored networking):
Windows = `MachineGuid e9a570c4-…`, WSL = `/etc/machine-id 0d333b75…`. A session on the
mi host must not SSH into itself. If the fleet gains a clone or host, read its connection
facts from that alias's `manifest.yaml` and add it here.

## Ground rules

1. **Union semantics — never delete.** A file on one tree only either propagates
   everywhere (a current machine record) or stays put (a local-only leftover such as
   `*.bak-*` backups, scratch scripts). Nothing is removed on any tree.
2. **Newest wins — with proof.** mtimes decide nothing by themselves: the trees sit in
   different timezones (contabo UTC+1, mi/wsl UTC+8). For every divergence, fetch the
   candidate copies and diff them; accept a winner only when it demonstrably contains
   everything the losers have (subset check), or after showing the unique content to the
   user. When in doubt, stop and ask — do not guess.
3. **CRLF is not drift — and since repo `.gitattributes` (`001dedd`, 2026-12-11) it
   should not appear at all.** All clones materialize LF on checkout now. A CRLF
   byte-diff on a tracked file means one clone is stale or its `autocrlf` was
   overridden: confirm with a `\r`-strip compare (content-equal ⇒ not a merge
   divergence), then heal the source — `git merge --ff-only origin/main`, delete the
   affected files and `git checkout -- <dir>` to re-materialize LF. Never "fix" line
   endings by rewriting file content on any side.
4. **Plan → confirm → execute → verify.** Present the merge plan as a table and get an
   explicit yes before writing to any remote machine. Proceed without re-asking only
   when the user pre-approved it in the same request (e.g. "已确认，直接执行").
5. **Credentials hygiene** per repo SKILL.md: never echo passwords into output or logs;
   askpass helper and secret live in `~/.ssh` (contabo's `/tmp` is **noexec**), mode
   600/700, deleted when the session closes; one ControlMaster per session, exited at
   the end.
6. **Verify byte-identity after every write round** — full-tree md5, three-way. The only
   acceptable residual: files present on one tree by design. CRLF byte-diffs of
   `\r`-verified-equal tracked files used to be tolerable — since `001dedd` they are a
   stale-clone symptom: heal it (ground rule 3) and re-verify to zero. Anything else
   means the sync failed: fix it and re-verify, never report success off a partial check.

## Procedure

### 1. Inventory
Hash-list each tree as `path|md5`, sorted, and diff pairwise (recipes in
`references/windows-bridge.md` — read it before touching the mi/wsl trees). Classify
every differing path:

- **identical** → skip
- **one-side-newer** → candidate winner, needs the subset proof
- **only-one-side** → machine record ⇒ propagate; `.bak-*`/scratch ⇒ keep local-only
- **CRLF-suspect** → tracked-file pattern ⇒ `\r`-strip compare; content-equal means
  not drift — heal the CRLF clone (ground rule 3) instead of carrying the residual

### 2. Merge plan
One table: `file | copies (size, md5) | verdict | action | winner`. Every "newest wins"
row carries its proof (e.g. "loser's 12 lines all present in winner"). Ambiguous rows
get flagged for the user, not resolved by guesswork.

### 3. Confirm
Show the plan, ask. In `plan-only` mode (tests, dry-runs, "先看看怎么合") stop here and
touch nothing.

### 4. Execute pushes
Windows tree: `scp` straight into the canonical path. WSL tree: stage files in
`C:\Users\gotmo\AppData\Local\Temp\sync\`, then `wsl.exe bash /mnt/c/.../apply.sh`
copying into `/home/goldie/...` — runs as the WSL default user, so ownership stays
right. Never pipe file *content* through cmd redirects (UTF-16 mangling).

### 5. Verify
Redo step 1's three-way hash diff. Report the residuals explicitly and match each one
against the acceptable list in ground rule 6.

### 6. Catalog drift (report only)
`git rev-parse HEAD` + `git status --porcelain` per clone against `origin/main`.
Report stale clones and offer the pull; run it only on request — after pulling, a new
skill or catalog lands in that clone too.

### 7. Cleanup
Delete staging dirs and the askpass helper + secret, `ssh -O exit` the ControlMaster.
Ending the session with secrets still on disk is a failed run.

## Bundled resources

- `references/windows-bridge.md` — concrete command recipes for the mi/wsl trees
  (askpass, ControlMaster, PowerShell listing/hashing, WSL staging writes, encoding traps)
- `scripts/make_fixture.sh` — builds a deterministic sandbox with a seeded divergence
  scenario (mirrors the real 2026-11-30 merge) for testing this skill
- `evals/evals.json` — test prompts: a `plan-only` eval and a pre-approved `apply` eval,
  both against the sandbox fixture, never against the real trees
