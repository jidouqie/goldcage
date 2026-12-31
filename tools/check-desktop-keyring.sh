#!/bin/bash
# 在现有桌面验证缺少或误传会话地址的入口。只检查，不启动或关闭 Claude。
set -eo pipefail
cd "$(dirname "$0")/.."
. mac/lib-instance.sh
instance_use "${1:-default}"
dc exec -T -u abc desktop bash -ec '
  test "$(command -v claude-desktop)" = /usr/local/bin/claude-desktop
  unset DBUS_SESSION_BUS_ADDRESS DISPLAY XAUTHORITY XDG_RUNTIME_DIR
  claude-desktop --check-keyring
  DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent/goldcage-test claude-desktop --check-keyring
'
