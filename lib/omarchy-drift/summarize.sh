# shellcheck shell=bash

SUMMARY_PROMPT='You summarize an Omarchy (Arch Linux with Hyprland) update for a user who customized parts of it.
Below, for each customization, are the reason it exists, what changed upstream since it was made, and
any files belonging to the user that migrations in this update changed or deleted.
For each customization write exactly one Markdown bullet:
- **<title>**: <what changed, 1-2 sentences>. Impact: <none, review, or likely broken>, <why, 1 sentence>.
Only describe changes shown below. No preamble, no closing remarks, no commands, at most 80 words per bullet.'

# The old upstream file: the copy saved at baseline, or, for a patched copy,
# the local file with its patch reversed.
old_copy() {
  local id=$1 rel=$2 out=$3 entry local_file patch_file
  if [[ -f $STATE/baseline/${rel#/} ]]; then
    cp "$STATE/baseline/${rel#/}" "$out"
    return
  fi
  entry=$(jq -c --arg id "$id" '.customizations[] | select(.id == $id)' "$CATALOG")
  [[ $(jq -r '.patch.upstream // empty' <<<"$entry") == "$rel" ]] || return 1
  local_file=$(expand_home "$(jq -r '.patch.local // empty' <<<"$entry")")
  patch_file=$CONFIG/$(jq -r '.patch.path' <<<"$entry")
  [[ -f $local_file && -f $patch_file ]] || return 1
  cp "$local_file" "$out" && patch -R -s -f "$out" <"$patch_file" >/dev/null 2>&1
}

# The user's own files the update's migrations changed or removed, diffed
# against the copy taken at the check before the update.
local_input() {
  local item=$1 file change migrations before
  while IFS=$'\t' read -r file change migrations; do
    [[ -n $file ]] || continue
    if [[ $change == missing ]]; then
      printf '\nThe user'"'"'s own file %s was deleted during the update (migrations that ran: %s).\n' "$file" "$migrations"
      continue
    fi
    printf '\n### The user'"'"'s own file %s changed during the update (migrations that ran: %s)\n' "$file" "$migrations"
    before=$(local_dir)/before-update$(expand_home "$file")
    if [[ -f $before ]]; then
      diff -u --label "before/$file" --label "after/$file" "$before" "$(expand_home "$file")" | head -n 400
    else
      echo "(No copy from before the update was kept, so no diff is available.)"
    fi
  done < <(jq -r '.local_changes[]? | "\(.file)\t\(.change)\t\(if .migrations_known then (.migrations | join(", ") | if . == "" then "none" else . end) else "unknown" end)"' <<<"$item")
}

summary_input() {
  local pending=$1 item id rel tmp
  tmp=$(mktemp) || return 1
  printf 'Omarchy version now: %s\n\n' "$(jq -r .omarchy_version "$pending")"
  while IFS= read -r item; do
    id=$(jq -r .id <<<"$item")
    printf '## %s\n' "$(jq -r .title <<<"$item")"
    jq -r --arg id "$id" '.customizations[] | select(.id == $id) | .why // empty | "Why it was customized: \(.)"' "$CATALOG"
    jq -r '.patch // empty | "Patch against the new upstream: \(.)"' <<<"$item"
    jq -r '.missing_files[]? | "Upstream file removed or moved: \(.)"' <<<"$item"
    jq -r '.missing_markers[]? | "No longer found in \(.file): \(.contains)"' <<<"$item"
    while IFS= read -r rel; do
      [[ -n $rel ]] || continue
      printf '\n### Diff of %s\n' "$rel"
      if old_copy "$id" "$rel" "$tmp"; then
        diff -u --label "old/$rel" --label "new/$rel" "$tmp" "$(resolve "$rel")" | head -n 400
      else
        echo "(No copy of the old file was kept, so no diff is available.)"
      fi
    done < <(jq -r '.changed_files[]?' <<<"$item")
    local_input "$item"
    echo
  done < <(jq -c '.items[]' "$pending")
  rm -f "$tmp"
}

# Started detached by check. Every agent failure falls back to a plain report,
# so the notification always arrives.
cmd_summarize() {
  local pending=$STATE/pending.json agent work rc size note="" count titles body
  [[ ${1:-} == --hook ]] && hook=${2:-manual}
  mkdir -p "$STATE" 2>/dev/null || exit 0
  exec 8>"$STATE/summary.lock"
  flock -n 8 || { log "skipped summary: another one is running"; exit 0; }
  [[ -r $pending ]] || { log "skipped summary: nothing pending"; exit 0; }

  # At login, give the desktop and network a moment before calling an agent.
  [[ $hook == post-boot ]] && sleep "${OMARCHY_DRIFT_BOOT_DELAY:-20}"

  agent=$(agent_name)
  work=$(mktemp -d) || exit 0
  trap 'rm -rf "$work"' EXIT
  summary_input "$pending" >"$work/diffs.md" 2>/dev/null
  { printf '%s\n\n' "$SUMMARY_PROMPT"; head -c 60000 "$work/diffs.md"; } >"$work/input.md"

  if [[ $agent == none ]]; then
    note="AI summary is off (agent: none)."
  elif run_agent "$agent" "$work/input.md" "$work/ai.md" "$work/ai.err"; then
    size=$(wc -c <"$work/ai.md" 2>/dev/null || echo 0)
    if ((size < 20 || size > 20000)) || ! grep -q '^[[:space:]]*[-*]' "$work/ai.md"; then
      note="The $agent summary came back empty or malformed, so it was left out."
      log "agent $agent output rejected ($size bytes)"
      : >"$work/ai.md"
    else
      log "agent $agent summarized"
    fi
  else
    rc=$?
    note="AI summary unavailable ($agent: $(agent_failure_reason "$agent" "$rc" "$work/ai.err"))."
    log "agent $agent failed: $note"
    : >"$work/ai.md"
  fi

  count=$(jq '.items | length' "$pending")
  {
    printf '# Omarchy update review\n\n'
    printf 'Omarchy %s on %s, checked %s.\n\n' "$(jq -r .omarchy_version "$pending")" \
      "$(jq -r .host "$pending")" "$(jq -r .checked_at "$pending")"
    printf '%s customized area(s) changed. omarchy-drift has changed nothing on this machine.\n\n' "$count"
    if [[ -s $work/ai.md ]]; then
      printf '## Summary (%s)\n\n' "$agent"
      cat "$work/ai.md"
      printf '\n'
    elif [[ -n $note ]]; then
      printf '_%s_\n\n' "$note"
    fi
    printf '## What changed\n\n'
    jq -r '.items[] |
      "- **\(.title)** (`\(.id)`)",
      (.changed_files[]? | "  - changed: `\(.)`"),
      (.missing_files[]? | "  - removed or moved: `\(.)`"),
      (.missing_markers[]? | "  - no longer found in `\(.file)`: `\(.contains)`"),
      (.patch // empty | "  - patch against the new upstream: \(.)"),
      (.local_changes[]? | "  - your file \(if .change == "missing" then "was deleted" else "was changed" end) during the update: `\(.file)`"
        + (if (.migrations | length) > 0 then " (migrations: \(.migrations | join(", ")))" else "" end))' "$pending"
    if jq -e '[.items[].local_changes[]? | select(.change == "changed")] | length > 0' "$pending" >/dev/null; then
      printf '\nCopies of your files from before the update are in `%s`.\n' "$(local_dir)/before-update"
    fi
    printf '\n## Next step\n\nRun `omarchy-drift review`, or give an AI agent this prompt:\n\n> %s\n\n' "$SKILL_PROMPT"
    printf 'The full diffs are in `%s`.\n' "$STATE/diffs.md"
  } >"$STATE/report.md.tmp" && mv -f "$STATE/report.md.tmp" "$STATE/report.md"
  cp -f "$work/diffs.md" "$STATE/diffs.md" 2>/dev/null

  titles=$(jq -r '[.items[].short] | join(", ")' "$pending")
  body="$titles. Click to review; nothing was changed."
  [[ $agent != none ]] && body="$titles. Click to review with $agent; nothing was changed."
  notify "Omarchy update changed $count customized area(s)" "$body"
  exit 0
}
