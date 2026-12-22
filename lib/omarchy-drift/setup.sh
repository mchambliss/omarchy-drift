# shellcheck shell=bash

HOOKS=(post-update post-boot)
HOOK_ROOT=${XDG_CONFIG_HOME:-$HOME/.config}/omarchy/hooks
UNIT_DIR=${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user
TIMER=omarchy-drift.timer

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

# The timer keeps checks running if Omarchy ever stops calling its hooks.
install_timer() {
  if ! command -v systemctl >/dev/null; then
    echo "Timer: skipped (no systemctl); the hooks still run"
    return
  fi
  mkdir -p "$UNIT_DIR" || { echo "Timer: could not create $UNIT_DIR"; return; }
  cat >"$UNIT_DIR/omarchy-drift.service" <<EOF
[Unit]
Description=omarchy-drift check, in case Omarchy's hooks didn't run

[Service]
Type=oneshot
ExecStart=timeout -k 5 60 "$SELF" check --hook timer
Nice=10
EOF
  cat >"$UNIT_DIR/$TIMER" <<EOF
[Unit]
Description=Run omarchy-drift hourly and after boot

[Timer]
OnBootSec=15min
OnUnitActiveSec=1h

[Install]
WantedBy=timers.target
EOF
  if timeout 15 systemctl --user daemon-reload >/dev/null 2>&1 &&
     timeout 15 systemctl --user enable --now "$TIMER" >/dev/null 2>&1; then
    echo "Timer: $UNIT_DIR/$TIMER (hourly)"
  else
    echo "Timer: written but not enabled (no user session?); run: systemctl --user enable --now $TIMER"
  fi
}

remove_timer() {
  [[ -f $UNIT_DIR/$TIMER || -f $UNIT_DIR/omarchy-drift.service ]] || return 0
  command -v systemctl >/dev/null && timeout 15 systemctl --user disable --now "$TIMER" >/dev/null 2>&1
  rm -f "$UNIT_DIR/$TIMER" "$UNIT_DIR/omarchy-drift.service"
  command -v systemctl >/dev/null && timeout 15 systemctl --user daemon-reload >/dev/null 2>&1
  echo "Removed timer: $UNIT_DIR/$TIMER"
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
  install_timer
  mkdir -p "$STATE"
  [[ -f $STATE/post-update-version ]] || omarchy_version >"$STATE/post-update-version"
  if catalog_ok; then
    track_local "$(entries_json)"
    drift >/dev/null 2>&1
  fi
  printf '\nAgent for summaries: %s (change "agent" in %s)\n' "$(agent_name)" "$(tilde "$SETTINGS")"
  printf 'Record a customization with: omarchy-drift record --help\n'
}

cmd_uninstall() {
  local h
  for h in "${HOOKS[@]}"; do
    rm -f "$HOOK_ROOT/$h.d/omarchy-drift" && echo "Removed hook: $HOOK_ROOT/$h.d/omarchy-drift"
  done
  remove_timer
  if [[ ${1:-} == --purge ]]; then
    rm -rf "$STATE" && echo "Removed state: $STATE"
  fi
  echo "Your catalog and settings stay in $CONFIG."
}

cmd_doctor() {
  local ok=true tool h agent rc work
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
  local ran current
  ran=$(cat "$STATE/post-update-version" 2>/dev/null)
  current=$(omarchy_version)
  if [[ -n $ran && $ran != "$current" ]]; then
    mark warn "post-update hook last ran on Omarchy $ran, but Omarchy is now $current"
  fi
  if [[ -f $UNIT_DIR/$TIMER ]] && timeout 5 systemctl --user is-active --quiet "$TIMER" 2>/dev/null; then
    mark ok "hourly timer"
  else
    mark FAIL "hourly timer not active (run: omarchy-drift setup)"
  fi
  if [[ -r $STATE/log ]]; then mark ok "last run: $(tail -1 "$STATE/log")"; fi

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
