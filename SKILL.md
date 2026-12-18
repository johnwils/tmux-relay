---
name: tmux-relay
description: Hand off tasks, get second opinions, or fan out parallel work across native coding CLIs (claude, codex, gemini, agy, grok) through plain tmux with no daemons or MCP servers. Use when hitting a usage limit, rate limit, or quota wall mid-task, when asked to hand a task off to another coding CLI, or when asked for a second opinion or parallel tmux workers.
compatibility: macOS, Linux, and Windows via WSL (requires bash and tmux)
---

# tmux-relay

Hand off tasks, get second opinions, or fan out parallel work from any coding CLI to any other native coding CLI through `tmux`.

Supported native harnesses:
- `claude` — Anthropic Claude Code (`claude -p`)
- `codex` — OpenAI Codex CLI (`codex exec`)
- `gemini` — Google Gemini CLI (`gemini -p`)
- `agy` — Google Antigravity CLI (`agy -p`)
- `grok` — xAI Grok Build CLI, unified with Cursor CLI (`grok -p`)

Non-goals: multi-model aggregators (`opencode`, `pi`, `aider`) and heavy UI wrappers (`T3`).

## When to trigger

Use this skill when the user asks to:
- Hand off an in-progress task to another coding CLI when hitting a usage limit, rate limit, or quota wall, or when switching CLIs mid-task.
- Ask another coding CLI for a plan, architecture critique, or code review.
- Spawn another model via its native harness (for example, ask Gemini in `agy` from Claude Code, or ask `grok` from `agy`).
- Fan out parallel workers across `tmux` panes (for example, spawn 4 `claude` Haiku workers to review or audit different files).

## Workflow

Locate the helper script at `scripts/tmux-relay.sh` relative to this `SKILL.md` file.

### 1. Check installed CLIs

Run `detect` first if you do not know which native CLIs exist on the machine.

```bash
bash "<skill-dir>/scripts/tmux-relay.sh" detect
```

### 2. Ask one CLI

Default mode is **read-only / plan**. Output prints cleanly to stdout, and the attach hint prints to stderr.

```bash
bash "<skill-dir>/scripts/tmux-relay.sh" ask agy \
  --cwd "$PWD" \
  --prompt "Critique the architecture in src/ and list the top 3 risks."
```

Pass `--model` when the user names a specific model, and `--write` only when the user asks the spawned CLI to edit files.

```bash
bash "<skill-dir>/scripts/tmux-relay.sh" ask claude \
  --model haiku \
  --cwd "$PWD" \
  --write \
  --prompt "Add unit tests for src/parser.ts."
```

Pass `--split` when the user wants to watch panes open live in their current `tmux` window. Without `--split`, panes run in a dedicated background `tmux-relay` session so the user's terminal layout stays untouched.

Pass provider-specific flags after `--`:

```bash
bash "<skill-dir>/scripts/tmux-relay.sh" ask agy \
  --prompt "Review the migration plan." \
  -- --effort high
```

For long or multiline prompts, pipe stdin or pass `--prompt-file`:

```bash
bash "<skill-dir>/scripts/tmux-relay.sh" ask codex --cwd "$PWD" <<'EOF'
Review the git diff for edge cases and race conditions.
Return a flat list of concrete bugs with file and line numbers.
EOF
```

#### Mid-task handoff template

When handing off an in-progress task (for example, on a usage limit or quota wall), write these four sections into `--prompt-file` or stdin so the next CLI continues without losing context. Add `--write` when the next CLI must continue editing files:

```text
1. Goal: <target outcome and verification check>
2. What's done: <changes already completed>
3. What's left: <concrete remaining steps>
4. Files touched: <modified or relevant paths>
```

### 3. Fan out parallel workers

Use `fanout` to run multiple native CLIs or multiple instances of one CLI in parallel panes.

```bash
bash "<skill-dir>/scripts/tmux-relay.sh" fanout \
  --cwd "$PWD" \
  --split \
  --task "claude:haiku=Audit src/auth.ts for security issues" \
  --task "claude:haiku=Audit src/db.ts for N+1 queries" \
  --task "grok=Review src/api.ts for error handling gaps" \
  --task "agy=Check src/ for dead code and unnecessary layers"
```

Use `@/path/to/prompt.txt` on the right side of `=` for multiline task prompts.

## Rules

- Never use raw `tmux send-keys` to type prompts. Always use `scripts/tmux-relay.sh` so multiline prompts and quotes never break.
- Keep spawned runs read-only by default. Pass `--write` only when edits are requested.
- Read-only caveat: enforcement varies by CLI. `codex` (`-s read-only`), `grok` (`--sandbox read-only`), and `agy` (`--mode plan`) use the CLI's own read-only mode.
  `claude` only blocks `Edit,Write,NotebookEdit`, so shell writes depend on its permission settings. `gemini` gets no flag and follows its default approval settings.
- Grok read-only mode has no shell. Put the diff or file text in the prompt instead of asking grok to run `git diff`.
- Failed, timed-out, and interrupted runs keep their run directory. The path prints to stderr as `run kept: <dir>`. Successful runs delete it. Set `TMUX_RELAY_DIR` to change where run directories live.
- `INT`, `TERM`, or `HUP` on `scripts/tmux-relay.sh` kills its worker panes. Give the calling tool a timeout above `--timeout`, or run the command in the background.
- Every grok run gets a session ID. It prints to stderr as `grok session <id>`. Run `grok export <id>` to read the full transcript.
- Default timeout is 900 seconds (15 minutes). Pass `--timeout` to override it for shorter checks or longer refactors.
- Synthesize the returned outputs concisely for the user instead of dumping noisy logs unchanged.
