---
name: omarchy-drift
description: Review Omarchy updates that changed upstream code the user has customized, and record new customizations in the omarchy-drift catalog. Use after `omarchy update` or an omarchy-drift notification, when a customized widget, binding or Hyprland behavior stops working, when asked "did the update break anything" or "check my customizations", and whenever you customize Omarchy for the user (record it).
---

# omarchy-drift

omarchy-drift keeps a catalog of the user's Omarchy customizations and, after
every `omarchy update` and at login, checks whether upstream changed the code
each one depends on. Your job is the judgment part: what changed, whether it
matters, and what the user wants to do about it.

Never change a customization, revert one, or accept a new baseline without the
user's go-ahead. Reviewing only reads.

## Where things are

- Catalog: `~/.config/omarchy-drift/catalog.json` (or `$OMARCHY_DRIFT_CONFIG/catalog.json`).
  Each entry has `id`, `title`, `why`, optional `hosts` (absent means every
  machine), `files` (the user's files holding the change; real files in it are
  watched for changes made by an update's migrations), `upstream.files`
  (Omarchy files it overrides or relies on, with their sha256 at baseline;
  paths are relative to `$OMARCHY_PATH`, normally `/usr/share/omarchy`, unless
  absolute), `upstream.markers` (text that must stay in an upstream file, or a
  `note` to read changes with in mind), optional `patch`
  (`{path, upstream, local}`: the diff from an upstream file to the user's
  edited copy), `checks` and `revert`.
- If `catalog.json` is a symlink (for example into a dotfiles repo), edit the
  file it points to and tell the user to commit there.
- State: `~/.local/state/omarchy-drift/`: `report.md` (the last report, with an
  AI summary if one was available), `diffs.md` (full upstream diffs),
  `baseline/` (each upstream file as it was at baseline), `local/before-update/`
  (the user's files as they were before an update changed them, at their full
  path), `log`.

## Review

1. **Start from the facts.** Read `report.md` and `diffs.md` if they exist, and
   run `omarchy-drift status`. `omarchy-drift status --json` gives, per
   affected customization, the changed and missing upstream files, the markers
   no longer found, whether its patch still applies, and `local_changes`: the
   user's own files that changed or disappeared during the update, with the
   migrations that ran.

2. **Understand each change.** For a changed file, diff the copy in
   `~/.local/state/omarchy-drift/baseline/<path>` against the current file. If
   there's no copy and the entry has a `patch`, rebuild the old upstream by
   reversing the patch on a copy of `patch.local`. Otherwise compare Omarchy
   versions in https://github.com/omacom/omarchy for that path. Decide
   whether the change touches what the customization relies on, and whether
   upstream now does the same thing itself.
   For a flagged file of the user's, diff
   `~/.local/state/omarchy-drift/local/before-update/<full path>` against the
   current file, and read the migrations that ran
   (`$OMARCHY_PATH/migrations/<name>`) to see what they meant to do.

3. **Check the live state.** Run each entry's `checks`. Checks written as
   instructions (open a window, click something) are for the user: list them.
   A check can fail without any upstream change, for example when a migration
   or `omarchy refresh` reset a file.

4. **Report.** One table: customization, status, what changed. Statuses:
   - `ok`: upstream unchanged and live checks pass.
   - `upstream changed, still compatible`: markers hold and any patch applies cleanly.
   - `upstream changed, needs attention`: a marker or file is gone, the patch
     doesn't apply (or only with fuzz), or upstream now covers it.
   - `live state missing`: a check failed.

   For each item that isn't `ok`, offer: **re-apply on the new upstream**
   (back up first; for a patched copy, re-copy the new upstream file and apply
   the patch, or port the change by hand), **go back to upstream** (follow
   `revert`), or **leave it**. For a user file a migration changed, also offer
   **restore it** from `local/before-update/`, merging in what the migration
   meant to add if that still matters.

## After changes

- Reload what changed (`hyprctl reload` then `hyprctl configerrors`;
  `omarchy restart shell` for shell plugins) and run the entry's checks.
- If a patched copy was re-applied, record the new patch:
  `omarchy-drift record <id> --patch <upstream>=<copy>`.
- When the user is satisfied, run `omarchy-drift accept` (or
  `omarchy-drift accept <id>...`). It stores the current upstream hashes and
  version and lists anything still flagged; fix a flagged marker or path in
  the catalog by hand.

## Recording a customization

Whenever you customize Omarchy for the user, record it in the same change:

```sh
omarchy-drift record <id> --title "<what it does>" --why "<why the user wants it>" \
  --upstream <omarchy file it overrides or relies on> \
  --marker <omarchy file>=<name it assumes, such as a tag or setting> \
  --file <the user's file> --revert "<how to go back>"
```

For an edited copy of an upstream file (a cloned shell plugin, for example),
use `--patch <upstream file>=<the copy>`. Use `--this-host` for a change that
only belongs on this machine. Fields `record` doesn't cover (`checks`, marker
`note`s) can be added to the entry with `jq` or an editor; keep the JSON valid.
`omarchy-drift record --help` lists every option.
