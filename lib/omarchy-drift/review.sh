# shellcheck shell=bash

review_dir() {
  local dir top
  dir=$(expand_home "$(setting .review_dir)")
  [[ -n $dir && -d $dir ]] && { echo "$dir"; return; }
  # A catalog linked from a dotfiles repo means edits get committed there.
  if [[ -L $CATALOG ]] && top=$(git -C "$(dirname "$(readlink -f "$CATALOG")")" rev-parse --show-toplevel 2>/dev/null); then
    echo "$top"
    return
  fi
  echo "$CONFIG"
}

# Agents start with their normal permission prompts. From a terminal the session
# runs right there; from a notification click it gets a new terminal window.
cmd_review() {
  local agent prompt dir
  local -a cmd=()
  agent=$(agent_name)
  prompt=$SKILL_PROMPT
  [[ -f $STATE/report.md ]] && prompt+=". The report from the last check is at $STATE/report.md."
  case $agent in
    claude) cmd=(claude "$prompt") ;;
    codex) cmd=(codex "$prompt") ;;
    agy) cmd=(agy --prompt-interactive "$prompt") ;;
  esac
  dir=$(review_dir)
  cd "$dir" 2>/dev/null || cd "$HOME" || return 1

  if ((${#cmd[@]} == 0)) || ! command -v "$agent" >/dev/null; then
    printf '%s' "$SKILL_PROMPT" | timeout 3 wl-copy 2>/dev/null
    if [[ -t 1 ]]; then
      echo "No AI agent available (agent: $agent). The prompt is on the clipboard:"
      echo "  $SKILL_PROMPT"
      cmd_report
      return
    fi
    exec xdg-terminal-exec -- "$SELF" report --wait
  fi
  [[ -t 0 && -t 1 ]] && exec "${cmd[@]}"
  exec xdg-terminal-exec -- "${cmd[@]}"
}

cmd_report() {
  local report=$STATE/report.md
  if [[ ! -f $report ]]; then
    echo "No report yet. Reports are written when an update changes customized code."
  elif [[ -t 1 ]] && command -v less >/dev/null; then
    less -R "$report"
  else
    cat "$report"
  fi
  [[ ${1:-} == --wait ]] && read -rp "Press Enter to close" _
  return 0
}
