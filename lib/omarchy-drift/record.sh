# shellcheck shell=bash

record_usage() {
  cat <<'USAGE'
Usage: omarchy-drift record <id> [options]

Add a customization to the catalog, or add to an existing one. Upstream paths
may be absolute or relative to $OMARCHY_PATH (/usr/share/omarchy).

  --title <text>            What it does (required for a new id)
  --short <text>            Short name for notifications
  --why <text>              Why it exists; helps the AI summary judge impact
  --upstream <path>         An Omarchy file it overrides or relies on (repeatable)
  --marker <path>=<text>    Text that must stay in a file (repeatable): in an
                            Omarchy file, a setting name or tag your change
                            assumes; in your own file (~/...), the change
                            itself, so a reset is noticed
  --patch <upstream>=<copy> Your edited copy of an upstream file; saves the diff
                            so it can be tested against new upstream versions
  --file <path>             Your file that holds the change (repeatable)
  --revert <text>           How to go back to stock
  --this-host               Only check it on this machine
  --all-hosts               Check it on every machine (the default for new ids)

Example:
  omarchy-drift record tray-expanded --title "Tray always expanded" \
    --patch shell/plugins/bar/widgets/Tray.qml=~/.config/omarchy/plugins/me.tray/Tray.qml \
    --why "I want every tray icon visible"
USAGE
}

upstream_rel() {
  local path
  path=$(expand_home "$1")
  case $path in
    "$OMARCHY_PATH"/*) printf '%s' "${path#"$OMARCHY_PATH"/}" ;;
    *) tilde "$path" ;;
  esac
}

cmd_record() {
  local id="" title="" short="" why="" revert="" hosts="" spec rel text local_file h tmp rc
  local upstream='{}' markers='[]' files='[]' patch='null'
  local -a ups=() marks=() file_args=() patch_specs=()

  [[ ${1:-} == -h || ${1:-} == --help || $# == 0 ]] && { record_usage; return; }
  id=$1
  shift
  while (($#)); do
    case $1 in
      --title) title=$2; shift 2 ;;
      --short) short=$2; shift 2 ;;
      --why) why=$2; shift 2 ;;
      --revert) revert=$2; shift 2 ;;
      --upstream) ups+=("$2"); shift 2 ;;
      --marker) marks+=("$2"); shift 2 ;;
      --file) file_args+=("$2"); shift 2 ;;
      --patch) patch_specs+=("$2"); shift 2 ;;
      --this-host) hosts=this; shift ;;
      --all-hosts) hosts=all; shift ;;
      -h|--help) record_usage; return ;;
      *) die "record: unknown option $1 (see omarchy-drift record --help)" ;;
    esac
  done

  [[ $id =~ ^[a-z0-9][a-z0-9-]*$ ]] || die "the id must be lowercase words joined by dashes, like tray-expanded"
  [[ -f $CATALOG ]] || die "no catalog yet; run: omarchy-drift setup"
  ((${#patch_specs[@]} <= 1)) || die "one --patch per customization"
  local exists
  exists=$(jq --arg id "$id" 'any(.customizations[]; .id == $id)' "$CATALOG")
  [[ $exists == true || -n $title ]] || die "--title is required for a new customization"

  for spec in "${ups[@]}"; do
    rel=$(upstream_rel "$spec")
    h=$(hash_of "$(resolve "$rel")") || true
    [[ -n $h ]] || die "upstream file not found: $(resolve "$rel")"
    upstream=$(jq -c --arg f "$rel" --arg h "$h" '.[$f] = $h' <<<"$upstream")
  done

  for spec in "${marks[@]}"; do
    [[ $spec == *=* ]] || die "--marker needs <path>=<text>"
    rel=$(upstream_rel "${spec%%=*}")
    text=${spec#*=}
    [[ -n $text ]] || die "--marker text is empty"
    grep -qF -- "$text" "$(resolve "$rel")" 2>/dev/null || die "'$text' is not in $(resolve "$rel")"
    markers=$(jq -c --arg f "$rel" --arg c "$text" '. + [{file: $f, contains: $c}]' <<<"$markers")
  done

  for spec in "${file_args[@]}"; do
    files=$(jq -c --arg f "$(tilde "$(expand_home "$spec")")" '. + [$f]' <<<"$files")
  done

  if ((${#patch_specs[@]})); then
    spec=${patch_specs[0]}
    [[ $spec == *=* ]] || die "--patch needs <upstream>=<your copy>"
    rel=$(upstream_rel "${spec%%=*}")
    local_file=$(expand_home "${spec#*=}")
    [[ -f $(resolve "$rel") ]] || die "upstream file not found: $(resolve "$rel")"
    [[ -f $local_file ]] || die "your copy not found: $local_file"
    mkdir -p "$CONFIG/patches"
    diff -u --label "a/$rel" --label "b/$(tilde "$local_file")" "$(resolve "$rel")" "$local_file" >"$CONFIG/patches/$id.patch"
    rc=$?
    ((rc == 1)) || { rm -f "$CONFIG/patches/$id.patch"; die "your copy is identical to upstream; nothing to record"; }
    h=$(hash_of "$(resolve "$rel")")
    upstream=$(jq -c --arg f "$rel" --arg h "$h" '.[$f] = $h' <<<"$upstream")
    files=$(jq -c --arg f "$(tilde "$local_file")" '. + [$f]' <<<"$files")
    patch=$(jq -nc --arg p "patches/$id.patch" --arg u "$rel" --arg l "$(tilde "$local_file")" \
      '{path: $p, upstream: $u, local: $l}')
  fi

  tmp=$(mktemp) || die "mktemp failed"
  jq --arg id "$id" --arg title "$title" --arg short "$short" --arg why "$why" --arg revert "$revert" \
     --arg hosts "$hosts" --arg host "$HOST" --argjson up "$upstream" --argjson mk "$markers" \
     --argjson files "$files" --argjson patch "$patch" '
    def set($k; $v): if $v != "" then .[$k] = $v else . end;
    (if any(.customizations[]; .id == $id) then . else .customizations += [{id: $id}] end)
    | .customizations |= map(if .id != $id then . else
        set("title"; $title) | set("short"; $short) | set("why"; $why) | set("revert"; $revert)
        | .upstream.files = ((.upstream.files // {}) + $up)
        | .upstream.markers = ((.upstream.markers // []) + $mk | unique)
        | .files = ((.files // []) + $files | unique)
        | (if $patch != null then .patch = $patch else . end)
        | (if $hosts == "this" then .hosts = ((.hosts // []) + [$host] | unique)
           elif $hosts == "all" then del(.hosts) else . end)
        | (if (.upstream.files | length) == 0 and (.upstream.markers | length) == 0 then del(.upstream) else . end)
      end)' "$CATALOG" >"$tmp" || { rm -f "$tmp"; die "could not update the catalog"; }
  write_catalog "$tmp"

  jq -r --arg id "$id" '.customizations[] | select(.id == $id) |
    "Recorded \(.id): \(.upstream.files // {} | length) upstream file(s), \(.upstream.markers // [] | length) marker(s)"
    + (if .patch then ", patch \(.patch.path)" else "" end)
    + (if .hosts then " (only on \(.hosts | join(", ")))" else "" end)' "$CATALOG"
  [[ -L $CATALOG ]] && echo "The catalog is linked from $(readlink -f "$CATALOG"); commit it there."
  return 0
}
