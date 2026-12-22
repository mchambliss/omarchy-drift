# shellcheck shell=bash
# shellcheck disable=SC2154  # hook is set in common.sh.

# Omarchy marks each migration it runs with a file here; package updates
# themselves don't touch ~/.config, so migrations are what reset user files.
MIGRATIONS=${OMARCHY_DRIFT_MIGRATIONS:-${XDG_STATE_HOME:-$HOME/.local/state}/omarchy/migrations}

STATE_ROOT=${XDG_STATE_HOME:-$HOME/.local/state}

local_dir() { printf '%s/local' "$STATE"; }

local_flags() {
  local flags
  flags=$(cat "$(local_dir)/flagged.json" 2>/dev/null) && jq -e 'type == "object"' <<<"$flags" >/dev/null 2>&1 &&
    { printf '%s\n' "$flags"; return; }
  echo '{}'
}

# Hash every real file in the entries' `files` lists and keep a copy of it. At
# post-update, a file that is gone, or changed while migrations ran, is flagged
# until accept; the copy from before is kept for diffs and restoring. Changes
# seen at any other time are taken to be the user's own edits.
track_local() {
  local entries=$1 dir seen flags='{}' newseen='{}' migrations='[]' migrations_known=true
  local id path file h prev change at
  dir=$(local_dir)
  mkdir -p "$dir/copies" "$dir/before-update" || return 0
  seen=$(cat "$dir/seen.json" 2>/dev/null) && jq -e 'type == "object"' <<<"$seen" >/dev/null 2>&1 || seen='{}'
  flags=$(local_flags)
  at=$(date -Is)

  if [[ $hook == post-update && -f $dir/seen.json ]]; then
    if [[ -d $MIGRATIONS ]]; then
      migrations=$(find "$MIGRATIONS" -maxdepth 1 -type f -newer "$dir/seen.json" -printf '%f\n' 2>/dev/null |
        sort | jq -R . | jq -sc .)
    else
      migrations_known=false
    fi
  fi

  while IFS=$'\t' read -r id path; do
    [[ -n $path ]] || continue
    # Entries may note what they changed after the path: "~/.config/x.lua (one line)".
    file=$(expand_home "${path%% (*}")
    [[ $file == /* ]] || continue
    # Runtime state changes on its own all the time; only config is watched.
    [[ $file == "$STATE_ROOT"/* ]] && continue
    prev=$(jq -r --arg f "$file" '.[$f] // empty' <<<"$seen")
    h=$(hash_of "$file")
    [[ -z $h && -z $prev ]] && continue
    [[ -n $h ]] && newseen=$(jq -c --arg f "$file" --arg h "$h" '.[$f] = $h' <<<"$newseen")

    change=""
    if [[ $hook == post-update && -n $prev && $h != "$prev" ]]; then
      if [[ -z $h ]]; then
        change=missing
      elif [[ $migrations != '[]' || $migrations_known == false ]]; then
        change=changed
      else
        log "local change absorbed (no migrations ran): $path"
      fi
    fi
    if [[ -n $change ]]; then
      if [[ -f $dir/copies$file && ! -f $dir/before-update$file ]]; then
        mkdir -p "$(dirname "$dir/before-update$file")" && cp -f "$dir/copies$file" "$dir/before-update$file"
      fi
      flags=$(jq -c --arg id "$id" --arg f "$(tilde "$file")" --arg c "$change" --arg at "$at" \
        --argjson m "$migrations" --argjson known "$migrations_known" '
        .[$id] = ((.[$id] // []) | map(select(.file != $f))
          + [{file: $f, change: $c, at: $at, migrations: $m, migrations_known: $known}])' <<<"$flags")
      log "local file $change during update: $path"
    fi
    if [[ -n $h ]]; then
      mkdir -p "$(dirname "$dir/copies$file")" && cp -f "$file" "$dir/copies$file"
    fi
  done < <(jq -r '.[] | .id as $id | .files[]? | strings | "\($id)\t\(.)"' <<<"$entries")

  printf '%s\n' "$newseen" >"$dir/seen.json.tmp" && mv -f "$dir/seen.json.tmp" "$dir/seen.json"
  printf '%s\n' "$flags" >"$dir/flagged.json"
}

clear_local_flags() {
  local ids=$1 dir flags
  dir=$(local_dir)
  [[ -f $dir/flagged.json ]] || return 0
  flags=$(local_flags)
  while IFS= read -r file; do
    [[ -n $file ]] && rm -f "$dir/before-update$(expand_home "$file")"
  done < <(jq -r --argjson ids "$ids" 'to_entries[] | select(.key as $k | $ids | index($k)) | .value[].file' <<<"$flags")
  jq -c --argjson ids "$ids" 'with_entries(select(.key as $k | $ids | index($k) | not))' <<<"$flags" >"$dir/flagged.json"
}
