# Browser MCP (sandboxed)

| | |
|---|---|
| id | `browser-mcp` |
| group | `ai-cli` |
| deps | `chrome`, `node-nvm`, `claude-code` |
| channel | npm (npx-delivered MCP servers) |

Chrome automation for AI agents with the browser's **kernel-level sandbox on**.

On a root-managed VPS Chrome refuses to start as root ([crbug.com/638180](https://crbug.com/638180)).
The usual workaround — `--no-sandbox` — turns off the browser's kernel protections, so a hostile
page can reach the root-owned host. This Component instead runs the whole MCP server as an
unprivileged account: the kernel provides user namespaces and Chrome's own setuid sandbox is
present, so Chrome keeps its real sandbox while the agent still drives it.

Covers the two official browser MCP servers: `playwright` (`@playwright/mcp`) and
`chrome-devtools` (`chrome-devtools-mcp`). Both are registered at **user scope** in
`~/.claude.json` — the tools surface as `mcp__playwright__*` and `mcp__chrome-devtools__*` —
and run through wrappers that drop them to the unprivileged run account. The two Claude Code
plugins that package the same servers (`playwright@claude-plugins-official`,
`chrome-devtools-mcp@claude-plugins-official`) are disabled and kept installed for
reversibility (step 4).

## Guard (idempotency)

The run account name is a machine detail (this Component creates `awb`, but an
existing machine may use another name), so it is read back from the wrapper rather
than hardcoded.

```bash
RUN_USER="$(sed -n 's/^RUN_USER="\(.*\)"$/\1/p' /root/.claude/mcp-wrappers/playwright-mcp.sh 2>/dev/null)"
test -x /root/.claude/mcp-wrappers/playwright-mcp.sh &&
test -x /root/.claude/mcp-wrappers/chrome-devtools-mcp.sh &&
test -n "${RUN_USER}" &&
id "${RUN_USER}" >/dev/null 2>&1 &&
grep -q '"/root/.claude/mcp-wrappers/playwright-mcp.sh"' /root/.claude.json 2>/dev/null &&
grep -q '"/root/.claude/mcp-wrappers/chrome-devtools-mcp.sh"' /root/.claude.json 2>/dev/null &&
echo present
```

## Install

### 1. The unprivileged run account

```bash
# A dedicated account for the browser (uid 1004 on this host). It needs no
# login — the MCP servers only run as it. The name `ubuntu` is deliberately NOT
# reused: on most Ubuntu cloud images that is the vendor login user, and
# Rootify (ADR-0003) requires leaving that account untouched.
id -u awb >/dev/null 2>&1 ||
  useradd -m -s /bin/bash -c "Automated Web Browser - headless browser automation run user" awb

# Home mode 750: the account's files are not readable outside the account.
chmod 750 /home/awb

# No password: nothing should ever log in as it. Set one only if you want to poke
# around by hand (`passwd awb`) and never record it in the manifest.
passwd -l awb >/dev/null 2>&1 || true
```

The run account name is a machine detail — checks read it back from the wrapper's
`RUN_USER` (see Guard), they do not hardcode it. The host's `mcpchrome` account belongs to
the separate mcp-chrome project and is not used here.

### 2. Wrapper scripts

Both MCP servers are started through a wrapper that drops privileges with `setpriv`. The
wrapper stays root so the runtime identity can be re-pointed by editing `RUN_USER` at the
top of the file — the registration (step 3) names only the wrapper, and the wrapper alone
names the account.

Each wrapper:

- resolves the newest Node under `/root/.nvm` itself (`sort -V | tail -n1`), never a
  hardcoded version;
- gives the run account its own npm cache (`npm_config_cache`), because it cannot read
  `/root/.npm`;
- keeps the server's state inside the run account's home: `~/playwright-out` for
  playwright's output files, `~/.cache/chrome-devtools-mcp` for chrome-devtools' browser
  profile;
- uses a display only when the X socket exists and the run account holds the cookie
  (`~/.Xauthority`, copied at step 6); otherwise the browser runs `--headless`;
- grants the run account write access to the session's workspace directory with a POSIX
  ACL, so explicitly named screenshots can be written (see Known Pitfalls).

The wrappers run `npx` from the nvm-managed Node under `/root/.nvm`, so the run
account has to be able to *traverse* `/root` to reach it. A stock `/root` is mode
`700` and the run account gets `npx: Permission denied`. Widen the directory to
`711` — traversable, still not listable — and make sure the Node tree itself is
world-readable:

```bash
chmod 711 /root                       # o+x only: no listing
chmod 755 /root/.nvm /root/.nvm/versions
```

A named-user POSIX ACL (`setfacl -m u:<run user>:rx /root`) is the narrower
alternative — it grants exactly one account traversal and nobody else. Either
way, verify the result in both directions: the run account must be able to
execute `/root/.nvm/versions/node/*/bin/node`, and must **not** be able to
`ls /root`.

```bash
install -d -m 0755 /root/.claude/mcp-wrappers

cat > /root/.claude/mcp-wrappers/playwright-mcp.sh <<'PLAYWRIGHT_LAUNCHER_EOF'
#!/usr/bin/env bash
set -euo pipefail

RUN_USER="awb"
RUN_HOME="/home/${RUN_USER}"
NODE_BIN="$(ls -1d /root/.nvm/versions/node/*/bin 2>/dev/null | sort -V | tail -n1 || true)"
if [ -z "${NODE_BIN}" ]; then
	echo "playwright-mcp: no Node under /root/.nvm/versions/node - install the node-nvm component first" >&2
	exit 1
fi

OUT_DIR="${RUN_HOME}/playwright-out"
install -d -o "${RUN_USER}" -g "${RUN_USER}" -m 0755 "${OUT_DIR}"
WORKSPACE="$(pwd)"
if [ -n "${WORKSPACE}" ] && [ -d "${WORKSPACE}" ] && command -v setfacl >/dev/null 2>&1; then
	setfacl -m "u:${RUN_USER}:rwx" "${WORKSPACE}" 2>/dev/null || true
fi

cd "${RUN_HOME}"

env_args=(
	"HOME=${RUN_HOME}"
	"USER=${RUN_USER}"
	"LOGNAME=${RUN_USER}"
	"PATH=${NODE_BIN}:/usr/local/bin:/usr/bin:/bin"
	"npm_config_cache=${RUN_HOME}/.npm"
)
browser_args=()
if [ -n "${DISPLAY:-}" ] && [ -S "/tmp/.X11-unix/X${DISPLAY##*:}" ] && [ -r "${RUN_HOME}/.Xauthority" ]; then
	env_args+=("DISPLAY=${DISPLAY}" "XAUTHORITY=${RUN_HOME}/.Xauthority")
else
	browser_args+=(--headless)
	unset DISPLAY
fi

exec /usr/bin/setpriv --reuid="${RUN_USER}" --regid="${RUN_USER}" --init-groups \
	env "${env_args[@]}" \
	npx -y @playwright/mcp@latest "${browser_args[@]}" --output-dir "${OUT_DIR}" "$@"
PLAYWRIGHT_LAUNCHER_EOF

cat > /root/.claude/mcp-wrappers/chrome-devtools-mcp.sh <<'DEVTOOLS_LAUNCHER_EOF'
#!/usr/bin/env bash
set -euo pipefail

RUN_USER="awb"
RUN_HOME="/home/${RUN_USER}"
NODE_BIN="$(ls -1d /root/.nvm/versions/node/*/bin 2>/dev/null | sort -V | tail -n1 || true)"
if [ -z "${NODE_BIN}" ]; then
	echo "chrome-devtools-mcp: no Node under /root/.nvm/versions/node - install the node-nvm component first" >&2
	exit 1
fi

install -d -o "${RUN_USER}" -g "${RUN_USER}" -m 0755 "${RUN_HOME}/.cache/chrome-devtools-mcp"

args=()
skip=0
for a in "$@"; do
	if [ "${skip}" -eq 1 ]; then
		skip=0
		continue
	fi
	case "${a}" in
	--prefix) skip=1 ;;
	--prefix=*) ;;
	*) args+=("${a}") ;;
	esac
done

env_args=(
	"HOME=${RUN_HOME}"
	"USER=${RUN_USER}"
	"LOGNAME=${RUN_USER}"
	"PATH=${NODE_BIN}:/usr/local/bin:/usr/bin:/bin"
	"npm_config_cache=${RUN_HOME}/.npm"
)
browser_args=()
if [ -n "${DISPLAY:-}" ] && [ -S "/tmp/.X11-unix/X${DISPLAY##*:}" ] && [ -r "${RUN_HOME}/.Xauthority" ]; then
	env_args+=("DISPLAY=${DISPLAY}" "XAUTHORITY=${RUN_HOME}/.Xauthority")
else
	browser_args+=(--headless)
	unset DISPLAY
fi

WORKSPACE="$(pwd)"
if [ -n "${WORKSPACE}" ] && [ -d "${WORKSPACE}" ] && command -v setfacl >/dev/null 2>&1; then
	setfacl -m "u:${RUN_USER}:rwx" "${WORKSPACE}" 2>/dev/null || true
fi

cd "${RUN_HOME}"

exec /usr/bin/setpriv --reuid="${RUN_USER}" --regid="${RUN_USER}" --init-groups \
	env "${env_args[@]}" \
	npx -y "${args[@]}" "${browser_args[@]}"
DEVTOOLS_LAUNCHER_EOF

chmod 0755 /root/.claude/mcp-wrappers/playwright-mcp.sh \
          /root/.claude/mcp-wrappers/chrome-devtools-mcp.sh
```

### 3. Register the servers as user-scope MCP servers

```bash
claude mcp add -s user playwright -- /root/.claude/mcp-wrappers/playwright-mcp.sh
claude mcp add -s user chrome-devtools -- /root/.claude/mcp-wrappers/chrome-devtools-mcp.sh chrome-devtools-mcp@latest
```

`-s user` stores both servers in `~/.claude.json` under `mcpServers`, so they load in
every project, and the tools surface as `mcp__playwright__*` and `mcp__chrome-devtools__*`.
A repeat run reports the name is taken and leaves the registration alone; change one with
`claude mcp remove <name>` followed by the `add` again.

There is no reload step and no `/reload-plugins` anywhere in this workflow. Claude Code
reads `~/.claude.json` when a session starts, so a session already running keeps the MCP
set it started with and picks the servers up on its next start. And because the
registration lives outside the plugin cache, a plugin upgrade cannot touch it — there is
no re-apply-after-upgrade step.

### 4. The plugins: disabled, kept installed

The servers' registration lives in `~/.claude.json`, so the two plugins that package the
same servers are **disabled**. They stay installed only so that going back is one
`claude plugin enable` away; nothing patches their manifests, and a plugin upgrade cannot
break the browser any more.

Claude Code ships only the built-in `anthropic-plugin-directory` marketplace. The
`claude-plugins-official` marketplace — the one carrying both plugins — has to be added
explicitly (measured 2026-10-20 on Claude Code 2.1.303, where
`claude plugin install playwright@claude-plugins-official` failed with
*"Plugin 'playwright' not found in marketplace 'claude-plugins-official'"*):

```bash
# The marketplace is a GitHub repo; adding it clones it into
# /root/.claude/plugins/marketplaces/claude-plugins-official.
claude plugin marketplace add anthropics/claude-plugins-official

claude plugin install playwright@claude-plugins-official
claude plugin install chrome-devtools-mcp@claude-plugins-official
claude plugin disable playwright@claude-plugins-official
claude plugin disable chrome-devtools-mcp@claude-plugins-official
```

All of these are idempotent (`already installed` / `already disabled` on a repeat run).
`claude plugin marketplace add` is idempotent too — it reports *"Marketplace
already exists"* on a repeat run.

If a plugin was previously installed from the built-in `anthropic-plugin-directory`
(the same plugin, different listing), the CLI refuses to install it again and asks
for `--replace`; pass `--replace` so the plugin lands under
`cache/claude-plugins-official/`, which is the listing the `disable` above addresses.

### 5. The plugin skills, re-homed as user skills

The seven skills that ship inside the `chrome-devtools` plugin — `a11y-debugging`,
`chrome-devtools`, `chrome-devtools-cli`, `cookie-debugging`, `debug-optimize-lcp`,
`memory-leak-debugging`, `troubleshooting` — are re-homed as ordinary user-level skills
under `~/.claude/skills/<name>/`, each a plain skill directory with its own `SKILL.md`.
As user skills they load with no plugin enabled, which is what keeps the
browser-debugging skills available while the plugin stays disabled.

If one of them goes missing, reinstall the plugin, copy the skill directory out of the
plugin cache into `~/.claude/skills/`, and disable the plugin again.

### 6. Let the run account reach the display and npm

```bash
# setfacl, for the workspace ACL the wrappers apply (see Known Pitfalls).
export DEBIAN_FRONTEND=noninteractive
apt-get install -y acl

# Chrome needs the X cookie to talk to the display; /root/.Xauthority is 600 root,
# so the run account gets its own copy.
if [ -f /root/.Xauthority ]; then
  install -o awb -g awb -m 0600 /root/.Xauthority /home/awb/.Xauthority
fi

# The MCP servers are delivered by npx, and the run account cannot read
# /root/.npm — it needs its own cache. Warm it so the first tool call does not
# wait on a registry download.
NODE_BIN="$(ls -1d /root/.nvm/versions/node/*/bin 2>/dev/null | sort -V | tail -n1)"
for pkg in @playwright/mcp@latest chrome-devtools-mcp@latest; do
  setpriv --reuid=awb --regid=awb --init-groups \
    env HOME=/home/awb \
        PATH="${NODE_BIN}:/usr/local/bin:/usr/bin:/bin" \
        npm_config_cache=/home/awb/.npm \
    npx -y "${pkg}" --version
done
```

## Verify

```bash
# 1) wrappers, run account, and the user-scope registration
RUN_USER="$(sed -n 's/^RUN_USER="\(.*\)"$/\1/p' /root/.claude/mcp-wrappers/playwright-mcp.sh 2>/dev/null)"
test -x /root/.claude/mcp-wrappers/playwright-mcp.sh &&
test -x /root/.claude/mcp-wrappers/chrome-devtools-mcp.sh &&
test -n "${RUN_USER}" &&
id "${RUN_USER}" >/dev/null 2>&1 || { echo "FAIL: wrapper or run account missing"; exit 1; }

python3 - <<'PY'
import json
import sys

with open("/root/.claude.json", encoding="utf-8") as handle:
    servers = json.load(handle).get("mcpServers", {})

pw = servers.get("playwright", {})
cd = servers.get("chrome-devtools", {})
if (
    pw.get("command") != "/root/.claude/mcp-wrappers/playwright-mcp.sh"
    or cd.get("command") != "/root/.claude/mcp-wrappers/chrome-devtools-mcp.sh"
    or "chrome-devtools-mcp@latest" not in cd.get("args", [])
):
    print("FAIL: the user-scope servers are missing or do not point at the wrappers")
    sys.exit(1)
print("OK: both servers registered at user scope, pointing at the wrappers")
PY

# 2) claude mcp list shows both user-scope servers healthy
mcp_list="$(claude mcp list 2>/dev/null)"
echo "${mcp_list}" | grep -F "playwright: /root/.claude/mcp-wrappers/playwright-mcp.sh" | grep -q "✔ Connected" ||
  { echo "FAIL: playwright not registered/healthy at user scope"; echo "${mcp_list}"; exit 1; }
echo "${mcp_list}" | grep -F "chrome-devtools: /root/.claude/mcp-wrappers/chrome-devtools-mcp.sh" | grep -q "✔ Connected" ||
  { echo "FAIL: chrome-devtools not registered/healthy at user scope"; echo "${mcp_list}"; exit 1; }

# 3) the real proof — a live stdio handshake through each wrapper directly, ending
#    in a real tools/call navigate against https://example.com, with the server and
#    its Chrome owned by the run account while the call is live. Chrome's dbus
#    warnings are noise.
workdir="$(mktemp -d)"
trap 'rm -rf "${workdir}"' EXIT

for spec in \
	"/root/.claude/mcp-wrappers/playwright-mcp.sh browser_navigate" \
	"/root/.claude/mcp-wrappers/chrome-devtools-mcp.sh new_page"; do
	set -- ${spec}
	{
		printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"verify","version":"0.0.0"}}}'
		printf '%s\n' '{"jsonrpc":"2.0","method":"notifications/initialized"}'
		printf '%s\n' '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"'"$2"'","arguments":{"url":"https://example.com"}}}'
	} > "${workdir}/requests.jsonl"
	: > "${workdir}/responses.jsonl"
	timeout 180 "$1" < "${workdir}/requests.jsonl" > "${workdir}/responses.jsonl" 2>/dev/null &
	pid=$!

	# while the call is live, the browser must belong to the run account, with no
	# --no-sandbox anywhere in its command line
	saw_chrome=""
	for _ in $(seq 1 300); do
		if ps -eo user,args | awk -v u="${RUN_USER}" '$1 == u && /[c]hrome/' | grep -q .; then
			saw_chrome=1
			ps -eo user,args | awk -v u="${RUN_USER}" '$1 == u && /[c]hrome/ && /--no-sandbox/' | grep -q . &&
				{ echo "FAIL: Chrome is running with --no-sandbox"; exit 1; }
			break
		fi
		kill -0 "${pid}" 2>/dev/null || break
		sleep 0.2
	done

	wait "${pid}" || true
	grep -q '"id":2' "${workdir}/responses.jsonl" ||
		{ echo "FAIL: no tools/call response through $1"; exit 1; }
	grep '"id":2' "${workdir}/responses.jsonl" | grep -q '"isError":true' &&
		{ echo "FAIL: the navigate tool call errored through $1"; exit 1; }
	test -n "${saw_chrome}" ||
		{ echo "FAIL: no Chrome process owned by ${RUN_USER} during the call"; exit 1; }
	echo "OK: $1 — live navigate completed, Chrome ran as ${RUN_USER} with its sandbox on"
done
```

Step 2's `claude mcp list` must show exactly the two user-scope servers, healthy:

```
playwright: /root/.claude/mcp-wrappers/playwright-mcp.sh - ✔ Connected
chrome-devtools: /root/.claude/mcp-wrappers/chrome-devtools-mcp.sh chrome-devtools-mcp@latest - ✔ Connected
```

Step 3 is a real check, not a formality: as root the same navigation dies with
`Running as root without --no-sandbox is not supported`, so a completed `tools/call`
whose Chrome belongs to `${RUN_USER}` proves both the handshake and the sandbox at once.
The `ps` evidence exists only while a call is live — with no session driving a browser,
no chrome process runs.

## Known Pitfalls

- **The run account cannot reach Node through a stock `/root`.** The wrappers
  run `npx` from `/root/.nvm/versions/node/*/bin`, but a stock `/root` is mode
  `700`, so the unprivileged account gets `env: 'npx': Permission denied` and
  every MCP server fails to start. Widen `/root` to `711` (traversable, not
  listable — the arrangement light-node-01 already uses) or grant a named-user
  ACL. Check both directions: the run account must execute `node`, and must
  still fail to `ls /root`.
- **`claude-plugins-official` is not built in any more.** Claude Code 2.1.303
  exposes only the built-in `anthropic-plugin-directory`, so the plugin install
  fails with *"Plugin 'playwright' not found in marketplace
  'claude-plugins-official'"* until the marketplace is added from
  `github.com/anthropics/claude-plugins-official`. The built-in directory does
  carry `playwright`, but installing from it lands the plugin in a different
  listing than the one this Component installs and disables — add the
  marketplace and install from it.
- **Re-enabling the plugins brings the root problem back.** The plugins register
  the same two servers with no wrapper, so the MCP server runs as root and
  Chrome refuses to start ([crbug.com/638180](https://crbug.com/638180)), and every tool
  appears twice under two names (`mcp__plugin_playwright_playwright__*` beside
  `mcp__playwright__*`). Keep them disabled; the user-scope registration in
  `~/.claude.json` is what carries the tools.
- **Do not reach for `--no-sandbox`.** It is what the `chrome` component's desktop wrapper uses
  for a human-facing browser in a root desktop session — a different case, documented there.
  For an agent-driven browser it disables the kernel protections that keep a hostile page away
  from the root-owned host. Run the server as an unprivileged account instead.
- **Concurrent sessions share the run account's browser profile.** Both servers keep their
  state inside the run account's home (`~/.cache/chrome-devtools-mcp`, and playwright's
  persistent profile under the account's cache), so two Claude Code sessions driving the same
  server at once contend for one profile — tool calls interleave or fail — and a crashed
  session can leave a Chrome process holding the profile lock. Drive one browser session at a
  time, kill the run account's leftover Chrome before retrying
  (`pkill -u "${RUN_USER}" -f chrome`), or register a second server entry through the same
  wrapper with an extra `--user-data-dir` so it gets its own profile.
- **User-scope servers do not load in `claude -p --bare` mode.** A bare run skips the
  user-scope config, so the browser tools are simply absent there. Hand the servers to that
  run explicitly: `claude -p --bare --mcp-config <file>`, where the file holds the same two
  `mcpServers` entries that step 3 writes into `~/.claude.json`.
- **`mcpchrome` is a different project's account.** The host also runs the separate
  mcp-chrome project, whose run account is `mcpchrome`; this Component's servers run as
  `awb`. When reading `ps` output or debugging permissions, do not mix the two.
- **The run account cannot read `/root/.npm`.** Both servers are delivered by `npx`, so give the
  account its own cache (`npm_config_cache=/home/awb/.npm`) and warm it during install.
  Otherwise the first tool call after every start blocks on a registry download.
- **Chrome needs the X cookie.** `/root/.Xauthority` is mode 600 root, so the run account needs
  its own copy and `XAUTHORITY` must point at it; otherwise Chrome reports
  `Authorization required, but no authorization protocol specified`. With no display at all the
  wrappers fall back to `--headless` automatically — check the X socket and the cookie before
  assuming the display is fine.
- **Do not hardcode the Node path.** `/root/.nvm/versions/node/<version>/bin` changes on every
  Node upgrade; resolve it with
  `ls -1d /root/.nvm/versions/node/*/bin | sort -V | tail -n1`.
- **The workspace belongs to root.** `playwright` resolves explicitly named output files against
  the workspace root — the directory Claude Code was started in — which the run account cannot
  write to, so a named screenshot fails with `EACCES: permission denied`. `--output-dir` only
  covers automatically named files. The wrappers therefore grant the run account access to the
  workspace directory with a POSIX ACL (`setfacl -m u:<run user>:rwx <workspace>`): additive,
  scoped to that one account, and undone with `setfacl -x u:<run user> <dir>`. Without
  `setfacl` (package `acl`) the wrapper skips it and named outputs keep failing — omit the
  filename instead, and the screenshot lands in `--output-dir`.
- **The wrapper strips `--prefix`.** A `--prefix` flag would point npx's install at a
  caller-chosen — and here root-owned — directory instead of the run account's own cache.
  Nothing in this registration passes one, but the wrapper strips the flag and the value
  behind it so a stray argument can never redirect the install.
- **The `ubuntu` name is not free on a cloud image.** Most Ubuntu VPS images ship a vendor
  `ubuntu` login user. Reusing it as the browser account would put the agent's browsing inside
  the fallback login's home directory; Rootify (ADR-0003) requires leaving that account
  untouched, so this Component creates a dedicated one instead.
- **The account is for the browser, not for the agent.** Keep it passwordless and unprivileged.
  Give it a password only for hand-inspection, and never record credentials in the manifest
  (ADR-0002).
