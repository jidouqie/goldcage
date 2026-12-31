#!/bin/bash
# GoldCage 金丝笼 · 作者 jidouqie（全网同名「吉豆茄」）· github.com/jidouqie/goldcage · 禁止去除署名，见 LICENSE-KEEP-ATTRIBUTION

# docker exec 不继承 XFCE 总线。仅导入当前用户唯一桌面的会话变量，绝不执行变量内容。
use_xfce_session() {
  local pid entry
  pid="$(pgrep -u "$UID" -x xfce4-session)" || return 1
  [[ "$pid" =~ ^[0-9]+$ ]] || return 1
  unset DISPLAY XAUTHORITY XDG_RUNTIME_DIR DBUS_SESSION_BUS_ADDRESS
  while IFS= read -r -d '' entry; do
    case "$entry" in
      DISPLAY=*|XAUTHORITY=*|XDG_RUNTIME_DIR=*|DBUS_SESSION_BUS_ADDRESS=*) export "${entry?}" ;;
    esac
  done < "/proc/$pid/environ"
  [[ -n "$DISPLAY" && -n "$DBUS_SESSION_BUS_ADDRESS" ]]
}
