#!/bin/sh
set -eu
umask 077
[ "$(uname -sm)" = "Linux x86_64" ] || { echo 'Requires x86-64 Linux.' >&2; exit 1; }
[ "$(id -u)" != 0 ] || { echo 'Install as your regular desktop user.' >&2; exit 1; }
case "${1:-}" in
  /UPDATEPID=*)
    pid=${1#/UPDATEPID=}
    case "$pid" in ''|*[!0-9]*) exit 1;; esac
    for n in $(seq 1 60); do
      kill -0 "$pid" 2>/dev/null || break
      sleep 1
    done
    if kill -0 "$pid" 2>/dev/null; then echo 'Quit Omux first.' >&2; exit 1; fi;;
  ''|--install-only) ;;
  *) exit 1;;
esac
base="$HOME/.local/opt/omux"
apps="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
mkdir -p "$base" "$apps" "$HOME/.local/bin"
stage=$(mktemp -d "$base/release.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
line=$(awk '/^__OMUX_ARCHIVE__$/ {print NR+1;exit}' "$0")
tail -n +"$line" "$0" | tar -xzf - -C "$stage"
test -x "$stage/omux"
test -x "$stage/resources/omux-node"
test -f "$stage/resources/app/dist/index.html"
ln -s "$stage" "$stage.next"
mv -Tf "$stage.next" "$base/current"
trap - EXIT
launcher="$HOME/.local/bin/omux"
if [ ! -e "$launcher" ] || [ "$(readlink "$launcher" || true)" = "$base/current/omux" ]; then
  ln -sfn "$base/current/omux" "$launcher"
fi
cat >"$apps/omux.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=Omux
Comment=Terminal workspaces and phone access
Exec="$base/current/omux" %u
Icon=$base/current/resources/app/dist/omux-icon.png
Terminal=false
Categories=Development;TerminalEmulator;
MimeType=x-scheme-handler/app.omux.desktop;
DESKTOP
if command -v xdg-mime >/dev/null; then
  xdg-mime default omux.desktop x-scheme-handler/app.omux.desktop || true
fi
echo "Installed Omux in $base/current"
if [ "${1:-}" != "--install-only" ]; then
  cd "$HOME"
  exec "$base/current/omux"
fi
exit 0
__OMUX_ARCHIVE__
