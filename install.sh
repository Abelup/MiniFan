#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
HELPER_SRC="$ROOT/build/minifan-helper"
APP_SRC="$ROOT/build/MiniFan.app"
HELPER_DST="/Library/PrivilegedHelperTools/local.minifan-helper"
PLIST_DST="/Library/LaunchDaemons/local.minifan.helper.plist"
APP_DST="/Applications/MiniFan.app"

if [[ ! -x "$HELPER_SRC" || ! -d "$APP_SRC" ]]; then
  echo "请先运行 ./build.sh 编译。" >&2
  exit 1
fi

if [[ $EUID -ne 0 ]]; then
  echo "安装 LaunchDaemon 需要 root 权限，请使用: sudo ./install.sh" >&2
  exit 1
fi

echo "[1/4] 停止旧服务（若存在）..."
launchctl bootout system/local.minifan.helper 2>/dev/null || true

echo "[2/4] 安装独立 helper 到 $HELPER_DST ..."
install -o root -g wheel -m 755 "$HELPER_SRC" "$HELPER_DST"

echo "[3/4] 写入 LaunchDaemon: $PLIST_DST ..."
cat > "$PLIST_DST" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>local.minifan.helper</string>
  <key>ProgramArguments</key>
  <array>
    <string>/Library/PrivilegedHelperTools/local.minifan-helper</string>
    <string>--daemon</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>StandardOutPath</key>
  <string>/var/log/local.minifan-helper.log</string>
  <key>StandardErrorPath</key>
  <string>/var/log/local.minifan-helper.err.log</string>
</dict>
</plist>
PLIST
chown root:wheel "$PLIST_DST"
chmod 644 "$PLIST_DST"
launchctl bootstrap system "$PLIST_DST"
launchctl kickstart -k system/local.minifan.helper

echo "[4/4] 安装菜单栏 App 到 $APP_DST ..."
rm -rf "$APP_DST"
cp -R "$APP_SRC" "$APP_DST"
if [[ -n "${SUDO_USER:-}" ]]; then
  chown -R "$SUDO_USER":staff "$APP_DST"
fi

echo "安装完成！可在访达或终端运行 open /Applications/MiniFan.app 启动。"
