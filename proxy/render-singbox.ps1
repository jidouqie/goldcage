# GoldCage 金丝笼 · 作者 jidouqie（全网同名「吉豆茄」）· github.com/jidouqie/goldcage · 禁止去除署名，见 LICENSE-KEEP-ATTRIBUTION
# GoldCage 节点链接 / 订阅内容 → sing-box 1.14 纯全局配置生成器（Windows 原生 PowerShell 5.1+，零外部依赖）
# 用法：
#   powershell -NoProfile -ExecutionPolicy Bypass -File proxy\render-singbox.ps1 -Mode port -Port "7890" -Out "proxy\sing-box.json"
#   powershell -NoProfile -ExecutionPolicy Bypass -File proxy\render-singbox.ps1 -Mode node -Uri "vless://..." -Out "proxy\sing-box.json"
#   powershell -NoProfile -ExecutionPolicy Bypass -File proxy\render-singbox.ps1 -Mode port -Port "7890" -WgFile "wg.conf" -Out "proxy\sing-box.json"
#   powershell -NoProfile -ExecutionPolicy Bypass -File proxy\render-singbox.ps1 -NormalizeWg -WgFile "wg.conf"
#   powershell -NoProfile -ExecutionPolicy Bypass -File proxy\render-singbox.ps1 -Mode node -SubFile "temp.txt" -List
#   powershell -NoProfile -ExecutionPolicy Bypass -File proxy\render-singbox.ps1 -Mode node -SubFile "temp.txt" -Select "1" -MixedOnly 18080 -Out "temp.json"
param(
    [ValidateSet('port', 'node')][string]$Mode = 'node',
    [string]$Port = '',
    [string]$Uri = '',
    [string]$SubFile = '',
    [string]$Select = '',
    [string]$Out = '',
    [switch]$List,
    [int]$MixedOnly = 0,
    [string]$Wg = '',
    [string]$WgFile = '',
    [switch]$NormalizeWg
)

$ErrorActionPreference = 'Stop'
$script:RenderRev = 'oS55GWZ5'
$script:LastWgErr = ''
[Console]::OutputEncoding = [Text.Encoding]::UTF8

function New-JsonList([object[]]$Items) {
    $l = New-Object System.Collections.Generic.List[object]
    foreach ($it in $Items) { [void]$l.Add($it) }
    return ,$l
}

function Decode-UrlPart([string]$s) {
    if ($null -eq $s -or $s -eq '') { return '' }
    return [Uri]::UnescapeDataString(($s -replace '\+', ' '))
}

function Decode-Base64Any([string]$s) {
    if (-not $s) { return '' }
    $clean = ($s -replace '\s+', '') -replace '-', '+' -replace '_', '/'
    $rem = $clean.Length % 4
    if ($rem -gt 0) { $clean += ('=' * (4 - $rem)) }
    try {
        $bytes = [Convert]::FromBase64String($clean)
        return [Text.Encoding]::UTF8.GetString($bytes)
    } catch { return '' }
}

function Parse-QueryMap([string]$q) {
    $h = @{}
    if (-not $q) { return $h }
    foreach ($pair in ($q -split '&')) {
        if (-not $pair) { continue }
        $idx = $pair.IndexOf('=')
        if ($idx -ge 0) {
            $k = Decode-UrlPart $pair.Substring(0, $idx)
            $v = Decode-UrlPart $pair.Substring($idx + 1)
            $h[$k] = $v
        } else {
            $h[(Decode-UrlPart $pair)] = ''
        }
    }
    return $h
}

function Test-IpLiteral([string]$h) {
    return ($h -match '^\d{1,3}(\.\d{1,3}){3}$' -or $h.Contains(':'))
}

function Add-DomainResolver([System.Collections.IDictionary]$ob) {
    $srv = [string]$ob['server']
    if ($srv -eq 'host.docker.internal') {
        $ob['domain_resolver'] = 'hosts-dns'
    } elseif ($srv -and -not (Test-IpLiteral $srv)) {
        $ob['domain_resolver'] = 'bootstrap'
    }
}

function Encode-UrlPart([string]$s) {
    if ($null -eq $s -or $s -eq '') { return '' }
    return [Uri]::EscapeDataString($s)
}

function ConvertTo-WgReserved($val) {
    if ($null -eq $val) { return $null }
    if ($val -is [System.Collections.IEnumerable] -and -not ($val -is [string])) {
        $arr = @($val | ForEach-Object { [int]$_ })
        if ($arr.Count -ne 3 -or @($arr | Where-Object { $_ -lt 0 -or $_ -gt 255 }).Count -gt 0) { return $null }
        return (New-JsonList $arr)
    }
    $s = ([string]$val).Trim().Trim('[', ']')
    if (-not $s) { return $null }
    if ($s -match '^\d+\s*,\s*\d+\s*,\s*\d+$') {
        $arr = @($s -split '\s*,\s*' | ForEach-Object { [int]$_ })
        if (@($arr | Where-Object { $_ -lt 0 -or $_ -gt 255 }).Count -gt 0) { return $null }
        return (New-JsonList $arr)
    }
    try {
        $clean = ($s -replace '\s+', '') -replace '-', '+' -replace '_', '/'
        $rem = $clean.Length % 4
        if ($rem -gt 0) { $clean += ('=' * (4 - $rem)) }
        $bytes = [Convert]::FromBase64String($clean)
        if ($bytes.Length -eq 3) { return (New-JsonList @([int]$bytes[0], [int]$bytes[1], [int]$bytes[2])) }
    } catch { }
    return $null
}

function ConvertTo-WgAddresses([object[]]$inputs) {
    $out = New-Object System.Collections.Generic.List[object]
    foreach ($inVal in $inputs) {
        if ($null -eq $inVal) { continue }
        $items = if ($inVal -is [System.Collections.IEnumerable] -and -not ($inVal -is [string])) { @($inVal) } else { @(([string]$inVal) -split '[\s,]+') }
        foreach ($rawIt in $items) {
            $it = ([string]$rawIt).Trim()
            if (-not $it) { continue }
            if ($it -match '^(\d{1,3}(?:\.\d{1,3}){3})(?:/(\d{1,2}))?$') {
                $plen = if ($Matches[2]) { [int]$Matches[2] } else { 32 }
                if ($plen -ge 1 -and $plen -le 32) { [void]$out.Add("$($Matches[1])/$plen") }
            } elseif ($it.Contains(':') -and $it -match '^([0-9A-Fa-f:]+)(?:/(\d{1,3}))?$') {
                $plen = if ($Matches[2]) { [int]$Matches[2] } else { 128 }
                if ($plen -ge 1 -and $plen -le 128) { [void]$out.Add("$($Matches[1])/$plen") }
            }
        }
    }
    return ,$out
}

function Test-WgKey([string]$k) {
    if (-not $k) { return $false }
    $s = $k.Trim()
    if ($s -notmatch '^[A-Za-z0-9+/=_\-]{42,46}$') { return $false }
    try {
        $clean = $s -replace '-', '+' -replace '_', '/'
        $rem = $clean.Length % 4
        if ($rem -gt 0) { $clean += ('=' * (4 - $rem)) }
        return ([Convert]::FromBase64String($clean).Length -eq 32)
    } catch { return $false }
}

function New-WgNode([hashtable]$p) {
    $rawHost = ([string]$p['server']).Trim().Trim('[', ']')
    $prt  = if ($p['port']) { [int]$p['port'] } else { 0 }
    $priv = ([string]$p['private_key']).Trim()
    $pub  = ([string]$p['public_key']).Trim()
    $psk  = ([string]$p['pre_shared_key']).Trim()
    $addrs = ConvertTo-WgAddresses @($p['address'], $p['ipv6'])

    if (-not $rawHost -or $prt -lt 1 -or $prt -gt 65535) { $script:LastWgErr = 'WireGuard 配置缺少有效的服务端 Endpoint（地址:端口）'; return $null }
    if (-not (Test-WgKey $priv)) { $script:LastWgErr = 'WireGuard 私钥（PrivateKey）缺失或格式无效（应为 32 字节 Base64 密钥）'; return $null }
    if (-not (Test-WgKey $pub))  { $script:LastWgErr = 'WireGuard 服务端公钥（PublicKey）缺失或格式无效（应为 32 字节 Base64 密钥）'; return $null }
    if ($psk -and -not (Test-WgKey $psk)) { $script:LastWgErr = 'WireGuard 预共享密钥（PresharedKey）格式无效'; return $null }
    if ($addrs.Count -eq 0) { $script:LastWgErr = 'WireGuard 配置缺少客户端内网地址（Address / ip，例如 10.7.0.2/32）'; return $null }

    $isLocal = ($rawHost -eq '127.0.0.1' -or $rawHost.ToLowerInvariant() -in @('localhost', 'host.docker.internal'))
    $dialHost = if ($rawHost -eq '127.0.0.1' -or $rawHost.ToLowerInvariant() -eq 'localhost') { 'host.docker.internal' } else { $rawHost }
    $hasV6 = (@($addrs | Where-Object { ([string]$_).Contains(':') }).Count -gt 0)
    $allowed = if ($hasV6) { New-JsonList @('0.0.0.0/0', '::/0') } else { New-JsonList @('0.0.0.0/0') }

    $mtu = if ($p['mtu']) { [int]$p['mtu'] } else { 0 }
    if ($mtu -lt 1200 -or $mtu -gt 1420) { $mtu = 1280 }
    $ka  = if ($p['keepalive']) { [int]$p['keepalive'] } else { 0 }
    $res = ConvertTo-WgReserved $p['reserved']

    $peer = [ordered]@{
        address     = $dialHost
        port        = $prt
        public_key  = $pub
        allowed_ips = $allowed
    }
    if ($psk) { $peer['pre_shared_key'] = $psk }
    if ($res) { $peer['reserved'] = $res }
    if ($ka -gt 0 -and $ka -le 3600) { $peer['persistent_keepalive_interval'] = $ka }

    $ep = [ordered]@{
        type        = 'wireguard'
        tag         = 'upstream-proxy'
        mtu         = $mtu
        address     = $addrs
        private_key = $priv
        peers       = (New-JsonList @( $peer ))
    }
    if ($dialHost -eq 'host.docker.internal') { $ep['domain_resolver'] = 'hosts-dns' }
    elseif (-not (Test-IpLiteral $dialHost))  { $ep['domain_resolver'] = 'bootstrap' }

    $hpDisp   = if ($rawHost.Contains(':'))  { "[${rawHost}]:$prt" }  else { "${rawHost}:$prt" }
    $dialDisp = if ($dialHost.Contains(':')) { "[${dialHost}]:$prt" } else { "${dialHost}:$prt" }
    $nm = if ($p['name']) { [string]$p['name'] } else { $hpDisp }

    $qparts = @(
        "address=$(Encode-UrlPart (($addrs | ForEach-Object { [string]$_ }) -join ','))",
        "publickey=$(Encode-UrlPart $pub)",
        "mtu=$mtu"
    )
    if ($psk) { $qparts += "presharedkey=$(Encode-UrlPart $psk)" }
    if ($res) { $qparts += "reserved=$((@($res) -join ','))" }
    if ($ka -gt 0 -and $ka -le 3600) { $qparts += "keepalive=$ka" }
    $canon = "wireguard://$(Encode-UrlPart $priv)@${hpDisp}?$($qparts -join '&')"
    if ($nm -and $nm -ne $hpDisp) { $canon += "#$(Encode-UrlPart $nm)" }

    return [pscustomobject]@{
        Name         = $nm
        Proto        = 'wireguard'
        Endpoint     = $dialDisp
        IsEndpoint   = $true
        IsLocalEp    = $isLocal
        EndpointCfg  = $ep
        CanonicalUri = $canon
    }
}

function Parse-WgConf([string]$txt) {
    if (-not $txt -or $txt -notmatch '(?i)\[Interface\]' -or $txt -notmatch '(?i)\[Peer\]') { return $null }
    $sec = ''; $commentName = ''
    $iface = @{}; $peer = @{}; $peerCount = 0
    foreach ($raw in ($txt -split "\r?\n")) {
        $line = $raw.Trim()
        if (-not $line) { continue }
        if ($line -match '^[#;]\s*(.+)$') {
            $c = $Matches[1].Trim()
            if (-not $sec -and -not $commentName -and $c.Length -le 48 -and $c -notmatch '^(?i)(generated|wireguard|config|interface|peer)') {
                $commentName = $c
            }
            continue
        }
        $line = $line -replace '\s+[#;].*$', ''
        if ($line -match '^\[([A-Za-z0-9_\-]+)\]$') {
            $sec = $Matches[1].ToLowerInvariant()
            if ($sec -eq 'peer') { $peerCount++; if ($peerCount -gt 1) { break } }
            continue
        }
        if ($line -match '^([A-Za-z0-9_.\-]+)\s*=\s*(.+)$') {
            $k = $Matches[1].ToLowerInvariant()
            $v = $Matches[2].Trim().Trim("'", '"')
            if ($sec -eq 'interface') {
                if ($k -eq 'address' -and $iface.ContainsKey('address')) { $iface['address'] = "$($iface['address']),$v" }
                else { $iface[$k] = $v }
            } elseif ($sec -eq 'peer') {
                $peer[$k] = $v
            }
        }
    }
    $hp = Split-HostPort ([string]$peer['endpoint'])
    return New-WgNode @{
        name           = $commentName
        server         = $hp[0]
        port           = $hp[1]
        private_key    = $(if ($iface['privatekey']) { $iface['privatekey'] } else { $iface['private_key'] })
        address        = $iface['address']
        mtu            = $iface['mtu']
        public_key     = $(if ($peer['publickey']) { $peer['publickey'] } else { $peer['public_key'] })
        pre_shared_key = $(if ($peer['presharedkey']) { $peer['presharedkey'] } else { $peer['pre_shared_key'] })
        reserved       = $peer['reserved']
        keepalive      = $(if ($peer['persistentkeepalive']) { $peer['persistentkeepalive'] } else { $peer['persistent_keepalive'] })
    }
}

function Split-HostPort([string]$hp) {
    if ($hp -match '^\[([^\]]+)\]:(\d+)$') { return @($Matches[1], [int]$Matches[2]) }
    if ($hp -match '^([^:]+):(\d+)$')      { return @($Matches[1], [int]$Matches[2]) }
    return @('', 0)
}

function Set-Transport([System.Collections.IDictionary]$ob, [string]$net, [System.Collections.IDictionary]$q) {
    $n = if ($net) { $net.ToLowerInvariant() } else { 'tcp' }
    if ($n -in @('ws', 'websocket')) {
        $tr = [ordered]@{ type = 'ws' }
        if ($q['path']) { $tr['path'] = [string]$q['path'] }
        $hostHdr = if ($q['host']) { [string]$q['host'] } elseif ($q['wsHost']) { [string]$q['wsHost'] } else { '' }
        if ($hostHdr) { $tr['headers'] = [ordered]@{ Host = $hostHdr } }
        $ob['transport'] = $tr
    } elseif ($n -eq 'grpc') {
        $tr = [ordered]@{ type = 'grpc' }
        $sn = if ($q['serviceName']) { [string]$q['serviceName'] } elseif ($q['path']) { [string]$q['path'] } else { '' }
        $sn = $sn.TrimStart('/')
        if ($sn) { $tr['service_name'] = $sn }
        $ob['transport'] = $tr
    } elseif ($n -eq 'httpupgrade') {
        $tr = [ordered]@{ type = 'httpupgrade' }
        if ($q['path']) { $tr['path'] = [string]$q['path'] }
        if ($q['host']) { $tr['host'] = [string]$q['host'] }
        $ob['transport'] = $tr
    } elseif ($n -in @('h2', 'http')) {
        $tr = [ordered]@{ type = 'http' }
        if ($q['path']) { $tr['path'] = [string]$q['path'] }
        if ($q['host']) { $tr['host'] = (New-JsonList @(([string]$q['host']) -split ',')) }
        $ob['transport'] = $tr
    }
}

function Set-Tls([System.Collections.IDictionary]$ob, [string]$sec, [string]$sni, [string]$fp, [string]$alpn, [bool]$insec, [string]$pbk, [string]$sid) {
    $s = if ($sec) { $sec.ToLowerInvariant() } else { '' }
    if ($s -notin @('tls', 'reality', 'xtls') -and -not $pbk) { return }
    $tls = [ordered]@{ enabled = $true }
    if ($sni) { $tls['server_name'] = $sni }
    if ($insec) { $tls['insecure'] = $true }
    if ($alpn) {
        $arr = @($alpn -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        if ($arr.Count -gt 0) { $tls['alpn'] = (New-JsonList $arr) }
    }
    if ($s -eq 'reality' -or $pbk) {
        if (-not $fp) { $fp = 'chrome' }
        $rl = [ordered]@{ enabled = $true; public_key = $pbk }
        if ($sid) { $rl['short_id'] = $sid }
        $tls['reality'] = $rl
    }
    if ($fp) {
        $tls['utls'] = [ordered]@{ enabled = $true; fingerprint = $fp }
    }
    $ob['tls'] = $tls
}

function Parse-NodeUri([string]$line) {
    $t = $line.Trim()
    if (-not $t) { return $null }

    if ($t -match '(?i)^vmess://(.+)$') {
        $rest = $Matches[1]
        if (-not $rest.Contains('@')) {
            $raw = Decode-Base64Any $rest
            if (-not $raw) { return $null }
            try { $j = $raw | ConvertFrom-Json } catch { return $null }
            if (-not $j.add -or -not $j.port -or -not $j.id) { return $null }
            $ob = [ordered]@{
                type        = 'vmess'
                tag         = 'upstream-proxy'
                server      = [string]$j.add
                server_port = [int]$j.port
                uuid        = [string]$j.id
                security    = if ($j.scy) { [string]$j.scy } else { 'auto' }
                alter_id    = if ($j.aid) { [int]$j.aid } else { 0 }
            }
            Set-Transport $ob ([string]$j.net) @{ path = [string]$j.path; host = [string]$j.host; serviceName = [string]$j.path }
            $tlsVal = ([string]$j.tls).ToLowerInvariant()
            if ($tlsVal -in @('tls', '1', 'true')) {
                $sni = if ($j.sni) { [string]$j.sni } elseif ($j.host) { [string]$j.host } else { [string]$j.add }
                $ins = ($j.allowInsecure -eq $true -or "$($j.allowInsecure)" -eq '1')
                Set-Tls $ob 'tls' $sni ([string]$j.fp) ([string]$j.alpn) $ins '' ''
            }
            Add-DomainResolver $ob
            $nm = if ($j.ps) { [string]$j.ps } else { "$($j.add):$($j.port)" }
            return [pscustomobject]@{ Name = $nm; Proto = 'vmess'; Endpoint = "$($j.add):$($j.port)"; Outbound = $ob }
        }
    }

    if ($t -notmatch '^([A-Za-z0-9+.\-]+)://([^#]*)(?:#(.*))?$') { return $null }
    $scheme = $Matches[1].ToLowerInvariant()
    $body   = $Matches[2]
    $frag   = if ($Matches[3]) { Decode-UrlPart $Matches[3] } else { '' }
    $qIdx   = $body.IndexOf('?')
    $hier   = if ($qIdx -ge 0) { $body.Substring(0, $qIdx) } else { $body }
    $qStr   = if ($qIdx -ge 0) { $body.Substring($qIdx + 1) } else { '' }
    $hier   = $hier.TrimEnd('/')
    $q      = Parse-QueryMap $qStr

    if ($scheme -eq 'ss') {
        $method = ''; $pass = ''; $hostName = ''; $prt = 0
        $at = $hier.LastIndexOf('@')
        if ($at -gt 0) {
            $uinfo = $hier.Substring(0, $at)
            $hp = Split-HostPort $hier.Substring($at + 1)
            $hostName = $hp[0]; $prt = $hp[1]
            $uDec = Decode-UrlPart $uinfo
            if ($uDec.Contains(':')) {
                $ci = $uDec.IndexOf(':')
                $method = $uDec.Substring(0, $ci); $pass = $uDec.Substring($ci + 1)
            } else {
                $b = Decode-Base64Any $uinfo
                if ($b.Contains(':')) {
                    $ci = $b.IndexOf(':')
                    $method = $b.Substring(0, $ci); $pass = $b.Substring($ci + 1)
                }
            }
        } else {
            $b = Decode-Base64Any $hier
            $at2 = $b.LastIndexOf('@')
            if ($at2 -gt 0) {
                $up = $b.Substring(0, $at2)
                $hp = Split-HostPort $b.Substring($at2 + 1)
                $hostName = $hp[0]; $prt = $hp[1]
                $ci = $up.IndexOf(':')
                if ($ci -gt 0) { $method = $up.Substring(0, $ci); $pass = $up.Substring($ci + 1) }
            }
        }
        if (-not $hostName -or $prt -le 0 -or -not $method) { return $null }
        $ob = [ordered]@{ type = 'shadowsocks'; tag = 'upstream-proxy'; server = $hostName; server_port = $prt; method = $method; password = $pass }
        Add-DomainResolver $ob
        return [pscustomobject]@{ Name = $(if ($frag) { $frag } else { "${hostName}:$prt" }); Proto = 'ss'; Endpoint = "${hostName}:$prt"; Outbound = $ob }
    }

    if ($scheme -in @('vless', 'trojan', 'vmess')) {
        $at = $hier.LastIndexOf('@')
        if ($at -le 0) { return $null }
        $cred = Decode-UrlPart $hier.Substring(0, $at)
        $hp   = Split-HostPort $hier.Substring($at + 1)
        $hostName = $hp[0]; $prt = $hp[1]
        if (-not $hostName -or $prt -le 0 -or -not $cred) { return $null }
        $ob = [ordered]@{ type = $scheme; tag = 'upstream-proxy'; server = $hostName; server_port = $prt }
        if ($scheme -eq 'trojan') {
            $ob['password'] = $cred
        } else {
            $ob['uuid'] = $cred
            if ($scheme -eq 'vless' -and $q['flow']) { $ob['flow'] = [string]$q['flow'] }
            if ($scheme -eq 'vmess') { $ob['security'] = $(if ($q['encryption']) { [string]$q['encryption'] } else { 'auto' }); $ob['alter_id'] = 0 }
        }
        $sec = if ($q['security']) { [string]$q['security'] } elseif ($scheme -eq 'trojan') { 'tls' } elseif ($q['pbk']) { 'reality' } else { '' }
        $sni = if ($q['sni']) { [string]$q['sni'] } elseif ($q['peer']) { [string]$q['peer'] } elseif ($q['host']) { [string]$q['host'] } else { $hostName }
        $insVal = if ($q['allowInsecure']) { [string]$q['allowInsecure'] } elseif ($q['insecure']) { [string]$q['insecure'] } else { '0' }
        $ins = ($insVal -match '^(?i)(1|true|yes)$')
        Set-Tls $ob $sec $sni ([string]$q['fp']) ([string]$q['alpn']) $ins ([string]$q['pbk']) ([string]$q['sid'])
        Set-Transport $ob ([string]$q['type']) $q
        Add-DomainResolver $ob
        return [pscustomobject]@{ Name = $(if ($frag) { $frag } else { "${hostName}:$prt" }); Proto = $scheme; Endpoint = "${hostName}:$prt"; Outbound = $ob }
    }

    if ($scheme -in @('hysteria2', 'hy2')) {
        $at = $hier.LastIndexOf('@')
        $cred = if ($at -ge 0) { Decode-UrlPart $hier.Substring(0, $at) } else { '' }
        $hpPart = if ($at -ge 0) { $hier.Substring($at + 1) } else { $hier }
        $hp = Split-HostPort $hpPart
        $hostName = if ($hp[0]) { $hp[0] } else { $hpPart }
        $prt = $hp[1]
        $mport = if ($q['mport']) { [string]$q['mport'] } elseif ($q['ports']) { [string]$q['ports'] } else { '' }
        if (-not $hostName -or ($prt -le 0 -and -not $mport)) { return $null }
        if (-not $cred -and $q['auth']) { $cred = [string]$q['auth'] }
        $ob = [ordered]@{ type = 'hysteria2'; tag = 'upstream-proxy'; server = $hostName; password = $cred }
        if ($mport) {
            $ranges = @()
            foreach ($seg in ($mport -split ',')) {
                $s2 = ($seg -replace '\s+', '') -replace '-', ':'
                if ($s2 -match '^\d+$') { $ranges += "${s2}:${s2}" }
                elseif ($s2 -match '^\d+:\d+$') { $ranges += $s2 }
            }
            if ($ranges.Count -gt 0) { $ob['server_ports'] = (New-JsonList $ranges) } else { $ob['server_port'] = $(if ($prt -gt 0) { $prt } else { 443 }) }
        } else {
            $ob['server_port'] = $(if ($prt -gt 0) { $prt } else { 443 })
        }
        if ($q['obfs'] -eq 'salamander') {
            $ob['obfs'] = [ordered]@{ type = 'salamander'; password = [string]$q['obfs-password'] }
        }
        $sni = if ($q['sni']) { [string]$q['sni'] } elseif ($q['peer']) { [string]$q['peer'] } else { $hostName }
        $insVal = if ($q['insecure']) { [string]$q['insecure'] } elseif ($q['allowInsecure']) { [string]$q['allowInsecure'] } else { '0' }
        Set-Tls $ob 'tls' $sni '' ([string]$q['alpn']) ($insVal -match '^(?i)(1|true|yes)$') '' ''
        Add-DomainResolver $ob
        $epPort = if ($prt -gt 0) { $prt } elseif ($mport) { $mport } else { 443 }
        return [pscustomobject]@{ Name = $(if ($frag) { $frag } else { "${hostName}:$epPort" }); Proto = 'hysteria2'; Endpoint = "${hostName}:$epPort"; Outbound = $ob }
    }

    if ($scheme -eq 'tuic') {
        $at = $hier.LastIndexOf('@')
        if ($at -le 0) { return $null }
        $uinfo = $hier.Substring(0, $at)
        $hp = Split-HostPort $hier.Substring($at + 1)
        $hostName = $hp[0]; $prt = $hp[1]
        $ci = $uinfo.IndexOf(':')
        $uuid = if ($ci -ge 0) { Decode-UrlPart $uinfo.Substring(0, $ci) } else { Decode-UrlPart $uinfo }
        $pass = if ($ci -ge 0) { Decode-UrlPart $uinfo.Substring($ci + 1) } else { '' }
        if (-not $hostName -or $prt -le 0 -or -not $uuid) { return $null }
        $cc = if ($q['congestion_control']) { [string]$q['congestion_control'] } else { 'bbr' }
        $ob = [ordered]@{ type = 'tuic'; tag = 'upstream-proxy'; server = $hostName; server_port = $prt; uuid = $uuid; password = $pass; congestion_control = $cc }
        if ($q['udp_relay_mode']) { $ob['udp_relay_mode'] = [string]$q['udp_relay_mode'] }
        $sni = if ($q['sni']) { [string]$q['sni'] } else { $hostName }
        $insVal = if ($q['allow_insecure']) { [string]$q['allow_insecure'] } elseif ($q['insecure']) { [string]$q['insecure'] } else { '0' }
        $alpn = if ($q['alpn']) { [string]$q['alpn'] } else { 'h3' }
        Set-Tls $ob 'tls' $sni '' $alpn ($insVal -match '^(?i)(1|true|yes)$') '' ''
        Add-DomainResolver $ob
        return [pscustomobject]@{ Name = $(if ($frag) { $frag } else { "${hostName}:$prt" }); Proto = 'tuic'; Endpoint = "${hostName}:$prt"; Outbound = $ob }
    }

    if ($scheme -in @('wireguard', 'wg')) {
        $at = $hier.LastIndexOf('@')
        $priv = if ($at -ge 0) { Decode-UrlPart $hier.Substring(0, $at) } else { '' }
        $hpPart = if ($at -ge 0) { $hier.Substring($at + 1) } else { $hier }
        $hp = Split-HostPort $hpPart
        $qlc = @{}
        foreach ($k in $q.Keys) { $qlc[$k.ToLowerInvariant()] = $q[$k] }
        if (-not $priv) { $priv = if ($qlc['privatekey']) { $qlc['privatekey'] } else { $qlc['private_key'] } }
        $pub = if ($qlc['publickey']) { $qlc['publickey'] } elseif ($qlc['public_key']) { $qlc['public_key'] } elseif ($qlc['peer_public_key']) { $qlc['peer_public_key'] } else { $qlc['pbk'] }
        $psk = if ($qlc['presharedkey']) { $qlc['presharedkey'] } elseif ($qlc['pre_shared_key']) { $qlc['pre_shared_key'] } else { $qlc['psk'] }
        $addr = if ($qlc['address']) { $qlc['address'] } else { $qlc['ip'] }
        $ka = if ($qlc['keepalive']) { $qlc['keepalive'] } elseif ($qlc['persistent_keepalive']) { $qlc['persistent_keepalive'] } else { $qlc['persistentkeepalive'] }
        return New-WgNode @{
            name           = $frag
            server         = $hp[0]
            port           = $hp[1]
            private_key    = $priv
            address        = $addr
            ipv6           = $qlc['ipv6']
            mtu            = $qlc['mtu']
            public_key     = $pub
            pre_shared_key = $psk
            reserved       = $qlc['reserved']
            keepalive      = $ka
        }
    }

    if ($scheme -in @('socks5', 'socks', 'socks5h', 'http', 'https')) {
        $at = $hier.LastIndexOf('@')
        $user = ''; $pass = ''
        $hpPart = $hier
        if ($at -ge 0) {
            $uinfo = $hier.Substring(0, $at); $hpPart = $hier.Substring($at + 1)
            $ci = $uinfo.IndexOf(':')
            if ($ci -ge 0) { $user = Decode-UrlPart $uinfo.Substring(0, $ci); $pass = Decode-UrlPart $uinfo.Substring($ci + 1) }
            else {
                $b = Decode-Base64Any $uinfo
                $ci2 = $b.IndexOf(':')
                if ($ci2 -ge 0) { $user = $b.Substring(0, $ci2); $pass = $b.Substring($ci2 + 1) } else { $user = Decode-UrlPart $uinfo }
            }
        }
        $hp = Split-HostPort $hpPart
        $hostName = $hp[0]; $prt = $hp[1]
        if (-not $hostName -or $prt -le 0) { return $null }
        if ($hostName -in @('127.0.0.1', 'localhost')) { $hostName = 'host.docker.internal' }
        $isSocks = $scheme.StartsWith('socks')
        $ob = [ordered]@{ type = $(if ($isSocks) { 'socks' } else { 'http' }); tag = 'upstream-proxy'; server = $hostName; server_port = $prt }
        if ($isSocks) { $ob['version'] = '5' }
        if ($user) { $ob['username'] = $user }
        if ($pass) { $ob['password'] = $pass }
        if ($scheme -eq 'https') { $ob['tls'] = [ordered]@{ enabled = $true; server_name = $hostName } }
        Add-DomainResolver $ob
        return [pscustomobject]@{ Name = $(if ($frag) { $frag } else { "${hostName}:$prt" }); Proto = $ob['type']; Endpoint = "${hostName}:$prt"; Outbound = $ob }
    }

    return $null
}

function Convert-ClashMapToNode([hashtable]$kv, [hashtable]$nested) {
    $t = if ($kv['type']) { ([string]$kv['type']).ToLowerInvariant() } else { '' }
    $srv = [string]$kv['server']
    $prt = if ($kv['port']) { [int]$kv['port'] } else { 0 }
    if (-not $t -or -not $srv -or ($prt -le 0 -and -not $kv['ports'])) { return $null }
    $nm = if ($kv['name']) { [string]$kv['name'] } else { "${srv}:$prt" }

    if ($t -eq 'ss') {
        if (-not $kv['cipher']) { return $null }
        $ob = [ordered]@{ type = 'shadowsocks'; tag = 'upstream-proxy'; server = $srv; server_port = $prt; method = [string]$kv['cipher']; password = [string]$kv['password'] }
        Add-DomainResolver $ob
        return [pscustomobject]@{ Name = $nm; Proto = 'ss'; Endpoint = "${srv}:$prt"; Outbound = $ob }
    }
    if ($t -in @('vless', 'trojan', 'vmess')) {
        $ob = [ordered]@{ type = $t; tag = 'upstream-proxy'; server = $srv; server_port = $prt }
        if ($t -eq 'trojan') { $ob['password'] = [string]$kv['password'] }
        else {
            $ob['uuid'] = [string]$kv['uuid']
            if ($t -eq 'vless' -and $kv['flow']) { $ob['flow'] = [string]$kv['flow'] }
            if ($t -eq 'vmess') { $ob['security'] = $(if ($kv['cipher']) { [string]$kv['cipher'] } else { 'auto' }); $ob['alter_id'] = $(if ($kv['alterId']) { [int]$kv['alterId'] } else { 0 }) }
        }
        $ro = if ($nested['reality-opts']) { $nested['reality-opts'] } else { @{} }
        $pbk = [string]$ro['public-key']; $sid = [string]$ro['short-id']
        $tlsOn = ($t -eq 'trojan') -or ("$($kv['tls'])" -match '^(?i)(true|1|yes)$') -or ([bool]$pbk)
        if ($tlsOn) {
            $sec = if ($pbk) { 'reality' } else { 'tls' }
            $sni = if ($kv['servername']) { [string]$kv['servername'] } elseif ($kv['sni']) { [string]$kv['sni'] } else { $srv }
            $ins = ("$($kv['skip-cert-verify'])" -match '^(?i)(true|1|yes)$')
            Set-Tls $ob $sec $sni ([string]$kv['client-fingerprint']) '' $ins $pbk $sid
        }
        $wo = if ($nested['ws-opts']) { $nested['ws-opts'] } else { @{} }
        $go = if ($nested['grpc-opts']) { $nested['grpc-opts'] } else { @{} }
        Set-Transport $ob ([string]$kv['network']) @{ path = [string]$wo['path']; host = $(if ($wo['Host']) { [string]$wo['Host'] } else { [string]$kv['servername'] }); serviceName = [string]$go['grpc-service-name'] }
        Add-DomainResolver $ob
        return [pscustomobject]@{ Name = $nm; Proto = $t; Endpoint = "${srv}:$prt"; Outbound = $ob }
    }
    if ($t -eq 'hysteria2') {
        $ob = [ordered]@{ type = 'hysteria2'; tag = 'upstream-proxy'; server = $srv; password = [string]$kv['password'] }
        if ($kv['ports']) {
            $ranges = @()
            foreach ($seg in (([string]$kv['ports']) -split ',')) {
                $s2 = ($seg -replace '\s+', '') -replace '-', ':'
                if ($s2 -match '^\d+$') { $ranges += "${s2}:${s2}" } elseif ($s2 -match '^\d+:\d+$') { $ranges += $s2 }
            }
            if ($ranges.Count -gt 0) { $ob['server_ports'] = (New-JsonList $ranges) } else { $ob['server_port'] = $(if ($prt -gt 0) { $prt } else { 443 }) }
        } else { $ob['server_port'] = $prt }
        if ($kv['obfs'] -eq 'salamander') { $ob['obfs'] = [ordered]@{ type = 'salamander'; password = [string]$kv['obfs-password'] } }
        $sni = if ($kv['sni']) { [string]$kv['sni'] } else { $srv }
        $ins = ("$($kv['skip-cert-verify'])" -match '^(?i)(true|1|yes)$')
        Set-Tls $ob 'tls' $sni '' '' $ins '' ''
        Add-DomainResolver $ob
        return [pscustomobject]@{ Name = $nm; Proto = 'hysteria2'; Endpoint = "${srv}:$prt"; Outbound = $ob }
    }
    if ($t -eq 'wireguard') {
        return New-WgNode @{
            name           = $nm
            server         = $srv
            port           = $prt
            private_key    = $(if ($kv['private-key']) { $kv['private-key'] } else { $kv['private_key'] })
            address        = $(if ($kv['ip']) { $kv['ip'] } else { $kv['address'] })
            ipv6           = $kv['ipv6']
            mtu            = $kv['mtu']
            public_key     = $(if ($kv['public-key']) { $kv['public-key'] } elseif ($kv['public_key']) { $kv['public_key'] } else { $kv['peer-public-key'] })
            pre_shared_key = $(if ($kv['pre-shared-key']) { $kv['pre-shared-key'] } else { $kv['pre_shared_key'] })
            reserved       = $kv['reserved']
            keepalive      = $(if ($kv['persistent-keepalive']) { $kv['persistent-keepalive'] } else { $kv['keepalive'] })
        }
    }
    if ($t -in @('socks5', 'http')) {
        $ob = [ordered]@{ type = $(if ($t -eq 'socks5') { 'socks' } else { 'http' }); tag = 'upstream-proxy'; server = $srv; server_port = $prt }
        if ($t -eq 'socks5') { $ob['version'] = '5' }
        if ($kv['username']) { $ob['username'] = [string]$kv['username'] }
        if ($kv['password']) { $ob['password'] = [string]$kv['password'] }
        Add-DomainResolver $ob
        return [pscustomobject]@{ Name = $nm; Proto = $ob['type']; Endpoint = "${srv}:$prt"; Outbound = $ob }
    }
    return $null
}

function Parse-SubscriptionText([string]$txt) {
    $t = ($txt -replace "^\uFEFF", '') -replace "\r\n", "`n"
    $nodes = New-Object System.Collections.Generic.List[object]

    if ($t -match '(?i)\[Interface\]' -and $t -match '(?i)\[Peer\]') {
        $wgn = Parse-WgConf $t
        if ($wgn) { $nodes.Add($wgn); return $nodes }
    }

    if ($t -match '^\s*\{') {
        try {
            $j = $t | ConvertFrom-Json
            if ($j.endpoints) {
                foreach ($e in $j.endpoints) {
                    if (([string]$e.type).ToLowerInvariant() -ne 'wireguard') { continue }
                    $p0 = if ($e.peers -and @($e.peers).Count -gt 0) { $e.peers[0] } else { [pscustomobject]@{} }
                    $wgn = New-WgNode @{
                        name           = [string]$e.tag
                        server         = $(if ($p0.address) { [string]$p0.address } else { [string]$e.server })
                        port           = $(if ($p0.port) { [int]$p0.port } else { [int]$e.server_port })
                        private_key    = [string]$e.private_key
                        address        = $(if ($e.address) { $e.address } else { $e.local_address })
                        mtu            = $e.mtu
                        public_key     = $(if ($p0.public_key) { [string]$p0.public_key } else { [string]$e.peer_public_key })
                        pre_shared_key = $(if ($p0.pre_shared_key) { [string]$p0.pre_shared_key } else { [string]$e.pre_shared_key })
                        reserved       = $(if ($p0.reserved) { $p0.reserved } else { $e.reserved })
                        keepalive      = $p0.persistent_keepalive_interval
                    }
                    if ($wgn) { $nodes.Add($wgn) }
                }
            }
            if ($j.outbounds) {
                foreach ($o in $j.outbounds) {
                    $ot = ([string]$o.type).ToLowerInvariant()
                    if (-not $ot -or $ot -in @('direct', 'block', 'dns', 'selector', 'urltest')) { continue }
                    if ($ot -eq 'wireguard') {
                        $p0 = if ($o.peers -and @($o.peers).Count -gt 0) { $o.peers[0] } else { [pscustomobject]@{} }
                        $wgn = New-WgNode @{
                            name           = [string]$o.tag
                            server         = $(if ($o.server) { [string]$o.server } else { [string]$p0.address })
                            port           = $(if ($o.server_port) { [int]$o.server_port } else { [int]$p0.port })
                            private_key    = [string]$o.private_key
                            address        = $(if ($o.local_address) { $o.local_address } else { $o.address })
                            mtu            = $o.mtu
                            public_key     = $(if ($o.peer_public_key) { [string]$o.peer_public_key } else { [string]$p0.public_key })
                            pre_shared_key = $(if ($o.pre_shared_key) { [string]$o.pre_shared_key } else { [string]$p0.pre_shared_key })
                            reserved       = $(if ($o.reserved) { $o.reserved } else { $p0.reserved })
                        }
                        if ($wgn) { $nodes.Add($wgn) }
                        continue
                    }
                    if (-not $o.server) { continue }
                    $origTag = if ($o.tag) { [string]$o.tag } else { "$($o.server):$($o.server_port)" }
                    $o | Add-Member -NotePropertyName 'tag' -NotePropertyValue 'upstream-proxy' -Force
                    if ($o.PSObject.Properties['detour']) { $o.PSObject.Properties.Remove('detour') }
                    $srv = [string]$o.server
                    if ($srv -eq 'host.docker.internal') { $o | Add-Member -NotePropertyName 'domain_resolver' -NotePropertyValue 'hosts-dns' -Force }
                    elseif (-not (Test-IpLiteral $srv)) { $o | Add-Member -NotePropertyName 'domain_resolver' -NotePropertyValue 'bootstrap' -Force }
                    $nodes.Add([pscustomobject]@{ Name = $origTag; Proto = $ot; Endpoint = "${srv}:$($o.server_port)"; Outbound = $o })
                }
            }
            if ($nodes.Count -gt 0) { return $nodes }
        } catch { }
    }

    if ($t -notmatch '://' -and $t -notmatch '(?m)^\s*proxies\s*:') {
        $dec = Decode-Base64Any $t
        if ($dec -and ($dec -match '://' -or $dec -match 'proxies\s*:' -or ($dec -match '(?i)\[Interface\]' -and $dec -match '(?i)\[Peer\]'))) {
            $t = $dec -replace "\r\n", "`n"
            if ($t -match '(?i)\[Interface\]' -and $t -match '(?i)\[Peer\]') {
                $wgn = Parse-WgConf $t
                if ($wgn) { $nodes.Add($wgn); return $nodes }
            }
        }
    }

    $inProxies = $false
    foreach ($rawLine in ($t -split "`n")) {
        $trimmed = $rawLine.Trim()
        if (-not $trimmed -or $trimmed.StartsWith('#')) { continue }
        if ($trimmed -match '^(?i)(vless|vmess|trojan|ss|hysteria2|hy2|tuic|wireguard|wg|socks5|socks5h|socks|http|https)://') {
            $n = Parse-NodeUri $trimmed
            if ($n) { $nodes.Add($n) }
            continue
        }
        if ($rawLine -match '^proxies\s*:') { $inProxies = $true; continue }
        if ($inProxies) {
            if ($rawLine -match '^[A-Za-z0-9_\-]+\s*:') { $inProxies = $false; continue }
            if ($trimmed -match '^-\s*\{(.*)\}\s*$') {
                $inner = $Matches[1]
                # 先取出 reserved: [a, b, c]：下面会清掉方括号数组，还会按逗号拆分
                $resCsv = if ($inner -cmatch 'reserved\s*:\s*\[\s*(\d+\s*,\s*\d+\s*,\s*\d+)\s*\]') { $Matches[1] } else { '' }
                $nested = @{}
                $inner = [regex]::Replace($inner, '([a-zA-Z0-9_\-]+)\s*:\s*\{([^{}]*)\}', {
                    param($m)
                    $nh = @{}
                    foreach ($p in ($m.Groups[2].Value -split ',')) {
                        if ($p -match '^\s*([a-zA-Z0-9_\-]+)\s*:\s*(.*?)\s*$') { $nh[$Matches[1]] = $Matches[2].Trim("'", '"') }
                    }
                    $nested[$m.Groups[1].Value] = $nh
                    return ''
                })
                $inner = $inner -replace '\[[^\]]*\]', ''
                $kv = @{}
                foreach ($p in ($inner -split ',')) {
                    if ($p -match '^\s*([a-zA-Z0-9_\-]+)\s*:\s*(.*?)\s*$') { $kv[$Matches[1]] = $Matches[2].Trim("'", '"') }
                }
                if ($resCsv) { $kv['reserved'] = $resCsv }
                $n = Convert-ClashMapToNode $kv $nested
                if ($n) { $nodes.Add($n) }
            }
        }
    }
    return $nodes
}

function Parse-SingleWgText([string]$raw) {
    $script:LastWgErr = ''
    $ns = Parse-SubscriptionText $raw
    foreach ($n in $ns) {
        if ($n.Proto -eq 'wireguard') { return $n }
    }
    $msg = if ($script:LastWgErr) { $script:LastWgErr } else { '未能识别有效的 WireGuard 配置（请粘贴完整的 [Interface]/[Peer] 配置文件内容，或 wireguard:// 链接）' }
    throw $msg
}

if ($NormalizeWg) {
    $raw = if ($WgFile) { [IO.File]::ReadAllText($WgFile, [Text.Encoding]::UTF8) } elseif ($Wg) { $Wg } elseif ($Uri) { $Uri } else { throw '请通过 -Wg、-WgFile 或 -Uri 提供 WireGuard 配置' }
    $wgn = Parse-SingleWgText $raw
    Write-Output $wgn.CanonicalUri
    exit 0
}

$chosen = $null
if ($Mode -eq 'port') {
    $s = ($Port.Trim() -replace '^[A-Za-z0-9+.\-]+://', '').TrimEnd('/')
    $hostName = ''; $prt = 0
    if ($s -match '^(\d{1,5})$') { $hostName = 'host.docker.internal'; $prt = [int]$Matches[1] }
    elseif ($s -match '^([A-Za-z0-9.\-]+):(\d{1,5})$') {
        $hostName = $Matches[1]; $prt = [int]$Matches[2]
        if ($hostName -in @('127.0.0.1', 'localhost')) { $hostName = 'host.docker.internal' }
    } else { throw "端口格式无效：$Port" }
    if ($prt -lt 1 -or $prt -gt 65535) { throw "端口超出范围：$prt" }
    $ob = [ordered]@{ type = 'socks'; tag = 'upstream-proxy'; server = $hostName; server_port = $prt; version = '5' }
    Add-DomainResolver $ob
    $chosen = [pscustomobject]@{ Name = "${hostName}:$prt"; Proto = 'socks5'; Endpoint = "${hostName}:$prt"; Outbound = $ob }
} else {
    $script:LastWgErr = ''
    $txt = if ($SubFile) { [IO.File]::ReadAllText($SubFile, [Text.Encoding]::UTF8) } else { $Uri }
    $nodes = @(Parse-SubscriptionText $txt)
    if ($nodes.Count -eq 0) {
        if ($script:LastWgErr) { throw $script:LastWgErr }
        throw "未能从输入链接或订阅中解析出任何有效节点（支持 vless / hy2 / hysteria2 / trojan / vmess / ss / tuic / wireguard / socks5 / WireGuard .conf / Base64 订阅 / Clash YAML / sing-box JSON）"
    }
    if ($List) {
        for ($i = 0; $i -lt $nodes.Count; $i++) {
            $n = $nodes[$i]
            $nm = ($n.Name -replace '[\t\r\n]+', ' ')
            Write-Output "$($i + 1)`t$($n.Proto)`t$($n.Endpoint)`t$nm"
        }
        exit 0
    }
    if ($Select) {
        $idx = 0
        if ([int]::TryParse($Select, [ref]$idx) -and $idx -ge 1 -and $idx -le $nodes.Count) {
            $chosen = $nodes[$idx - 1]
        } else {
            $kw = $Select.ToLowerInvariant()
            $chosen = $nodes | Where-Object { $_.Name.ToLowerInvariant().Contains($kw) -or $_.Endpoint.ToLowerInvariant().Contains($kw) } | Select-Object -First 1
            if (-not $chosen) { throw "在订阅中未找到匹配「$Select」的节点" }
        }
    } else {
        $chosen = $nodes[0]
    }
}

$wgOverlay = $null
if ($WgFile) {
    $wgRaw = [IO.File]::ReadAllText($WgFile, [Text.Encoding]::UTF8)
    if ($wgRaw.Trim()) { $wgOverlay = Parse-SingleWgText $wgRaw }
} elseif ($Wg -and $Wg.Trim()) {
    $wgOverlay = Parse-SingleWgText $Wg
}

$inbObj = if ($MixedOnly -gt 0) {
    [ordered]@{ type = 'mixed'; tag = 'mixed-in'; listen = '0.0.0.0'; listen_port = $MixedOnly }
} else {
    [ordered]@{
        type                  = 'tun'
        tag                   = 'tun-in'
        interface_name        = 'tun0'
        address               = (New-JsonList @('172.19.0.1/30'))
        auto_route            = $true
        strict_route          = $true
        stack                 = 'gvisor'
        route_exclude_address = (New-JsonList @('127.0.0.0/8', '172.16.0.0/12', '192.168.65.0/24'))
    }
}

$dnsServers = New-Object System.Collections.Generic.List[object]
[void]$dnsServers.Add([ordered]@{ tag = 'remote';    type = 'https'; server = '1.1.1.1'; detour = 'upstream-proxy' })
[void]$dnsServers.Add([ordered]@{ tag = 'hosts-dns'; type = 'hosts' })
[void]$dnsServers.Add([ordered]@{ tag = 'bootstrap'; type = 'https'; server = '223.5.5.5' })

$outboundsList = New-Object System.Collections.Generic.List[object]
$endpointsList = New-Object System.Collections.Generic.List[object]

if ($wgOverlay) {
    if ($chosen.Proto -eq 'http') {
        throw "HTTP 代理不支持转发 WireGuard 的 UDP 握手流量，请改用 SOCKS5 混合端口或支持 UDP 的节点（VLESS / Hysteria2 / Trojan / Shadowsocks / TUIC）"
    }
    if ($wgOverlay.IsLocalEp) {
        throw "启用「前置代理 + WireGuard」链式落地时，WireGuard 的 Endpoint 必须填海外服务端的真实公网 IP 或域名，不能填 127.0.0.1（若你已在本机做 UDP 端口转发，请关闭前置代理叠加，直接将 WireGuard 作为独立节点导入）"
    }
    if ($chosen.PSObject.Properties['IsEndpoint'] -and $chosen.IsEndpoint) {
        $chosen.EndpointCfg['tag'] = 'front-proxy'
        [void]$endpointsList.Add($chosen.EndpointCfg)
    } else {
        if ($chosen.Outbound -is [System.Collections.IDictionary]) { $chosen.Outbound['tag'] = 'front-proxy' }
        else { $chosen.Outbound | Add-Member -NotePropertyName 'tag' -NotePropertyValue 'front-proxy' -Force }
        [void]$outboundsList.Add($chosen.Outbound)
    }
    $wgEp = $wgOverlay.EndpointCfg
    $wgEp['tag']    = 'upstream-proxy'
    $wgEp['detour'] = 'front-proxy'
    if (-not $wgEp['mtu'] -or [int]$wgEp['mtu'] -gt 1280) { $wgEp['mtu'] = 1280 }
    $peer0 = $wgEp['peers'][0]
    if (-not $peer0['persistent_keepalive_interval']) { $peer0['persistent_keepalive_interval'] = 25 }
    if (-not (Test-IpLiteral ([string]$peer0['address']))) {
        $dnsServers.Insert(1, [ordered]@{ tag = 'front-dns'; type = 'https'; server = '1.1.1.1'; detour = 'front-proxy' })
        $wgEp['domain_resolver'] = 'front-dns'
    } else {
        [void]$wgEp.Remove('domain_resolver')
    }
    [void]$endpointsList.Add($wgEp)
} elseif ($chosen.PSObject.Properties['IsEndpoint'] -and $chosen.IsEndpoint) {
    [void]$endpointsList.Add($chosen.EndpointCfg)
} else {
    [void]$outboundsList.Add($chosen.Outbound)
}

$cfg = [ordered]@{
    log = [ordered]@{ level = 'warn'; timestamp = $true }
    dns = [ordered]@{
        servers    = $dnsServers
        rules      = (New-JsonList @( [ordered]@{ domain = (New-JsonList @('host.docker.internal')); server = 'hosts-dns' } ))
        final      = 'remote'
        strategy   = 'ipv4_only'
        optimistic = [ordered]@{ enabled = $true; timeout = '1h' }
    }
    inbounds = (New-JsonList @( $inbObj ))
    route    = [ordered]@{
        auto_detect_interface   = $true
        default_mark            = 666
        default_domain_resolver = 'bootstrap'
        rules                   = (New-JsonList @(
            [ordered]@{ action = 'sniff' },
            [ordered]@{ protocol = 'dns'; action = 'hijack-dns' }
        ))
        final = 'upstream-proxy'
    }
}
if ($endpointsList.Count -gt 0) { $cfg['endpoints'] = $endpointsList }
if ($outboundsList.Count -gt 0) { $cfg['outbounds'] = $outboundsList }

$jsonOut = $cfg | ConvertTo-Json -Depth 16
if ($Out) {
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [IO.File]::WriteAllText($Out, ($jsonOut + "`n"), $utf8NoBom)
    if ($wgOverlay) {
        $nm = ($wgOverlay.Name -replace '[\t\r\n]+', ' ')
        Write-Output "wireguard+$($chosen.Proto)`t$($wgOverlay.Endpoint) (经 $($chosen.Endpoint))`t$nm"
    } else {
        $nm = ($chosen.Name -replace '[\t\r\n]+', ' ')
        Write-Output "$($chosen.Proto)`t$($chosen.Endpoint)`t$nm"
    }
} else {
    Write-Output $jsonOut
}
