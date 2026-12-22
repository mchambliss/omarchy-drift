# omarchy-drift

Know when an Omarchy update changes something you've customized.

You clone a shell plugin, override a Hyprland default, or build on an Omarchy
script. Then `omarchy update` changes the upstream code underneath it, and
your customization quietly breaks or goes stale. omarchy-drift keeps a catalog
of what you've customized and what upstream code each change depends on. After
every update (and at login) it checks that code, and your own files the
update's migrations may have rewritten. When something changed:

1. It prints a note in the update terminal.
2. It asks an AI agent of your choice (Claude Code, Codex or Antigravity) to
   summarize what changed and whether it likely matters.
3. It sends a notification. Click it to open an agent session that works
   through the changes with you.

It never changes anything on its own.

> Unofficial: not part of or endorsed by the Omarchy project.

## Built not to break your update

- The hooks have a 10-second limit and always exit 0. The check itself needs no
  AI and takes well under a second.
- The AI summary runs in the background, after the hook has returned.
- If the agent is missing, signed out, out of usage, slow or returns nonsense,
  the report leaves the summary out, says why, and the notification still goes
  out.
- Missing tools, a broken catalog or a second run at the same time are logged
  and skipped.
- Each change is announced once. Later updates remind you in the terminal; logins
  stay silent.

## Even if Omarchy's hooks stop working

A big Omarchy release could change how hooks run, and a check that never runs
looks just like "nothing changed". So omarchy-drift doesn't rely on the hooks
alone: a systemd user timer runs the same check hourly and 15 minutes after
boot. If Omarchy's version changes without the post-update hook having run, it
sends a one-time alert, and `omarchy-drift doctor` shows it too. The timer
skips any run that would land in the middle of an update.

## Your own files

Updates sometimes run migrations that rewrite files in `~/.config`. Every real
file listed in a customization's `files` is watched: each check keeps its hash
and a copy. If one changes or disappears during an update in which Omarchy ran
migrations, it's flagged (with the migrations that ran) and the version from
before the update is kept in `~/.local/state/omarchy-drift/local/before-update/`
so you can compare or restore it. Changes seen at login or by the timer are
taken to be your own edits. Flags stay until `omarchy-drift accept`.

## Install

```sh
git clone https://github.com/mchambliss/omarchy-drift.git
cd omarchy-drift
./install.sh
```

This installs `omarchy-drift` into `~/.local/bin`, creates
`~/.config/omarchy-drift/` with an empty catalog and settings, and adds
`post-update` and `post-boot` hooks in `~/.config/omarchy/hooks/`, and an
hourly `omarchy-drift.timer` in `~/.config/systemd/user/`.
Use `./install.sh --link` to run from the checkout so `git pull` updates it.
`omarchy-drift doctor` checks that everything works, including the agent.

## Record your customizations

```sh
# A cloned shell plugin: save the diff from upstream to your copy
omarchy-drift record tray-expanded --title "Tray always expanded" --short Tray \
  --why "I want every tray icon visible" \
  --patch shell/plugins/bar/widgets/Tray.qml=~/.config/omarchy/plugins/me.tray/Tray.qml

# A Hyprland override that relies on an Omarchy tag name
omarchy-drift record window-memory --title "Remember window sizes" \
  --upstream default/hypr/workspace-modes.lua \
  --marker 'default/hypr/workspace-modes.lua=local OPENED_TAG = "omarchy-mode-opened"' \
  --file ~/.config/hypr/window-memory.lua
```

- `--upstream` watches an Omarchy file for any change.
- `--marker` checks that specific text is still in it: a setting, tag or
  command name your change assumes.
- `--patch` stores the diff to your edited copy and tests it against each new
  upstream version.
- `--this-host` limits an entry to the current machine.

Paths are relative to `/usr/share/omarchy` unless absolute. Easier still:
ask your AI agent to make the customization and record it. The bundled skill
(`share/omarchy-drift/SKILL.md`) tells it how.

## After an update

```sh
omarchy-drift status    # what changed, per customization
omarchy-drift report    # the last report, with the AI summary
omarchy-drift review    # start an agent session to work through it
omarchy-drift accept    # once you're done: make the current upstream the new baseline
```

## Settings

`~/.config/omarchy-drift/settings.json`:

| Key | Default | |
|---|---|---|
| `agent` | `auto` | `auto` (first of claude, codex, agy that is installed), `claude`, `codex`, `agy` or `none` |
| `timeout_seconds` | `120` | Limit for the AI summary |
| `models` | `{"claude": "haiku"}` | Model per agent; empty uses the agent's default |
| `review_dir` | | Where review sessions start. By default, the git repo the catalog is linked from, else the config folder |

Agents run headless with no tools for the summary, and with their normal
permission prompts for review sessions.

## One catalog per machine, or shared

By default each machine keeps its own catalog, and that's the safer choice
when your machines differ. The catalog records hashes of the Omarchy files on
the machine that recorded them. A machine on another Omarchy version, or with
different customizations, would compare against the wrong baseline and report
changes that aren't really there.

If your machines run the same Omarchy version with the same customizations,
you can share one catalog through a dotfiles repo instead. Link
`~/.config/omarchy-drift/catalog.json` (and `patches/`) from the repo;
omarchy-drift writes through the link, starts review sessions in that repo,
and reminds you to commit. Use `--this-host` for changes that belong on only
one machine, and `accept` on one machine at a time, committing in between.

## Test without an update

```sh
cp -R /usr/share/omarchy /tmp/fake-omarchy   # then edit a watched file
omarchy-drift check --foreground --simulate /tmp/fake-omarchy
```

Simulations use a throwaway state folder and send no notification. The test
suite (`tests/run.sh`) runs entirely in a temporary home with fake agents.

## Uninstall

```sh
./install.sh --uninstall   # removes hooks, timer and files; keeps your catalog
```

## License

MIT
