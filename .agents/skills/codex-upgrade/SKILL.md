---
name: codex-upgrade
description: On-demand runbook for upgrading the OpenAI Codex CLI on a vps2desktop machine (npm always-latest channel) and proving nothing else drifted — config.toml co-managed-rewrite checks, claude-mem plugin/hook gates, auth mode, doctor posture, manifest/profile recording. Use when the user asks to 升级 codex / update Codex / Codex 升级到最新 / upgrade the Codex CLI, or after a Codex/ChatGPT desktop app update that may have rewritten ~/.codex/config.toml. Invoked manually — never trigger on its own.
---

# codex-upgrade — upgrade Codex CLI with drift gates

The commands live in [`catalog/codex.md`](../../../catalog/codex.md) (§Upgrade is
the machine-agnostic authority). This runbook sequences them into one session and
carries the fleet realities catalog must stay silent about. Every step runs on the
**target machine** — identify it per repo SKILL.md §Connection discipline first
(contabo is usually the current host, hostname `vmi3680092`); run locally when
already on target, otherwise reuse one multiplexed SSH connection and prefix
commands with the nvm PATH export from SKILL.md.

## Ground rules

1. **Backup before anything.** `cp -p ~/.codex/config.toml
   ~/.codex/config.toml.bak-codex-upgrade-$(date +%Y%m%d-%H%M%S)`. The backup is
   the restore source for step 5, not a formality.
2. **One gate failed = stop.** Fix or report; never record a partial upgrade.
3. **Third-party plugins stay frozen.** Never run `plugin add/upgrade` or
   `/plugin update` for third-party plugins as a side effect. The claude-mem
   plugin is fleet-frozen at its installed version by user decision.
4. **npm upgrades do not rewrite `~/.codex/config.toml`** — the co-managing
   ChatGPT desktop app does. Check anyway on every upgrade; the rewrites came
   from app-side events (config mtime jumps), not from `npm install -g`.

## Steps

### 1. Baseline

```bash
codex --version                                  # current version + which nvm tree (which codex)
npm view @openai/codex version                   # npm latest
```

If equal, this is a confirmatory run — still do steps 2–6 if the user asked for a
full pass; otherwise report "already latest" and stop.

### 2. Backup + upgrade

Timestamped config backup (rule 1), then `npm install -g @openai/codex@latest`
under the nvm tree `codex` currently lives in (contabo: v26 default since the
2026-12-18 node migration). If npm ≥12 blocks postinstall scripts, rerun with
`--allow-scripts=@openai/codex`. An npm upgrade does not touch config.toml —
verify its mtime is unchanged as a cheap sanity check.

### 3. Verify gates (all must pass)

- `codex --version` == `npm view @openai/codex version`.
- `codex doctor`: overall ok, posture still `unrestricted fs + enabled network ·
  approval Never` (catalog §Permission posture), and no *new* warnings beyond the
  machine's known ones (contabo: `node_repl` missing MCP env vars, pre-existing).
- `codex login status` reports the expected auth mode (contabo: ChatGPT login;
  an `API key configured` result is auth drift — flag, don't auto-fix).

### 4. Config drift check (mandatory)

Diff `~/.codex/config.toml` against the step-2 backup. On a clean upgrade the
diff is empty. If hand-maintained blocks vanished (top-level
`sandbox_mode`/`approval_policy`, `[marketplaces.claude-mem-local]`,
`[projects."<path>"] trust_level`, `[hooks.state."…"]` trusted hashes), restore
them from the backup — or from the oldest known-good `config.toml.bak-*` when the
current one is already a post-rewrite file — then re-verify:

- `codex plugin marketplace list` shows the custom marketplace(s).
- `codex plugin list` shows third-party plugins installed/enabled. It fetches
  remote catalogs and can take ~2 minutes; background it rather than calling it
  a hang.
- Hook trust is proven live, not assumed: `codex exec` inside the hooked project
  must fire the hooks, and the integration's own log must show the captured
  session (claude-mem: worker log lines `INIT_COMPLETE | … | project=<proj>`,
  `PostToolUse`, `Stop: Requesting summary`).

### 5. claude-mem integration gate (machines that have it)

Check the machine's profile for whether Codex claude-mem integration exists
(contabo does, project-scoped to `ai-os-platform`). If it does:

- The three config blocks above must be present, plus the project
  `.codex/config.toml` (`[plugins."claude-mem@claude-mem-local"] enabled = true`)
  and `.codex/hooks.json` untouched.
- The plugin stays at its frozen version — record a drift if `codex plugin list`
  reports a different version than the frozen one, but do not upgrade.
- The `codex exec` smoke test from step 4 doubles as this gate's proof.

### 6. Record

Update `machines/<alias>/manifest.yaml` `installed:` codex entry (full version
chain + today's date) and the profile's codex row; add a dated profile section
whenever anything beyond the version number changed (drift found/restored, auth
mode change, plugin version change). Note the backup filename(s) created.

## Known pitfalls (fleet history)

- 2026-12-15/12-19 (contabo): app-side rewrites dropped the claude-mem
  marketplace, project trust and 7 `hooks.state` hash entries; restored from
  `config.toml.bak-20261202-151541` and verified with `codex exec`.
- 2026-12-24 (contabo): npm upgrade 0.179.0 → 0.180.0 left config.toml
  untouched (mtime unchanged) — gates passed without restoration. The absence
  of drift on an npm upgrade does not excuse skipping step 4.
- `codex plugin list` slowness (~2 min, remote curated catalog) is expected.
