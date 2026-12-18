# tmux-relay

One bash script, `scripts/tmux-relay.sh`, hands tasks to `claude`, `codex`, `gemini`, `agy` and `grok` through tmux panes. Commands: `detect`, `ask`, `fanout`.

- `SKILL.md` is the skill entry point. `README.md` is the human doc. Keep the read-only caveat and the handoff template in sync in both.
- `tests/test_tmux_relay.sh` uses mock CLIs on PATH and a temp `TMUX_RELAY_DIR`.
- `tests/smoke.sh` calls real CLIs and spends tokens. Never run it without approval.

## Done-check

Run all three. Each must pass.

```bash
bash -n scripts/tmux-relay.sh
shellcheck scripts/tmux-relay.sh tests/test_tmux_relay.sh tests/smoke.sh
bash tests/test_tmux_relay.sh
```

There is no formatter, typecheck or CI.

## Notes

- Requires `bash` and `tmux`. `jq` is optional and only streams `grok` output.
- Default timeout is 900 seconds.
- A run that fails, or that receives INT, TERM or HUP, kills its worker panes. A failed run keeps its run directory.
- Installed copies of the skill live at `~/.agents/skills/tmux-relay` (which `~/.claude/skills/tmux-relay` symlinks to) and `~/.gemini/config/skills/tmux-relay`. Both are copies, not links to this repo, and do not update themselves. Reinstall or sync both after a change.
- Work on a branch, not `main`.
