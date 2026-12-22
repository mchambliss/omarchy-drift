# shellcheck shell=bash

HOOKS=(post-update post-boot)
HOOK_ROOT=${XDG_CONFIG_HOME:-$HOME/.config}/omarchy/hooks

hook_script() {
  cat <<EOF
#!/bin/bash
# Installed by omarchy-drift setup. The time limit and exit 0 keep it from ever stalling Omarchy.
bin=$(printf '%q' "$SELF")
[[ -x \$bin ]] || bin=\$(command -v omarchy-drift) || exit 0
timeout -k 2 10 "\$bin" check --hook $1 </dev/null 2>/dev/null
exit 0
EOF
}

# The skills folder of every agent that has a config folder; the same ones Omarchy links its skills into.
skill_dirs() {
  local dir
  for dir in "$HOME/.claude" "$HOME/.codex" "$HOME/.gemini/config" "$HOME/.agents"; do
    [[ -d $dir ]] && echo "$dir/skills"
  done
}

# True for a link made by this or another omarchy-drift install, even one that's gone.
our_skill_link() {
  [[ -L $1 && $(readlink "$1") == */share/omarchy-drift ]]
}

link_skills() {
  local dir link
  while read -r dir; do
    link=$dir/omarchy-drift
    if [[ -e $link || -L $link ]] && ! our_skill_link "$link"; then
      echo "Skill: $link (kept; not made by omarchy-drift)"
    elif mkdir -p "$dir" && ln -sfn "$SHARE" "$link"; then
      echo "Skill: $link"
    else
      echo "Warning: could not link the skill into $dir" >&2
    fi
  done < <(skill_dirs)
}

cmd_init() {
  mkdir -p "$CONFIG" || die "cannot create $CONFIG"
  if [[ -e $CATALOG ]]; then
    echo "Catalog: $CATALOG (kept)"
  else
    empty_catalog >"$CATALOG"
    echo "Catalog: $CATALOG (new)"
  fi
  if [[ -e $SETTINGS ]]; then
    echo "Settings: $SETTINGS (kept)"
  else
    cp "$SHARE/settings.json" "$SETTINGS"
    echo "Settings: $SETTINGS (new)"
  fi
}

cmd_setup() {
  local h dir tmp
  cmd_init
  tmp=$(mktemp -d) || die "mktemp failed"
  for h in "${HOOKS[@]}"; do
    hook_script "$h" >"$tmp/omarchy-drift"
    if command -v omarchy-hook-install >/dev/null; then
      omarchy-hook-install "$h" "$tmp/omarchy-drift" >/dev/null || die "could not install the $h hook"
    else
      dir=$HOOK_ROOT/$h.d
      { mkdir -p "$dir" && install -m 755 "$tmp/omarchy-drift" "$dir/omarchy-drift"; } || die "could not install the $h hook"
    fi
    echo "Hook: $HOOK_ROOT/$h.d/omarchy-drift"
  done
  rm -rf "$tmp"
  link_skills
  catalog_ok && drift >/dev/null 2>&1
  printf '\nAgent for summaries: %s (change "agent" in %s)\n' "$(agent_name)" "$(tilde "$SETTINGS")"
  printf 'Record a customization with: omarchy-drift record --help\n'
}

cmd_uninstall() {
  local h dir link
  for h in "${HOOKS[@]}"; do
    rm -f "$HOOK_ROOT/$h.d/omarchy-drift" && echo "Removed hook: $HOOK_ROOT/$h.d/omarchy-drift"
  done
  while read -r dir; do
    link=$dir/omarchy-drift
    our_skill_link "$link" && rm -f "$link" && echo "Removed skill: $link"
  done < <(skill_dirs)
  if [[ ${1:-} == --purge ]]; then
    rm -rf "$STATE" && echo "Removed state: $STATE"
  fi
  echo "Your catalog and settings stay in $CONFIG."
}

cmd_doctor() {
  local ok=true tool h agent rc work others dir link found=false
  mark() { if [[ $1 == ok ]]; then printf '  ok    %s\n' "$2"; else printf '  %-5s %s\n' "$1" "$2"; [[ $1 == FAIL ]] && ok=false; fi; }

  echo "Tools"
  for tool in jq sha256sum patch flock diff timeout; do
    if command -v "$tool" >/dev/null; then mark ok "$tool"; else mark FAIL "$tool is missing (needed for every check)"; fi
  done
  for tool in systemd-run omarchy-notification-send xdg-terminal-exec; do
    if command -v "$tool" >/dev/null; then mark ok "$tool"; else mark warn "$tool is missing (a fallback is used)"; fi
  done

  echo "Omarchy"
  if [[ -d $OMARCHY_PATH ]]; then mark ok "$OMARCHY_PATH ($(omarchy_version))"; else mark FAIL "$OMARCHY_PATH not found"; fi

  echo "Catalog"
  if catalog_ok; then
    mark ok "$(tilde "$CATALOG"): $(entries_json | jq length) customization(s) on $HOST"
    if others=$(other_hosts); then
      mark warn "nothing is watched on $HOST; entries name only: $others. If this machine was renamed, replace the old name in each entry's hosts."
    fi
  else
    mark FAIL "$(tilde "$CATALOG") is missing or invalid (run: omarchy-drift setup)"
  fi
  if [[ -e $SETTINGS ]] && ! jq -e 'type == "object"' "$SETTINGS" >/dev/null 2>&1; then
    mark FAIL "$(tilde "$SETTINGS") is not valid JSON (defaults are used)"
  fi

  echo "Hooks"
  for h in "${HOOKS[@]}"; do
    if [[ -f $HOOK_ROOT/$h.d/omarchy-drift ]]; then mark ok "$h"; else mark FAIL "$h hook missing (run: omarchy-drift setup)"; fi
  done
  if [[ -r $STATE/log ]]; then mark ok "last run: $(tail -1 "$STATE/log")"; fi

  echo "Skill"
  while read -r dir; do
    found=true link=$dir/omarchy-drift
    if [[ -r $link/SKILL.md && $(readlink -f "$link") == "$SHARE" ]]; then
      mark ok "$(tilde "$link")"
    elif [[ -e $link || -L $link ]] && ! our_skill_link "$link"; then
      mark warn "$(tilde "$link") was not made by omarchy-drift, so it was left alone"
    else
      mark warn "$(tilde "$link") is missing or out of date (run: omarchy-drift setup)"
    fi
  done < <(skill_dirs)
  [[ $found == true ]] || mark warn "no agent folders found; run omarchy-drift setup after installing an agent"

  echo "Agent"
  agent=$(agent_name)
  if [[ $agent == none ]]; then
    mark warn "none: reports are written without an AI summary"
  elif [[ ${1:-} == --no-agent ]]; then
    mark ok "$agent (not tested)"
  else
    work=$(mktemp -d)
    printf 'Reply with exactly: OK\n' >"$work/in"
    run_agent "$agent" "$work/in" "$work/out" "$work/err"
    rc=$?
    if ((rc == 0)) && grep -q OK "$work/out"; then
      mark ok "$agent answered"
    else
      mark FAIL "$agent: $(agent_failure_reason "$agent" "$rc" "$work/err")"
    fi
    rm -rf "$work"
  fi
  [[ $ok == true ]]
}

update_usage() {
  cat <<'USAGE'
Usage: omarchy-drift update [--check]

Update an install that runs from a git checkout (./install.sh --link) with
git pull --ff-only, then refresh the hooks. --check only says whether an
update is available. Copied and packaged installs are updated the way they
were installed.
USAGE
}

cmd_update() {
  local check=false before after branch upstream behind hooks_before hooks_after
  case ${1:-} in
    --check) check=true ;;
    -h|--help) update_usage; return ;;
    "") ;;
    *) die "update: unknown option $1" ;;
  esac

  if ! git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    case $ROOT in
      /usr|/usr/*) echo "omarchy-drift was installed by a package; omarchy update keeps it current." ;;
      *) echo "omarchy-drift in $ROOT is a copy. Update your clone with git pull, then run ./install.sh there again." ;;
    esac
    return 0
  fi

  branch=$(git -C "$ROOT" symbolic-ref --short -q HEAD) || die "$ROOT is not on a branch; check it out to update"
  upstream=$(git -C "$ROOT" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null) ||
    die "branch $branch in $ROOT doesn't track a remote branch"
  git -C "$ROOT" fetch -q || die "could not reach the remote for $ROOT"
  behind=$(git -C "$ROOT" rev-list --count "HEAD..$upstream")
  if ((behind == 0)); then
    echo "omarchy-drift $VERSION is up to date."
    return 0
  fi
  echo "$behind new commit(s) on $upstream:"
  git -C "$ROOT" --no-pager log --format='  %h %s' "HEAD..$upstream"
  [[ $check == true ]] && { echo "Run omarchy-drift update to install them."; return 0; }

  before=$(git -C "$ROOT" rev-parse --short HEAD)
  git -C "$ROOT" pull -q --ff-only ||
    die "could not fast-forward $ROOT (local changes or a diverged branch); resolve it there with git"
  after=$(git -C "$ROOT" rev-parse --short HEAD)

  hooks_before=$(cat "$HOOK_ROOT"/*/omarchy-drift 2>/dev/null | sha256sum)
  # The new code does the refresh, so hooks match the version just pulled.
  "$SELF" setup >/dev/null 2>&1 || echo "Warning: refreshing the hooks failed; run omarchy-drift setup"
  hooks_after=$(cat "$HOOK_ROOT"/*/omarchy-drift 2>/dev/null | sha256sum)
  echo "Updated $before -> $after: $("$SELF" --version)."
  [[ $hooks_before != "$hooks_after" ]] && echo "The hooks were refreshed too."
  return 0
}
