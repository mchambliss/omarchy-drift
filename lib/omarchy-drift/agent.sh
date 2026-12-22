# shellcheck shell=bash

AGENTS=(claude codex agy)

agent_name() {
  local agent=${OMARCHY_DRIFT_AGENT:-}
  [[ -n $agent ]] || agent=$(setting .agent)
  agent=${agent:-auto}
  if [[ $agent == auto ]]; then
    for agent in "${AGENTS[@]}"; do
      command -v "$agent" >/dev/null && { echo "$agent"; return; }
    done
    echo none
    return
  fi
  echo "$agent"
}

# Headless and tool-less: the agent only reads the prompt and writes text.
# Returns the agent's exit status; 124 or 137 means it ran out of time.
run_agent() {
  local agent=$1 input=$2 out=$3 err=$4 limit model
  local -a cmd
  limit=$(setting .timeout_seconds)
  [[ $limit =~ ^[0-9]+$ ]] && ((limit >= 10)) || limit=120
  model=$(setting ".models.\"$agent\"")
  : >"$out"
  case $agent in
    claude|codex|agy) ;;
    *) echo "unknown agent '$agent' (use auto, claude, codex, agy or none)" >"$err"; return 2 ;;
  esac
  command -v "$agent" >/dev/null || { echo "$agent is not installed" >"$err"; return 127; }
  mkdir -p "$STATE"
  case $agent in
    claude)
      cmd=(claude -p --tools "" --strict-mcp-config --no-session-persistence --output-format text)
      [[ -n $model ]] && cmd+=(--model "$model")
      (cd "$STATE" && timeout -k 10 "$limit" "${cmd[@]}") <"$input" >"$out" 2>"$err"
      ;;
    codex)
      cmd=(codex exec --sandbox read-only --skip-git-repo-check --ephemeral --color never -o "$out")
      [[ -n $model ]] && cmd+=(-m "$model")
      (cd "$STATE" && timeout -k 10 "$limit" "${cmd[@]}" -) <"$input" >/dev/null 2>"$err"
      ;;
    agy)
      cmd=(agy --sandbox --print-timeout "$((limit - 5))s")
      [[ -n $model ]] && cmd+=(--model "$model")
      (cd "$STATE" && timeout -k 10 "$limit" "${cmd[@]}" -p "$(cat "$input")") </dev/null >"$out" 2>"$err"
      ;;
  esac
}

agent_failure_reason() {
  local agent=$1 rc=$2 err=$3 reason
  if ((rc == 124 || rc == 137)); then
    echo "no answer within $(setting .timeout_seconds)s"
    return
  fi
  reason=$(tail -c 300 "$err" 2>/dev/null | tr '\n' ' ' | sed 's/ *$//')
  echo "${reason:-$agent exited with status $rc}"
}
