#!/bin/sh
# 在实际网络命名空间内选地址。只写容器内的副本，用户配置始终只读。
set -eu
umask 077
source_file=/etc/sing-box/config.json
runtime=/run/goldcage
mkdir -p "$runtime"

prepare_config() {
    # 用 sing-box 自己的解析器统一缩进、单值/数组和 JSON 注释。
    sing-box format -c "$source_file" > "$runtime/formatted.json" || return 1
    interfaces=$(ip -o -4 addr show) || return 1
    gateway=$(ip -4 route show default | awk '$1=="default" && $2=="via" {print $3; exit}')
    if [ -z "$gateway" ]; then
        echo '[net] 找不到 Docker IPv4 默认网关' >&2
        return 1
    fi
    INTERFACES="$interfaces" awk -v gateway="$gateway" \
        -f /etc/sing-box/tun-address.awk "$runtime/formatted.json" > "$runtime/next.json" || return 1
    sing-box check -c "$runtime/next.json" || return 1
    mv "$runtime/next.json" "$runtime/config.json"
}

prepare_config || exit 1
# Docker 把信号发给 PID 1。HUP 时重新读挂载文件，校验失败则保留正在用的配置。
sing-box run -c "$runtime/config.json" &
pid=$!
trap 'kill -TERM "$pid" 2>/dev/null || :' TERM INT
reload=0
trap 'reload=1' HUP
while :; do
    status=0
    wait "$pid" || status=$?
    kill -0 "$pid" 2>/dev/null || exit "$status"
    if [ "$reload" = 1 ]; then
        reload=0
        if prepare_config; then
            kill -HUP "$pid"
        else
            echo '[net] 新配置未通过检查，继续使用上次配置' >&2
        fi
    fi
done
