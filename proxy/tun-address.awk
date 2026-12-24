# 输入是 sing-box format 的标准输出。只处理 GoldCage 的 tun0，保留 IPv6、代理和 DNS。
function overlaps(a,b,    x,y,i,p,n,m,block) {
    split(a,x,"[./]")
    split(b,y,"[./]")
    # 取较短前缀比较，包含 CIDR 互相包含但两张网卡地址不同的情况。
    p = (x[5]+0 < y[5]+0) ? x[5]+0 : y[5]+0
    block = 2^(32-p)
    for (i=1; i<=4; i++) {
        n = n*256+x[i]
        m = m*256+y[i]
    }
    return int(n/block) == int(m/block)
}
function conflict(cidr,    i) {
    for (i in used) if (overlaps(cidr,i)) return i
    return ""
}
function fail(msg) { print "[net] " msg > "/dev/stderr"; exit 1 }
BEGIN {
    FS = "\""
    count = split(ENVIRON["INTERFACES"],rows,"\n")
    for (i=1; i<=count; i++) {
        split(rows[i],fields," ")
        if (fields[2] != "tun0" && fields[3] == "inet") {
            used[fields[4]]=1
            if (fields[2] != "lo") haveInterface=1
        }
    }
    used[gateway "/32"]=1
}
{ lines[NR]=$0 }
/^  "inbounds": \[/ { inbound=1 }
/^  \]/ { inbound=0 }
inbound && /^    \{/ { tun=target=0 }
inbound && /^      "type":/ { tun=($4=="tun") }
inbound && tun && /^      "interface_name": "tun0"/ { target=1; insertAt=NR }
inbound && target && /^      "(address|route_exclude_address)":/ {
    key=$2
    if (key=="route_exclude_address") { excludeAt=NR; single=$4 }
}
inbound && target && (/^      "(address|route_exclude_address)":/ || /^        "/) {
    value=($0 ~ /^        "/ ? $2 : $4)
    if (value ~ /^[0-9.]+\/[0-9]+$/) {
        if (key=="address") { address=value; addressAt=NR; found++ }
        if (key=="route_exclude_address" && overlaps(value,gateway "/32")) covered=1
    }
    if ($0 !~ /\[$/ && $0 !~ /^        "/) key=""
}
/^      \]/ { key="" }
/^      "server": "[0-9.]+"/ { used[$4 "/32"]=1 }
END {
    if (!haveInterface) fail("无法读取 Docker 网卡的 IPv4 网段")
    if (found!=1) fail("需要 tun0 上的一个 IPv4 CIDR，请检查 sing-box 配置")
    hit=conflict(address)
    if (hit!="") {
        n=split("10.255.255.1/30 10.0.255.1/30 172.31.255.1/30 192.168.254.1/30",pool," ")
        for (i=1; i<=n; i++) if (!conflict(pool[i])) break
        if (i>n) fail("TUN 候选网段均被占用，请手动指定独立网段")
        sub(address,pool[i],lines[addressAt])
        print "[net] TUN " address " 与 " hit " 重叠，运行时改用 " pool[i] > "/dev/stderr"
    }
    # 自定义 Docker 网段可能不在原有排除列表中。只排除网关本身，供宿主机端口映射回包。
    if (!covered) {
        gw="\"" gateway "/32\""
        if (!excludeAt) lines[insertAt]=lines[insertAt] "\n      \"route_exclude_address\": " gw ","
        else if (lines[excludeAt] ~ /\[$/) lines[excludeAt]=lines[excludeAt] "\n        " gw ","
        else sub(/: "[^"]+"/,": [" gw ", \"" single "\"]",lines[excludeAt])
    }
    for (i=1; i<=NR; i++) print lines[i]
}
