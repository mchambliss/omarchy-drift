# shellcheck shell=bash

# Keep each upstream file as it was when accepted, so a later change can still
# be shown as a diff after the package has replaced it.
snapshot() {
  local rel=$1 baseline=$2 file copy
  file=$(resolve "$rel")
  copy=$STATE/baseline/${rel#/}
  [[ -f $copy && $(hash_of "$copy") == "$baseline" ]] && return
  if [[ $(hash_of "$file") == "$baseline" ]]; then
    mkdir -p "$(dirname "$copy")" && cp -f "$file" "$copy"
  fi
}

patch_status() {
  local entry=$1 patch_file target tmp out rc
  patch_file=$CONFIG/$(jq -r '.patch.path' <<<"$entry")
  target=$(resolve "$(jq -r '.patch.upstream' <<<"$entry")")
  [[ -f $patch_file ]] || { echo "patch file missing"; return; }
  [[ -f $target ]] || { echo "upstream file missing"; return; }
  tmp=$(mktemp) || { echo unknown; return; }
  cp "$target" "$tmp"
  out=$(patch --dry-run -s -f "$tmp" <"$patch_file" 2>&1)
  rc=$?
  if ((rc == 0)); then
    grep -qi fuzz <<<"$out" && echo "applies with fuzz" || echo "applies cleanly"
  else
    cp "$target" "$tmp"
    if patch --dry-run -s -f -F3 "$tmp" <"$patch_file" >/dev/null 2>&1; then
      echo "applies only with heavy fuzz"
    else
      echo "does not apply"
    fi
  fi
  rm -f "$tmp"
}

drift() {
  local entries entry rel baseline current file contains changed missing markers pstatus out='[]'
  entries=$(entries_json) || return 1
  while IFS= read -r entry; do
    [[ -n $entry ]] || continue
    changed='[]' missing='[]' markers='[]'
    while IFS=$'\t' read -r rel baseline; do
      [[ -n $rel ]] || continue
      snapshot "$rel" "$baseline"
      file=$(resolve "$rel")
      current=$(hash_of "$file")
      if [[ -z $current ]]; then
        missing=$(jq -c --arg f "$rel" '. + [$f]' <<<"$missing")
      elif [[ $current != "$baseline" ]]; then
        changed=$(jq -c --arg f "$rel" '. + [$f]' <<<"$changed")
      fi
    done < <(jq -r '.upstream.files // {} | to_entries[] | "\(.key)\t\(.value)"' <<<"$entry")
    while IFS=$'\t' read -r rel contains; do
      [[ -n $rel ]] || continue
      if ! grep -qF -- "$contains" "$(resolve "$rel")" 2>/dev/null; then
        markers=$(jq -c --arg f "$rel" --arg c "$contains" '. + [{file: $f, contains: $c}]' <<<"$markers")
      fi
    done < <(jq -r '.upstream.markers // [] | .[] | select(.file and .contains) | "\(.file)\t\(.contains)"' <<<"$entry")

    if [[ $changed != '[]' || $missing != '[]' || $markers != '[]' ]]; then
      pstatus=""
      jq -e '.patch.path' <<<"$entry" >/dev/null 2>&1 && pstatus=$(patch_status "$entry")
      out=$(jq -c --argjson e "$entry" --argjson c "$changed" --argjson m "$missing" \
        --argjson k "$markers" --arg p "$pstatus" \
        '. + [{id: $e.id, title: $e.title, short: ($e.short // $e.title), changed_files: $c, missing_files: $m,
               missing_markers: $k, patch: (if $p == "" then null else $p end)}]' <<<"$out")
    fi
  done < <(jq -c '.[]' <<<"$entries")
  printf '%s\n' "$out"
}

require_tools() {
  local tool
  for tool in jq sha256sum patch flock diff timeout; do
    command -v "$tool" >/dev/null || { echo "$tool"; return 1; }
  done
}

catalog_ok() {
  [[ -r $CATALOG ]] && jq -e '.customizations | type == "array"' "$CATALOG" >/dev/null 2>&1
}

check_usage() {
  cat <<'USAGE'
Usage: omarchy-drift check [--hook post-update|post-boot|manual] [--foreground] [--simulate <omarchy-root>]

  --hook        Where it was started from. post-boot prints nothing and does not
                announce changes already reported.
  --foreground  Write the summary in this process instead of in the background.
  --simulate    Use <omarchy-root> in place of $OMARCHY_PATH, with a throwaway
                state folder and no notification, to test without an update.
USAGE
}

# Runs inside Omarchy's post-update and post-boot hooks: it must stay fast, never
# prompt, and always exit 0, logging any problem instead.
cmd_check() {
  local foreground=false missing_tool result version count fingerprint say_quiet=false

  while (($#)); do
    case $1 in
      --hook) hook=${2:-manual}; shift 2 || shift ;;
      --foreground) foreground=true; shift ;;
      --simulate)
        [[ -d ${2:-} ]] || { echo "check: --simulate needs an Omarchy root folder" >&2; exit 0; }
        local real_state=$STATE
        OMARCHY_PATH=$(readlink -f "$2")
        STATE=$(mktemp -d -t omarchy-drift-sim.XXXXXX)
        [[ -d $real_state/baseline ]] && cp -R "$real_state/baseline" "$STATE/"
        export OMARCHY_DRIFT_OMARCHY_VERSION=${OMARCHY_DRIFT_OMARCHY_VERSION:-simulated}
        export OMARCHY_DRIFT_NO_NOTIFY=${OMARCHY_DRIFT_NO_NOTIFY-1}
        echo "Simulating with $OMARCHY_PATH; state in $STATE" >&2
        shift 2
        ;;
      -h|--help) check_usage; exit 0 ;;
      *) echo "check: unknown option $1" >&2; check_usage >&2; exit 0 ;;
    esac
  done
  [[ $hook == post-boot ]] && say_quiet=true

  say() { [[ $say_quiet == true ]] || printf '%s\n' "$*"; }
  say_in() { [[ $say_quiet == true ]] || gradient "$1" "$2"; }

  mkdir -p "$STATE" 2>/dev/null || exit 0
  missing_tool=$(require_tools) || { log "skipped: $missing_tool is missing"; exit 0; }
  [[ -r $CATALOG ]] || { log "skipped: no catalog at $CATALOG"; exit 0; }
  catalog_ok || { log "skipped: catalog is not valid"; exit 0; }

  exec 9>"$STATE/check.lock"
  flock -n 9 || { log "skipped: another check is running"; exit 0; }

  result=$(drift) || { log "skipped: drift check failed"; exit 0; }
  version=$(omarchy_version)
  echo "$version" >"$STATE/last-checked-version" 2>/dev/null

  count=$(jq length <<<"$result")
  if ((count == 0)); then
    log "no drift (Omarchy $version)"
    rm -f "$STATE/pending.json" "$STATE/reported"
    [[ $hook == post-update ]] && say_in NEON "Omarchy drift: no customized upstream files changed."
    exit 0
  fi

  fingerprint=$(jq -cS . <<<"$result" | sha256sum | cut -d' ' -f1)
  if [[ -f $STATE/reported && $(cat "$STATE/reported") == "$fingerprint" ]]; then
    log "drift already reported ($count)"
    say_in FLAME "Omarchy drift: $count customized area(s) changed upstream and still need review."
    say "  See it with: omarchy-drift report"
    exit 0
  fi

  jq --arg v "$version" --arg h "$hook" --arg host "$HOST" --arg at "$(date -Is)" \
    '{omarchy_version: $v, hook: $h, host: $host, checked_at: $at, items: .}' <<<"$result" >"$STATE/pending.json"
  log "drift in $count: $(jq -r '[.[].id] | join(",")' <<<"$result")"

  say ""
  say_in FLAME "Omarchy drift: this update changed upstream code you've customized:"
  while IFS= read -r line; do say "$line"; done < <(jq -r '.[] | "  - \(.title)"
    + (if .patch then " (patch \(.patch))" else "" end)
    + (if (.missing_markers | map(select(.file | startswith("~/"))) | length) > 0 then " [your change is missing]" else "" end)
    + (if (.missing_markers | map(select(.file | startswith("~/") | not)) | length) > 0 then " [an assumption no longer holds]" else "" end)
    + (if (.missing_files | length) > 0 then " [an upstream file is gone]" else "" end)' <<<"$result")
  say "  A summary will arrive as a notification. Nothing has been changed."
  say ""

  echo "$fingerprint" >"$STATE/reported"

  local -a summary=(env OMARCHY_PATH="$OMARCHY_PATH" OMARCHY_DRIFT_STATE="$STATE" OMARCHY_DRIFT_CONFIG="$CONFIG"
    OMARCHY_DRIFT_HOSTNAME="$HOST" OMARCHY_DRIFT_AGENT="${OMARCHY_DRIFT_AGENT:-}"
    OMARCHY_DRIFT_NO_NOTIFY="${OMARCHY_DRIFT_NO_NOTIFY:-}" OMARCHY_DRIFT_OMARCHY_VERSION="${OMARCHY_DRIFT_OMARCHY_VERSION:-}"
    "$SELF" summarize --hook "$hook")
  if [[ $foreground == true ]]; then
    "${summary[@]}"
    say "Report: $STATE/report.md"
  elif ! timeout 5 systemd-run --user --no-block --collect --quiet \
      --unit="omarchy-drift-summary-$(date +%s%N)" -p RuntimeMaxSec=900 \
      --setenv=PATH="$PATH" --setenv=HOME="$HOME" \
      "${summary[@]}" </dev/null >/dev/null 2>&1; then
    log "systemd-run failed; starting the summary with setsid"
    # The lock is this check's alone; a summary holding it would block the next check.
    setsid -f "${summary[@]}" </dev/null >/dev/null 2>&1 9>&-
  fi
  exit 0
}

cmd_status() {
  local json=false entries result version base others
  [[ ${1:-} == --json ]] && json=true
  [[ -r $CATALOG ]] || die "no catalog yet; run: omarchy-drift setup"
  catalog_ok || die "$CATALOG is not a valid catalog"
  result=$(drift) || die "could not read the catalog"
  if [[ $json == true ]]; then printf '%s\n' "$result"; return; fi

  entries=$(entries_json)
  version=$(omarchy_version)
  base=$(jq -r '.baseline.omarchy_version // "unknown"' "$CATALOG")
  printf 'Omarchy %s (baseline %s, recorded %s) on %s\n\n' "$version" "$base" \
    "$(jq -r '.baseline.recorded // "?"' "$CATALOG")" "$HOST"
  if [[ $(jq length <<<"$entries") == 0 ]]; then
    if others=$(other_hosts); then
      echo "Nothing is watched on $HOST: the catalog's entries name only $others."
      echo "If this machine was renamed, replace the old name in each entry's hosts in $(tilde "$CATALOG")."
      return
    fi
    echo "No customizations recorded for this machine. Add one with: omarchy-drift record --help"
    return
  fi
  jq -r --argjson d "$result" '.[] | . as $e | ($d | map(select(.id == $e.id)) | first) as $x |
    if $x == null then
      if (.upstream.files // {} | length) == 0 and (.upstream.markers // [] | map(select(.file)) | length) == 0
      then "  not watched  \(.short // .title)" else "  ok           \(.short // .title)" end
    elif ($x.missing_markers | length) > 0 or ($x.missing_files | length) > 0 or ($x.patch == "does not apply")
    then "  BROKEN       \(.short // .title)"
    else "  changed      \(.short // .title)" end' <<<"$entries"
  jq -r '.[] | "\n\(.short):"
    , (.changed_files[] | "    changed: \(.)")
    , (.missing_files[] | "    gone: \(.)")
    , (.missing_markers[] | "    no longer in \(.file): \(.contains)")
    , (.patch // empty | "    patch: \(.)")' <<<"$result"
  if [[ $(jq length <<<"$result") != 0 ]]; then
    printf '\nReview with: omarchy-drift review\n'
  fi
}

accept_usage() {
  cat <<'USAGE'
Usage: omarchy-drift accept [id...]

Make the current upstream files the new baseline for the given customizations,
or for every customization on this machine when none are given (which also
records the current Omarchy version). Run it once a review is done.
USAGE
}

cmd_accept() {
  local entries ids updates='{}' id rel h tmp left all=true
  [[ ${1:-} == -h || ${1:-} == --help ]] && { accept_usage; return; }
  catalog_ok || die "no valid catalog at $CATALOG"
  entries=$(entries_json)
  if (($#)); then
    all=false
    ids=$(printf '%s\n' "$@" | jq -R . | jq -sc .)
    for id in "$@"; do
      jq -e --arg id "$id" 'any(.[]; .id == $id)' <<<"$entries" >/dev/null || die "no customization '$id' on this machine"
    done
  else
    ids=$(jq -c '[.[].id]' <<<"$entries")
  fi
  while IFS=$'\t' read -r id rel; do
    [[ -n $id ]] || continue
    h=$(hash_of "$(resolve "$rel")")
    [[ -n $h ]] && updates=$(jq -c --arg id "$id" --arg f "$rel" --arg h "$h" '.[$id][$f] = $h' <<<"$updates")
  done < <(jq -r --argjson ids "$ids" '.[] | select(.id as $i | $ids | index($i)) | .id as $id
    | .upstream.files // {} | keys[] | "\($id)\t\(.)"' <<<"$entries")
  tmp=$(mktemp) || die "mktemp failed"
  jq --argjson u "$updates" --arg v "$(omarchy_version)" --arg hv "$(hyprland_version)" --arg d "$(date +%F)" \
     --argjson all "$all" '
    .customizations |= map(if $u[.id] then .upstream.files = (.upstream.files + $u[.id]) else . end)
    | if $all then .baseline.omarchy_version = $v | .baseline.recorded = $d
        | (if $hv != "" then .baseline.hyprland_version = $hv else . end) else . end
  ' "$CATALOG" >"$tmp" || { rm -f "$tmp"; die "accept failed; catalog unchanged"; }
  write_catalog "$tmp"
  rm -rf "$STATE/baseline" "$STATE/reported" "$STATE/pending.json"
  echo "Accepted current upstream for: $(jq -r 'join(", ")' <<<"$ids")"
  left=$(drift | jq -r --argjson ids "$ids" '.[] | select(.id as $i | $ids | index($i))
    | "  - \(.id): " + ([.missing_markers[].contains, .missing_files[]] | join("; "))')
  [[ -n $left ]] && printf 'Still flagged; fix these markers or file paths in the catalog:\n%s\n' "$left"
  [[ -L $CATALOG ]] && echo "The catalog is linked from $(readlink -f "$CATALOG"); commit it there."
  return 0
}
