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
  [[ -z ${NO_COLOR:-} && ${TERM:-} != dumb ]] || return 1
  [[ ${OMARCHY_DRIFT_COLOR:-} == always || -t 1 ]]
}

rainbow() {
  local text=$1 i out=""
  local -a colors=(196 202 208 214 220 226 190 154 118 82 46 48 50 51 45 39 33 27 57 93 129 165 201 199)
  if ! use_color; then printf '%s\n' "$text"; return; fi
  for ((i = 0; i < ${#text}; i++)); do
    out+=$'\e[1;38;5;'"${colors[i * ${#colors[@]} / ${#text}]}m${text:i:1}"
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

empty_catalog() {
  jq -n --arg v "$(omarchy_version)" --arg hv "$(hyprland_version)" --arg d "$(date +%F)" '{
    schema: 1,
    baseline: ({recorded: $d, omarchy_version: $v} + (if $hv != "" then {hyprland_version: $hv} else {} end)),
    customizations: []
  }'
}
