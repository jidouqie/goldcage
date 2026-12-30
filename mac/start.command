#!/bin/bash
# GoldCage 金丝笼 · 作者 jidouqie（全网同名「吉豆茄」）· github.com/jidouqie/goldcage · 禁止去除署名，见 LICENSE-KEEP-ATTRIBUTION
# 双击启动 GoldCage（Mac）。有多套实例时会让你选择启动哪一套，或全部启动。
# 命令行与 AI 自动部署用法：
#   mac/start.command [实例名]                               启动指定实例（NO_BROWSER=1 时不自动打开浏览器）
#   mac/start.command --auto [--proxy 端口或IP:端口]         非交互全自动部署（默认走本机代理端口，未指定时自动扫描）
#   mac/start.command --auto --node "节点或订阅链接" [--sub-node 序号或关键字]  非交互导入独立 VPN 节点直连部署（零本机 VPN 依赖）
#   mac/start.command --auto [--proxy 7890 | --node "..."] --wg "wireguard://或.conf路径"  叠加三层 WireGuard 隧道落地
#   mac/start.command --auto --pure-isolation                非交互纯隔离模式部署（不挂载宿主机目录、不开启 SSH 互通）
cd "$(dirname "$0")/.." || exit 1
# shellcheck source=lib-instance.sh
. mac/lib-instance.sh

AUTO_DEPLOY=0
AUTO_PROXY=""
AUTO_NODE=""
AUTO_SUB_NODE=""
AUTO_WG=""
AUTO_ISOLATION=0
TARGET_INSTANCE=""

while [ $# -gt 0 ]; do
  case "$1" in
    --auto)
      AUTO_DEPLOY=1
      export AUTO_DEPLOY
      export NO_BROWSER="${NO_BROWSER:-1}"
      shift ;;
    --proxy)
      [ $# -ge 2 ] || fail "--proxy 需要指定端口（如 7890）、IP:端口或节点链接"
      if printf '%s' "$2" | grep -qE '^(vless|vmess|trojan|ss|hysteria2|hy2|tuic|wireguard|wg|https?)://'; then
        AUTO_NODE="$2"; export AUTO_NODE
      else
        AUTO_PROXY="$2"; export AUTO_PROXY
      fi
      shift 2 ;;
    --node)
      [ $# -ge 2 ] || fail "--node 需要指定 VPN 节点分享链接、WireGuard 配置文件或 https:// 订阅链接"
      AUTO_NODE="$2"
      export AUTO_NODE
      shift 2 ;;
    --sub-node)
      [ $# -ge 2 ] || fail "--sub-node 需要指定订阅内的节点序号（如 1）或名称关键字"
      AUTO_SUB_NODE="$2"
      export AUTO_SUB_NODE
      shift 2 ;;
    --wg)
      [ $# -ge 2 ] || fail "--wg 需要指定海外 WireGuard 配置文件路径或 wireguard:// 链接"
      AUTO_WG="$2"
      export AUTO_WG
      shift 2 ;;
    --pure-isolation)
      AUTO_ISOLATION=1
      export AUTO_ISOLATION
      shift ;;
    --open-browser)
      export NO_BROWSER=0
      shift ;;
    *)
      TARGET_INSTANCE="$1"
      shift ;;
  esac
done

ensure_docker
# AI 或脚本没指定环境，而本机已有启动器建好的环境：直接用它，不再另建一套默认环境
if [ "$AUTO_DEPLOY" = 1 ] && [ -z "$TARGET_INSTANCE" ] && ! instance_list | grep -qx default; then
  for i in $(instance_list); do
    instance_use "$i" >/dev/null 2>&1 || continue
    [ -n "$TARGET_INSTANCE" ] || TARGET_INSTANCE="$i"
    if service_running desktop; then TARGET_INSTANCE="$i"; break; fi
  done
  echo "  本机已有环境 ${TARGET_INSTANCE}，直接使用它，不再新建（确实要另建一套默认环境时，在命令末尾加 default）"
  if [ -n "$AUTO_PROXY$AUTO_NODE$AUTO_WG" ] || [ "$AUTO_ISOLATION" = 1 ]; then
    echo "  ⚠ 已有环境保持原来的出口和互通设置，本次传入的出口、隔离参数没有生效；要更换出口请在启动器里操作"
  fi
  AUTO_PROXY=""; AUTO_NODE=""; AUTO_SUB_NODE=""; AUTO_WG=""; AUTO_ISOLATION=0
fi
first_run_default "$TARGET_INSTANCE"
if [ "$AUTO_DEPLOY" = 1 ]; then
  PICKED="${TARGET_INSTANCE:-default}"
else
  ALLOW_ALL=1 instance_pick "$TARGET_INSTANCE"
fi
if [ "$PICKED" = all ]; then
  for i in $(instance_list); do start_instance "$i"; done
else
  start_instance "$PICKED"
fi
if [ "${NO_BROWSER:-0}" != 1 ]; then
  ensure_desktop_app
fi
if [ "$AUTO_DEPLOY" = 1 ] && [ "$PICKED" != all ]; then
  instance_use "$PICKED"
  echo "桌面地址：http://127.0.0.1:$(port_of "$PICKED")"
  echo "自检命令：docker compose -p $PROJECT --env-file $ENV_FILE exec -T -u root desktop /usr/local/bin/box-check"
fi
show_notice
[ "$AUTO_DEPLOY" = 1 ] || echo "提示：如需将 Cmd+W / Cmd+T 优先传进桌面，请点左侧菜单进入全屏（Ctrl+Shift+F），或在窗口模式下直接用 Ctrl+W。"
