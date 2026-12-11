# windows-bridge.md — command recipes for the mi / wsl-desktop-01 trees

Read this before touching the Windows or WSL trees. Every snippet here was exercised in
the real 2026-11-30 merge; the traps at the bottom are all things that actually bit.

## Open one ControlMaster to the Windows host (mi)

```bash
# Primary: SSH KEY. contabo's id_ed25519 is installed on the Windows host
# (administrators_authorized_keys + ~/.ssh/authorized_keys, since 2026-12-11, tested
# working; see machines/mi/manifest.yaml notes — “不要再用密码试，走 key”).
# Fallback (only if key auth fails): password from machines/wsl-desktop-01/manifest.yaml
# — askpass recipe in “Password fallback” at the bottom of this file.

SSHCTL="$HOME/.ssh/vps2desktop-mi"; rm -f "$SSHCTL"
ssh -o ControlMaster=yes -o ControlPath="$SSHCTL" -o ControlPersist=30m \
    -o StrictHostKeyChecking=accept-new -o ConnectTimeout=8 \
    gotmo@100.65.21.114 'true'                  # open once; reuse for everything after
# reuse:  ssh -o ControlPath="$SSHCTL" gotmo@100.65.21.114 '<cmd>'
# close:  ssh -O exit -o ControlPath="$SSHCTL" gotmo@100.65.21.114
```

The Windows default shell over SSH is **cmd.exe**. cmd eats inline quotes, so never send
complex one-liners — write a `.ps1`/`.sh`, `scp` it over, run it by path.

## Hash-list the Windows tree

Push this as `listmach.ps1` (adjust `$root` if the clone moved):

```powershell
$root='C:\Users\gotmo\Code\vps2desktop\machines'
Get-ChildItem -LiteralPath $root -Recurse -File | ForEach-Object {
  '{0}|{1}' -f $_.FullName.Substring($root.Length+1).Replace('\','/'),
             (Get-FileHash -LiteralPath $_.FullName -Algorithm MD5).Hash.ToLower()
}
```

```
scp -o ControlPath="$SSHCTL" listmach.ps1 'gotmo@100.65.21.114:C:/Users/gotmo/AppData/Local/Temp/'
ssh -o ControlPath="$SSHCTL" gotmo@100.65.21.114 \
  'powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\gotmo\AppData\Local\Temp\listmach.ps1'
```

Pipe the output through `tr -d '\r'` — PowerShell stdout has CRLF endings, which makes
every diff line look changed if you forget.

## Write into the WSL tree (staging pattern)

Direct writes to `/home/goldie/...` only work through wsl.exe, and content piped through
cmd gets mangled. Stage on the Windows side, apply with a script:

```
ssh ... 'if not exist C:\Users\gotmo\AppData\Local\Temp\sync mkdir C:\Users\gotmo\AppData\Local\Temp\sync'
scp file1 file2 'gotmo@100.65.21.114:C:/Users/gotmo/AppData/Local/Temp/sync/'
scp apply.sh   'gotmo@100.65.21.114:C:/Users/gotmo/AppData/Local/Temp/sync/'
ssh ... 'wsl.exe bash /mnt/c/Users/gotmo/AppData/Local/Temp/sync/apply.sh'
```

`apply.sh` (plain `cp` commands, `set -e`, `echo DONE` at the end):

```bash
set -e
cp /mnt/c/Users/gotmo/AppData/Local/Temp/sync/file1 /home/goldie/Code/vps2desktop/machines/<alias>/<name>
echo DONE
```

Runs as the WSL default user (goldie) → file ownership stays correct.

## Fetch candidate copies out of the WSL tree (newest-wins proof)

Every divergence needs the remote copy fetched back for diffing. Stage WSL→Windows
first (never pipe content through cmd), then `scp` back. **`scp` into `Temp\sync`
fails outright if the dir does not exist — create it before any scp into it**
(bit 2026-12-11):

```
ssh ... 'if not exist C:\Users\gotmo\AppData\Local\Temp\sync mkdir C:\Users\gotmo\AppData\Local\Temp\sync'
```

`fetchwsl.sh` (plain `cp` commands, `set -e`, `echo FETCH_OK` at the end):

```bash
set -e
S=/mnt/c/Users/gotmo/AppData/Local/Temp/sync
mkdir -p "$S"
cp /home/goldie/Code/vps2desktop/machines/<alias>/<file> "$S/wsl-<file>"
echo FETCH_OK
```

```
scp fetchwsl.sh 'gotmo@100.65.21.114:C:/Users/gotmo/AppData/Local/Temp/sync/'
ssh ... 'wsl.exe bash /mnt/c/Users/gotmo/AppData/Local/Temp/sync/fetchwsl.sh' | tr -d '\0' | tr -d '\r'
scp 'gotmo@100.65.21.114:C:/Users/gotmo/AppData/Local/Temp/sync/wsl-<file>' .
```

## Hash-list the WSL tree

Same staging trick, run script:

```bash
cd /home/goldie/Code/vps2desktop/machines && find . -type f | sort | sed 's|^\./||' | xargs md5sum | awk '{print $2"|"$1}'
```

## Git state of a clone (catalog drift report)

```
# Windows clone:
ssh ... 'git -C C:\Users\gotmo\Code\vps2desktop rev-parse HEAD & git -C C:\Users\gotmo\Code\vps2desktop status --porcelain'
# WSL clone:
ssh ... 'wsl.exe git -C /home/goldie/Code/vps2desktop rev-parse HEAD'
```

Pull a stale clone only on user request: `wsl.exe git -C /home/goldie/Code/vps2desktop
fetch origin` then `merge --ff-only origin/main` (ff-only refuses a diverged tree —
report instead of force).

## Encoding & quoting traps (all real, all bit during the 2026-11-30 run)

| Trap | Effect | Countermeasure |
|---|---|---|
| contabo `/tmp` is noexec | `ssh_askpass: exec(...) Permission denied` | askpass helper in `~/.ssh`, mode 700 |
| cmd eats `\"` in inline PowerShell | mangled command, wrong output | push `.ps1`/`.sh` via scp, run by path |
| PowerShell stdout is CRLF | every diff line "changed" | `tr -d '\r'` on captured output |
| `wsl.exe` prints its own messages as UTF-16 | NUL bytes / mojibake in pipes | `tr -d '\0'`; Linux command stdout passes through raw |
| `wsl.exe <cmd> > %TEMP%\f.txt` inside cmd | fine for files, but never pipe *content* back through the console for copying | stage files, apply via script |
| mtimes UTC+1 vs UTC+8 | "newer" is wrong by 8h across trees | md5 + content diff decide, mtimes only hint |
| `certutil -hashfile` console encoding | garbled banner text (hash line is clean) | prefer PowerShell `Get-FileHash`; tolerate certutil noise |
| `\r`-strip before comparing tracked files | CRLF copies declared divergent | content compare after `tr -d '\r'` — **legacy: since `001dedd` checkouts are LF; CRLF reappearing = stale clone, heal it (SKILL.md rule 3)** |
| `scp` into a staging dir that doesn't exist | `dest open ...: Failure`, upload aborts | `if not exist ... mkdir` before any scp into `Temp\sync` |
| `wsl.exe git` prints localized (zh) output | grep/parse unreliable | prefix `wsl.exe LANG=C git ...` when parsing output |

## Password fallback (only if key auth fails)

The known-good Windows account password lives in `machines/wsl-desktop-01/manifest.yaml`
(verified 2026-12-11 by actual login). `machines/mi/manifest.yaml`'s password field holds
a **stale value** (the 2026-11-30 password was rejected; the correct one is unrecorded —
per that manifest: ask the user, or use the key). Askpass helper in `~/.ssh`, never
`/tmp` — contabo's `/tmp` is noexec:

```bash
PASS=$(awk '/^  password:/{print $2}' machines/wsl-desktop-01/manifest.yaml)
AP="$HOME/.ssh/.askpass-mi"
printf '#!/bin/bash\ncat %s/.ssh/.askpass-mi.secret\n' "$HOME" > "$AP"; chmod 700 "$AP"
printf '%s' "$PASS" > "$HOME/.ssh/.askpass-mi.secret"; chmod 600 "$HOME/.ssh/.askpass-mi.secret"
unset PASS                                        # never keep it in a shell var longer than needed

SSHCTL="$HOME/.ssh/vps2desktop-mi"; rm -f "$SSHCTL"
SSH_ASKPASS="$AP" SSH_ASKPASS_REQUIRE=force DISPLAY=:0 \
  ssh -o ControlMaster=yes -o ControlPath="$SSHCTL" -o ControlPersist=30m \
      -o StrictHostKeyChecking=accept-new -o ConnectTimeout=8 \
      -o PreferredAuthentications=password,keyboard-interactive -o PubkeyAuthentication=no \
      gotmo@100.65.21.114 'true'
```

## Hygiene at the end

```
ssh ... 'rmdir /s /q C:\Users\gotmo\AppData\Local\Temp\sync'
ssh -O exit -o ControlPath="$SSHCTL" gotmo@100.65.21.114
rm -f "$HOME/.ssh/.askpass-mi" "$HOME/.ssh/.askpass-mi.secret"   # only if the password fallback was used
```
