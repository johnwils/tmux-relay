# tmux-relay

Hit a usage limit on one coding CLI? Hand the task off mid-flight to another CLI you already pay for. Plain `tmux`, no daemon, no MCP servers.

Works across **Claude Code**, **Codex**, **Gemini CLI**, **Antigravity CLI**, and **Grok Build**. Use it for mid-task quota handoffs, second opinions, or parallel fan-out across tmux panes.

```text
Claude Code (approaching usage limit):
> Hand the rest of the OAuth token refresh fix to codex with --write in a split pane.

● Bash(bash .../scripts/tmux-relay.sh ask codex --cwd "$PWD" --write --split <<'EOF'
  1. Goal: Finish OAuth refresh token rotation and get auth tests passing.
  2. What's done: Added refresh rotation in src/auth/tokens.ts.
  3. What's left: Update session middleware and add an expired-token test.
  4. Files touched: src/auth/tokens.ts, src/auth/types.ts
  EOF)
  [tmux-relay] running codex in split pane %14
  Updated src/auth/middleware.ts and added expired-token test in tests/auth.test.ts.
  Ran npm test — 18/18 passing.
```

## Install

Install globally across every coding agent on your machine:

```bash
npx skills add johnwils/tmux-relay -g
```

Requires `bash` and `tmux` (macOS: `brew install tmux`, Linux or WSL: `apt install tmux`). `jq` is optional. When `jq` is installed, the script uses it to format both the live `grok` pane and the captured `output.txt`.

## Why

You already pay for first-party subscriptions. Each provider's native CLI gives you the best harness, tool use, and billing for its own models.

You do not need an Electron app, a background daemon, or five MCP servers to hand off a task or get a second opinion from another CLI. `tmux` is enough.

**Supported native harnesses:**
- `claude` — Anthropic Claude Code
- `codex` — OpenAI Codex CLI
- `gemini` — Google Gemini CLI
- `agy` — Google Antigravity CLI
- `grok` — xAI Grok Build CLI (unified with Cursor CLI)

Multi-model aggregators (`opencode`, `pi`, `aider`) and heavy UI wrappers (`T3`) are intentionally out of scope.

## What you can say in any CLI

Once installed, ask naturally:

- *"I'm about to hit my usage limit — hand the rest of this task off to `codex` with `--write` in a split pane."*
- *"Ask `agy` to critique this architecture before we write code."*
- *"Get a second opinion on this git diff from `grok`."*
- *"Spawn 4 `claude` Haiku workers in tmux split panes to audit `src/auth.ts`, `src/db.ts`, `src/api.ts`, and `src/billing.ts`."*

## Mid-task handoff template

When handing off mid-task, put these four sections in the prompt file or stdin so the next CLI picks up without starting over:

```text
1. Goal: <target outcome and verification check>
2. What's done: <changes already completed>
3. What's left: <concrete remaining steps>
4. Files touched: <modified or relevant paths>
```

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

**Read-only caveat:** Enforcement varies by CLI. `codex` (`-s read-only`), `grok` (`--sandbox read-only`), and `agy` (`--mode plan`) use the CLI's own read-only mode.
`claude` only blocks `Edit,Write,NotebookEdit`, so shell writes depend on its permission settings. `gemini` gets no flag and follows its default approval settings.

Each run times out after 900 seconds. These flags change a run:

- `--timeout <seconds>` sets the time limit.
- `--write` allows edits.
- `--model` picks a model.
- `--split` opens a live pane in your current tmux window.
- `--` passes provider-specific flags.

For example:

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

## License

MIT. See [LICENSE](LICENSE).

---

Built by [John Wilson](https://jdwilson.ca) — maker of [Whetstone](https://index9.dev).
