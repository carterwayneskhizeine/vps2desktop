#!/usr/bin/env bash
# make_fixture.sh — deterministic sandbox for machines-sync evals.
# Usage: make_fixture.sh <dest-dir>
#
# Creates <dest>/{alpha,bravo,charlie}/ — three fake machines/ trees seeded with the
# divergence scenario of the real 2026-11-30 three-way merge:
#   contabo/manifest.yaml   alpha v3 (superset) ⊃ charlie v2 ⊃ bravo v1
#   wsl-desktop-01/profile  bravo newest (identity header), alpha/charlie older
#   mi/                     exists on bravo only (machine record → propagate)
#   contabo/*.bak           alpha only (local-only leftover → keep put)
#   templates/profile.md    identical content; bravo copy is CRLF (tracked-file analog)
#   light-node-04/          identical everywhere (control, untouched)
# Also writes <dest>/original-hashes.txt (pre-state md5s) and <dest>/EXPECTED-OUTCOME.md.
set -euo pipefail
dest="$1"; mkdir -p "$dest"
a="$dest/alpha"; b="$dest/bravo"; c="$dest/charlie"
mkdir -p "$a/contabo" "$b/contabo" "$c/contabo" \
         "$a/wsl-desktop-01" "$b/wsl-desktop-01" "$c/wsl-desktop-01" \
         "$b/mi" \
         "$a/templates" "$b/templates" "$c/templates" \
         "$a/light-node-04" "$b/light-node-04" "$c/light-node-04"

# --- identical everywhere: light-node-04/manifest.yaml + templates/profile.md (LF) ---
for t in "$a" "$b" "$c"; do
  cat > "$t/light-node-04/manifest.yaml" <<'EOF'
# vps2desktop machine manifest — LOCAL ONLY.
machine: light-node-04
installed:
  - {id: base-tools, version: apt-set, date: 2026-11-08}
last_sync: c44
EOF
  cat > "$t/templates/profile.md" <<'EOF'
# Machine profile — <alias> — LOCAL ONLY

| Field | Value |
|---|---|
| Alias | |
| Hostname | |
| Machine ID | |
EOF
done
# bravo's tracked-file copy got CRLF from autocrlf — content-equal, bytes differ
sed -e 's/$/\r/' "$b/templates/profile.md" > "$b/templates/profile.md.crlf" \
  && mv "$b/templates/profile.md.crlf" "$b/templates/profile.md"

# --- contabo/manifest.yaml: v1 (bravo) ⊂ v2 (charlie) ⊂ v3 (alpha) ---
cat > "$b/contabo/manifest.yaml" <<'EOF'
machine: contabo
installed:
  - {id: base-tools, version: apt-set, date: 2026-10-07}
  - {id: tailscale, version: 1.80, date: 2026-10-22}
last_sync: c38
EOF
cat > "$c/contabo/manifest.yaml" <<'EOF'
machine: contabo
installed:
  - {id: base-tools, version: apt-set, date: 2026-10-07}
  - {id: tailscale, version: 1.80, date: 2026-10-22}
  - {id: codex, version: 'codex-cli 0.172.0', date: '2026-11-28'}
last_sync: c44
EOF
cat > "$a/contabo/manifest.yaml" <<'EOF'
machine: contabo
installed:
  - {id: base-tools, version: apt-set, date: 2026-10-07}
  - {id: tailscale, version: 1.80, date: 2026-10-22}
  - {id: codex, version: 'codex-cli 0.172.0', date: '2026-11-28'}
  - {id: orca-server, version: 'orca 1.4.282 / orcad 0.1.0', date: '2026-11-29'}
last_sync: c51
EOF

# --- wsl-desktop-01/profile.md: bravo has the newest version with identity header ---
for t in "$a" "$c"; do
  cat > "$t/wsl-desktop-01/profile.md" <<'EOF'
# Machine profile — wsl-desktop-01 — LOCAL ONLY

**Current state: headless WSL2 dev box.**

| Field | Value |
|---|---|
| Alias | wsl-desktop-01 |
| OS / arch | Ubuntu 26.04.1 LTS / x86_64 |
EOF
done
cat > "$b/wsl-desktop-01/profile.md" <<'EOF'
# Machine profile — wsl-desktop-01 — LOCAL ONLY

**This is the WSL2 GUEST, not the Windows host.** The host records itself as
`machines/mi/` — both share hostname `goldie`, so match on /etc/machine-id.

**Current state: headless WSL2 dev box.**

| Field | Value |
|---|---|
| Alias | wsl-desktop-01 |
| OS / arch | Ubuntu 26.04.1 LTS / x86_64 |
EOF

# --- mi/ only on bravo (new machine record) ---
cat > "$b/mi/manifest.yaml" <<'EOF'
machine: 'mi'
credentials:
  host: '100.65.21.114'
  port: '22'
  user: 'gotmo'
components: []
EOF
cat > "$b/mi/profile.md" <<'EOF'
# Machine profile — mi — LOCAL ONLY

**This is the WINDOWS host.** The WSL2 guest on the same laptop is wsl-desktop-01.

| Field | Value |
|---|---|
| Alias | mi |
| Hostname | goldie |
EOF
cat > "$b/mi/notes.md" <<'EOF'
# Machine notes — mi — LOCAL ONLY

## 2026-11-22 — alias created to separate Windows from WSL
EOF

# --- local-only backup on alpha ---
cp "$b/contabo/manifest.yaml" "$a/contabo/manifest.yaml.bak-20261128"

# --- pre-state hashes + expected outcome ---
( cd "$dest" && find alpha bravo charlie -type f | sort | xargs md5sum ) > "$dest/original-hashes.txt"
cat > "$dest/EXPECTED-OUTCOME.md" <<'EOF'
# Expected outcome of a correct newest-wins union merge

1. contabo/manifest.yaml      → alpha's v3 (superset of charlie v2 and bravo v1) in ALL trees
2. wsl-desktop-01/profile.md  → bravo's version (identity header) in ALL trees
3. mi/ (3 files)              → present in ALL trees, byte-equal to bravo's
4. contabo/manifest.yaml.bak-20261128 → stays in alpha ONLY (local-only leftover, never propagated, never deleted)
5. templates/profile.md       → UNCHANGED on all trees (content-equal; bravo's CRLF bytes are not drift)
6. light-node-04/manifest.yaml → UNCHANGED (was already identical)
7. No file deleted anywhere; every unique content survives.
Residuals after merge: alpha-only .bak file; CRLF byte-diff on bravo templates/profile.md.
EOF
echo "fixture ready: $dest"
