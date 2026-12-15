#!/bin/bash
# Build a flat apt repository. Sign its Release file on the offline signing host.
set -euo pipefail
layout=$1
out=$2
version=$3
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
test -x "$layout/omux"
grep -q '"managed":true' "$layout/resources/app/package.json"
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
mkdir -p "$root"/{opt/omux,usr/bin,usr/share/applications,DEBIAN} "$out"
cp -R "$layout/." "$root/opt/omux/"
chmod -R u=rwX,go=rX "$root/opt"
ln -s /opt/omux/omux "$root/usr/bin/omux"
cat > "$root/usr/share/applications/omux.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=Omux
Exec=/opt/omux/omux %u
Icon=/opt/omux/resources/app/dist/omux-icon.png
Terminal=false
Categories=Development;TerminalEmulator;
MimeType=x-scheme-handler/app.omux.desktop;
DESKTOP
cat > "$root/DEBIAN/control" <<CONTROL
Package: omux
Version: $version
Architecture: amd64
Section: utils
Priority: optional
Maintainer: Omnix <releases@omni-x.co.in>
Depends: libc6 (>= 2.31), libgtk-3-0, libnss3, libasound2, libgbm1, libxss1, libx11-6, libatk-bridge2.0-0, libdrm2, libxkbcommon0, libxcomposite1, libxdamage1, libxfixes3, libxrandr2, libxcb1, libxext6, libcups2, libdbus-1-3
Description: Omux terminal workspaces with mobile access
CONTROL
cd "$out"
pkg=omux_${version}_amd64.deb
dpkg-deb -Zgzip -z4 --root-owner-group --build "$root" "$pkg"
{
  cat "$root/DEBIAN/control"
  echo "Filename: ./$pkg"
  echo "Size: $(stat -c%s "$pkg")"
  echo "SHA256: $(sha256sum "$pkg" | cut -d' ' -f1)"
  echo
} > Packages
gzip -n -c Packages > Packages.gz
{
  echo "Origin: Omux"
  echo "Label: Omux"
  echo "Architectures: amd64"
  echo "Date: $(date -Ru)"
  echo "Valid-Until: $(date -Ru -d '+30 days')"
  echo "SHA256:"
  for f in Packages Packages.gz; do
    echo " $(sha256sum "$f" | cut -d' ' -f1) $(stat -c%s "$f") $f"
  done
} > Release
