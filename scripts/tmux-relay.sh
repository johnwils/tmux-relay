#!/usr/bin/env bash
set -euo pipefail

SUPPORTED_CLIS=(claude codex gemini agy grok)
DEFAULT_SESSION="tmux-relay"
DEFAULT_TIMEOUT=900
RUN_ROOT=""
SPAWNED=0
SPAWNED_PANES=()
# shellcheck disable=SC2016
GROK_JQ_FILTER='. as $l | (try fromjson catch null) as $e
| if ($e|type) != "object" then $l + "\n"
  elif $e.type == "text" then $e.data
  elif $e.type == "tool_call" then "\n[tool] \($e.title // $e.toolName // "?") \($e.rawInput // {} | tojson | .[0:120])\n"
  elif $e.type == "error" then "\n[error] \($e.message // "unknown")\n"
  elif $e.type == "end" then "\n"
  else empty end'

on_exit() {
  local rc="$1"
  if [[ "$rc" != "0" && ${#SPAWNED_PANES[@]} -gt 0 ]]; then
    local pane_id
    for pane_id in "${SPAWNED_PANES[@]}"; do
      tmux kill-pane -t "$pane_id" 2>/dev/null || true
    done
  fi
  [[ -n "$RUN_ROOT" && -d "$RUN_ROOT" ]] || return 0
  : > "$RUN_ROOT/release"
  if [[ "$rc" == "0" || "$SPAWNED" == "0" ]]; then
    rm -rf "$RUN_ROOT"
  else
    log "run kept: $RUN_ROOT"
  fi
}
trap 'on_exit $?' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

make_run_root() {
  local tmp="${TMPDIR:-/tmp}"
  local base="${TMUX_RELAY_DIR:-${tmp%/}/tmux-relay}"
  mkdir -p "$base"
  RUN_ROOT="$(mktemp -d "$base/$(date +%Y%m%d-%H%M%S)-XXXXXX")"
}

new_session_id() {
  local id=""
  if command -v uuidgen >/dev/null 2>&1; then
    id="$(uuidgen | tr '[:upper:]' '[:lower:]')"
  elif [[ -r /proc/sys/kernel/random/uuid ]]; then
    id="$(cat /proc/sys/kernel/random/uuid)"
  fi
  printf '%s' "$id"
}

log_session() {
  local id
  if [[ -s "$1/session_id" ]]; then
    id="$(<"$1/session_id")"
    log "grok session $id (grok export $id)"
  fi
}

die() {
  printf '[tmux-relay] error: %s\n' "$*" >&2
  exit 1
}

log() {
  printf '[tmux-relay] %s\n' "$*" >&2
}

usage() {
  cat <<'EOF'
Usage:
  tmux-relay.sh detect
  tmux-relay.sh ask <cli> [options] [-- <extra-cli-args...>]
  tmux-relay.sh fanout [options] --task "<cli[:model]>=<prompt|@file>" [--task ...]

Supported CLIs:
  claude   Anthropic Claude Code
  codex    OpenAI Codex CLI
  gemini   Google Gemini CLI
  agy      Google Antigravity CLI
  grok     xAI Grok Build CLI (unified with Cursor CLI)

Environment:
  TMUX_RELAY_DIR            Run directory root (default: ${TMPDIR:-/tmp}/tmux-relay). Failed runs are kept there.

Common options:
  -m, --model <model>       Model ID or alias for the target CLI (ask only)
  -C, --cwd <dir>           Working directory for the spawned CLI (default: current dir)
  -t, --timeout <seconds>   Timeout in seconds (default: 900)
  -w, --write               Allow file edits (default is read-only / plan mode)
  -s, --split               Open panes in the current tmux window when inside tmux
      --session <name>      Background tmux session name (default: tmux-relay)
  -p, --prompt <text>       Prompt text (ask only; or pipe via stdin)
      --prompt-file <path>  Read prompt from file (ask only)
      --task <spec>         Task spec for fanout: cli=prompt, cli:model=prompt, or cli=@file
  -h, --help                Show this help
EOF
}

require_tmux() {
  command -v tmux >/dev/null 2>&1 || die "tmux is not installed. Install tmux (macOS: brew install tmux, Linux/WSL: apt install tmux)."
}

is_supported_cli() {
  local target="$1"
  local cli
  for cli in "${SUPPORTED_CLIS[@]}"; do
    if [[ "$cli" == "$target" ]]; then
      return 0
    fi
  done
  return 1
}

cmd_detect() {
  local tmux_path
  if tmux_path="$(command -v tmux 2>/dev/null)"; then
    printf 'tmux\tinstalled\t%s\n' "$tmux_path"
  else
    printf 'tmux\tmissing\t-\n'
  fi

  local cli cli_path
  for cli in "${SUPPORTED_CLIS[@]}"; do
    if cli_path="$(command -v "$cli" 2>/dev/null)"; then
      printf '%s\tinstalled\t%s\n' "$cli" "$cli_path"
    else
      printf '%s\tmissing\t-\n' "$cli"
    fi
  done

  [[ -n "${tmux_path:-}" ]]
}

# shellcheck disable=SC2016
build_runner_script() {
  local run_dir="$1"
  local cli="$2"
  local model="$3"
  local cwd="$4"
  local write_mode="$5"
  local barrier="$6"
  shift 6
  local extra_args=("$@")
  local session_id=""
  local stream=0
  if [[ "$cli" == "grok" ]]; then
    session_id="$(new_session_id)"
    if [[ -n "$session_id" ]]; then
      printf '%s\n' "$session_id" > "$run_dir/session_id"
      log_session "$run_dir"
    fi
    if command -v jq >/dev/null 2>&1; then
      stream=1
    fi
  fi

  local runner="$run_dir/run.sh"
  local quoted_extra=""
  local arg
  for arg in "${extra_args[@]:-}"; do
    if [[ -n "$arg" ]]; then
      quoted_extra+=" $(printf '%q' "$arg")"
    fi
  done

  {
    printf '#!/usr/bin/env bash\n'
    printf 'set -u\n'
    printf 'export PATH=%q\n' "$PATH"
    printf 'export CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=0\n'
    printf 'unset CLAUDECODE\n'
    printf 'printf "\\033[2;36m[tmux-relay] %%s\\033[0m\\n\\n" %q > /dev/tty 2>/dev/null || true\n' "${cli}${model:+ ($model)}${session_id:+ session $session_id}"
    printf 'cd %q || { echo 1 > %q; exit 1; }\n' "$cwd" "$run_dir/exit_code"
    printf 'PROMPT="$(cat %q)"\n' "$run_dir/prompt.txt"
    printf 'set +e\n'

    case "$cli" in
      claude)
        printf 'cmd=(claude -p "$PROMPT"'
        if [[ -n "$model" ]]; then
          printf ' --model %q' "$model"
        fi
        if [[ "$write_mode" == "1" ]]; then
          printf ' --permission-mode acceptEdits'
        else
          printf ' --disallowedTools Edit,Write,NotebookEdit'
        fi
        printf '%s)\n' "$quoted_extra"
        ;;
      codex)
        printf 'cmd=(codex exec'
        if [[ -n "$model" ]]; then
          printf ' -m %q' "$model"
        fi
        if [[ "$write_mode" == "1" ]]; then
          printf ' -s workspace-write'
        else
          printf ' -s read-only'
        fi
        printf '%s "$PROMPT")\n' "$quoted_extra"
        ;;
      gemini)
        printf 'cmd=(gemini -p "$PROMPT"'
        if [[ -n "$model" ]]; then
          printf ' -m %q' "$model"
        fi
        if [[ "$write_mode" == "1" ]]; then
          printf ' --yolo'
        fi
        printf '%s)\n' "$quoted_extra"
        ;;
      agy)
        printf 'cmd=(agy -p "$PROMPT"'
        if [[ -n "$model" ]]; then
          printf ' --model %q' "$model"
        fi
        if [[ "$write_mode" == "1" ]]; then
          printf ' --mode accept-edits'
        else
          printf ' --mode plan'
        fi
        printf '%s)\n' "$quoted_extra"
        ;;
      grok)
        printf 'cmd=(grok -p "$PROMPT"'
        if [[ -n "$model" ]]; then
          printf ' -m %q' "$model"
        fi
        if [[ "$write_mode" == "1" ]]; then
          printf ' --permission-mode acceptEdits'
        else
          printf ' --tools Read,Glob,Grep --always-approve --sandbox read-only'
        fi
        if [[ -n "$session_id" ]]; then
          printf ' -s %q' "$session_id"
        fi
        if [[ "$stream" == "1" ]]; then
          printf ' --output-format streaming-json'
        fi
        printf '%s)\n' "$quoted_extra"
        ;;
      *)
        die "unsupported CLI: $cli"
        ;;
    esac

    if [[ "$stream" == "1" ]]; then
      printf '"${cmd[@]}" 2>%q | jq --unbuffered -Rrj %q | tee %q\n' "$run_dir/stderr.txt" "$GROK_JQ_FILTER" "$run_dir/output.txt"
      printf 'rc="${PIPESTATUS[0]}"\n'
      printf 'if [[ "$rc" != "0" && -s %q ]]; then tee -a %q < %q; fi\n' "$run_dir/stderr.txt" "$run_dir/output.txt" "$run_dir/stderr.txt"
    else
      printf '"${cmd[@]}" 2>&1 | tee %q\n' "$run_dir/output.txt"
      printf 'rc="${PIPESTATUS[0]}"\n'
    fi
    printf 'printf "%%s\\n" "$rc" > %q && mv %q %q\n' "$run_dir/exit_code.tmp" "$run_dir/exit_code.tmp" "$run_dir/exit_code"
    if [[ -n "$barrier" ]]; then
      printf 'while [[ -d %q && ! -f %q ]] && kill -0 %q 2>/dev/null; do sleep 0.1; done\n' "$run_dir" "$barrier" "$$"
    fi
    printf 'exit "$rc"\n'
  } > "$runner"

  chmod +x "$runner"
}

spawn_pane() {
  local runner="$1"
  local cwd="$2"
  local split_mode="$3"
  local session="$4"
  local target_window="${5:-}"
  local pane_id=""

  if [[ "$split_mode" == "1" && -n "${TMUX:-}" ]]; then
    pane_id="$(tmux split-window -h -d -P -F '#{pane_id}' -c "$cwd" "bash '$runner'")"
  elif [[ -n "$target_window" ]]; then
    pane_id="$(tmux split-window -d -t "$target_window" -P -F '#{pane_id}' -c "$cwd" "bash '$runner'")"
  else
    pane_id="$(tmux new-window -d -t "$session" -P -F '#{pane_id}' -c "$cwd" "bash '$runner'" 2>/dev/null)" \
      || pane_id="$(tmux new-session -d -s "$session" -c "$cwd" -P -F '#{pane_id}' "bash '$runner'")"
  fi

  [[ -n "$pane_id" ]] || die "tmux could not start a pane in session '$session'"

  printf '%s\n' "$pane_id"
}

pane_exists() {
  local pane_id="$1"
  local panes
  panes="$(tmux list-panes -a -F '#{pane_id}' 2>/dev/null || true)"
  grep -Fxq -- "$pane_id" <<< "$panes"
}

wait_for_runs() {
  local timeout="$1"
  shift
  local entries=("$@")
  local start_ts now elapsed
  start_ts="$(date +%s)"

  while true; do
    local all_done=1
    local entry run_dir pane_id

    for entry in "${entries[@]}"; do
      run_dir="${entry%%|*}"
      pane_id="${entry#*|}"
      if [[ ! -f "$run_dir/exit_code" ]]; then
        if ! pane_exists "$pane_id"; then
          if [[ ! -f "$run_dir/exit_code" ]]; then
            printf '1\n' > "$run_dir/exit_code"
          fi
        else
          all_done=0
        fi
      fi
    done

    if [[ "$all_done" == "1" ]]; then
      return 0
    fi

    now="$(date +%s)"
    elapsed=$((now - start_ts))
    if (( elapsed >= timeout )); then
      for entry in "${entries[@]}"; do
        run_dir="${entry%%|*}"
        pane_id="${entry#*|}"
        if [[ ! -f "$run_dir/exit_code" ]]; then
          tmux kill-pane -t "$pane_id" 2>/dev/null || true
          printf '\n[tmux-relay] timed out after %ss\n' "$timeout" >> "$run_dir/output.txt"
          printf '124\n' > "$run_dir/exit_code"
        fi
      done
      return 124
    fi

    sleep 0.25
  done
}

cmd_ask() {
  [[ $# -ge 1 ]] || die "ask requires a CLI name (claude, codex, gemini, agy, grok)"
  local cli="$1"
  shift

  is_supported_cli "$cli" || die "unsupported CLI '$cli'. Supported: ${SUPPORTED_CLIS[*]}"
  require_tmux
  command -v "$cli" >/dev/null 2>&1 || die "CLI '$cli' is not installed or not on PATH"

  local model=""
  local cwd="$PWD"
  local timeout="$DEFAULT_TIMEOUT"
  local write_mode=0
  local split_mode=0
  local session="$DEFAULT_SESSION"
  local prompt=""
  local prompt_file=""
  local extra_args=()

  while [[ $# -gt 0 ]]; do
    case "$1" in
      -m|--model)
        [[ $# -ge 2 ]] || die "$1 requires a value"
        model="$2"
        shift 2
        ;;
      -C|--cwd)
        [[ $# -ge 2 ]] || die "$1 requires a value"
        cwd="$2"
        shift 2
        ;;
      -t|--timeout)
        [[ $# -ge 2 ]] || die "$1 requires a value"
        timeout="$2"
        shift 2
        ;;
      -w|--write)
        write_mode=1
        shift
        ;;
      -s|--split)
        split_mode=1
        shift
        ;;
      --session)
        [[ $# -ge 2 ]] || die "$1 requires a value"
        session="$2"
        shift 2
        ;;
      -p|--prompt)
        [[ $# -ge 2 ]] || die "$1 requires a value"
        prompt="$2"
        shift 2
        ;;
      --prompt-file)
        [[ $# -ge 2 ]] || die "$1 requires a value"
        prompt_file="$2"
        shift 2
        ;;
      --)
        shift
        extra_args=("$@")
        break
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "unknown option for ask: $1"
        ;;
    esac
  done

  [[ -d "$cwd" ]] || die "working directory does not exist: $cwd"
  [[ "$timeout" =~ ^[0-9]+$ ]] || die "timeout must be a positive integer: $timeout"

  local run_dir
  make_run_root
  run_dir="$RUN_ROOT/1-$cli"
  mkdir -p "$run_dir"

  if [[ -n "$prompt_file" ]]; then
    [[ -f "$prompt_file" ]] || die "prompt file not found: $prompt_file"
    cp "$prompt_file" "$run_dir/prompt.txt"
  elif [[ -n "$prompt" ]]; then
    printf '%s' "$prompt" > "$run_dir/prompt.txt"
  elif [[ ! -t 0 ]]; then
    cat > "$run_dir/prompt.txt"
  else
    die "provide a prompt via --prompt, --prompt-file, or stdin"
  fi

  [[ -s "$run_dir/prompt.txt" ]] || die "prompt is empty"

  : > "$run_dir/output.txt"
  build_runner_script "$run_dir" "$cli" "$model" "$cwd" "$write_mode" "" "${extra_args[@]:-}"

  local pane_id
  pane_id="$(spawn_pane "$run_dir/run.sh" "$cwd" "$split_mode" "$session")"
  SPAWNED_PANES+=("$pane_id")
  SPAWNED=1

  if [[ "$split_mode" == "1" && -n "${TMUX:-}" ]]; then
    log "running $cli${model:+ ($model)} in split pane $pane_id"
  else
    log "running $cli${model:+ ($model)} in tmux session '$session' (attach: tmux attach -t $session)"
  fi

  wait_for_runs "$timeout" "$run_dir|$pane_id" || true

  local rc
  rc="$(cat "$run_dir/exit_code")"
  cat "$run_dir/output.txt"
  log_session "$run_dir"
  return "$rc"
}

cmd_fanout() {
  require_tmux

  local cwd="$PWD"
  local timeout="$DEFAULT_TIMEOUT"
  local write_mode=0
  local split_mode=0
  local session="$DEFAULT_SESSION"
  local tasks=()
  local extra_args=()

  while [[ $# -gt 0 ]]; do
    case "$1" in
      -C|--cwd)
        [[ $# -ge 2 ]] || die "$1 requires a value"
        cwd="$2"
        shift 2
        ;;
      -t|--timeout)
        [[ $# -ge 2 ]] || die "$1 requires a value"
        timeout="$2"
        shift 2
        ;;
      -w|--write)
        write_mode=1
        shift
        ;;
      -s|--split)
        split_mode=1
        shift
        ;;
      --session)
        [[ $# -ge 2 ]] || die "$1 requires a value"
        session="$2"
        shift 2
        ;;
      --task)
        [[ $# -ge 2 ]] || die "$1 requires a value"
        tasks+=("$2")
        shift 2
        ;;
      --)
        shift
        extra_args=("$@")
        break
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "unknown option for fanout: $1"
        ;;
    esac
  done

  [[ ${#tasks[@]} -gt 0 ]] || die "fanout requires at least one --task '<cli[:model]>=<prompt|@file>'"
  [[ -d "$cwd" ]] || die "working directory does not exist: $cwd"
  [[ "$timeout" =~ ^[0-9]+$ ]] || die "timeout must be a positive integer: $timeout"

  local entries=()
  local labels=()
  local run_dirs=()
  local target_window=""
  make_run_root
  local barrier="$RUN_ROOT/release"
  local task lhs rhs cli model run_dir pane_id
  local n=0

  for task in "${tasks[@]}"; do
    [[ "$task" == *=* ]] || die "invalid --task format (expected cli[:model]=prompt): $task"
    lhs="${task%%=*}"
    rhs="${task#*=}"

    if [[ "$lhs" == *:* ]]; then
      cli="${lhs%%:*}"
      model="${lhs#*:}"
    else
      cli="$lhs"
      model=""
    fi

    is_supported_cli "$cli" || die "unsupported CLI '$cli'. Supported: ${SUPPORTED_CLIS[*]}"
    command -v "$cli" >/dev/null 2>&1 || die "CLI '$cli' is not installed or not on PATH"

    n=$((n + 1))
    run_dir="$RUN_ROOT/$n-$cli"
    mkdir -p "$run_dir"

    if [[ "$rhs" == @* ]]; then
      local file_path="${rhs#@}"
      [[ -f "$file_path" ]] || die "task prompt file not found: $file_path"
      cp "$file_path" "$run_dir/prompt.txt"
    else
      printf '%s' "$rhs" > "$run_dir/prompt.txt"
    fi

    [[ -s "$run_dir/prompt.txt" ]] || die "task prompt is empty for $lhs"

    : > "$run_dir/output.txt"
    build_runner_script "$run_dir" "$cli" "$model" "$cwd" "$write_mode" "$barrier" "${extra_args[@]:-}"

    pane_id="$(spawn_pane "$run_dir/run.sh" "$cwd" "$split_mode" "$session" "$target_window")"
    SPAWNED_PANES+=("$pane_id")
    SPAWNED=1
    if [[ -z "$target_window" && "$split_mode" != "1" ]]; then
      target_window="$(tmux display-message -p -t "$pane_id" '#{session_name}:#{window_index}' 2>/dev/null || true)"
    fi

    entries+=("$run_dir|$pane_id")
    labels+=("$cli${model:+ ($model)}")
    run_dirs+=("$run_dir")
  done

  if [[ "$split_mode" == "1" && -n "${TMUX:-}" ]]; then
    tmux select-layout tiled >/dev/null 2>&1 || true
    log "running ${#tasks[@]} tasks in split panes"
  else
    if [[ -n "$target_window" ]]; then
      tmux select-layout -t "$target_window" tiled >/dev/null 2>&1 || true
    fi
    log "running ${#tasks[@]} tasks in tmux session '$session' (attach: tmux attach -t $session)"
  fi

  wait_for_runs "$timeout" "${entries[@]}" || true

  if [[ "${TMUX_RELAY_HOLD:-0}" != "0" ]]; then
    sleep "${TMUX_RELAY_HOLD}"
  fi
  : > "$barrier"

  local overall_rc=0
  local i rc
  for (( i=0; i<${#run_dirs[@]}; i++ )); do
    rc="$(cat "${run_dirs[$i]}/exit_code")"
    if [[ "$rc" != "0" ]]; then
      overall_rc=1
    fi
    printf '=== [%d] %s [exit=%s] ===\n' "$((i + 1))" "${labels[$i]}" "$rc"
    cat "${run_dirs[$i]}/output.txt"
    printf '\n'
    log_session "${run_dirs[$i]}"
  done

  return "$overall_rc"
}

main() {
  [[ $# -ge 1 ]] || { usage >&2; exit 1; }
  local cmd="$1"
  shift

  case "$cmd" in
    detect) cmd_detect "$@" ;;
    ask)    cmd_ask "$@" ;;
    fanout) cmd_fanout "$@" ;;
    -h|--help) usage ;;
    *) die "unknown command: $cmd (expected: detect, ask, fanout)" ;;
  esac
}

main "$@"
