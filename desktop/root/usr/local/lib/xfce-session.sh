#!/bin/bash
# GoldCage 金丝笼 · 作者 jidouqie（全网同名「吉豆茄」）· github.com/jidouqie/goldcage · 禁止去除署名，见 LICENSE-KEEP-ATTRIBUTION
# docker exec 等会话外入口不继承 XFCE 会话总线（且容易误连 Selkies 的 XDG_RUNTIME_DIR/bus）。
# 仅从当前用户运行中的 xfce4-session 安全导入四个会话变量，绝不 eval 变量内容。

use_xfce_session() {
  local pid entry
  pid="$(pgrep -n -u "${UID:-$(id -u)}" -x xfce4-session 2>/dev/null)" || return 1
  [[ "$pid" =~ ^[0-9]+$ ]] && [ -r "/proc/$pid/environ" ] || return 1
  unset DISPLAY XAUTHORITY XDG_RUNTIME_DIR DBUS_SESSION_BUS_ADDRESS
  while IFS= read -r -d '' entry; do
    case "$entry" in
      DISPLAY=*|XAUTHORITY=*|XDG_RUNTIME_DIR=*|DBUS_SESSION_BUS_ADDRESS=*) export "${entry?}" ;;
    esac
  done < "/proc/$pid/environ"
  [[ -n "${DISPLAY:-}" && -n "${DBUS_SESSION_BUS_ADDRESS:-}" ]]
}
