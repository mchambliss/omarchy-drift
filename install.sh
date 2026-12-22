#!/bin/bash
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: ./install.sh [--prefix <dir>] [--link] [--no-setup]
       ./install.sh --uninstall [--prefix <dir>]

  --prefix     Where to install (default ~/.local; packages use /usr)
  --link       Link to this checkout instead of copying, so `git pull` updates it
  --no-setup   Install the files only; don't create the catalog or hooks
  --uninstall  Remove the hooks and installed files; keeps your catalog and state

DESTDIR is honored for packaging and implies --no-setup.
USAGE
}

src=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
prefix=$HOME/.local
link=false
setup=true
uninstall=false
destdir=${DESTDIR:-}

while (($#)); do
  case $1 in
    --prefix) prefix=${2:?--prefix needs a folder}; shift 2 ;;
    --link) link=true; shift ;;
    --no-setup) setup=false; shift ;;
    --uninstall) uninstall=true; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "install.sh: unknown option $1" >&2; usage >&2; exit 2 ;;
  esac
done
[[ -n $destdir ]] && setup=false

bin=$destdir$prefix/bin/omarchy-drift
lib=$destdir$prefix/lib/omarchy-drift
share=$destdir$prefix/share/omarchy-drift

if [[ $uninstall == true ]]; then
  [[ -x $bin ]] && "$bin" uninstall || true
  rm -rf "$bin" "$lib" "$share"
  echo "Removed omarchy-drift from $prefix."
  exit 0
fi

for tool in jq sha256sum patch flock diff timeout; do
  command -v "$tool" >/dev/null || { echo "install.sh: $tool is required" >&2; exit 1; }
done

rm -rf "$bin" "$lib" "$share"
if [[ $link == true ]]; then
  mkdir -p "$(dirname "$bin")"
  ln -s "$src/bin/omarchy-drift" "$bin"
else
  install -Dm755 "$src/bin/omarchy-drift" "$bin"
  for file in "$src"/lib/omarchy-drift/*; do install -Dm644 "$file" "$lib/$(basename "$file")"; done
  for file in "$src"/share/omarchy-drift/*; do install -Dm644 "$file" "$share/$(basename "$file")"; done
fi
echo "Installed omarchy-drift to $prefix/bin$([[ $link == true ]] && echo " (linked to $src)")."

if [[ $setup == true ]]; then
  echo
  "$bin" setup
fi

case ":$PATH:" in
  *":$prefix/bin:"*) ;;
  *) echo; echo "Note: $prefix/bin is not on your PATH; add it to run omarchy-drift by name." ;;
esac
