#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT_DIR/scripts/tmux-relay.sh"
TEST_SESSION="tmux-relay-test-$$"
TERM_SESSION="${TEST_SESSION}-term"
INT_SESSION="${TEST_SESSION}-int"

PASS=0
FAIL=0

MOCK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tmux-relay-mocks.XXXXXX")"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tmux-relay-work.XXXXXX")"

cleanup() {
  tmux kill-session -t "$TEST_SESSION" 2>/dev/null || true
  tmux kill-session -t "$TERM_SESSION" 2>/dev/null || true
  tmux kill-session -t "$INT_SESSION" 2>/dev/null || true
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
for arg in "\$@"; do
  if [[ "\$arg" == __TOUCH__* ]]; then
    printf '%s\n' "\$\$" > "\${arg#__TOUCH__}"
    sleep 10
  fi
done
if [[ "\$*" == *"__STREAM__"* ]]; then
  printf '%s\n' '{"type":"text","data":"Hello "}' '{"type":"text","data":"stream"}' '{"type":"tool_call","title":"read_file","rawInput":{"path":"a.txt"}}' '{"type":"end"}'
  echo WARN-SANDBOX >&2
fi
if [[ "\$*" == *"__PARTIAL__"* ]]; then
  printf '%s\n' '{"type":"text","data":"partial-text"}'
  sleep 10
fi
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
export TMUX_RELAY_DIR="$WORK_DIR/relay"

reset_runs() {
  rm -rf "$TMUX_RELAY_DIR"
  mkdir -p "$TMUX_RELAY_DIR"
}

count_runs() {
  find "$TMUX_RELAY_DIR" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' '
}

first_root() {
  find "$TMUX_RELAY_DIR" -mindepth 1 -maxdepth 1 -type d | head -n 1
}

HAVE_JQ=0
command -v jq >/dev/null 2>&1 && HAVE_JQ=1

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

wait_for_pid_exit() {
  local pid="$1"
  for _ in $(seq 1 50); do
    kill -0 "$pid" 2>/dev/null || return 0
    sleep 0.1
  done
  return 1
}

out="$(bash "$SCRIPT" --help)"
assert_contains "help shows 900s default timeout" "$out" "default: 900"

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

reset_runs
err_file="$WORK_DIR/stderr.txt"
out="$(bash "$SCRIPT" ask grok --session "$TEST_SESSION" --cwd "$WORK_DIR" --prompt "inspect" 2>"$err_file")"
err="$(cat "$err_file")"
assert_contains "grok read-only allows only read tools" "$out" "ARG3=--tools"
assert_contains "grok read-only tool list" "$out" "ARG4=Read,Glob,Grep"
assert_contains "grok read-only auto-approves" "$out" "ARG5=--always-approve"
assert_contains "grok read-only uses sandbox" "$out" "ARG7=read-only"
assert_eq "grok read-only drops NotebookEdit" "no" "$([[ "$out" == *NotebookEdit* ]] && echo yes || echo no)"
sid="$(printf '%s\n' "$out" | sed -n '/^ARG[0-9]*=-s$/{n;s/^ARG[0-9]*=//;p;}')"
uuid_re='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
assert_eq "grok gets a lowercase uuid session id" "yes" "$([[ "$sid" =~ $uuid_re ]] && echo yes || echo no)"
assert_contains "stderr names the grok session id" "$err" "grok session $sid"
assert_eq "exit 0 prunes the run root" "0" "$(count_runs)"

if [[ "$HAVE_JQ" == "1" ]]; then
  reset_runs
  out="$(bash "$SCRIPT" ask grok --session "$TEST_SESSION" --cwd "$WORK_DIR" --prompt "__STREAM__" 2>/dev/null)"
  assert_contains "grok stream renders text" "$out" "Hello stream"
  assert_contains "grok stream renders tool line" "$out" "[tool] read_file"
  assert_eq "grok stream hides raw json" "no" "$([[ "$out" == *'{"type"'* ]] && echo yes || echo no)"
  assert_eq "grok stream hides stderr warning on success" "no" "$([[ "$out" == *WARN-SANDBOX* ]] && echo yes || echo no)"

  reset_runs
  set +e
  out="$(bash "$SCRIPT" ask grok --session "$TEST_SESSION" --cwd "$WORK_DIR" --prompt "__STREAM__ __FAIL__" 2>/dev/null)"
  set -e
  assert_contains "grok stream appends stderr on failure" "$out" "WARN-SANDBOX"
fi

reset_runs
set +e
out="$(bash "$SCRIPT" ask grok --session "$TEST_SESSION" --cwd "$WORK_DIR" --prompt "__FAIL__" 2>"$err_file")"
rc=$?
set -e
err="$(cat "$err_file")"
root="$(first_root)"
assert_eq "failed run returns its exit code" "7" "$rc"
assert_eq "failed run keeps the run root" "1" "$(count_runs)"
assert_eq "failed run keeps output.txt" "yes" "$([[ -f "$root/1-grok/output.txt" ]] && echo yes || echo no)"
assert_eq "failed run keeps session_id" "yes" "$([[ -s "$root/1-grok/session_id" ]] && echo yes || echo no)"
assert_contains "failed run logs the kept dir" "$err" "run kept: $root"

if [[ "$HAVE_JQ" == "1" ]]; then
  reset_runs
  set +e
  out="$(bash "$SCRIPT" ask grok --session "$TEST_SESSION" --cwd "$WORK_DIR" --timeout 3 --prompt "__PARTIAL__" 2>/dev/null)"
  rc=$?
  set -e
  root="$(first_root)"
  assert_eq "grok timeout returns 124" "124" "$rc"
  assert_contains "grok timeout prints partial output" "$out" "partial-text"
  assert_contains "grok timeout keeps partial output on disk" "$(cat "$root/1-grok/output.txt")" "partial-text"
fi

reset_runs
marker="$WORK_DIR/started"
bash "$SCRIPT" ask claude --session "$TERM_SESSION" --cwd "$WORK_DIR" --timeout 60 --prompt "__TOUCH__$marker" >/dev/null 2>&1 &
relay_pid=$!
for _ in $(seq 1 200); do
  [[ -s "$marker" ]] && break
  sleep 0.1
done
assert_eq "TERM test: pane work started" "yes" "$([[ -s "$marker" ]] && echo yes || echo no)"
child_pid="$(cat "$marker")"
kill -TERM "$relay_pid"
set +e
wait "$relay_pid"
rc=$?
set -e
assert_eq "TERM exits 143" "143" "$rc"
assert_eq "TERM keeps the run root" "1" "$(count_runs)"
assert_eq "TERM kills the spawned pane" "no" "$(tmux list-panes -t "$TERM_SESSION" >/dev/null 2>&1 && echo yes || echo no)"
assert_eq "TERM stops the spawned worker" "yes" "$(wait_for_pid_exit "$child_pid" && echo yes || echo no)"

reset_runs
marker1="$WORK_DIR/int-started-1"
marker2="$WORK_DIR/int-started-2"
set -m
bash "$SCRIPT" fanout --session "$INT_SESSION" --cwd "$WORK_DIR" --timeout 60 \
  --task "claude=__TOUCH__$marker1" \
  --task "grok=__TOUCH__$marker2" >/dev/null 2>&1 &
relay_pid=$!
set +m
for _ in $(seq 1 200); do
  [[ -s "$marker1" && -s "$marker2" ]] && break
  sleep 0.1
done
assert_eq "INT test: fanout panes started" "yes" "$([[ -s "$marker1" && -s "$marker2" ]] && echo yes || echo no)"
child_pid1="$(cat "$marker1")"
child_pid2="$(cat "$marker2")"
kill -INT "$relay_pid"
set +e
wait "$relay_pid"
rc=$?
set -e
assert_eq "INT exits 130" "130" "$rc"
assert_eq "INT keeps the run root" "1" "$(count_runs)"
assert_eq "INT kills all spawned panes" "no" "$(tmux list-panes -t "$INT_SESSION" >/dev/null 2>&1 && echo yes || echo no)"
assert_eq "INT stops fanout worker 1" "yes" "$(wait_for_pid_exit "$child_pid1" && echo yes || echo no)"
assert_eq "INT stops fanout worker 2" "yes" "$(wait_for_pid_exit "$child_pid2" && echo yes || echo no)"

reset_runs
set +e
bash "$SCRIPT" fanout --session "$TEST_SESSION" --cwd "$WORK_DIR" \
  --task "claude=ok" \
  --task "grok=__FAIL__" >/dev/null 2>&1
set -e
root="$(first_root)"
assert_eq "fanout failure keeps every task dir" "yes" "$([[ -f "$root/1-claude/output.txt" && -f "$root/2-grok/output.txt" ]] && echo yes || echo no)"

printf '\nResults: %d passed, %d failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
