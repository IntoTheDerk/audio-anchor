#!/usr/bin/env bash
set -euo pipefail

APP_NAME="AudioAnchor"
LABEL="com.intothederk.audioanchor"
TARGET_APP="$HOME/Applications/$APP_NAME.app"
PLIST_PATH="$HOME/Library/LaunchAgents/$LABEL.plist"
CONFIG_DIR="$HOME/Library/Application Support/AudioAnchor"
USER_UID="$(id -u)"

launchctl bootout "gui/$USER_UID/$LABEL" 2>/dev/null || true
pkill -x "$APP_NAME" 2>/dev/null || true

rm -f "$PLIST_PATH"
rm -rf "$TARGET_APP"

if [[ "${1:-}" == "--purge" ]]; then
  rm -rf "$CONFIG_DIR"
  echo "Uninstalled $APP_NAME and removed config at $CONFIG_DIR"
else
  echo "Uninstalled $APP_NAME. Config preserved at: $CONFIG_DIR"
  echo "Pass --purge to also remove your configuration."
fi
