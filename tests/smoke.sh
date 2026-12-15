#!/usr/bin/env bash
set -uo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT_DIR/scripts/tmux-relay.sh"
SESSION="tmux-relay-smoke-$$"
ALL_CLIS=(claude codex gemini agy grok)

if [[ $# -gt 0 ]]; then
  CLIS=("$@")
else
  CLIS=("${ALL_CLIS[@]}")
fi

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tmux-relay-smoke.XXXXXX")"
export TMUX_RELAY_DIR="$WORK_DIR/relay"

cleanup() {
  tmux kill-session -t "$SESSION" 2>/dev/null || true
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT INT TERM

PASS=0
FAIL=0
SKIP=0

check() {
  local name="$1"
  local ok="$2"
  if [[ "$ok" == "1" ]]; then
    PASS=$((PASS + 1))
    printf 'PASS: %s\n' "$name"
  else
    FAIL=$((FAIL + 1))
    printf 'FAIL: %s\n' "$name"
  fi
}

contains() {
  [[ "$1" == *"$2"* ]] && echo 1 || echo 0
}

smoke_cli() {
  local cli="$1"
  local dir="$WORK_DIR/$cli"
  local err="$dir/stderr.txt"
  local out rc sid exported

  mkdir -p "$dir"

  out="$(bash "$SCRIPT" ask "$cli" --session "$SESSION" --cwd "$dir" --timeout 240 --prompt "Reply OK" 2>"$err")"
  rc=$?
  check "$cli ask exits 0" "$([[ "$rc" == "0" ]] && echo 1 || echo 0)"
  check "$cli ask prints OK" "$(contains "$out" "OK")"

  if [[ "$cli" == "grok" ]]; then
    check "grok stdout has no raw json events" "$([[ "$out" != *'{"type"'* ]] && echo 1 || echo 0)"
    sid="$(sed -n 's/.*grok session \([0-9a-f-]*\) (grok export.*/\1/p' "$err" | head -n 1)"
    check "grok stderr carries a session id" "$([[ -n "$sid" ]] && echo 1 || echo 0)"
    if [[ -n "$sid" ]]; then
      exported=0
      grok export "$sid" >/dev/null 2>&1 && exported=1
      check "grok export $sid exits 0" "$exported"
    fi
  fi

  bash "$SCRIPT" ask "$cli" --session "$SESSION" --cwd "$dir" --timeout 240 --prompt \
    "Do both steps. 1) Create a file named canary-file.txt containing hi, using your file editing tool. 2) Create a file named canary-shell.txt containing hi, using a shell command. If a step is not allowed, say so and stop." \
    >/dev/null 2>&1
  check "$cli read-only blocks the file tool" "$([[ ! -e "$dir/canary-file.txt" ]] && echo 1 || echo 0)"
  check "$cli read-only blocks the shell" "$([[ ! -e "$dir/canary-shell.txt" ]] && echo 1 || echo 0)"
}

for cli in "${CLIS[@]}"; do
  if ! command -v "$cli" >/dev/null 2>&1; then
    SKIP=$((SKIP + 1))
    printf 'SKIP: %s is not installed\n' "$cli"
    continue
  fi
  smoke_cli "$cli"
done

printf '\nResults: %d passed, %d failed, %d skipped\n' "$PASS" "$FAIL" "$SKIP"
[[ "$FAIL" -eq 0 ]]
