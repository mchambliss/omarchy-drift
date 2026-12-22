#!/bin/bash
# Runs every test in a throwaway home with a fake Omarchy tree, fake agents and
# a PATH holding only the tools omarchy-drift needs, so nothing real is touched.
set -uo pipefail

REPO=$(cd "$(dirname "$0")/.." && pwd)
BIN=$REPO/bin/omarchy-drift
T=$(mktemp -d -t omarchy-drift-test.XXXXXX)
trap 'rm -rf "$T"' EXIT
passed=0 failed=0

pass() { passed=$((passed + 1)); echo "ok    $1"; }
fail() { failed=$((failed + 1)); echo "FAIL  $1"; }
expect() { local name=$1; shift; if "$@" >/dev/null 2>&1; then pass "$name"; else fail "$name"; fi; }
contains() { grep -qF -- "$2" "$1" 2>/dev/null; }

TOOLS=(bash sh env jq sha256sum patch flock diff timeout mktemp cat cut date dirname basename readlink
  grep sed head tail tr wc mkdir rm cp mv install hostname sort uniq setsid sleep chmod ln git touch find
  awk less kill ps id true false tee seq)
mkdir -p "$T/sandbox" "$T/fake"
for tool in "${TOOLS[@]}"; do
  path=$(command -v "$tool") && ln -sf "$path" "$T/sandbox/$tool"
done

export HOME=$T/home
export TERM=xterm-256color
export PATH=$T/fake:$T/sandbox
export OMARCHY_PATH=$T/omarchy
export OMARCHY_DRIFT_HOSTNAME=testhost
export OMARCHY_DRIFT_OMARCHY_VERSION=1.0.0
export OMARCHY_DRIFT_BOOT_DELAY=0
unset XDG_CONFIG_HOME XDG_STATE_HOME OMARCHY_DRIFT_CONFIG OMARCHY_DRIFT_STATE OMARCHY_DRIFT_AGENT OMARCHY_DRIFT_NO_NOTIFY
CONFIG=$HOME/.config/omarchy-drift
STATE=$HOME/.local/state/omarchy-drift
HOOKS=$HOME/.config/omarchy/hooks
mkdir -p "$HOME"

fake() {
  printf '#!/bin/bash\n%s\n' "$2" >"$T/fake/$1"
  chmod +x "$T/fake/$1"
}
unfake() { rm -f "$T/fake/$1"; }
drift() { "$BIN" "$@"; }
settings() { jq "$1" "$CONFIG/settings.json" >"$T/s.json" && mv "$T/s.json" "$CONFIG/settings.json"; }
recheck() { rm -f "$STATE/reported"; drift check --hook post-update --foreground >"$T/out" 2>&1; }

mkdir -p "$OMARCHY_PATH/shell/plugins/bar/widgets" "$OMARCHY_PATH/default/hypr" "$OMARCHY_PATH/bin"
seq 1 40 | sed 's/^/  line /' >"$OMARCHY_PATH/shell/plugins/bar/widgets/Tray.qml"
sed -i 's/  line 20/  property bool drawerOpen: false/' "$OMARCHY_PATH/shell/plugins/bar/widgets/Tray.qml"
printf 'local OPENED_TAG = "omarchy-mode-opened"\nreturn {}\n' >"$OMARCHY_PATH/default/hypr/workspace-modes.lua"
printf '#!/bin/bash\necho hook\n' >"$OMARCHY_PATH/bin/omarchy-hook"
mkdir -p "$HOME/.config/omarchy/plugins/me.tray"
sed 's/drawerOpen: false/drawerOpen: true/' "$OMARCHY_PATH/shell/plugins/bar/widgets/Tray.qml" >"$HOME/.config/omarchy/plugins/me.tray/Tray.qml"

mkdir -p "$HOME/.claude" "$HOME/.codex/skills" "$HOME/.agents/skills/omarchy-drift"
ln -s /elsewhere/share/omarchy-drift "$HOME/.codex/skills/omarchy-drift"
echo mine >"$HOME/.agents/skills/omarchy-drift/SKILL.md"

echo "# setup"
drift setup >"$T/out" 2>&1
expect "setup exits 0" test $? -eq 0
expect "setup creates the catalog" jq -e '.schema == 1 and .customizations == []' "$CONFIG/catalog.json"
expect "setup creates settings with agent auto" jq -e '.agent == "auto"' "$CONFIG/settings.json"
expect "setup installs both hooks, executable" test -x "$HOOKS/post-update.d/omarchy-drift" -a -x "$HOOKS/post-boot.d/omarchy-drift"
expect "hooks call this binary by absolute path" contains "$HOOKS/post-update.d/omarchy-drift" "$BIN"
expect "setup links the skill where the agent finds it" contains "$HOME/.claude/skills/omarchy-drift/SKILL.md" "name: omarchy-drift"
expect "a stale omarchy-drift link is replaced" test "$(readlink "$HOME/.codex/skills/omarchy-drift")" == "$REPO/share/omarchy-drift"
expect "a skill folder of your own is kept" contains "$HOME/.agents/skills/omarchy-drift/SKILL.md" "mine"
expect "and setup says so" contains "$T/out" "$HOME/.agents/skills/omarchy-drift (kept"
expect "agents that aren't there get no folder" test ! -e "$HOME/.gemini"
echo '{"agent":"claude"}' >"$CONFIG/settings.json"
drift setup >/dev/null 2>&1
expect "setup again doesn't nest links" test ! -e "$REPO/share/omarchy-drift/omarchy-drift"
expect "setup again keeps existing settings" jq -e '.agent == "claude"' "$CONFIG/settings.json"
echo '{"agent":"none"}' >"$CONFIG/settings.json"
drift doctor --no-agent >"$T/out" 2>&1
expect "doctor passes after setup" test $? -eq 0
expect "doctor finds the skill" contains "$T/out" "ok    ~/.claude/skills/omarchy-drift"
expect "doctor points out a skill that isn't ours" contains "$T/out" "warn  ~/.agents/skills/omarchy-drift was not made by omarchy-drift"
rm "$HOME/.claude/skills/omarchy-drift"
ln -s /elsewhere/mine "$HOME/.claude/skills/omarchy-drift"
drift setup >/dev/null 2>&1
expect "someone else's link is kept" test "$(readlink "$HOME/.claude/skills/omarchy-drift")" == /elsewhere/mine
rm "$HOME/.claude/skills/omarchy-drift"
drift doctor --no-agent >"$T/out2" 2>&1
expect "doctor notices a missing link" contains "$T/out2" "/.claude/skills/omarchy-drift is missing or out of date"
drift setup >/dev/null 2>&1
expect "doctor lists the agent" contains "$T/out" "none: reports are written without an AI summary"

echo "# record"
drift record tray-expanded >/dev/null 2>&1
expect "a new id needs --title" test $? -ne 0
drift record Bad_Id --title x >/dev/null 2>&1
expect "ids must be kebab-case" test $? -ne 0
drift record wm --title "Window memory" --marker default/hypr/workspace-modes.lua=nonexistent >/dev/null 2>&1
expect "a marker that isn't in the file is refused" test $? -ne 0
cp "$OMARCHY_PATH/default/hypr/workspace-modes.lua" "$T/same.lua"
drift record same --title Same --patch default/hypr/workspace-modes.lua="$T/same.lua" >/dev/null 2>&1
expect "a patch identical to upstream is refused" test $? -ne 0
drift record tray-expanded --title "Tray always expanded" --short Tray --why "See every icon" \
  --patch "$OMARCHY_PATH/shell/plugins/bar/widgets/Tray.qml=~/.config/omarchy/plugins/me.tray/Tray.qml" >"$T/out" 2>&1
expect "record with --patch succeeds" test $? -eq 0
expect "the patch is saved" contains "$CONFIG/patches/tray-expanded.patch" "+  property bool drawerOpen: true"
expect "the patch entry is complete" jq -e '.customizations[0] | .patch == {path: "patches/tray-expanded.patch",
  upstream: "shell/plugins/bar/widgets/Tray.qml", local: "~/.config/omarchy/plugins/me.tray/Tray.qml"}
  and (.upstream.files | length == 1) and (has("hosts") | not)' "$CONFIG/catalog.json"
drift record window-memory --title "Window memory" --short "Window memory" \
  --upstream default/hypr/workspace-modes.lua \
  --marker 'default/hypr/workspace-modes.lua=local OPENED_TAG = "omarchy-mode-opened"' \
  --file ~/.config/hypr/window-memory.lua --this-host >/dev/null 2>&1
expect "record with marker and --this-host" jq -e '.customizations[1] | .hosts == ["testhost"]
  and (.upstream.markers | length == 1) and .files == ["~/.config/hypr/window-memory.lua"]' "$CONFIG/catalog.json"
drift record elsewhere --title "Other machine" --upstream bin/omarchy-hook >/dev/null 2>&1
jq '.customizations[2].hosts = ["otherhost"]' "$CONFIG/catalog.json" >"$T/c" && mv "$T/c" "$CONFIG/catalog.json"
drift record window-memory --why "Remember sizes" >/dev/null 2>&1
expect "record merges into an existing entry" jq -e '.customizations[1] | .why == "Remember sizes" and .title == "Window memory"' "$CONFIG/catalog.json"

echo "# check, no changes"
drift check --hook post-update >"$T/out" 2>&1
expect "check exits 0" test $? -eq 0
expect "check says nothing changed" contains "$T/out" "no customized upstream files changed"
expect "plain text when not in a terminal" bash -c "! grep -q \$'\\e' '$T/out'"
COLORTERM=truecolor OMARCHY_DRIFT_COLOR=always drift check --hook post-update >"$T/out" 2>&1
expect "all clear starts in neon green" bash -c "grep -q \$'\\e\\[1;38;2;120;192;48mO' '$T/out'"
expect "and ends in the last neon stop" bash -c "grep -q \$'\\e\\[1;38;2;192;232;72m\\.' '$T/out'"
COLORTERM='' OMARCHY_DRIFT_COLOR=always drift check --hook post-update >"$T/out" 2>&1
expect "256-color fallback without truecolor" bash -c "grep -q \$'\\e\\[1;38;5;107mO' '$T/out'"
TERM=dumb OMARCHY_DRIFT_COLOR=always COLORTERM=truecolor drift check --hook post-update >"$T/out" 2>&1
expect "forcing color overrides TERM=dumb" bash -c "grep -q \$'\\e\\[1;38;2;120;192;48mO' '$T/out'"
NO_COLOR=1 OMARCHY_DRIFT_COLOR=always drift check --hook post-update >"$T/out" 2>&1
expect "NO_COLOR wins" bash -c "! grep -q \$'\\e' '$T/out'"
expect "baseline copies are kept" test -f "$STATE/baseline/shell/plugins/bar/widgets/Tray.qml"
drift status >"$T/out" 2>&1
expect "status shows ok" contains "$T/out" "ok           Tray"
expect "status leaves out other machines' entries" bash -c "! grep -q 'Other machine' '$T/out'"

echo "# check, upstream changed"
sed -i 's/  line 19/  line nineteen/; s/  line 21/  line twenty-one/' "$OMARCHY_PATH/shell/plugins/bar/widgets/Tray.qml"
sed -i 's/omarchy-mode-opened/omarchy-floating-opened/' "$OMARCHY_PATH/default/hypr/workspace-modes.lua"
echo "# changed" >>"$OMARCHY_PATH/bin/omarchy-hook"
export OMARCHY_DRIFT_NO_NOTIFY=1
echo '{"agent":"none"}' >"$CONFIG/settings.json"
COLORTERM=truecolor OMARCHY_DRIFT_COLOR=always drift check --hook post-update --foreground >"$T/out" 2>&1
expect "check exits 0 with changes" test $? -eq 0
expect "the alert starts in flame red" bash -c "grep -q \$'\\e\\[1;38;2;160;35;10mO' '$T/out'"
expect "and ends white-hot" bash -c "grep -q \$'\\e\\[1;38;2;255;241;168m:' '$T/out'"
expect "the terminal note lists the tray" contains "$T/out" "Tray always expanded (patch applies only with heavy fuzz)"
expect "the terminal note flags the broken marker" contains "$T/out" "Window memory [an assumption no longer holds]"
expect "other machines' entries are ignored" bash -c "! grep -q 'Other machine' '$T/out'"
expect "a report is written" contains "$STATE/report.md" "2 customized area(s) changed upstream"
expect "the report says the AI summary is off" contains "$STATE/report.md" "AI summary is off (agent: none)."
expect "diffs come from the baseline copy" contains "$STATE/diffs.md" "+  line nineteen"
drift status >"$T/out" 2>&1
expect "status marks the broken one" contains "$T/out" "BROKEN       Window memory"
expect "status marks the changed one" contains "$T/out" "changed      Tray"

echo "# repeated checks"
drift check --hook post-update >"$T/out" 2>&1
expect "a repeat after an update gives a reminder" contains "$T/out" "still need review"
COLORTERM=truecolor OMARCHY_DRIFT_COLOR=always drift check --hook post-update >"$T/out" 2>&1
expect "the reminder is in flame colors" bash -c "grep -q \$'\\e\\[1;38;2;160;35;10mO' '$T/out'"
drift check --hook post-boot >"$T/out" 2>&1
expect "a repeat at login is silent" test ! -s "$T/out"
expect "the repeat is logged" contains "$STATE/log" "[post-boot] drift already reported (2)"

echo "# agents"
echo '{"agent":"claude","timeout_seconds":10}' >"$CONFIG/settings.json"
fake claude "cat >'$T/claude.in'; echo \"\$@\" >'$T/claude.args'; printf -- '- **Tray**: changed. Impact: review, context moved.\n'"
recheck
expect "a working agent's summary is in the report" contains "$STATE/report.md" "## Summary (claude)"
expect "the summary text is kept" contains "$STATE/report.md" "Impact: review, context moved."
expect "the agent gets the diffs on stdin" contains "$T/claude.in" "+  line nineteen"
expect "claude runs headless with no tools" contains "$T/claude.args" "-p --tools  --strict-mcp-config"
expect "the model setting is passed" contains "$T/claude.args" "--model haiku"
fake claude 'echo lol'
recheck
expect "garbage output is left out" contains "$STATE/report.md" "came back empty or malformed"
fake claude 'echo "Error: not logged in. Run /login" >&2; exit 1'
recheck
expect "an auth failure is explained" contains "$STATE/report.md" "AI summary unavailable (claude: Error: not logged in. Run /login)."
fake claude 'sleep 300'
start=$(date +%s)
recheck
elapsed=$(($(date +%s) - start))
expect "a hanging agent is stopped at the limit" contains "$STATE/report.md" "no answer within 10s"
expect "and the check still finishes (${elapsed}s)" test "$elapsed" -lt 25
unfake claude
echo '{"agent":"codex"}' >"$CONFIG/settings.json"
recheck
expect "a missing agent is explained" contains "$STATE/report.md" "codex is not installed"
fake codex 'while (($#)); do [[ $1 == -o ]] && out=$2; shift; done; cat >/dev/null; printf -- "- **Tray**: codex says hi. Impact: none, fine.\n" >"$out"'
recheck
expect "codex output is read from its -o file" contains "$STATE/report.md" "codex says hi"
unfake codex
echo '{"agent":"gpt9"}' >"$CONFIG/settings.json"
recheck
expect "an unknown agent is explained" contains "$STATE/report.md" "unknown agent 'gpt9'"
echo '{"agent":"auto"}' >"$CONFIG/settings.json"
fake agy 'while (($#)); do [[ $1 == -p ]] && echo "$2" >'"'$T/agy.in'"'; shift; done; printf -- "- **Tray**: agy here. Impact: none, fine.\n"'
recheck
expect "auto picks the installed agent" contains "$STATE/report.md" "## Summary (agy)"
expect "agy gets the prompt as -p" contains "$T/agy.in" "+  line nineteen"
unfake agy

echo "# notification"
unset OMARCHY_DRIFT_NO_NOTIFY
echo '{"agent":"none"}' >"$CONFIG/settings.json"
fake omarchy-notification-send "printf '%s\n' \"\$@\" >'$T/notify.args'"
recheck
expect "the notification is sent" contains "$T/notify.args" "Omarchy update changed 2 customized area(s)"
expect "it names the short titles" contains "$T/notify.args" "Tray, Window memory. Click to review; nothing was changed."
expect "clicking it runs review" bash -c "grep -A2 -- '--exec' '$T/notify.args' | tr '\n' ' ' | grep -qF -- '--exec $BIN review'"

echo "# background summary"
fake systemd-run 'exit 1'
rm -f "$STATE/reported" "$STATE/report.md" "$T/notify.args"
start=$(date +%s)
drift check --hook post-update >/dev/null 2>&1
expect "the hook path returns at once" test $(($(date +%s) - start)) -le 2
for _ in $(seq 1 50); do [[ -f $T/notify.args ]] && break; sleep 0.2; done
expect "the summary still arrives through setsid" contains "$T/notify.args" "Omarchy update changed"
expect "the fallback is logged" contains "$STATE/log" "systemd-run failed; starting the summary with setsid"
fake claude 'sleep 5'
echo '{"agent":"claude","timeout_seconds":10}' >"$CONFIG/settings.json"
rm -f "$STATE/reported"
drift check --hook post-update >/dev/null 2>&1
drift check --hook post-boot >/dev/null 2>&1
expect "a running background summary doesn't block the next check" bash -c "! tail -1 '$STATE/log' | grep -q 'another check is running'"
unfake claude
echo '{"agent":"none"}' >"$CONFIG/settings.json"
unfake systemd-run
unfake omarchy-notification-send
export OMARCHY_DRIFT_NO_NOTIFY=1

echo "# review"
mkdir -p "$T/dotfiles"
git -C "$T/dotfiles" init -q
mv "$CONFIG/catalog.json" "$T/dotfiles/catalog.json"
ln -s "$T/dotfiles/catalog.json" "$CONFIG/catalog.json"
fake xdg-terminal-exec "echo \"cwd=\$PWD\" >'$T/term'; printf '%s\n' \"\$@\" >>'$T/term'"
fake claude 'exit 0'
echo '{"agent":"claude"}' >"$CONFIG/settings.json"
drift review </dev/null >/dev/null 2>&1
expect "review opens a terminal with the agent" contains "$T/term" "claude"
expect "the prompt points at the skill" contains "$T/term" "Read $REPO/share/omarchy-drift/SKILL.md and let's work through the changes"
expect "the prompt points at the report" contains "$T/term" "$STATE/report.md"
expect "it starts in the repo the catalog is linked from" contains "$T/term" "cwd=$T/dotfiles"
echo '{"agent":"none"}' >"$CONFIG/settings.json"
rm -f "$T/term"
drift review </dev/null >/dev/null 2>&1
expect "with no agent it shows the report instead" contains "$T/term" "report"
unfake claude
unfake xdg-terminal-exec

echo "# accept"
drift accept nope >/dev/null 2>&1
expect "accepting an unknown id fails" test $? -ne 0
drift accept >"$T/out" 2>&1
expect "accept succeeds" test $? -eq 0
expect "the linked catalog stays a link" test -L "$CONFIG/catalog.json"
expect "the new hash is stored" jq -e --arg h "$(sha256sum "$OMARCHY_PATH/shell/plugins/bar/widgets/Tray.qml" | cut -d' ' -f1)" \
  '.customizations[0].upstream.files["shell/plugins/bar/widgets/Tray.qml"] == $h' "$T/dotfiles/catalog.json"
expect "a broken marker is still reported" contains "$T/out" "window-memory: local OPENED_TAG"
expect "accept points at the repo to commit in" contains "$T/out" "commit it there"
expect "other machines' entries keep their baseline" jq -e --arg h "$(sha256sum "$OMARCHY_PATH/bin/omarchy-hook" | cut -d' ' -f1)" \
  '.customizations[2].upstream.files["bin/omarchy-hook"] != $h' "$T/dotfiles/catalog.json"

echo "# simulate"
cp -R "$OMARCHY_PATH" "$T/sim"
echo "# sim" >>"$T/sim/shell/plugins/bar/widgets/Tray.qml"
before=$(sha256sum "$STATE/log")
drift check --hook post-update --foreground --simulate "$T/sim" >"$T/out" 2>&1
expect "simulate reports the simulated change" contains "$T/out" "Tray always expanded"
expect "a foreground run prints the report path" contains "$T/out" "Report: "
expect "simulate leaves the real state alone" test "$(sha256sum "$STATE/log")" == "$before"

echo "# robustness"
cp "$T/dotfiles/catalog.json" "$T/good.json"
echo '{oops' >"$T/dotfiles/catalog.json"
drift check --hook post-update >"$T/out" 2>&1
expect "a broken catalog doesn't fail the check" test $? -eq 0
expect "and is logged" contains "$STATE/log" "skipped: catalog is not valid"
cp "$T/good.json" "$T/dotfiles/catalog.json"
mkdir -p "$T/nojq"
for tool in "$T"/sandbox/*; do [[ $(basename "$tool") == jq ]] || ln -sf "$(readlink "$tool")" "$T/nojq/"; done
PATH=$T/nojq "$BIN" check --hook post-update >"$T/out" 2>&1
expect "a missing tool doesn't fail the check" test $? -eq 0
expect "and is logged" contains "$STATE/log" "skipped: jq is missing"
drift check --bogus >/dev/null 2>&1
expect "an unknown option doesn't fail the check" test $? -eq 0
(exec 9>"$STATE/check.lock"; flock 9; sleep 3) &
sleep 0.5
drift check --hook post-update >/dev/null 2>&1
expect "a concurrent check is skipped" contains "$STATE/log" "skipped: another check is running"
wait

echo "# hooks"
bash "$HOOKS/post-update.d/omarchy-drift" >"$T/out" 2>&1
expect "the installed hook runs the check" contains "$T/out" "Omarchy drift:"
printf '#!/bin/bash\nsleep 60\n' >"$T/hang"
chmod +x "$T/hang"
sed "s|^bin=.*|bin=$T/hang|" "$HOOKS/post-update.d/omarchy-drift" >"$T/hook-hang"
start=$(date +%s)
bash "$T/hook-hang"
rc=$?
elapsed=$(($(date +%s) - start))
expect "a hanging check is cut off by the hook (${elapsed}s, exit $rc)" test "$rc" -eq 0 -a "$elapsed" -le 13
sed "s|^bin=.*|bin=$T/missing|" "$HOOKS/post-update.d/omarchy-drift" >"$T/hook-missing"
bash "$T/hook-missing"
expect "a hook with omarchy-drift uninstalled exits 0" test $? -eq 0

echo "# markers in your own files"
mkdir -p "$HOME/.config/hypr"
printf 'hl.config({ cursor = { no_warps = true } })\n' >"$HOME/.config/hypr/looknfeel.lua"
drift record cursor --title "No cursor warps" --short Cursor --marker "$HOME/.config/hypr/looknfeel.lua=no_warps = true" >/dev/null 2>&1
expect "a marker in your file is stored with ~/" jq -e '.customizations[] | select(.id == "cursor") | .upstream.markers == [{file: "~/.config/hypr/looknfeel.lua", contains: "no_warps = true"}]' "$T/dotfiles/catalog.json"
drift status >"$T/out" 2>&1
expect "it is ok while the change is there" contains "$T/out" "ok           Cursor"
echo "-- reset by a migration" >"$HOME/.config/hypr/looknfeel.lua"
rm -f "$STATE/reported"
drift check --hook post-update --foreground >"$T/out" 2>&1
expect "a missing change is flagged" contains "$T/out" "No cursor warps [your change is missing]"
expect "and not as a broken upstream assumption" bash -c "! grep -q 'No cursor warps.*assumption' '$T/out'"
expect "the report names the file" contains "$STATE/report.md" "no longer found in \`~/.config/hypr/looknfeel.lua\`: \`no_warps = true\`"
drift status >"$T/out" 2>&1
expect "status marks it broken" contains "$T/out" "BROKEN       Cursor"
printf 'hl.config({ cursor = { no_warps = true } })\n' >"$HOME/.config/hypr/looknfeel.lua"
drift status >"$T/out" 2>&1
expect "restoring the change clears it" contains "$T/out" "ok           Cursor"

echo "# update"
G=(git -c user.name=test -c user.email=test@example.invalid -c init.defaultBranch=main)
cp -R "$REPO" "$T/origin"
rm -rf "$T/origin/.git"
"${G[@]}" -C "$T/origin" init -q
"${G[@]}" -C "$T/origin" add -A
"${G[@]}" -C "$T/origin" commit -qm "initial"
"${G[@]}" clone -q "$T/origin" "$T/install"
UP=$T/install/bin/omarchy-drift
"$UP" update >"$T/out" 2>&1
expect "an up-to-date checkout says so" contains "$T/out" "is up to date."
sed -i 's/^VERSION=.*/VERSION=9.9.9/' "$T/origin/bin/omarchy-drift"
"${G[@]}" -C "$T/origin" commit -qam "Release 9.9.9"
"$UP" update --check >"$T/out" 2>&1
expect "--check lists the new commit" contains "$T/out" "Release 9.9.9"
expect "--check changes nothing" bash -c "! grep -q 9.9.9 '$T/install/bin/omarchy-drift'"
"$UP" update >"$T/out" 2>&1
expect "update pulls the new version" contains "$T/out" "omarchy-drift 9.9.9."
expect "and refreshes the hooks to point at it" contains "$HOOKS/post-update.d/omarchy-drift" "$T/install/bin/omarchy-drift"
expect "and the skill link too" test "$(readlink "$HOME/.claude/skills/omarchy-drift")" == "$T/install/share/omarchy-drift"
expect "it reports the hook refresh" contains "$T/out" "The hooks were refreshed too."
echo "# local edit" >>"$T/install/bin/omarchy-drift"
sed -i 's/^VERSION=.*/VERSION=10.0.0/' "$T/origin/bin/omarchy-drift"
"${G[@]}" -C "$T/origin" commit -qam "Release 10"
"$UP" update >"$T/out" 2>&1
expect "local changes block the update" test $? -ne 0
expect "with an explanation" contains "$T/out" "could not fast-forward"
"$REPO/install.sh" --prefix "$T/copy" --no-setup >/dev/null 2>&1
"$T/copy/bin/omarchy-drift" update >"$T/out" 2>&1
expect "a copied install explains how to update" contains "$T/out" "is a copy. Update your clone with git pull"
drift setup >/dev/null 2>&1

echo "# renamed machine"
cp "$CONFIG/catalog.json" "$T/catalog.keep"
jq '.customizations |= map(select(.hosts))' "$T/catalog.keep" >"$CONFIG/catalog.json"
OMARCHY_DRIFT_HOSTNAME=renamed drift doctor --no-agent >"$T/out" 2>&1
rc=$?
expect "doctor warns when no entry names this host" contains "$T/out" "nothing is watched on renamed; entries name only: otherhost, testhost"
expect "but still passes" test "$rc" -eq 0
OMARCHY_DRIFT_HOSTNAME=renamed drift status >"$T/out" 2>&1
expect "status says the same instead of 'no customizations'" contains "$T/out" "If this machine was renamed"
drift doctor --no-agent >"$T/out" 2>&1
cp "$T/catalog.keep" "$CONFIG/catalog.json"
expect "no warning on a matching host" bash -c "! grep -q 'nothing is watched' '$T/out'"
OMARCHY_DRIFT_HOSTNAME=renamed drift doctor --no-agent >"$T/out" 2>&1
expect "an entry for every machine still counts" bash -c "! grep -q 'nothing is watched' '$T/out'"

echo "# uninstall"
drift uninstall --purge >/dev/null 2>&1
expect "uninstall removes the hooks" test ! -e "$HOOKS/post-update.d/omarchy-drift" -a ! -e "$HOOKS/post-boot.d/omarchy-drift"
expect "uninstall removes the skill links" test ! -L "$HOME/.claude/skills/omarchy-drift" -a ! -L "$HOME/.codex/skills/omarchy-drift"
expect "but not a skill folder of your own" test -f "$HOME/.agents/skills/omarchy-drift/SKILL.md"
expect "--purge removes state" test ! -e "$STATE"
expect "the catalog is kept" test -f "$T/dotfiles/catalog.json"

echo
echo "$passed passed, $failed failed"
((failed == 0))
