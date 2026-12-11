#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT_DIR/scripts/tmux-relay.sh"
TEST_SESSION="tmux-relay-test-$$"

PASS=0
FAIL=0

MOCK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tmux-relay-mocks.XXXXXX")"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tmux-relay-work.XXXXXX")"

cleanup() {
  tmux kill-session -t "$TEST_SESSION" 2>/dev/null || true
  rm -rf "$MOCK_DIR" "$WORK_DIR"
}
trap cleanup EXIT INT TERM

for cli in claude codex gemini agy grok; do
  cat > "$MOCK_DIR/$cli" <<EOF
#!/usr/bin/env bash
printf 'CLI=%s\n' "$cli"
printf 'CWD=%s\n' "\$PWD"
printf 'CLAUDECODE=%s\n' "\${CLAUDECODE:-unset}"
idx=1
for arg in "\$@"; do
  printf 'ARG%d=%s\n' "\$idx" "\$arg"
  idx=\$((idx + 1))
done
if [[ "\$*" == *"__SLEEP__"* ]]; then
  sleep 10
fi
if [[ "\$*" == *"__FAIL__"* ]]; then
  exit 7
fi
EOF
  chmod +x "$MOCK_DIR/$cli"
done

export PATH="$MOCK_DIR:$PATH"

assert_contains() {
  local name="$1"
  local haystack="$2"
  local needle="$3"
  if [[ "$haystack" == *"$needle"* ]]; then
    PASS=$((PASS + 1))
    printf 'PASS: %s\n' "$name"
  else
    FAIL=$((FAIL + 1))
    printf 'FAIL: %s\n  expected to contain: %s\n  actual:\n%s\n' "$name" "$needle" "$haystack" >&2
  fi
}

assert_eq() {
  local name="$1"
  local expected="$2"
  local actual="$3"
  if [[ "$expected" == "$actual" ]]; then
    PASS=$((PASS + 1))
    printf 'PASS: %s\n' "$name"
  else
    FAIL=$((FAIL + 1))
    printf 'FAIL: %s\n  expected: %s\n  actual:   %s\n' "$name" "$expected" "$actual" >&2
  fi
}

out="$(bash "$SCRIPT" detect)"
assert_contains "detect finds tmux" "$out" "tmux	installed"
assert_contains "detect finds claude" "$out" "claude	installed"
assert_contains "detect finds codex" "$out" "codex	installed"
assert_contains "detect finds gemini" "$out" "gemini	installed"
assert_contains "detect finds agy" "$out" "agy	installed"
assert_contains "detect finds grok" "$out" "grok	installed"

out="$(CLAUDECODE=1 bash "$SCRIPT" ask claude --session "$TEST_SESSION" --cwd "$WORK_DIR" --model haiku --prompt "hello world" 2>/dev/null)"
assert_contains "claude ask runs claude" "$out" "CLI=claude"
assert_contains "claude ask unsets CLAUDECODE" "$out" "CLAUDECODE=unset"
assert_contains "claude ask uses -p" "$out" "ARG1=-p"
assert_contains "claude ask passes prompt" "$out" "ARG2=hello world"
assert_contains "claude ask passes model" "$out" "ARG4=haiku"
assert_contains "claude ask defaults to read-only" "$out" "ARG6=Edit,Write,NotebookEdit"

out="$(bash "$SCRIPT" ask codex --session "$TEST_SESSION" --cwd "$WORK_DIR" --model o4-mini --write --prompt "fix bug" 2>/dev/null)"
assert_contains "codex ask uses exec" "$out" "ARG1=exec"
assert_contains "codex ask passes model" "$out" "ARG3=o4-mini"
assert_contains "codex write uses workspace-write" "$out" "ARG5=workspace-write"
assert_contains "codex prompt is last arg" "$out" "ARG6=fix bug"

out="$(bash "$SCRIPT" ask gemini --session "$TEST_SESSION" --cwd "$WORK_DIR" --write --prompt "check" 2>/dev/null)"
assert_contains "gemini ask uses -p" "$out" "ARG1=-p"
assert_contains "gemini write uses --yolo" "$out" "ARG3=--yolo"

out="$(bash "$SCRIPT" ask agy --session "$TEST_SESSION" --cwd "$WORK_DIR" --prompt "plan" -- --effort high 2>/dev/null)"
assert_contains "agy ask defaults to plan mode" "$out" "ARG4=plan"
assert_contains "agy passthrough flag works" "$out" "ARG5=--effort"
assert_contains "agy passthrough value works" "$out" "ARG6=high"

out="$(bash "$SCRIPT" ask grok --session "$TEST_SESSION" --cwd "$WORK_DIR" --write --model grok-code --prompt "edit" 2>/dev/null)"
assert_contains "grok ask uses -p" "$out" "ARG1=-p"
assert_contains "grok ask passes model" "$out" "ARG4=grok-code"
assert_contains "grok write uses acceptEdits" "$out" "ARG6=acceptEdits"

# shellcheck disable=SC2016
multiline_prompt=$'Line 1 with "double quotes" and '\''single quotes'\''\nLine 2 with `backticks` and $HOME'
out="$(printf '%s' "$multiline_prompt" | bash "$SCRIPT" ask claude --session "$TEST_SESSION" --cwd "$WORK_DIR" 2>/dev/null)"
# shellcheck disable=SC2016
assert_contains "multiline prompt preserves quotes and vars" "$out" 'Line 2 with `backticks` and $HOME'

set +e
out="$(bash "$SCRIPT" ask claude --session "$TEST_SESSION" --cwd "$WORK_DIR" --timeout 1 --prompt "__SLEEP__" 2>/dev/null)"
rc=$?
set -e
assert_eq "timeout returns 124" "124" "$rc"
assert_contains "timeout logs message" "$out" "timed out after 1s"

prompt_file="$WORK_DIR/task.txt"
printf 'From file task' > "$prompt_file"
out="$(bash "$SCRIPT" fanout --session "$TEST_SESSION" --cwd "$WORK_DIR" \
  --task "claude:haiku=task one" \
  --task "grok=@$prompt_file" \
  --task "agy=task three" 2>/dev/null)"
assert_contains "fanout section 1" "$out" "=== [1] claude (haiku) [exit=0] ==="
assert_contains "fanout section 2" "$out" "=== [2] grok [exit=0] ==="
assert_contains "fanout reads @file prompt" "$out" "ARG2=From file task"
assert_contains "fanout section 3" "$out" "=== [3] agy [exit=0] ==="

set +e
out="$(bash "$SCRIPT" fanout --session "$TEST_SESSION" --cwd "$WORK_DIR" \
  --task "claude=ok" \
  --task "grok=__FAIL__" 2>/dev/null)"
rc=$?
set -e
assert_eq "fanout propagates non-zero exit" "1" "$rc"
assert_contains "fanout records failing exit code" "$out" "=== [2] grok [exit=7] ==="

printf '\nResults: %d passed, %d failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
