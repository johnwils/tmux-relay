# tmux-relay

One agent skill. Plain `tmux`. Zero daemons, zero MCP servers, zero wrappers.

Use the native coding CLIs you already pay for — **Claude Code**, **Codex**, **Gemini CLI**, **Antigravity CLI**, and **Grok Build** — and let any one of them delegate or fan out work to any other.

## Install

Install globally across every coding agent on your machine:

```bash
npx skills add johnwils/tmux-relay -g
```

Requires `bash` and `tmux` (macOS, Linux, or Windows via WSL).

## Why

You already pay for first-party subscriptions. Each provider's native CLI gives you the best harness, tool use, and billing for its own models.

You do not need an Electron app, a background daemon, or five MCP servers to ask one CLI for a second opinion from another. `tmux` is already on your machine.

**Supported native harnesses:**
- `claude` — Anthropic Claude Code
- `codex` — OpenAI Codex CLI
- `gemini` — Google Gemini CLI
- `agy` — Google Antigravity CLI
- `grok` — xAI Grok Build CLI (unified with Cursor CLI)

Multi-model aggregators (`opencode`, `pi`, `aider`) and heavy UI wrappers (`T3`) are intentionally out of scope.

## What you can say in any CLI

Once installed, just ask naturally:

- *"Ask `agy` to critique this architecture before we write code."*
- *"Get a second opinion on this git diff from `grok`."*
- *"Spawn 4 `claude` Haiku workers in tmux split panes to audit `src/auth.ts`, `src/db.ts`, `src/api.ts`, and `src/billing.ts`."*

## Script usage

Agents call `scripts/tmux-relay.sh` directly, and you can run it yourself too.

### Detect installed native CLIs

```bash
bash scripts/tmux-relay.sh detect
```

### Ask one CLI (read-only by default)

```bash
bash scripts/tmux-relay.sh ask agy \
  --prompt "Review src/ and list the top 3 architectural risks."
```

Pass `--write` to allow edits, `--model` to pick a model, `--split` to open a live pane in your current tmux window, and `--` to pass provider-specific flags:

```bash
bash scripts/tmux-relay.sh ask claude \
  --model haiku \
  --write \
  --split \
  --prompt "Add unit tests for src/parser.ts."
```

### Fan out parallel workers

```bash
bash scripts/tmux-relay.sh fanout --split \
  --task "claude:haiku=Audit src/auth.ts for security issues" \
  --task "claude:haiku=Audit src/db.ts for N+1 queries" \
  --task "grok=Review src/api.ts for error handling" \
  --task "agy=Find dead code in src/"
```

Without `--split`, panes run in a dedicated background `tmux-relay` session so your terminal layout stays clean. Attach anytime with `tmux attach -t tmux-relay`.

## Development

Run the syntax check, linter, and automated test suite:

```bash
bash -n scripts/tmux-relay.sh
shellcheck scripts/tmux-relay.sh tests/test_tmux_relay.sh tests/smoke.sh
bash tests/test_tmux_relay.sh
```

The smoke test calls the real CLIs and spends model tokens, so it never runs by default. It skips any CLI that is not installed. Pass CLI names to limit the run:

```bash
bash tests/smoke.sh
bash tests/smoke.sh grok
```

Each run checks a plain reply and a read-only write canary. Grok also checks live output and `grok export`.

Failed runs keep their files under `TMUX_RELAY_DIR` (default `${TMPDIR:-/tmp}/tmux-relay`). The path prints to stderr as `run kept: <dir>`.

---

Built by [John Wilson](https://jdwilson.ca) — maker of [Whetstone](https://index9.dev).
