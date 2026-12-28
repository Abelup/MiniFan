#!/usr/bin/env bash
set -euo pipefail

HELPER_DST="/Library/PrivilegedHelperTools/local.minifan-helper"
PLIST_DST="/Library/LaunchDaemons/local.minifan.helper.plist"
APP_DST="/Applications/MiniFan.app"

if [[ $EUID -ne 0 ]]; then
  echo "卸载需要 root 权限，请使用: sudo ./uninstall.sh" >&2
  exit 1
fi

echo "[1/4] 恢复风扇为系统自动控制..."
if [[ -x "$HELPER_DST" ]]; then
  "$HELPER_DST" --restore || true
fi

echo "[2/4] 停止并移除 LaunchDaemon..."
launchctl bootout system/local.minifan.helper 2>/dev/null || true
rm -f "$PLIST_DST" /var/run/local.minifan.sock

echo "[3/4] 移除 helper 与 App..."
rm -f "$HELPER_DST"
rm -rf "$APP_DST"

echo "[4/4] 卸载完成。"
