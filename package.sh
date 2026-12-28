#!/bin/bash
# Build a stand-alone app archive and a macOS installer with the optional fan service.
set -euo pipefail
cd "$(dirname "$0")"
bash ./build.sh
ver=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' build/MiniFan.app/Contents/Info.plist)
name="MiniFan-$ver-macOS-arm64"
out="$PWD/build"
work=$(mktemp -d "${TMPDIR:-/tmp}/MiniFanPkg.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/scripts" "$work/root/Applications" "$work/root/Library/PrivilegedHelperTools" "$work/root/Library/LaunchDaemons"
/usr/bin/ditto --norsrc --noextattr --noacl build/MiniFan.app "$work/root/Applications/MiniFan.app"
/usr/bin/install -m 755 build/minifan-helper "$work/root/Library/PrivilegedHelperTools/local.minifan-helper"
plist="$work/root/Library/LaunchDaemons/local.minifan.helper.plist"
sed -n '/^<?xml/,/^<\/plist>/p' install.sh > "$plist"
plutil -lint "$plist"
chmod 644 "$plist"
cat > "$work/scripts/preinstall" <<'PRE'
#!/bin/bash
set -eu
if [ "$3" != / ] || [ "$(uname -m)" != arm64 ]; then
  echo "Please use the startup volume on an Apple silicon Mac." >&2
  exit 1
fi
if [ "$(sw_vers -productVersion | cut -d. -f1)" -lt 13 ]; then exit 1; fi
if pgrep -x MiniFan >/dev/null; then
  echo "Please select automatic control and quit MiniFan before installing." >&2
  exit 1
fi
if [ -e /Applications/MiniFan.app ]; then
  identifier=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' /Applications/MiniFan.app/Contents/Info.plist)
  if [ "$identifier" != local.minifan.app ]; then
    echo "Uninstall the previous MiniFan edition first." >&2
    exit 1
  fi
fi
if [ -x /Library/PrivilegedHelperTools/local.minifan-helper ]; then
  /Library/PrivilegedHelperTools/local.minifan-helper --restore || true
fi
launchctl bootout system/local.minifan.helper 2>/dev/null || true
PRE
cat > "$work/scripts/postinstall" <<'POST'
#!/bin/bash
set -eu
launchctl bootstrap system /Library/LaunchDaemons/local.minifan.helper.plist
launchctl print system/local.minifan.helper >/dev/null
POST
chmod 755 "$work/scripts/preinstall" "$work/scripts/postinstall"
for f in "$work/scripts/"*; do /bin/bash -n "$f"; done
pkgbuild --analyze --root "$work/root" "$work/components.plist"
/usr/libexec/PlistBuddy -c 'Set :0:BundleIsRelocatable false' "$work/components.plist" 2>/dev/null || \
  /usr/libexec/PlistBuddy -c 'Add :0:BundleIsRelocatable bool false' "$work/components.plist"
pkgbuild --root "$work/root" --scripts "$work/scripts" --component-plist "$work/components.plist" \
  --identifier local.minifan.installer --version "$ver" --install-location / --ownership recommended "$out/$name.pkg"
cp INSTALL.txt "$out/INSTALL.txt"
cp INSTALL.txt "$work/root/Applications/INSTALL.txt"
(cd "$work/root/Applications" && COPYFILE_DISABLE=1 /usr/bin/zip -Xqr "$out/$name.zip" MiniFan.app INSTALL.txt)
(cd "$out" && /usr/bin/shasum -a 256 "$name.zip" "$name.pkg" > SHA256SUMS.txt)
