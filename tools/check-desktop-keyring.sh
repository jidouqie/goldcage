#!/bin/bash
# GoldCage 金丝笼 · 作者 jidouqie（全网同名「吉豆茄」）· github.com/jidouqie/goldcage · 禁止去除署名，见 LICENSE-KEEP-ATTRIBUTION
# 在运行中的桌面容器内核验缺少或误传 D-Bus 会话地址时，claude-desktop 入口仍能正确绑定 XFCE 密钥环总线（只检查，不启动或关闭 Claude）。
set -eo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=../mac/lib-instance.sh
. mac/lib-instance.sh
instance_use "${1:-default}"
dc exec -T -u abc desktop bash -ec '
  test "$(command -v claude-desktop)" = /usr/local/bin/claude-desktop
  unset DBUS_SESSION_BUS_ADDRESS DISPLAY XAUTHORITY XDG_RUNTIME_DIR
  claude-desktop --check-keyring
  DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent/goldcage-test claude-desktop --check-keyring
'
