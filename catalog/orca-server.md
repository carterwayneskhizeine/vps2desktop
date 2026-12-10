# Orca server (remote agent IDE backend)

| | |
|---|---|
| id | `orca-server` |
| group | ai-cli |
| deps | none (Tailscale recommended for desktop clients; the phone can use Orca Relay instead — see follow-ups) |
| channel | github-latest (official server-only release tarball, always latest) |

The headless backend of the Orca IDE: orcad (Orca's own Node runtime server)
plus the `orca-ide` CLI, from the official server-only release — no desktop
packages (GTK/X11/Xvfb) needed. It stores the repos, worktrees, terminals and
agent sessions; paired Orca clients (desktop app, mobile app) connect to it and
drive agents on this machine.

Official sources: [Remote Orca Servers](https://orca.dev/docs/remote-servers)
and [releases](https://github.com/stablyai/orca/releases) (asset
`orca-server-linux-<arch>.tar.gz` with `orca-server-sha256sums.txt`).

Follow SKILL.md's identity check first. Run locally when already on the target
VPS; otherwise reuse the session's SSH connection. All commands run as root.
Needs glibc ≥ 2.28 (Ubuntu 20.04+). The agents it launches are the machine's
own CLIs — install and authenticate them first (`claude-code`, `codex`, …);
a login on a client never carries over to the server.

## Guard (idempotency)

```bash
test -x /opt/orca-server/bin/orca-ide &&
  XDG_RUNTIME_DIR=/run/user/0 systemctl --user is-active --quiet orca-serve
```

If present, run Verify. Skip only when Verify passes; otherwise run Install to
repair (the service-install step replaces the unit cleanly).

## Install

Tailscale must already be authorized (`tailscale.ip` component) — the recipe
refuses to bind anything on a firewallless host without a private address.
`orca-ide serve service install` writes a systemd **user** unit that runs
`orca-ide serve --supervise --no-pairing`; the `--bind`/`--pairing-address`
flags are carried into it.

```bash
set -euo pipefail
. /etc/os-release
test "$ID" = ubuntu
test "$(uname -m)" = x86_64        # an arm64 variant exists: aarch64 -> arm64
test "${VERSION_ID%%.*}" -ge 24    # not a hard floor; glibc >= 2.28 is

TS_IP=$(tailscale ip -4 2>/dev/null || true)
test -n "$TS_IP" || { echo "tailscale not authorized; refusing to pick a bind address" >&2; exit 1; }

arch=$(uname -m | sed 's/x86_64/x64/; s/aarch64/arm64/')
base=https://github.com/stablyai/orca/releases/latest/download
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
curl --fail --location --retry 3 -o "$TMP/orca-server-linux-$arch.tar.gz" "$base/orca-server-linux-$arch.tar.gz"
curl --fail --location --retry 3 -o "$TMP/sha256sums.txt" "$base/orca-server-sha256sums.txt"
(cd "$TMP" && sha256sum --check --ignore-missing sha256sums.txt)
mkdir -p /opt/orca-server
tar -xzf "$TMP/orca-server-linux-$arch.tar.gz" -C /opt/orca-server --strip-components=1

loginctl enable-linger root        # the user unit stops at logout without it
/opt/orca-server/bin/orca-ide serve service install \
  --port 6768 \
  --bind "$TS_IP" --pairing-address "$TS_IP" \
  --command /opt/orca-server/bin/orca-ide

export XDG_RUNTIME_DIR=/run/user/0
systemctl --user daemon-reload
systemctl --user enable --now orca-serve
```

Inspect the unit before installing it for real by adding `--dry-run`: check
that its `Environment=PATH=` line carries the nvm Node and `~/.local/bin`
(see Known Pitfalls).

## Verify

```bash
set -euo pipefail
export XDG_RUNTIME_DIR=/run/user/0
/opt/orca-server/bin/orca-ide --version    # orca X.Y.Z / orcad 0.1.0+<sha> / node / target linux-x64-glibc
systemctl --user is-enabled orca-serve
systemctl --user is-active orca-serve
test "$(loginctl show-user "$UID" -p Linger --value)" = yes
# the listener is bound to the tailnet IP only — never 0.0.0.0:
ss -tlnp | grep -E ":6768\s.*100\.|:6768\s.*\[?fd7a:" 
# an offer can be generated (the link itself is a secret — never print it):
/opt/orca-server/bin/orca-ide pair --address "$(tailscale ip -4)" | grep -q '^orca://pair?code='
```

The version of record is the first line of `orca-ide --version` (e.g.
`1.4.282`). Disk footprint measured ~190 MB installed (~60 MB download);
idle RSS ~0.5 GB.

## Manual follow-ups

- **Pair the clients.** The service never prints links (it runs `--no-pairing`
  by design). Generate offers while it runs:
  - desktop app: `orca-ide pair --address "$(tailscale ip -4)"` — paste into
    the client's *Settings → Remote Orca Servers → Add Server*;
  - phone: `orca-ide pair --mobile --address "$(tailscale ip -4)"` — QR + link
    for Orca Mobile (*Pair*); the phone needs its Tailscale connected.
  Links grant full access — treat them like passwords, hand them only to the
  user's own devices, never into logs or the manifest.
- **Pair the phone to the server itself via Orca Relay.** A phone paired with
  `--address` rides the client that minted the offer — its runtime hop arrives
  at the server from that desktop's address, so closing the desktop drops the
  phone (observed live 2026-12-10). To cut the middleman: sign the server in
  (`orca-ide auth login` — prints a browser link plus a code to verify) and
  mint a relay offer: `orca-ide pair --mobile --relay`. The phone then reaches
  the server through Orca's cloud (E2EE) with only internet. Confirm in
  `journalctl --user -u orca-serve`: `[orcad] relay registered`, then
  `client connected … transport=relay`. Relay invites expire (~1 h) — re-run
  the pair command for a fresh one. Keep the direct offers too; the phone
  falls back to them when the relay is unreachable.
- **Register projects** (otherwise the clients see an empty sidebar):
  `orca-ide project setup-existing-folder --project <id> --host local
  --path /root/Code/<repo> --kind git`.
- **Terminal memory caps are off by default.** To stop one runaway terminal
  from OOM-killing the host, add a drop-in on the service:
  `systemctl --user edit orca-serve` with
  `Environment=ORCA_TERMINAL_MEMORY_MAX=8G` and
  `Environment=ORCA_TERMINAL_MEMORY_SWAP_MAX=0`, then restart it (needs
  cgroup v2 + linger, both present after Install; the cap applies when the
  terminal host next starts).
- **Updates are manual.** Paired clients cannot update a server-only install:
  stop the service, replace `/opt/orca-server` with the newer release
  (`--strip-components=1` as above), start it again. Keep server and clients
  on compatible versions — a client reports an incompatible protocol when
  they drift.

## Known Pitfalls

- **The generated user unit inherits the invoking shell's PATH.**
  `serve service install` snapshots the current `PATH` into
  `Environment=PATH=…`. Run it from a login shell with the nvm PATH loaded —
  a bare unit PATH (`/usr/local/sbin:/usr/bin:…`) leaves the server unable to
  find the agent CLIs under `/root/.nvm` and `~/.local/bin`, and launched
  agents fail with "command not found" only at first use. `--dry-run` shows
  the line before it is written.
- **`systemctl --user` from a script needs `XDG_RUNTIME_DIR=/run/user/<uid>`.**
  An interactive root login has it; a non-login shell (`bash -c`, an agent
  tool call) does not, and systemctl fails with "Failed to connect to bus".
  Export it explicitly in every recipe.
- **Bind the tailnet IP, never `0.0.0.0`.** These machines carry no ufw, so a
  wildcard bind publishes port 6768 on the public address. Orca refuses
  unpaired public clients at the application layer, but that is a second
  line of defence, not a fence — the same lesson as webssh's loopback bind
  (a loopback/wildcard bind is not a firewall). `--mobile-pairing` would
  demand all interfaces; the service path avoids it entirely.
- **`--mobile-pairing` and `--bind <ip>` are mutually exclusive**, and the
  service runs `--no-pairing` by design: a fixed-bind server pairs through
  `orca-ide pair` afterwards, which works unchanged on a fixed bind.
- **Save the tarball under its release asset name.** `orca-server-sha256sums.txt`
  lists the original asset filenames, and `sha256sum --check` matches by
  filename: a renamed download (e.g. `server.tar.gz`) plus `--ignore-missing`
  verifies nothing — modern coreutils then abort with "no file was verified",
  older ones pass vacuously. The Install recipe downloads under the asset name
  for exactly this reason.
- **Pairing links are passwords with surprising persistence.** An unused
  offer is reused until `--rotate` replaces it; a restart cannot reprint the
  old offer and issues a new one, and *the earlier link keeps working until
  rotated*. Desktop and mobile offers coexist as separate device grants.
  Revoke by rotating, or from a paired client's settings.
- **The CLI is `orca-ide` on Linux, not `orca`.** GNOME Orca's screen reader
  owns the `orca` name; a packaged `orca serve` writes a bare `orca` shim
  into `~/.local/bin` only transiently while starting. Use `orca-ide`
  everywhere.
- **One host mode per machine.** A second serve on the same profile exits
  with code 3 — don't stack `orca serve` on a desktop app that is already
  sharing, or the service on a foreground serve.
- **Server identity lives in `/root/.config/orca`** (`orca-e2ee-keypair.json`,
  `orca-devices.json`). Cloning a machine image clones the pairing identity —
  set `ORCA_INSTANCE_ID` per copy in the unit, or run
  `orca-ide serve reset-identity` on the copy, or revoked devices stay
  working on the clone.
- **Idle cost is real**: ~0.5 GB RSS for the server plus per-terminal
  processes later. On a 4 GB box, plan for it or set the terminal memory caps.
