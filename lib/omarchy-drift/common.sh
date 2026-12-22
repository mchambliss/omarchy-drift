# shellcheck shell=bash
# shellcheck disable=SC2034  # Variables here are read by the command files.

OMARCHY_PATH=${OMARCHY_PATH:-/usr/share/omarchy}
CONFIG=${OMARCHY_DRIFT_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/omarchy-drift}
STATE=${OMARCHY_DRIFT_STATE:-${XDG_STATE_HOME:-$HOME/.local/state}/omarchy-drift}
CATALOG=$CONFIG/catalog.json
SETTINGS=$CONFIG/settings.json
HOST=${OMARCHY_DRIFT_HOSTNAME:-$(hostname 2>/dev/null || cat /etc/hostname 2>/dev/null || echo unknown)}
SKILL=$SHARE/SKILL.md
SKILL_PROMPT="Read $SKILL and let's work through the changes"
hook=manual

log() {
  mkdir -p "$STATE" 2>/dev/null
  printf '%s [%s] %s\n' "$(date '+%F %T')" "$hook" "$*" >>"$STATE/log" 2>/dev/null
}

die() {
  echo "omarchy-drift: $*" >&2
  exit 1
}

use_color() {
  [[ -z ${NO_COLOR:-} ]] || return 1
  [[ ${OMARCHY_DRIFT_COLOR:-} == always ]] && return 0
  [[ ${TERM:-} != dumb && -t 1 ]]
}

# Gradient stops: a flame for changes found, neon green for all clear.
FLAME=(A0230A C1451B D96409 F19916 F8D728 FFF1A8)
FLAME_256=(124 130 166 208 220 229)
NEON=(78C030 90C030 A8D830 C0E848)
NEON_256=(107 107 149 149)

gradient() {
  local name=$1 text=$2 n=${#2} i pos seg f from to r g b out=""
  local -n stops=$name fallback=${name}_256
  local count=${#stops[@]}
  if ! use_color || ((n == 0)); then printf '%s\n' "$text"; return; fi
  for ((i = 0; i < n; i++)); do
    if [[ ${COLORTERM:-} == truecolor || ${COLORTERM:-} == 24bit ]]; then
      pos=$((n > 1 ? i * 1000 * (count - 1) / (n - 1) : 0))
      seg=$((pos / 1000)) f=$((pos % 1000))
      ((seg >= count - 1)) && seg=$((count - 2)) f=1000
      from=${stops[seg]} to=${stops[seg + 1]}
      r=$((16#${from:0:2} + (16#${to:0:2} - 16#${from:0:2}) * f / 1000))
      g=$((16#${from:2:2} + (16#${to:2:2} - 16#${from:2:2}) * f / 1000))
      b=$((16#${from:4:2} + (16#${to:4:2} - 16#${from:4:2}) * f / 1000))
      out+=$'\e[1;38;2;'"$r;$g;${b}m${text:i:1}"
    else
      out+=$'\e[1;38;5;'"${fallback[i * count / n]}m${text:i:1}"
    fi
  done
  printf '%s\e[0m\n' "$out"
}

# shellcheck disable=SC2088  # These match and print a literal ~.
expand_home() {
  case $1 in
    "~") printf '%s' "$HOME" ;;
    "~/"*) printf '%s/%s' "$HOME" "${1#\~/}" ;;
    *) printf '%s' "$1" ;;
  esac
}

# shellcheck disable=SC2088
tilde() {
  case $1 in
    "$HOME") printf '~' ;;
    "$HOME/"*) printf '~/%s' "${1#"$HOME"/}" ;;
    *) printf '%s' "$1" ;;
  esac
}

resolve() {
  [[ $1 == /* ]] && printf '%s' "$1" || printf '%s/%s' "$OMARCHY_PATH" "$1"
}

hash_of() {
  [[ -f $1 ]] && sha256sum "$1" 2>/dev/null | cut -d' ' -f1
}

settings_json() {
  local user='{}'
  if [[ -r $SETTINGS ]] && jq -e 'type == "object"' "$SETTINGS" >/dev/null 2>&1; then
    user=$(cat "$SETTINGS")
  fi
  jq -c --argjson user "$user" '. * $user' "$SHARE/settings.json" 2>/dev/null || cat "$SHARE/settings.json"
}

setting() {
  settings_json | jq -r "$1 // empty" 2>/dev/null
}

omarchy_version() {
  if [[ -n ${OMARCHY_DRIFT_OMARCHY_VERSION:-} ]]; then echo "$OMARCHY_DRIFT_OMARCHY_VERSION"; return; fi
  local v
  v=$(timeout 3 omarchy version 2>/dev/null) || v=$(pacman -Q omarchy 2>/dev/null | cut -d' ' -f2)
  echo "${v:-unknown}"
}

hyprland_version() {
  timeout 3 hyprctl version -j 2>/dev/null | jq -r '.version // empty' 2>/dev/null
}

entries_json() {
  jq -c --arg host "$HOST" \
    '[.customizations[]? | select((.hosts // []) as $h | ($h | length) == 0 or ($h | index($host)))]' "$CATALOG"
}

# Writes through a linked catalog, so a copy kept in a dotfiles repo stays the only one.
write_catalog() {
  local tmp=$1
  if ! jq -e '.customizations | type == "array"' "$tmp" >/dev/null 2>&1; then
    rm -f "$tmp"
    die "refusing to write an invalid catalog; $CATALOG is unchanged"
  fi
  cat "$tmp" >"$CATALOG" && rm -f "$tmp"
}

# The click opens a review session unless the third argument is "none".
notify() {
  local headline=$1 body=$2 action=${3:-review}
  local -a click=(--exec "$SELF" review)
  [[ $action == none ]] && click=()
  if [[ -n ${OMARCHY_DRIFT_NO_NOTIFY:-} ]]; then
    log "notification suppressed: $headline | $body"
  elif command -v omarchy-notification-send >/dev/null &&
       timeout 10 omarchy-notification-send -g "󰚰" --sticky "$headline" "$body" "${click[@]}" >/dev/null 2>&1; then
    log "notified"
  elif timeout 10 notify-send -a "omarchy-drift" "$headline" "$body" >/dev/null 2>&1; then
    log "notified with notify-send (no click action)"
  else
    log "could not send a notification: $headline"
  fi
}

empty_catalog() {
  jq -n --arg v "$(omarchy_version)" --arg hv "$(hyprland_version)" --arg d "$(date +%F)" '{
    schema: 1,
    baseline: ({recorded: $d, omarchy_version: $v} + (if $hv != "" then {hyprland_version: $hv} else {} end)),
    customizations: []
  }'
}
