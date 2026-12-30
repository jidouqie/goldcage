#!/usr/bin/perl
# GoldCage 金丝笼 · 作者 jidouqie（全网同名「吉豆茄」）· github.com/jidouqie/goldcage · 禁止去除署名，见 LICENSE-KEEP-ATTRIBUTION
# GoldCage 节点链接 / 订阅内容 → sing-box 1.14 纯全局配置生成器（macOS / Linux 原生 Perl，零第三方依赖）
# 支持：
#   1) 本机/局域网端口模式：--mode port --port 7890 | 192.168.1.10:7890
#   2) 独立节点/订阅模式：  --mode node (--uri <链接或WG配置> | --sub-file <订阅或WG配置文件>) [--select <序号或关键字>] [--list]
#   3) 叠加三层 WG 落地：   [--wg <wireguard://链接或.conf内容> | --wg-file <WG配置文件>]（经前置代理 UDP 转发至海外 WG，消除 TCP/浏览器延迟差）
#   4) WG 配置归一化校验：  --normalize-wg (--wg <文本> | --wg-file <文件> | --uri <文本>) → 输出单行 wireguard:// 链接
#   5) 临时测试/构建桥接：  [--mixed-only <监听端口>]（仅开 mixed HTTP+SOCKS5 入站供宿主机探测/docker build 用；默认写纯 tun0 全局模式）
use strict;
use warnings;
use utf8;
use JSON::PP qw(encode_json decode_json);
use MIME::Base64 qw(decode_base64);

binmode(STDOUT, ':utf8');
binmode(STDERR, ':utf8');
utf8::decode($_) for @ARGV;

my ($mode, $port_spec, $uri_arg, $sub_file, $select, $out_file, $list_only, $mixed_only, $wg_arg, $wg_file, $norm_wg) =
   ('node', '', '', '', '', '', 0, 0, '', '', 0);
my $tag_salt = 'klma8V2Z';
my $LAST_WG_ERR = '';

while (@ARGV) {
    my $a = shift @ARGV;
    if    ($a eq '--mode')         { $mode       = shift(@ARGV) // ''; }
    elsif ($a eq '--port')         { $port_spec  = shift(@ARGV) // ''; }
    elsif ($a eq '--uri')          { $uri_arg    = shift(@ARGV) // ''; }
    elsif ($a eq '--sub-file')     { $sub_file   = shift(@ARGV) // ''; }
    elsif ($a eq '--select')       { $select     = shift(@ARGV) // ''; }
    elsif ($a eq '--out')          { $out_file   = shift(@ARGV) // ''; }
    elsif ($a eq '--list')         { $list_only  = 1; }
    elsif ($a eq '--mixed-only')   { $mixed_only = int(shift(@ARGV) // 1080); }
    elsif ($a eq '--wg')           { $wg_arg     = shift(@ARGV) // ''; }
    elsif ($a eq '--wg-file')      { $wg_file    = shift(@ARGV) // ''; }
    elsif ($a eq '--normalize-wg') { $norm_wg    = 1; }
    else { die "未知参数: $a\n"; }
}

sub url_decode {
    my ($s) = @_;
    return '' unless defined $s;
    $s =~ tr/+/ /;
    $s =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/eg;
    my $out = $s;
    utf8::decode($out);
    return $out;
}

sub b64_decode_any {
    my ($s) = @_;
    return '' unless defined $s;
    $s =~ s/\s+//g;
    $s =~ tr/-_/+\//;
    my $rem = length($s) % 4;
    $s .= ('=' x (4 - $rem)) if $rem;
    my $dec = eval { decode_base64($s) };
    return defined($dec) ? $dec : '';
}

sub parse_query {
    my ($q) = @_;
    my %h;
    return \%h unless defined $q && length $q;
    for my $pair (split /&/, $q) {
        next unless length $pair;
        my ($k, $v) = split /=/, $pair, 2;
        $h{url_decode($k)} = defined($v) ? url_decode($v) : '';
    }
    return \%h;
}

sub is_ip_literal {
    my ($h) = @_;
    return 1 if $h =~ /^\d{1,3}(?:\.\d{1,3}){3}$/;
    return 1 if $h =~ /:/;
    return 0;
}

sub url_encode {
    my ($s) = @_;
    return '' unless defined $s;
    my $bytes = $s;
    utf8::encode($bytes);
    $bytes =~ s/([^A-Za-z0-9_.~-])/sprintf("%%%02X", ord($1))/eg;
    return $bytes;
}

sub attach_resolver {
    my ($ob) = @_;
    my $srv = $ob->{server} // '';
    if ($srv eq 'host.docker.internal') {
        $ob->{domain_resolver} = 'hosts-dns';
    } elsif (length($srv) && !is_ip_literal($srv)) {
        $ob->{domain_resolver} = 'bootstrap';
    }
    return $ob;
}

sub parse_wg_reserved {
    my ($val) = @_;
    return undef unless defined $val;
    if (ref($val) eq 'ARRAY') {
        return undef unless @$val == 3;
        my @r = map { int($_) } @$val;
        return (grep { $_ < 0 || $_ > 255 } @r) ? undef : \@r;
    }
    my $s = "$val";
    $s =~ s/^\s+|\s+$//g;
    return undef unless length $s;
    $s =~ s/^\[|\]$//g;
    if ($s =~ /^\d+\s*,\s*\d+\s*,\s*\d+$/) {
        my @r = map { int($_) } split /\s*,\s*/, $s;
        return (grep { $_ < 0 || $_ > 255 } @r) ? undef : \@r;
    }
    my $dec = b64_decode_any($s);
    if (length($dec) == 3) {
        return [ map { ord(substr($dec, $_, 1)) } (0..2) ];
    }
    return undef;
}

sub normalize_wg_addresses {
    my (@inputs) = @_;
    my @out;
    for my $in (@inputs) {
        next unless defined $in;
        my @items = ref($in) eq 'ARRAY' ? @$in : split(/[\s,]+/, "$in");
        for my $it (@items) {
            $it =~ s/^\s+|\s+$//g;
            next unless length $it;
            if ($it =~ m{^(\d{1,3}(?:\.\d{1,3}){3})(?:/(\d{1,2}))?$}) {
                my ($ip, $plen) = ($1, defined($2) ? int($2) : 32);
                next if $plen < 1 || $plen > 32;
                push @out, "$ip/$plen";
            } elsif ($it =~ /:/ && $it =~ m{^([0-9A-Fa-f:]+)(?:/(\d{1,3}))?$}) {
                my ($ip, $plen) = ($1, defined($2) ? int($2) : 128);
                next if $plen < 1 || $plen > 128;
                push @out, "$ip/$plen";
            }
        }
    }
    return \@out;
}

sub is_valid_wg_key {
    my ($k) = @_;
    return 0 unless defined $k;
    $k =~ s/^\s+|\s+$//g;
    return 0 unless $k =~ m{^[A-Za-z0-9+/=_-]{42,46}$};
    my $dec = b64_decode_any($k);
    return length($dec) == 32 ? 1 : 0;
}

sub build_wg_node {
    my (%p) = @_;
    my $raw_host = $p{server} // '';
    $raw_host =~ s/^\s+|\s+$//g;
    $raw_host =~ s/^\[|\]$//g;
    my $port = int($p{port} // 0);
    my $priv = $p{private_key} // ''; $priv =~ s/^\s+|\s+$//g;
    my $pub  = $p{public_key}  // ''; $pub  =~ s/^\s+|\s+$//g;
    my $psk  = $p{pre_shared_key} // ''; $psk =~ s/^\s+|\s+$//g;
    my $addrs = normalize_wg_addresses($p{address}, $p{ipv6});
    return (undef, 'WireGuard 配置缺少有效的服务端 Endpoint（地址:端口）') unless length($raw_host) && $port >= 1 && $port <= 65535;
    return (undef, 'WireGuard 私钥（PrivateKey）缺失或格式无效（应为 32 字节 Base64 密钥）') unless is_valid_wg_key($priv);
    return (undef, 'WireGuard 服务端公钥（PublicKey）缺失或格式无效（应为 32 字节 Base64 密钥）') unless is_valid_wg_key($pub);
    return (undef, 'WireGuard 预共享密钥（PresharedKey）格式无效') if length($psk) && !is_valid_wg_key($psk);
    return (undef, 'WireGuard 配置缺少客户端内网地址（Address / ip，例如 10.7.0.2/32）') unless @$addrs;

    my $is_local = ($raw_host eq '127.0.0.1' || lc($raw_host) eq 'localhost' || lc($raw_host) eq 'host.docker.internal') ? 1 : 0;
    my $dial_host = ($raw_host eq '127.0.0.1' || lc($raw_host) eq 'localhost') ? 'host.docker.internal' : $raw_host;
    my $has_v6 = (grep { /:/ } @$addrs) ? 1 : 0;
    my @allowed = $has_v6 ? ('0.0.0.0/0', '::/0') : ('0.0.0.0/0');

    my $mtu = int($p{mtu} // 0);
    $mtu = 1280 if $mtu < 1200 || $mtu > 1420;
    my $ka = int($p{keepalive} // 0);
    my $res = parse_wg_reserved($p{reserved});

    my %peer = (
        address     => $dial_host,
        port        => $port,
        public_key  => $pub,
        allowed_ips => \@allowed,
    );
    $peer{pre_shared_key} = $psk if length $psk;
    $peer{reserved} = $res if $res;
    $peer{persistent_keepalive_interval} = $ka if $ka > 0 && $ka <= 3600;

    my %ep = (
        type        => 'wireguard',
        tag         => 'upstream-proxy',
        mtu         => $mtu,
        address     => $addrs,
        private_key => $priv,
        peers       => [ \%peer ],
    );
    if ($dial_host eq 'host.docker.internal') {
        $ep{domain_resolver} = 'hosts-dns';
    } elsif (!is_ip_literal($dial_host)) {
        $ep{domain_resolver} = 'bootstrap';
    }

    my $hp_disp = ($raw_host =~ /:/) ? "[$raw_host]:$port" : "$raw_host:$port";
    my $dial_disp = ($dial_host =~ /:/) ? "[$dial_host]:$port" : "$dial_host:$port";
    my $name = (defined $p{name} && length $p{name}) ? $p{name} : $hp_disp;

    my @qparts = (
        'address=' . url_encode(join(',', @$addrs)),
        'publickey=' . url_encode($pub),
        "mtu=$mtu",
    );
    push @qparts, 'presharedkey=' . url_encode($psk) if length $psk;
    push @qparts, 'reserved=' . join(',', @$res) if $res;
    push @qparts, "keepalive=$ka" if $ka > 0 && $ka <= 3600;
    my $canon = 'wireguard://' . url_encode($priv) . '@' . $hp_disp . '?' . join('&', @qparts);
    $canon .= '#' . url_encode($name) if length($name) && $name ne $hp_disp;

    return ({
        name          => $name,
        proto         => 'wireguard',
        endpoint      => $dial_disp,
        is_endpoint   => 1,
        is_local_ep   => $is_local,
        endpoint_cfg  => \%ep,
        canonical_uri => $canon,
    }, '');
}

sub parse_wg_conf {
    my ($txt) = @_;
    return (undef, '') unless defined $txt && $txt =~ /\[Interface\]/i && $txt =~ /\[Peer\]/i;
    my ($sec, $comment_name) = ('', '');
    my (%iface, %peer);
    my $peer_count = 0;
    for my $raw (split /\r?\n/, $txt) {
        my $line = $raw;
        $line =~ s/^\s+|\s+$//g;
        next unless length $line;
        if ($line =~ /^[#;]\s*(.+)$/) {
            my $c = $1;
            $c =~ s/^\s+|\s+$//g;
            if (!$sec && !$comment_name && length($c) <= 48 && $c !~ /^(?:generated|wireguard|config|interface|peer)/i) {
                $comment_name = $c;
            }
            next;
        }
        $line =~ s/\s+[#;].*$//;
        if ($line =~ /^\[([A-Za-z0-9_-]+)\]$/) {
            $sec = lc($1);
            if ($sec eq 'peer') {
                $peer_count++;
                last if $peer_count > 1;
            }
            next;
        }
        if ($line =~ /^([A-Za-z0-9_.-]+)\s*=\s*(.+)$/) {
            my ($k, $v) = (lc($1), $2);
            $v =~ s/^\s+|\s+$//g;
            $v =~ s/^['"]|['"]$//g;
            if ($sec eq 'interface') {
                if ($k eq 'address' && exists $iface{address}) { $iface{address} .= ",$v"; }
                else { $iface{$k} = $v; }
            } elsif ($sec eq 'peer') {
                $peer{$k} = $v;
            }
        }
    }
    my ($host, $port) = parse_host_port($peer{endpoint} // '');
    return build_wg_node(
        name           => $comment_name,
        server         => $host,
        port           => $port,
        private_key    => ($iface{privatekey} // $iface{private_key} // ''),
        address        => ($iface{address} // ''),
        mtu            => ($iface{mtu} // 0),
        public_key     => ($peer{publickey} // $peer{public_key} // ''),
        pre_shared_key => ($peer{presharedkey} // $peer{pre_shared_key} // ''),
        reserved       => ($peer{reserved} // undef),
        keepalive      => ($peer{persistentkeepalive} // $peer{persistent_keepalive} // 0),
    );
}

sub parse_host_port {
    my ($hp) = @_;
    if ($hp =~ /^\[([^\]]+)\]:(\d+)$/) { return ($1, int($2)); }
    if ($hp =~ /^([^:]+):(\d+)$/)      { return ($1, int($2)); }
    return ('', 0);
}

sub apply_transport {
    my ($ob, $net, $q) = @_;
    $net = lc($net // 'tcp');
    if ($net eq 'ws' || $net eq 'websocket') {
        my %tr = (type => 'ws');
        $tr{path} = $q->{path} if defined $q->{path} && length $q->{path};
        my $host = $q->{host} // $q->{wsHost} // '';
        $tr{headers} = { Host => $host } if length $host;
        $ob->{transport} = \%tr;
    } elsif ($net eq 'grpc') {
        my %tr = (type => 'grpc');
        my $sn = $q->{serviceName} // $q->{path} // '';
        $sn =~ s#^/##;
        $tr{service_name} = $sn if length $sn;
        $ob->{transport} = \%tr;
    } elsif ($net eq 'httpupgrade') {
        my %tr = (type => 'httpupgrade');
        $tr{path} = $q->{path} if defined $q->{path} && length $q->{path};
        $tr{host} = $q->{host} if defined $q->{host} && length $q->{host};
        $ob->{transport} = \%tr;
    } elsif ($net eq 'h2' || $net eq 'http') {
        my %tr = (type => 'http');
        $tr{path} = $q->{path} if defined $q->{path} && length $q->{path};
        $tr{host} = [ split /,/, $q->{host} ] if defined $q->{host} && length $q->{host};
        $ob->{transport} = \%tr;
    }
}

sub apply_tls {
    my ($ob, $sec, $sni, $fp, $alpn_str, $insecure, $pbk, $sid) = @_;
    $sec = lc($sec // '');
    return unless $sec eq 'tls' || $sec eq 'reality' || $sec eq 'xtls' || length($pbk // '');
    my %tls = (enabled => JSON::PP::true);
    $tls{server_name} = $sni if defined $sni && length $sni;
    $tls{insecure} = JSON::PP::true if $insecure;
    if (defined $alpn_str && length $alpn_str) {
        my @a = grep { length $_ } map { s/^\s+|\s+$//gr } split /,/, $alpn_str;
        $tls{alpn} = \@a if @a;
    }
    if ($sec eq 'reality' || length($pbk // '')) {
        $fp = 'chrome' unless defined $fp && length $fp;
        my %rl = (enabled => JSON::PP::true, public_key => ($pbk // ''));
        $rl{short_id} = $sid if defined $sid && length $sid;
        $tls{reality} = \%rl;
    }
    if (defined $fp && length $fp) {
        $tls{utls} = { enabled => JSON::PP::true, fingerprint => $fp };
    }
    $ob->{tls} = \%tls;
}

sub parse_uri {
    my ($line) = @_;
    $line =~ s/^\s+|\s+$//g;
    return undef unless length $line;

    if ($line =~ m{^vmess://(.+)$}i) {
        my $rest = $1;
        if ($rest !~ /\@/) {
            my $raw = b64_decode_any($rest);
            utf8::decode($raw);
            my $j = eval { decode_json($raw) };
            return undef unless ref($j) eq 'HASH' && $j->{add} && $j->{port} && $j->{id};
            my $name = $j->{ps} // "$j->{add}:$j->{port}";
            my %ob = (
                type        => 'vmess',
                tag         => 'upstream-proxy',
                server      => "$j->{add}",
                server_port => int($j->{port}),
                uuid        => "$j->{id}",
                security    => ($j->{scy} && length($j->{scy})) ? "$j->{scy}" : 'auto',
                alter_id    => int($j->{aid} // 0),
            );
            my $net = lc($j->{net} // 'tcp');
            apply_transport(\%ob, $net, {
                path        => $j->{path} // '',
                host        => $j->{host} // '',
                serviceName => $j->{path} // '',
            });
            my $tls_on = lc($j->{tls} // '');
            if ($tls_on eq 'tls' || $tls_on eq '1' || $tls_on eq 'true') {
                my $sni = $j->{sni} || $j->{host} || $j->{add};
                my $insec = ($j->{allowInsecure} || $j->{insecure}) ? 1 : 0;
                apply_tls(\%ob, 'tls', $sni, $j->{fp} // '', $j->{alpn} // '', $insec, '', '');
            }
            attach_resolver(\%ob);
            return { name => $name, proto => 'vmess', endpoint => "$ob{server}:$ob{server_port}", outbound => \%ob };
        }
    }

    return undef unless $line =~ m{^([a-zA-Z0-9+.-]+)://([^#]*)(?:#(.*))?$};
    my ($scheme, $body, $frag) = (lc($1), $2, defined($3) ? url_decode($3) : '');
    my ($hier, $query_str) = split /\?/, $body, 2;
    $hier =~ s{/$}{};
    my $q = parse_query($query_str // '');

    if ($scheme eq 'ss') {
        my ($method, $pass, $host, $port);
        if ($hier =~ /^(.*)\@([^@]+)$/) {
            my ($uinfo, $hp) = ($1, $2);
            ($host, $port) = parse_host_port($hp);
            my $u_dec = url_decode($uinfo);
            if ($u_dec =~ /^([^:]+):(.*)$/) {
                ($method, $pass) = ($1, $2);
            } else {
                my $b = b64_decode_any($uinfo);
                utf8::decode($b);
                ($method, $pass) = split /:/, $b, 2;
            }
        } else {
            my $b = b64_decode_any($hier);
            utf8::decode($b);
            if ($b =~ /^(.*)\@([^@]+)$/) {
                my ($up, $hp) = ($1, $2);
                ($method, $pass) = split /:/, $up, 2;
                ($host, $port) = parse_host_port($hp);
            }
        }
        return undef unless $host && $port && $method && defined($pass);
        my %ob = (
            type        => 'shadowsocks',
            tag         => 'upstream-proxy',
            server      => $host,
            server_port => $port,
            method      => $method,
            password    => $pass,
        );
        attach_resolver(\%ob);
        return { name => ($frag || "$host:$port"), proto => 'ss', endpoint => "$host:$port", outbound => \%ob };
    }

    if ($scheme eq 'vless' || $scheme eq 'trojan' || $scheme eq 'vmess') {
        return undef unless $hier =~ /^(.*)\@([^@]+)$/;
        my ($cred, $hp) = (url_decode($1), $2);
        my ($host, $port) = parse_host_port($hp);
        return undef unless $host && $port && length($cred);
        my %ob = (
            type        => $scheme,
            tag         => 'upstream-proxy',
            server      => $host,
            server_port => $port,
        );
        if ($scheme eq 'trojan') {
            $ob{password} = $cred;
        } else {
            $ob{uuid} = $cred;
            if ($scheme eq 'vless' && $q->{flow} && length($q->{flow})) {
                $ob{flow} = $q->{flow};
            }
            if ($scheme eq 'vmess') {
                $ob{security} = $q->{encryption} || 'auto';
                $ob{alter_id} = 0;
            }
        }
        my $sec = $q->{security} // ($scheme eq 'trojan' ? 'tls' : '');
        $sec = 'reality' if !$sec && $q->{pbk};
        my $sni = $q->{sni} // $q->{peer} // $q->{host} // $host;
        my $insec = (($q->{allowInsecure} // $q->{insecure} // '0') =~ /^(1|true|yes)$/i) ? 1 : 0;
        apply_tls(\%ob, $sec, $sni, $q->{fp} // '', $q->{alpn} // '', $insec, $q->{pbk} // '', $q->{sid} // '');
        apply_transport(\%ob, $q->{type} // 'tcp', $q);
        attach_resolver(\%ob);
        return { name => ($frag || "$host:$port"), proto => $scheme, endpoint => "$host:$port", outbound => \%ob };
    }

    if ($scheme eq 'hysteria2' || $scheme eq 'hy2') {
        my ($cred, $hp) = ('', $hier);
        if ($hier =~ /^(.*)\@([^@]+)$/) { ($cred, $hp) = (url_decode($1), $2); }
        my ($host, $port) = parse_host_port($hp);
        return undef unless $host && ($port || $q->{mport} || $q->{ports});
        $cred = $q->{auth} // '' unless length $cred;
        my %ob = (
            type     => 'hysteria2',
            tag      => 'upstream-proxy',
            server   => $host,
            password => $cred,
        );
        my $mport = $q->{mport} // $q->{ports} // '';
        if (length $mport) {
            my @ranges;
            for my $seg (split /,/, $mport) {
                $seg =~ s/\s+//g;
                $seg =~ s/-/:/g;
                if ($seg =~ /^\d+$/) { push @ranges, "$seg:$seg"; }
                elsif ($seg =~ /^\d+:\d+$/) { push @ranges, $seg; }
            }
            if (@ranges) { $ob{server_ports} = \@ranges; }
            else         { $ob{server_port}  = $port || 443; }
        } else {
            $ob{server_port} = $port || 443;
        }
        if (($q->{obfs} // '') eq 'salamander') {
            $ob{obfs} = { type => 'salamander', password => ($q->{'obfs-password'} // '') };
        }
        my $sni = $q->{sni} // $q->{peer} // $host;
        my $insec = (($q->{insecure} // $q->{allowInsecure} // '0') =~ /^(1|true|yes)$/i) ? 1 : 0;
        apply_tls(\%ob, 'tls', $sni, '', $q->{alpn} // '', $insec, '', '');
        attach_resolver(\%ob);
        my $ep_port = $port || $mport || 443;
        return { name => ($frag || "$host:$ep_port"), proto => 'hysteria2', endpoint => "$host:$ep_port", outbound => \%ob };
    }

    if ($scheme eq 'tuic') {
        return undef unless $hier =~ /^(.*)\@([^@]+)$/;
        my ($uinfo, $hp) = ($1, $2);
        my ($uuid, $pass) = map { url_decode($_) } split /:/, $uinfo, 2;
        my ($host, $port) = parse_host_port($hp);
        return undef unless $host && $port && $uuid;
        my %ob = (
            type               => 'tuic',
            tag                => 'upstream-proxy',
            server             => $host,
            server_port        => $port,
            uuid               => $uuid,
            password           => ($pass // ''),
            congestion_control => ($q->{congestion_control} || 'bbr'),
        );
        $ob{udp_relay_mode} = $q->{udp_relay_mode} if $q->{udp_relay_mode};
        my $sni = $q->{sni} // $host;
        my $insec = (($q->{allow_insecure} // $q->{insecure} // '0') =~ /^(1|true|yes)$/i) ? 1 : 0;
        apply_tls(\%ob, 'tls', $sni, '', $q->{alpn} // 'h3', $insec, '', '');
        attach_resolver(\%ob);
        return { name => ($frag || "$host:$port"), proto => 'tuic', endpoint => "$host:$port", outbound => \%ob };
    }

    if ($scheme eq 'wireguard' || $scheme eq 'wg') {
        my ($priv, $hp) = ('', $hier);
        if ($hier =~ /^(.*)\@([^@]+)$/) {
            ($priv, $hp) = (url_decode($1), $2);
        }
        my ($host, $port) = parse_host_port($hp);
        my %qlc = map { lc($_) => $q->{$_} } keys %$q;
        $priv = $qlc{privatekey} // $qlc{private_key} // '' unless length $priv;
        my ($node, $err) = build_wg_node(
            name           => $frag,
            server         => $host,
            port           => $port,
            private_key    => $priv,
            address        => ($qlc{address} // $qlc{ip} // ''),
            ipv6           => ($qlc{ipv6} // ''),
            mtu            => ($qlc{mtu} // 0),
            public_key     => ($qlc{publickey} // $qlc{public_key} // $qlc{peer_public_key} // $qlc{pbk} // ''),
            pre_shared_key => ($qlc{presharedkey} // $qlc{pre_shared_key} // $qlc{psk} // ''),
            reserved       => ($qlc{reserved} // undef),
            keepalive      => ($qlc{keepalive} // $qlc{persistent_keepalive} // $qlc{persistentkeepalive} // 0),
        );
        $LAST_WG_ERR = $err if !$node && $err;
        return $node;
    }

    if ($scheme eq 'socks5' || $scheme eq 'socks' || $scheme eq 'socks5h' || $scheme eq 'http' || $scheme eq 'https') {
        my ($user, $pass, $hp) = ('', '', $hier);
        if ($hier =~ /^(.*)\@([^@]+)$/) {
            my $uinfo = $1; $hp = $2;
            if ($uinfo =~ /^([^:]+):(.*)$/) {
                ($user, $pass) = (url_decode($1), url_decode($2));
            } else {
                my $b = b64_decode_any($uinfo);
                if ($b =~ /^([^:]+):(.*)$/) { ($user, $pass) = ($1, $2); }
                else { $user = url_decode($uinfo); }
            }
        }
        my ($host, $port) = parse_host_port($hp);
        return undef unless $host && $port;
        $host = 'host.docker.internal' if $host eq '127.0.0.1' || $host eq 'localhost';
        my $is_socks = ($scheme =~ /^socks/);
        my %ob = (
            type        => ($is_socks ? 'socks' : 'http'),
            tag         => 'upstream-proxy',
            server      => $host,
            server_port => $port,
        );
        $ob{version}  = '5'   if $is_socks;
        $ob{username} = $user if length $user;
        $ob{password} = $pass if length $pass;
        if ($scheme eq 'https') {
            $ob{tls} = { enabled => JSON::PP::true, server_name => $host };
        }
        attach_resolver(\%ob);
        return { name => ($frag || "$host:$port"), proto => $ob{type}, endpoint => "$host:$port", outbound => \%ob };
    }

    return undef;
}

# 解析 Clash / Mihomo YAML 订阅里的行内字典节点：- { name: ..., type: ..., server: ..., port: ... }
sub parse_clash_flow_map {
    my ($inner, $res_csv) = @_;
    my %kv;
    # 先抽嵌套小对象（reality-opts / ws-opts / grpc-opts）
    my %nested;
    while ($inner =~ s/([a-zA-Z0-9_-]+)\s*:\s*\{([^{}]*)\}//) {
        my ($nk, $nv) = ($1, $2);
        my %nh;
        for my $p (split /,/, $nv) {
            if ($p =~ /^\s*([a-zA-Z0-9_-]+)\s*:\s*(.*?)\s*$/) {
                my ($k, $v) = ($1, $2);
                $v =~ s/^['"]|['"]$//g;
                $nh{$k} = $v;
            }
        }
        $nested{$nk} = \%nh;
    }
    $inner =~ s/\[[^\]]*\]//g;
    for my $p (split /,/, $inner) {
        if ($p =~ /^\s*([a-zA-Z0-9_-]+)\s*:\s*(.*?)\s*$/) {
            my ($k, $v) = ($1, $2);
            $v =~ s/^['"]|['"]$//g;
            $kv{$k} = $v;
        }
    }
    $kv{reserved} = $res_csv if defined $res_csv;
    return clash_hash_to_node(\%kv, \%nested);
}

sub clash_hash_to_node {
    my ($kv, $nested) = @_;
    my $t = lc($kv->{type} // '');
    my $srv = $kv->{server} // '';
    my $prt = int($kv->{port} // 0);
    return undef unless $t && $srv && ($prt > 0 || $kv->{ports});
    my $name = $kv->{name} // "$srv:$prt";

    if ($t eq 'ss') {
        my %ob = (
            type        => 'shadowsocks',
            tag         => 'upstream-proxy',
            server      => $srv,
            server_port => $prt,
            method      => ($kv->{cipher} // ''),
            password    => ($kv->{password} // ''),
        );
        return undef unless $ob{method};
        attach_resolver(\%ob);
        return { name => $name, proto => 'ss', endpoint => "$srv:$prt", outbound => \%ob };
    }
    if ($t eq 'vless' || $t eq 'trojan' || $t eq 'vmess') {
        my %ob = (type => $t, tag => 'upstream-proxy', server => $srv, server_port => $prt);
        if ($t eq 'trojan') {
            $ob{password} = $kv->{password} // '';
        } else {
            $ob{uuid} = $kv->{uuid} // '';
            $ob{flow} = $kv->{flow} if $t eq 'vless' && $kv->{flow};
            if ($t eq 'vmess') {
                $ob{security} = $kv->{cipher} || 'auto';
                $ob{alter_id} = int($kv->{alterId} // 0);
            }
        }
        my $ro = $nested->{'reality-opts'} // {};
        my $pbk = $ro->{'public-key'} // '';
        my $sid = $ro->{'short-id'} // '';
        my $tls_on = ($t eq 'trojan') || (($kv->{tls} // '') =~ /^(true|1|yes)$/i) || length($pbk);
        if ($tls_on) {
            my $sec = length($pbk) ? 'reality' : 'tls';
            my $sni = $kv->{servername} // $kv->{sni} // $srv;
            my $fp  = $kv->{'client-fingerprint'} // '';
            my $ins = (($kv->{'skip-cert-verify'} // '') =~ /^(true|1|yes)$/i) ? 1 : 0;
            apply_tls(\%ob, $sec, $sni, $fp, '', $ins, $pbk, $sid);
        }
        my $net = lc($kv->{network} // 'tcp');
        my $wo = $nested->{'ws-opts'} // {};
        my $go = $nested->{'grpc-opts'} // {};
        apply_transport(\%ob, $net, {
            path        => ($wo->{path} // ''),
            host        => ($wo->{Host} // $kv->{servername} // ''),
            serviceName => ($go->{'grpc-service-name'} // ''),
        });
        attach_resolver(\%ob);
        return { name => $name, proto => $t, endpoint => "$srv:$prt", outbound => \%ob };
    }
    if ($t eq 'hysteria2') {
        my %ob = (type => 'hysteria2', tag => 'upstream-proxy', server => $srv, password => ($kv->{password} // ''));
        if ($kv->{ports}) {
            my @r;
            for my $seg (split /,/, $kv->{ports}) {
                $seg =~ s/\s+//g; $seg =~ s/-/:/g;
                push @r, ($seg =~ /^\d+$/) ? "$seg:$seg" : $seg if $seg =~ /^\d+(?::\d+)?$/;
            }
            if (@r) { $ob{server_ports} = \@r; } else { $ob{server_port} = $prt || 443; }
        } else {
            $ob{server_port} = $prt;
        }
        if (($kv->{obfs} // '') eq 'salamander') {
            $ob{obfs} = { type => 'salamander', password => ($kv->{'obfs-password'} // '') };
        }
        my $sni = $kv->{sni} // $srv;
        my $ins = (($kv->{'skip-cert-verify'} // '') =~ /^(true|1|yes)$/i) ? 1 : 0;
        apply_tls(\%ob, 'tls', $sni, '', '', $ins, '', '');
        attach_resolver(\%ob);
        return { name => $name, proto => 'hysteria2', endpoint => "$srv:$prt", outbound => \%ob };
    }
    if ($t eq 'wireguard') {
        my ($node, $err) = build_wg_node(
            name           => $name,
            server         => $srv,
            port           => $prt,
            private_key    => ($kv->{'private-key'} // $kv->{private_key} // ''),
            address        => ($kv->{ip} // $kv->{address} // ''),
            ipv6           => ($kv->{ipv6} // ''),
            mtu            => ($kv->{mtu} // 0),
            public_key     => ($kv->{'public-key'} // $kv->{public_key} // $kv->{'peer-public-key'} // ''),
            pre_shared_key => ($kv->{'pre-shared-key'} // $kv->{pre_shared_key} // ''),
            reserved       => ($kv->{reserved} // undef),
            keepalive      => ($kv->{'persistent-keepalive'} // $kv->{keepalive} // 0),
        );
        $LAST_WG_ERR = $err if !$node && $err;
        return $node;
    }
    if ($t eq 'socks5' || $t eq 'http') {
        my %ob = (type => ($t eq 'socks5' ? 'socks' : 'http'), tag => 'upstream-proxy', server => $srv, server_port => $prt);
        $ob{version}  = '5' if $t eq 'socks5';
        $ob{username} = $kv->{username} if $kv->{username};
        $ob{password} = $kv->{password} if $kv->{password};
        attach_resolver(\%ob);
        return { name => $name, proto => $ob{type}, endpoint => "$srv:$prt", outbound => \%ob };
    }
    return undef;
}

sub parse_subscription_text {
    my ($txt) = @_;
    $txt =~ s/^\x{FEFF}//;
    $txt =~ s/\r\n/\n/g;
    my @nodes;

    # 0) 原生 WireGuard .conf 配置文件（含 [Interface] 与 [Peer]）
    if ($txt =~ /\[Interface\]/i && $txt =~ /\[Peer\]/i) {
        my ($wgn, $wgerr) = parse_wg_conf($txt);
        if ($wgn) { push @nodes, $wgn; return \@nodes; }
        $LAST_WG_ERR = $wgerr if $wgerr;
    }

    # 1) 尝试 sing-box JSON（含 endpoints 或 outbounds 数组）
    if ($txt =~ /^\s*\{/) {
        my $j = eval { decode_json($txt) };
        if (ref($j) eq 'HASH') {
            if (ref($j->{endpoints}) eq 'ARRAY') {
                for my $e (@{ $j->{endpoints} }) {
                    next unless ref($e) eq 'HASH' && lc($e->{type} // '') eq 'wireguard';
                    my $p0 = (ref($e->{peers}) eq 'ARRAY' && @{ $e->{peers} }) ? $e->{peers}[0] : {};
                    my ($wgn) = build_wg_node(
                        name           => ($e->{tag} // ''),
                        server         => ($p0->{address} // $e->{server} // ''),
                        port           => ($p0->{port} // $e->{server_port} // 0),
                        private_key    => ($e->{private_key} // ''),
                        address        => ($e->{address} // $e->{local_address} // []),
                        mtu            => ($e->{mtu} // 0),
                        public_key     => ($p0->{public_key} // $e->{peer_public_key} // ''),
                        pre_shared_key => ($p0->{pre_shared_key} // $e->{pre_shared_key} // ''),
                        reserved       => ($p0->{reserved} // $e->{reserved}),
                        keepalive      => ($p0->{persistent_keepalive_interval} // 0),
                    );
                    push @nodes, $wgn if $wgn;
                }
            }
            if (ref($j->{outbounds}) eq 'ARRAY') {
                for my $o (@{ $j->{outbounds} }) {
                    next unless ref($o) eq 'HASH';
                    my $t = lc($o->{type} // '');
                    next if !$t || $t =~ /^(direct|block|dns|selector|urltest)$/;
                    if ($t eq 'wireguard') {
                        my $p0 = (ref($o->{peers}) eq 'ARRAY' && @{ $o->{peers} }) ? $o->{peers}[0] : {};
                        my ($wgn) = build_wg_node(
                            name           => ($o->{tag} // ''),
                            server         => ($o->{server} // $p0->{address} // ''),
                            port           => ($o->{server_port} // $p0->{port} // 0),
                            private_key    => ($o->{private_key} // ''),
                            address        => ($o->{local_address} // $o->{address} // []),
                            mtu            => ($o->{mtu} // 0),
                            public_key     => ($o->{peer_public_key} // $p0->{public_key} // ''),
                            pre_shared_key => ($o->{pre_shared_key} // $p0->{pre_shared_key} // ''),
                            reserved       => ($o->{reserved} // $p0->{reserved}),
                        );
                        push @nodes, $wgn if $wgn;
                        next;
                    }
                    next unless $o->{server};
                    my %copy = %$o;
                    my $orig_tag = $copy{tag} // "$copy{server}:" . ($copy{server_port} // '');
                    $copy{tag} = 'upstream-proxy';
                    delete $copy{detour};
                    attach_resolver(\%copy);
                    push @nodes, {
                        name     => $orig_tag,
                        proto    => $t,
                        endpoint => "$copy{server}:" . ($copy{server_port} // 'multi'),
                        outbound => \%copy,
                    };
                }
            }
            return \@nodes if @nodes;
        }
    }

    # 2) 若整段是 Base64（不含 :// 且无 proxies:），先解码
    if ($txt !~ m{://} && $txt !~ /^\s*proxies\s*:/m) {
        my $dec = b64_decode_any($txt);
        if (length($dec) && ($dec =~ m{://} || $dec =~ /proxies\s*:/ || ($dec =~ /\[Interface\]/i && $dec =~ /\[Peer\]/i))) {
            utf8::decode($dec);
            $txt = $dec;
            $txt =~ s/\r\n/\n/g;
            if ($txt =~ /\[Interface\]/i && $txt =~ /\[Peer\]/i) {
                my ($wgn, $wgerr) = parse_wg_conf($txt);
                if ($wgn) { push @nodes, $wgn; return \@nodes; }
                $LAST_WG_ERR = $wgerr if $wgerr;
            }
        }
    }

    # 3) 逐行扫描 URI 分享链接与 Clash 行内/块状节点
    my @lines = split /\n/, $txt;
    my $in_proxies = 0;
    my (%cur_kv, %cur_nested, $cur_sub);
    my $flush_block = sub {
        if (%cur_kv) {
            my $n = clash_hash_to_node(\%cur_kv, \%cur_nested);
            push @nodes, $n if $n;
        }
        %cur_kv = (); %cur_nested = (); $cur_sub = '';
    };

    for my $raw_line (@lines) {
        my $trimmed = $raw_line;
        $trimmed =~ s/^\s+|\s+$//g;
        next unless length $trimmed;
        next if $trimmed =~ /^#/;

        if ($trimmed =~ m{^(?:vless|vmess|trojan|ss|hysteria2|hy2|tuic|wireguard|wg|socks5|socks5h|socks|http|https)://}i) {
            my $n = parse_uri($trimmed);
            push @nodes, $n if $n;
            next;
        }
        if ($raw_line =~ /^proxies\s*:/) {
            $in_proxies = 1;
            next;
        }
        if ($in_proxies) {
            if ($raw_line =~ /^[A-Za-z0-9_-]+\s*:/) {
                $flush_block->();
                $in_proxies = 0;
                next;
            }
            if ($trimmed =~ /^-\s*\{(.*)\}\s*$/) {
                $flush_block->();
                my $inner_flow = $1;
                # 先取出 reserved: [a, b, c]：parse_clash_flow_map 会清掉方括号数组，还会按逗号拆分
                my ($res_csv) = $inner_flow =~ /reserved\s*:\s*\[\s*(\d+\s*,\s*\d+\s*,\s*\d+)\s*\]/;
                my $n = parse_clash_flow_map($inner_flow, $res_csv);
                push @nodes, $n if $n;
                next;
            }
            if ($raw_line =~ /^\s*-\s+([a-zA-Z0-9_-]+)\s*:\s*(.*?)\s*$/) {
                $flush_block->();
                my ($k, $v) = ($1, $2);
                $v =~ s/^['"]|['"]$//g;
                $cur_kv{$k} = $v;
                next;
            }
            if (%cur_kv) {
                if ($raw_line =~ /^\s{4,}([a-zA-Z0-9_-]+-opts|headers)\s*:\s*$/) {
                    $cur_sub = ($1 eq 'headers') ? 'ws-opts' : $1;
                    $cur_nested{$cur_sub} //= {};
                } elsif ($cur_sub && $raw_line =~ /^\s{6,}([a-zA-Z0-9_-]+)\s*:\s*(.*?)\s*$/) {
                    my ($k, $v) = ($1, $2);
                    $v =~ s/^['"]|['"]$//g;
                    $cur_nested{$cur_sub}{$k} = $v;
                } elsif ($raw_line =~ /^\s{2,4}([a-zA-Z0-9_-]+)\s*:\s*(.*?)\s*$/) {
                    $cur_sub = '';
                    my ($k, $v) = ($1, $2);
                    $v =~ s/^['"]|['"]$//g;
                    $cur_kv{$k} = $v;
                }
            }
        }
    }
    $flush_block->();
    return \@nodes;
}

sub parse_single_wg_text {
    my ($raw) = @_;
    $LAST_WG_ERR = '';
    my $nodes = parse_subscription_text($raw // '');
    for my $n (@$nodes) {
        return $n if ($n->{proto} // '') eq 'wireguard';
    }
    my $msg = $LAST_WG_ERR || '未能识别有效的 WireGuard 配置（请粘贴完整的 [Interface]/[Peer] 配置文件内容，或 wireguard:// 链接）';
    die "$msg\n";
}

sub build_full_config {
    my ($chosen_node, $wg_overlay, $mixed_port) = @_;
    my @inbounds;
    if ($mixed_port > 0) {
        push @inbounds, {
            type        => 'mixed',
            tag         => 'mixed-in',
            listen      => '0.0.0.0',
            listen_port => int($mixed_port),
        };
    } else {
        push @inbounds, {
            type                  => 'tun',
            tag                   => 'tun-in',
            interface_name        => 'tun0',
            address               => [ '172.19.0.1/30' ],
            auto_route            => JSON::PP::true,
            strict_route          => JSON::PP::true,
            stack                 => 'gvisor',
            route_exclude_address => [ '127.0.0.0/8', '172.16.0.0/12', '192.168.65.0/24' ],
        };
    }

    my @dns_servers = (
        { tag => 'remote',    type => 'https', server => '1.1.1.1', detour => 'upstream-proxy' },
        { tag => 'hosts-dns', type => 'hosts' },
        { tag => 'bootstrap', type => 'https', server => '223.5.5.5' },
    );
    my (@outbounds, @endpoints);

    if ($wg_overlay) {
        if (($chosen_node->{proto} // '') eq 'http') {
            die "HTTP 代理不支持转发 WireGuard 的 UDP 握手流量，请改用 SOCKS5 混合端口或支持 UDP 的节点（VLESS / Hysteria2 / Trojan / Shadowsocks / TUIC）\n";
        }
        if ($wg_overlay->{is_local_ep}) {
            die "启用「前置代理 + WireGuard」链式落地时，WireGuard 的 Endpoint 必须填海外服务端的真实公网 IP 或域名，不能填 127.0.0.1（若你已在本机做 UDP 端口转发，请关闭前置代理叠加，直接将 WireGuard 作为独立节点导入）\n";
        }
        if ($chosen_node->{is_endpoint}) {
            my %front_ep = %{ $chosen_node->{endpoint_cfg} };
            $front_ep{tag} = 'front-proxy';
            push @endpoints, \%front_ep;
        } else {
            my %front_ob = %{ $chosen_node->{outbound} };
            $front_ob{tag} = 'front-proxy';
            push @outbounds, \%front_ob;
        }

        my %wg_ep = %{ $wg_overlay->{endpoint_cfg} };
        my %peer0 = %{ $wg_ep{peers}[0] };
        $wg_ep{tag}    = 'upstream-proxy';
        $wg_ep{detour} = 'front-proxy';
        $wg_ep{mtu}    = 1280 if !$wg_ep{mtu} || $wg_ep{mtu} > 1280;
        $peer0{persistent_keepalive_interval} ||= 25;
        $wg_ep{peers} = [ \%peer0 ];
        if (!is_ip_literal($peer0{address})) {
            splice(@dns_servers, 1, 0, { tag => 'front-dns', type => 'https', server => '1.1.1.1', detour => 'front-proxy' });
            $wg_ep{domain_resolver} = 'front-dns';
        } else {
            delete $wg_ep{domain_resolver};
        }
        push @endpoints, \%wg_ep;
    } elsif ($chosen_node->{is_endpoint}) {
        push @endpoints, $chosen_node->{endpoint_cfg};
    } else {
        push @outbounds, $chosen_node->{outbound};
    }

    my %cfg = (
        log => { level => 'warn', timestamp => JSON::PP::true },
        dns => {
            servers    => \@dns_servers,
            rules      => [ { domain => [ 'host.docker.internal' ], server => 'hosts-dns' } ],
            final      => 'remote',
            strategy   => 'ipv4_only',
            optimistic => { enabled => JSON::PP::true, timeout => '1h' },
        },
        inbounds => \@inbounds,
        route    => {
            auto_detect_interface   => JSON::PP::true,
            default_mark            => 666,
            default_domain_resolver => 'bootstrap',
            rules                   => [
                { action => 'sniff' },
                { protocol => 'dns', action => 'hijack-dns' },
            ],
            final => 'upstream-proxy',
        },
    );
    $cfg{endpoints} = \@endpoints if @endpoints;
    $cfg{outbounds} = \@outbounds if @outbounds;
    return \%cfg;
}

$LAST_WG_ERR = '';

if ($norm_wg) {
    my $raw = '';
    if (length $wg_file) {
        open my $fh, '<:raw', $wg_file or die "无法读取 WireGuard 文件 $wg_file: $!\n";
        local $/; $raw = <$fh>; close $fh; utf8::decode($raw);
    } elsif (length $wg_arg) {
        $raw = $wg_arg;
    } elsif (length $uri_arg) {
        $raw = $uri_arg;
    } else {
        die "请通过 --wg、--wg-file 或 --uri 提供 WireGuard 配置\n";
    }
    my $wgn = parse_single_wg_text($raw);
    print "$wgn->{canonical_uri}\n";
    exit 0;
}

my $chosen;

if ($mode eq 'port') {
    my $s = $port_spec;
    $s =~ s/^\s+|\s+$//g;
    $s =~ s{^[A-Za-z0-9+.-]+://}{};
    $s =~ s{/$}{};
    my ($host, $port);
    if ($s =~ /^(\d{1,5})$/) {
        $host = 'host.docker.internal'; $port = int($1);
    } elsif ($s =~ /^([A-Za-z0-9.-]+):(\d{1,5})$/) {
        $host = $1; $port = int($2);
        $host = 'host.docker.internal' if $host eq '127.0.0.1' || $host eq 'localhost';
    } else {
        die "端口格式无效：$port_spec\n";
    }
    die "端口超出范围：$port\n" if $port < 1 || $port > 65535;
    my %ob = (
        type        => 'socks',
        tag         => 'upstream-proxy',
        server      => $host,
        server_port => $port,
        version     => '5',
    );
    attach_resolver(\%ob);
    $chosen = { name => "$host:$port", proto => 'socks5', endpoint => "$host:$port", outbound => \%ob };
} else {
    my @nodes;
    $LAST_WG_ERR = '';
    if (length $sub_file) {
        open my $fh, '<:raw', $sub_file or die "无法读取订阅文件 $sub_file: $!\n";
        local $/; my $raw = <$fh>; close $fh;
        utf8::decode($raw);
        @nodes = @{ parse_subscription_text($raw) };
    } elsif (length $uri_arg) {
        @nodes = @{ parse_subscription_text($uri_arg) };
    } else {
        die "请提供 --uri 或 --sub-file\n";
    }

    if (!@nodes) {
        die "$LAST_WG_ERR\n" if $LAST_WG_ERR;
        die "未能从输入链接或订阅中解析出任何有效节点（支持 vless / hy2 / hysteria2 / trojan / vmess / ss / tuic / wireguard / socks5 / WireGuard .conf / Base64 订阅 / Clash YAML / sing-box JSON）\n";
    }

    if ($list_only) {
        for (my $i = 0; $i < @nodes; $i++) {
            my $n = $nodes[$i];
            my $nm = $n->{name} // '';
            $nm =~ s/[\t\r\n]+/ /g;
            print(($i + 1) . "\t$n->{proto}\t$n->{endpoint}\t$nm\n");
        }
        exit 0;
    }

    if (defined $select && length $select) {
        if ($select =~ /^\d+$/ && int($select) >= 1 && int($select) <= scalar(@nodes)) {
            $chosen = $nodes[int($select) - 1];
        } else {
            my $kw = lc($select);
            for my $n (@nodes) {
                if (index(lc($n->{name} // ''), $kw) >= 0 || index(lc($n->{endpoint} // ''), $kw) >= 0) {
                    $chosen = $n; last;
                }
            }
            die "在订阅中未找到匹配「$select」的节点\n" unless $chosen;
        }
    } else {
        $chosen = $nodes[0];
    }
}

my $wg_overlay;
if (length $wg_file) {
    open my $fh, '<:raw', $wg_file or die "无法读取 WireGuard 配置文件 $wg_file: $!\n";
    local $/; my $raw = <$fh>; close $fh; utf8::decode($raw);
    $wg_overlay = parse_single_wg_text($raw) if $raw =~ /\S/;
} elsif (length $wg_arg && $wg_arg =~ /\S/) {
    $wg_overlay = parse_single_wg_text($wg_arg);
}

my $cfg = build_full_config($chosen, $wg_overlay, $mixed_only);
my $json_out = JSON::PP->new->utf8->pretty->canonical->encode($cfg);

if (length $out_file) {
    open my $fh, '>:raw', $out_file or die "无法写入 $out_file: $!\n";
    print $fh $json_out;
    close $fh;
    if ($wg_overlay) {
        my $nm = $wg_overlay->{name} // '';
        $nm =~ s/[\t\r\n]+/ /g;
        print "wireguard+$chosen->{proto}\t$wg_overlay->{endpoint} (经 $chosen->{endpoint})\t$nm\n";
    } else {
        my $nm = $chosen->{name} // '';
        $nm =~ s/[\t\r\n]+/ /g;
        print "$chosen->{proto}\t$chosen->{endpoint}\t$nm\n";
    }
} else {
    print $json_out;
}
