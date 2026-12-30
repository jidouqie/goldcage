#!/bin/sh
# GoldCage 金丝笼 · 作者 jidouqie（全网同名「吉豆茄」）· github.com/jidouqie/goldcage · 禁止去除署名，见 LICENSE-KEEP-ATTRIBUTION
# GoldCage 网关容器入口：内核级硬件断流开关（Hardware Kill-Switch）+ 启动期断网防漏自检
#
# 原理：
# 1. sing-box 所有加密隧道出站包统一打上内核标记 0x29a（default_mark: 666）；
# 2. 在启动 sing-box 之前，先在共享网络命名空间（net + desktop 共用）挂载 nftables 内核防火墙：
#    - 放行 lo 与 tun0 网卡（容器内所有流量必须进入 tun0 走全局代理隧道）；
#    - 在物理出口 eth0 上，仅放行带 0x29a 标记的 sing-box 加密隧道包，以及宿主机内网互通网段
#      （127.0.0.0/8、172.16.0.0/12、192.168.65.0/24 与 host.docker.internal）；
#    - 其余任何试图经 eth0 直接发往公网的 IPv4 / IPv6 / DNS 数据包在内核层一律直接拒绝（Reject）！
# 3. 因此哪怕远端 VPN 节点断线，甚至 sing-box 进程自身崩溃重启导致 tun0 消失，
#    desktop 容器（无 NET_ADMIN 权限，root 也无法卸载防火墙）也只会原地断网，绝无任何直连泄露风险。
set -eu

HOST_INTERNAL_IP="$(awk '$2 == "host.docker.internal" { print $1; exit }' /etc/hosts 2>/dev/null || true)"
EXTRA_V4=""
RULESET_ID="hNEZs92R"
case "$HOST_INTERNAL_IP" in
  *[0-9].[0-9]*) EXTRA_V4=", ${HOST_INTERNAL_IP}" ;;
esac
# Docker 网关可能不在上面的内网段里（自定义地址池），端口映射的回包要发给它：只放行这一个地址
GATEWAY_IP="$(ip -4 route show default 2>/dev/null | awk '$2 == "via" { print $3; exit }')"
if [ -n "$GATEWAY_IP" ] && [ "$GATEWAY_IP" != "$HOST_INTERNAL_IP" ]; then
  EXTRA_V4="${EXTRA_V4}, ${GATEWAY_IP}"
fi

if command -v nft >/dev/null 2>&1; then
  nft delete table inet goldcage_killswitch 2>/dev/null || true
  nft -f - <<EOF
table inet goldcage_killswitch {
  chain output {
    type filter hook output priority 0; policy accept;
    oifname != "eth0" accept
    meta mark 0x0000029a accept
    ip daddr { 127.0.0.0/8, 172.16.0.0/12, 192.168.65.0/24${EXTRA_V4} } accept
    reject with icmpx type admin-prohibited
  }
}
EOF

  # 启动期真断网防漏自检：此时 sing-box 尚未启动、tun0 尚不存在（完全等价于 sing-box 崩溃后的极端裸网状态），
  # 验证不带 0x29a 标记直连公网 IP（1.1.1.1:80）必须被内核立即拦截拒绝；若未被拦截则拒绝启动并报错！
  if nc -z -w 1 1.1.1.1 80 >/dev/null 2>&1; then
    echo "[GoldCage Kill-Switch] 严重错误：直连防漏自检未通过（公网裸连未被阻断），已紧急中止启动！" >&2
    exit 1
  fi
fi

# ---------- TUN 网段避让（问题与思路来自 owlfy-ai 的 PR 6）----------
# Docker 自动分配的网段可能与 tun0 地址重叠，端口映射的回包会被送错地方，浏览器打不开桌面。
# 重叠时换一个空闲网段，并保证 Docker 网关不进 TUN。用户的配置文件只读，改动只写在容器内的副本里。
SRC=/etc/sing-box/config.json
RUN_CONF=/tmp/sing-box-run.json

# 有改动时生成 $RUN_CONF 并返回 0；不需要改返回 1；出错返回 2
prepare_config() {
  ( umask 077; sing-box format -c "$SRC" >"$RUN_CONF.fmt" 2>/dev/null ) || return 2
  rc=0
  ( umask 077
    IFACES="$(ip -o -4 addr show)" awk -v gw="$GATEWAY_IP" '
      function num(ip,  o) { split(ip, o, "."); return ((o[1]*256+o[2])*256+o[3])*256+o[4] }
      function overlaps(a, b,  x, y, p) {
        split(a, x, "/"); split(b, y, "/")
        p = 2 ^ (32 - ((x[2]+0 < y[2]+0) ? x[2] : y[2]))
        return int(num(x[1]) / p) == int(num(y[1]) / p)
      }
      function busy(c,  i) { for (i in used) if (overlaps(c, i)) return i; return "" }
      BEGIN {
        FS = "\""; cidr = "^[0-9.]+/[0-9]+$"
        n = split(ENVIRON["IFACES"], row, "\n")
        for (i = 1; i <= n; i++) { split(row[i], f, " "); if (f[2] != "tun0" && f[2] != "lo" && f[4] ~ cidr) used[f[4]] = 1 }
        if (gw != "") used[gw "/32"] = 1
      }
      # 输入是 sing-box format 的标准缩进；只有一个元素的数组可能写成单值
      { line[NR] = $0 }
      /^  "/ { inb = ($2 == "inbounds"); key = "" }
      inb && /^    [{]/ { tun = 0 }
      inb && /^      "/ { key = $2; if (key == "type") { tun = ($4 == "tun"); if (tun) typeAt = NR } }
      /^      "server": "[0-9.]+"/ { used[$4 "/32"] = 1 }
      !inb && /^          "address": "[0-9.]+"/ { used[$4 "/32"] = 1 }
      inb && tun && (key == "address" || key == "route_exclude_address") {
        v = ($0 ~ /^        "/) ? $2 : $4
        if (key == "route_exclude_address" && !exAt) exAt = NR
        if (v ~ cidr) {
          if (key == "address" && !addrAt) { addr = v; addrAt = NR }
          if (key == "route_exclude_address" && gw != "" && overlaps(v, gw "/32")) covered = 1
        }
      }
      END {
        if (!addrAt) exit 1
        hit = busy(addr)
        if (hit != "") {
          n = split("10.255.255.1/30 10.0.255.1/30 172.31.255.1/30 192.168.254.1/30", pool, " ")
          for (i = 1; i <= n; i++) if (busy(pool[i]) == "") break
          if (i > n) { print "[GoldCage] 备选 TUN 网段都被占用，请在 sing-box.json 里手动指定" > "/dev/stderr"; exit 2 }
          sub(addr, pool[i], line[addrAt]); changed = 1
          print "[GoldCage] TUN 网段 " addr " 与 " hit " 重叠，本次运行改用 " pool[i] > "/dev/stderr"
        }
        if (gw != "" && !covered) {
          g = "\"" gw "/32\""; changed = 1
          if (!exAt) line[typeAt] = line[typeAt] "\n      \"route_exclude_address\": [" g "],"
          else if (line[exAt] ~ /\[$/) line[exAt] = line[exAt] "\n        " g ","
          else { match(line[exAt], /: "[^"]*"/); old = substr(line[exAt], RSTART + 2, RLENGTH - 2); sub(/: "[^"]*"/, ": [" g ", " old "]", line[exAt]) }
        }
        if (!changed) exit 1
        for (i = 1; i <= NR; i++) print line[i]
      }' "$RUN_CONF.fmt" >"$RUN_CONF.new" ) || rc=$?
  if [ "$rc" = 0 ]; then
    sing-box check -c "$RUN_CONF.new" || return 2
    mv "$RUN_CONF.new" "$RUN_CONF"
  fi
  return "$rc"
}

rc=0
prepare_config || rc=$?
# 不需要避让（绝大多数情况）或检查出错：照原样直接运行用户的配置
[ "$rc" = 0 ] || exec sing-box "$@"

# 运行的是副本：收到 HUP 时先按最新的用户配置重新生成，再让 sing-box 热加载；新配置有错就继续用旧的
sing-box run -c "$RUN_CONF" &
pid=$!
reload=0
trap 'kill -TERM "$pid" 2>/dev/null || :' TERM INT
trap 'reload=1' HUP
while :; do
  st=0
  wait "$pid" || st=$?
  kill -0 "$pid" 2>/dev/null || exit "$st"
  [ "$reload" = 1 ] || continue
  reload=0; rc=0
  prepare_config || rc=$?
  case "$rc" in
    0) kill -HUP "$pid" ;;
    1) if sing-box check -c "$SRC"; then cat "$SRC" >"$RUN_CONF"; kill -HUP "$pid"; fi ;;
    *) echo "[GoldCage] 新配置未通过检查，继续使用上次的配置" >&2 ;;
  esac
done
