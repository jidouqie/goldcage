#!/usr/bin/perl
# GoldCage 金丝笼 · 作者 jidouqie（全网同名「吉豆茄」）· github.com/jidouqie/goldcage · 禁止去除署名，见 LICENSE-KEEP-ATTRIBUTION
# GoldCage 启动器本地后台管理服务（macOS 原生 Perl 标准库实现，零第三方依赖）
# 仅监听 127.0.0.1，通过随机启动 Token + 无 CORS 头防御外部网页跨站请求（CSRF）。
# 全链路严格处理 UTF-8 文件系统路径（完美兼容含中文路径如「桌面」「作者版」等目录）。
use strict;
use warnings;
use utf8;
use IO::Socket::INET;
use JSON::PP qw(encode_json decode_json);
use POSIX qw(:sys_wait_h strftime);
use Cwd qw(abs_path);
use File::Basename qw(dirname);
use File::Path qw(make_path);
use File::Temp qw(tempfile);
use Fcntl qw(:flock);
use MIME::Base64 qw(encode_base64 decode_base64);
use Math::BigInt;

binmode(STDOUT, ':utf8');
binmode(STDERR, ':utf8');

$ENV{PATH} = "/usr/local/bin:/opt/homebrew/bin:/Applications/Docker.app/Contents/Resources/bin:/usr/bin:/bin:/usr/sbin:/sbin:" . ($ENV{PATH} // '');

# 操作系统边界 UTF-8 编解码辅助函数：内部一律使用解码后的 Unicode 字符，进出内核/Shell 一律转为 UTF-8 字节流
sub fs_bytes {
    my ($s) = @_;
    return '' unless defined $s;
    my $b = "$s";
    utf8::encode($b) if utf8::is_utf8($b);
    return $b;
}

sub dec_utf8 {
    my ($s) = @_;
    return '' unless defined $s;
    my $c = "$s";
    utf8::decode($c) unless utf8::is_utf8($c);
    return $c;
}

sub f_exists { return -f fs_bytes($_[0]); }
sub d_exists { return -d fs_bytes($_[0]); }
sub w_exists { return -w fs_bytes($_[0]); }

my $ROOT_RAW = abs_path(dirname(abs_path($0)) . '/..');
chdir($ROOT_RAW) or die "无法进入项目目录 $ROOT_RAW: $!\n";
my $ROOT = dec_utf8($ROOT_RAW);

my $REQ_PORT   = int($ENV{LAUNCHER_PORT} // 3399);
my $STATE_FILE = "$ROOT/.launcher-state";
my $TOKEN_FILE = "$ROOT/.launcher-token";
my $TASK_DIR   = "$ROOT/.launcher-tasks";
my $BOOT_VERSION = read_file_utf8('VERSION') // '';
$BOOT_VERSION =~ s/^\s+|\s+$//g;
my $BUILD_REV  = 'ukjMtITMt';
mkdir(fs_bytes($TASK_DIR), 0700) unless d_exists($TASK_DIR);

# 持久化本机专属防跨站 Token（权限 0600 仅当前系统用户可读；服务重启后已打开的窗口仍无缝有效，不再报 Invalid launcher token）
my @HEX = ('0'..'9', 'a'..'f');
my $BOOT_TOKEN = '';
if (f_exists($TOKEN_FILE)) {
    if (open(my $tfh, '<:raw', fs_bytes($TOKEN_FILE))) {
        my $saved = <$tfh> // '';
        close($tfh);
        $saved =~ s/\s+//g;
        $BOOT_TOKEN = $saved if $saved =~ /^[0-9a-f]{32}$/;
    }
}
if (!$BOOT_TOKEN) {
    $BOOT_TOKEN = join('', map { $HEX[int(rand(16))] } 1..32);
    if (open(my $tfh, '>:raw', fs_bytes($TOKEN_FILE))) {
        chmod(0600, fs_bytes($TOKEN_FILE));
        print $tfh "$BOOT_TOKEN\n";
        close($tfh);
    }
}

$SIG{PIPE} = 'IGNORE';

my $server;
my $PORT = $REQ_PORT;
for (my $try = 0; $try < ($ENV{GC_RESTART} ? 1 : 40); $try++) {
    $server = IO::Socket::INET->new(
        LocalAddr => '127.0.0.1',
        LocalPort => $PORT,
        Proto     => 'tcp',
        Listen    => 32,
        ReuseAddr => 1,
    );
    last if $server;
    $PORT++;
}
die "无法在 127.0.0.1 绑定启动器端口\n" unless $server;
$PORT = $server->sockport;

if (open(my $sf, '>:raw', fs_bytes($STATE_FILE))) {
    chmod(0600, fs_bytes($STATE_FILE));
    print $sf "$$:$PORT\n";
    close($sf);
}

END {
    if (defined($STATE_FILE) && f_exists($STATE_FILE)) {
        if (open(my $fh, '<:raw', fs_bytes($STATE_FILE))) {
            my $line = <$fh> // '';
            close($fh);
            unlink(fs_bytes($STATE_FILE)) if $line =~ /^$$:/;
        }
    }
}

print "GoldCage Launcher listening on http://127.0.0.1:$PORT\n";

sub read_file_utf8 {
    my ($p) = @_;
    open(my $fh, '<:raw', fs_bytes($p)) or return '';
    local $/; my $s = <$fh>; close($fh);
    return dec_utf8($s);
}

sub read_env_map {
    my ($p) = @_;
    my %m;
    return \%m unless f_exists($p);
    for my $line (split /\r?\n/, read_file_utf8($p)) {
        next if $line =~ /^\s*#/ || $line !~ /^([A-Za-z0-9_]+)=(.*)$/;
        $m{$1} = $2;
    }
    return \%m;
}

sub write_env_key {
    my ($p, $key, $val) = @_;
    $val //= '';
    $val =~ s/[\r\n]+/ /g;
    my @lines = f_exists($p) ? split(/\r?\n/, read_file_utf8($p), -1) : ();
    pop @lines if @lines && $lines[-1] eq '';
    my $done = 0;
    for my $ln (@lines) {
        if (!$done && $ln =~ /^#?\Q$key\E=/) {
            $ln = "$key=$val";
            $done = 1;
        }
    }
    push @lines, "$key=$val" unless $done;
    my $content = join("\n", @lines) . "\n";
    open(my $fh, '>:raw', fs_bytes($p)) or return 0;
    print $fh fs_bytes($content);
    close($fh);
    return 1;
}

sub mask_node_url {
    my ($u) = @_;
    return '' unless defined $u && length $u;
    my $m = $u;
    if ($m =~ m{^([a-zA-Z0-9+.-]+://)([^@#\?]+)\@(.+)$}) {
        $m = "${1}***\@$3";
    } elsif ($m =~ m{^(vmess://)(.{10}).+$}i) {
        return "${1}${2}...";
    } elsif ($m =~ m{^(https?://[^/\?]+)(/.*)$}i) {
        return "${1}/***";
    }
    $m =~ s/((?:[?&])(?:presharedkey|pre_shared_key|psk|privatekey|private_key)=)[^&#]+/${1}***/gi;
    return $m;
}

sub shell_quote {
    my ($s) = @_;
    $s //= '';
    $s =~ s/'/'\\''/g;
    return "'$s'";
}

sub run_bash_capture {
    my ($script) = @_;
    my $cmd = fs_bytes("/bin/bash -c " . shell_quote($script) . " 2>&1");
    my $out = `$cmd`;
    my $rc  = ($? == -1) ? 1 : ($? >> 8);
    return ($rc, dec_utf8($out));
}

my $client;
sub detach {
    my ($log, $work) = @_;
    my $pid = fork();
    return 0 unless defined $pid;
    if (!$pid) {
        # 后台任务不能占着监听端口或当前请求，否则原端口无法重启。
        close($server);
        close($client);
        POSIX::setsid() >= 0 or POSIX::_exit(1);
        open(STDIN, '<', '/dev/null') or POSIX::_exit(1);
        open(STDOUT, '>>:raw', fs_bytes($log)) or POSIX::_exit(1);
        open(STDERR, '>&STDOUT') or POSIX::_exit(1);
        my $grand = fork();
        POSIX::_exit(1) unless defined $grand;
        $work->() unless $grand;
        POSIX::_exit(0);
    }
    waitpid($pid, 0);
    return $? == 0;
}

# 在子进程里处理当前请求；子进程用完请求连接后直接退出，不执行主进程的清理。
sub respond_in_background {
    my ($work) = @_;
    my $pid = fork();
    return 0 unless defined $pid;
    if (!$pid) {
        close($server);
        my $grand = fork();
        POSIX::_exit(1) unless defined $grand;
        if (!$grand) {
            eval { $work->() };
            close($client);
        }
        POSIX::_exit(0);
    }
    waitpid($pid, 0);
    return $? == 0;
}

sub start_async_task {
    my ($bash_body, $kind) = @_;
    my $prefix = $kind || 't';
    my ($lock, $log) = tempfile("${prefix}_" . time() . "_XXXXXXXX", DIR => fs_bytes($TASK_DIR), SUFFIX => '.log');
    my ($tid) = $log =~ m{/([^/]+)\.log\z};
    my $code = fs_bytes("$TASK_DIR/$tid.exit");
    # 在返回任务号前就持锁。子进程异常退出，系统也会释放锁，不会被旧日志永久卡住。
    flock($lock, LOCK_EX) or die "无法锁定任务日志\n";
    my $started = detach($log, sub {
        my $rc = system('/bin/bash', '-c', fs_bytes($bash_body));
        my $exit_code = ($rc == -1 || ($rc & 127)) ? 1 : ($rc >> 8);
        if (open(my $cf, '>:raw', "$code.tmp")) {
            print $cf "$exit_code\n" and close($cf) and rename("$code.tmp", $code);
        }
    });
    die "无法启动任务\n" unless $started;
    return $tid;
}

sub task_response {
    my $tid = eval { start_async_task(@_) };
    return { ok => JSON::PP::false, error => '无法启动任务，请检查文件夹权限和磁盘空间' } unless $tid;
    return { ok => JSON::PP::true, task_id => $tid };
}

sub task_running {
    my ($tid) = @_;
    return 0 if f_exists("$TASK_DIR/$tid.exit");
    open(my $fh, '<', fs_bytes("$TASK_DIR/$tid.log")) or return 0;
    return !flock($fh, LOCK_SH | LOCK_NB);
}

sub busy {
    my ($prefix) = @_;
    opendir(my $dir, fs_bytes($TASK_DIR)) or return 0;
    while (my $file = readdir($dir)) {
        return 1 if $file =~ /\A(\Q$prefix\E\w+)\.log\z/ && task_running($1);
    }
    return 0;
}

sub get_project_prefix {
    my $compose = read_file_utf8("$ROOT/compose.yaml");
    if ($compose =~ /^name:\s*([A-Za-z0-9_-]+)/m) {
        return $1;
    }
    return 'goldcage';
}

sub parse_singbox_summary {
    my ($sb_path) = @_;
    return ('', '', '', '') unless f_exists($sb_path);
    my $raw = read_file_utf8($sb_path);
    my $j = eval { decode_json(fs_bytes($raw)) };
    return ('', '', '', '') unless ref($j) eq 'HASH';

    my ($fproto, $fep, $ftag) = ('', '', '');
    if (ref($j->{outbounds}) eq 'ARRAY' && @{ $j->{outbounds} }) {
        my $ob = $j->{outbounds}[0];
        $fproto = $ob->{type} // '';
        my $srv = $ob->{server} // '';
        my $prt = $ob->{server_port} // (ref($ob->{server_ports}) eq 'ARRAY' ? join(',', @{ $ob->{server_ports} }) : '');
        $fep  = ($srv eq 'host.docker.internal') ? "127.0.0.1:$prt" : ($srv ? "$srv:$prt" : '');
        $ftag = $ob->{tag} // '';
    }

    if (ref($j->{endpoints}) eq 'ARRAY' && @{ $j->{endpoints} }) {
        my ($wge) = grep { ($_->{tag} // '') eq 'upstream-proxy' } @{ $j->{endpoints} };
        $wge ||= $j->{endpoints}[-1];
        if (ref($wge) eq 'HASH' && lc($wge->{type} // '') eq 'wireguard') {
            my $p0 = (ref($wge->{peers}) eq 'ARRAY' && @{ $wge->{peers} }) ? $wge->{peers}[0] : {};
            my $wsrv = $p0->{address} // '';
            my $wprt = $p0->{port} // '';
            my $wep  = ($wsrv eq 'host.docker.internal') ? "127.0.0.1:$wprt" : ($wsrv ? "$wsrv:$wprt" : '');
            if (($wge->{detour} // '') && $fproto) {
                my $disp_ep = ($wep && $fep) ? "$wep (经 $fep)" : ($wep || $fep);
                return ("wireguard+$fproto", $disp_ep, ($wge->{tag} // ''), $fproto);
            }
            return ('wireguard', $wep, ($wge->{tag} // ''), 'wireguard');
        }
    }

    return ($fproto, $fep, $ftag, $fproto);
}

my %ENV_REGISTRY;

sub probe_live_container_meta {
    my ($cid) = @_;
    return ('', '', '', '', '', '') unless $cid;
    my $sh = q~
v=""; p=""; ip=""; cc=""; city=""; tz=""; lang=""
if [ -r /config/.identity ]; then
  v=$(grep -E '^VENDOR=' /config/.identity | head -n1 | cut -d= -f2- | sed 's/\\ / /g' | tr -d '"')
  p=$(grep -E '^PRODUCT=' /config/.identity | head -n1 | cut -d= -f2- | sed 's/\\ / /g' | tr -d '"')
fi
if [ -r /config/.region ]; then
  . /config/.region 2>/dev/null || true
  ip="$SAVED_IP"; cc="$SAVED_COUNTRY"; city="$SAVED_CITY"; tz="$SAVED_TZ"; lang="$SAVED_LANG"
fi
[ -z "$tz" ] && [ -r /etc/timezone ] && tz=$(cat /etc/timezone)
printf "%s|%s|%s|%s|%s|%s\n" "${v}${p:+ $p}" "$ip" "$cc" "$city" "$tz" "$lang"
~;
    my ($rc, $out) = run_bash_capture("docker exec " . shell_quote($cid) . " sh -c " . shell_quote($sh) . " 2>/dev/null");
    $out =~ s/\r?\n$//;
    my ($hw, $ip, $cc, $city, $tz, $lang) = split /\|/, ($out // ''), 6;
    $hw =~ s/\\ / /g if defined $hw;
    return ($hw // '', $ip // '', $cc // '', $city // '', $tz // '', $lang // '');
}

sub discover_docker_projects {
    my %projs;
    my ($rc, $out) = run_bash_capture(q{docker ps -a --format '{{.ID}}|{{.Names}}|{{.State}}|{{.Label "com.docker.compose.project"}}|{{.Label "com.docker.compose.service"}}|{{.Label "com.docker.compose.project.working_dir"}}'});
    return \%projs unless $rc == 0 && length $out;

    for my $ln (split /\r?\n/, $out) {
        my ($cid, $cname, $cstate, $proj, $svc, $wdir) = split /\|/, $ln, 6;
        next unless $proj && $proj =~ /^(?:goldcage|claudebox)(?:-[A-Za-z0-9_-]+)?$/;
        next unless $svc && ($svc eq 'desktop' || $svc eq 'net');
        $projs{$proj} //= { project => $proj, workdir => ($wdir // ''), running => 0 };
        $projs{$proj}{workdir} ||= $wdir if $wdir;
        if ($svc eq 'desktop') {
            $projs{$proj}{desktop_cid} = $cid;
            $projs{$proj}{running} = 1 if ($cstate // '') eq 'running';
        } elsif ($svc eq 'net') {
            $projs{$proj}{net_cid} = $cid;
        }
    }

    for my $p (keys %projs) {
        my $info = $projs{$p};
        if ($info->{net_cid}) {
            my ($nrc, $nout) = run_bash_capture("docker inspect " . shell_quote($info->{net_cid}));
            my $arr = eval { decode_json(fs_bytes($nout)) };
            if (ref($arr) eq 'ARRAY' && @$arr) {
                my $ins = $arr->[0];
                $info->{hostname} = $ins->{Config}{Hostname} // '';
                my $ports = $ins->{NetworkSettings}{Ports}{'3000/tcp'};
                if (ref($ports) eq 'ARRAY' && @$ports && $ports->[0]{HostPort}) {
                    $info->{host_port} = int($ports->[0]{HostPort});
                }
                for my $m (@{ $ins->{Mounts} // [] }) {
                    if (($m->{Destination} // '') eq '/etc/sing-box/config.json' && $m->{Source}) {
                        $info->{singbox_path} = $m->{Source};
                    }
                }
            }
        }
        if ($info->{desktop_cid}) {
            my ($drc, $dout) = run_bash_capture("docker inspect " . shell_quote($info->{desktop_cid}));
            my $arr = eval { decode_json(fs_bytes($dout)) };
            if (ref($arr) eq 'ARRAY' && @$arr) {
                my $ins = $arr->[0];
                for my $m (@{ $ins->{Mounts} // [] }) {
                    if (($m->{Destination} // '') eq '/config') {
                        $info->{data_volume} = $m->{Name} || $m->{Source} || '';
                    }
                }
                my %cenv;
                for my $e (@{ $ins->{Config}{Env} // [] }) {
                    if ($e =~ /^([A-Za-z0-9_]+)=(.*)$/) { $cenv{$1} = $2; }
                }
                $info->{cenv} = \%cenv;
            }
            if ($info->{running}) {
                my ($hw, $ip, $cc, $city, $tz, $lang) = probe_live_container_meta($info->{desktop_cid});
                $info->{hw} = $hw; $info->{live_ip} = $ip; $info->{live_cc} = $cc;
                $info->{live_city} = $city; $info->{live_tz} = $tz; $info->{live_lang} = $lang;
            }
        }
    }
    return \%projs;
}

my @SHARED_DIRS = qw(skills_dir desktop_dir downloads_dir code_dir);

sub host_default_dirs {
    my $home = dec_utf8($ENV{HOME} // '');
    $home =~ s{/+\z}{};
    return { code_dir => '', desktop_dir => '', downloads_dir => '', skills_dir => '' } unless length $home;
    return {
        code_dir      => "$home/code",
        desktop_dir   => (d_exists("$home/Desktop")   ? "$home/Desktop"   : ''),
        downloads_dir => (d_exists("$home/Downloads") ? "$home/Downloads" : ''),
        skills_dir    => "$home/.agents/skills",
    };
}

sub probe_local_socks5_port {
    my ($p) = @_;
    local $SIG{PIPE} = 'IGNORE';
    my $sock = IO::Socket::INET->new(
        PeerAddr => '127.0.0.1',
        PeerPort => $p,
        Proto    => 'tcp',
        Timeout  => 0.12,
    ) or return 0;
    my $ok = 0;
    my $w = syswrite($sock, "\x05\x01\x00", 3);
    if (defined($w) && $w == 3) {
        my $rin = '';
        vec($rin, fileno($sock), 1) = 1;
        if (select($rin, undef, undef, 0.18) > 0) {
            my $buf = '';
            my $r = sysread($sock, $buf, 2);
            $ok = 1 if defined($r) && $r == 2 && ($buf eq "\x05\x00" || $buf eq "\x05\x02");
        }
    }
    close($sock);
    return $ok;
}

sub detect_local_proxy_port {
    my ($prefer_author) = @_;
    my @cands;
    push @cands, 3066 if $prefer_author;
    my $sc = `scutil --proxy 2>/dev/null` // '';
    while ($sc =~ /(?:SOCKSPort|HTTPPort|HTTPSPort)\s*:\s*(\d{2,5})/g) {
        push @cands, int($1);
    }
    push @cands, (7890, 7897, 7891, 10808, 10809, 20170, 1080, 3066, 6152, 6153);
    my %seen;
    for my $p (@cands) {
        next if !$p || $p < 1 || $p > 65535 || $seen{$p}++;
        return "$p" if probe_local_socks5_port($p);
    }
    return '';
}

sub env_settings {
    my ($env, $port) = @_;
    my $mem = 8;  # compose.yaml 的 MEM_LIMIT 默认值
    if (($env->{MEM_LIMIT} // '') =~ /\A([0-9]+)([gm])\z/i) {
        $mem = lc($2) eq 'm' ? int(($1 + 512) / 1024) : int($1);
    }
    return {
        mem_gb          => $mem,
        scale           => (($env->{BOX_SCALE} // '') eq '1' ? '1' : '2'),
        quality         => (lc($env->{BOX_FULLCOLOR} // '') eq 'true' ? 'full' : 'standard'),
        hostrun_enabled => (($env->{HOSTRUN_ENABLED} // '1') ne '0' ? JSON::PP::true : JSON::PP::false),
        desktop_port    => int($env->{DESKTOP_PORT} || $port),
        extra_ports     => ($env->{BOX_EXTRA_PORTS} // ''),
        map { $_ => ($env->{uc $_} // '') } @SHARED_DIRS,
    };
}

sub build_instance_record {
    my ($id, $nm, $proj, $wdir, $ef, $def_port_fallback, $docker_running, $dinfo, $is_ext, $disc_label) = @_;
    my $env = f_exists($ef) ? read_env_map($ef) : {};
    my $cenv = ($dinfo && $dinfo->{cenv}) ? $dinfo->{cenv} : {};

    my $prt = int($env->{DESKTOP_PORT} || ($dinfo && $dinfo->{host_port}) || $def_port_fallback);
    my $pending = read_env_map(dirname($ef) . '/.settings-pending');
    # 只看自己的容器：端口有响应可能是别的程序占着
    my $running = ($docker_running && $dinfo && $dinfo->{running}) ? 1 : 0;

    my $sb_abs = '';
    if ($env->{SINGBOX_CONFIG}) {
        my $rel = $env->{SINGBOX_CONFIG}; $rel =~ s{^\./}{};
        $sb_abs = ($rel =~ m{^/}) ? $rel : "$wdir/$rel";
    } elsif ($dinfo && $dinfo->{singbox_path}) {
        $sb_abs = $dinfo->{singbox_path};
    } else {
        $sb_abs = ($nm eq 'default' || $is_ext) ? "$wdir/proxy/sing-box.json" : "$wdir/instances/$nm/sing-box.json";
    }
    my ($ob_proto, $ob_ep, undef, $base_proto) = parse_singbox_summary($sb_abs);

    my $pmode = $env->{PROXY_MODE} || '';
    if (!$pmode) {
        if ($env->{PROXY_NODE_URL}) { $pmode = 'node'; }
        elsif ($base_proto && $base_proto ne 'socks') { $pmode = 'node'; }
        else { $pmode = 'port'; }
    }
    my $pport = $env->{PROXY_PORT} || '';
    if (!$pport && ($base_proto // '') eq 'socks' && $ob_ep =~ /(?:^|经\s*)127\.0\.0\.1:(\d+)/) { $pport = $1; }
    $pport ||= ($proj =~ /^goldcage-author/ ? '3066' : '7890');

    my $node_url = $env->{PROXY_NODE_URL} // '';
    my $wg_url   = $env->{PROXY_WG_URL} // '';
    if ($pmode ne 'custom' && exists $env->{PROXY_MODE} && !length($wg_url)) {
        if (($ob_proto // '') =~ /^wireguard\+(.+)$/i) {
            $ob_proto = $1;
            $ob_ep = $1 if ($ob_ep // '') =~ /\(经\s*([^)]+)\)/;
        } elsif ($pmode eq 'port' && ($ob_proto // '') ne 'socks') {
            $ob_proto = 'socks';
            $ob_ep = ($pport =~ /:/) ? $pport : "127.0.0.1:$pport";
        } elsif ($pmode eq 'node' && ($ob_proto // '') eq 'wireguard'
                 && $node_url !~ /^(?:wireguard|wg):\/\//i && $node_url !~ /\[Interface\]/i) {
            $ob_proto = ($node_url =~ /^([a-z0-9+.-]+):\/\//i && lc($1) !~ /^https?$/) ? lc($1) : 'node';
            $ob_ep = '';
        }
    }
    my $wg_on = ($pmode ne 'custom' && exists $env->{PROXY_MODE})
        ? (length($wg_url) ? 1 : 0)
        : ((length($wg_url) || ($ob_proto // '') =~ /\+/) ? 1 : 0);
    my $node_label = '';
    for my $u ($wg_url, $node_url) {
        if ($u =~ /#(.+)$/) {
            $node_label = $1;
            $node_label =~ tr/+/ /;
            $node_label =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/eg;
            $node_label = dec_utf8($node_label);
            last if length $node_label;
        }
    }

    my $locked_ip = $env->{BOX_LOCKED_IP} || ($dinfo && $dinfo->{live_ip}) || $cenv->{BOX_LOCKED_IP} || '';
    my $country   = $env->{BOX_COUNTRY}   || ($dinfo && $dinfo->{live_cc}) || $cenv->{BOX_COUNTRY}   || 'auto';
    $country = ($dinfo->{live_cc}) if ($country eq 'auto' && $dinfo && $dinfo->{live_cc});
    my $city      = $env->{BOX_CITY}      || ($dinfo && $dinfo->{live_city}) || $cenv->{BOX_CITY}    || '';
    my $tz        = $env->{BOX_TZ}        || ($dinfo && $dinfo->{live_tz})   || $cenv->{BOX_TZ}      || 'auto';
    $tz = ($dinfo->{live_tz}) if ($tz eq 'auto' && $dinfo && $dinfo->{live_tz});
    if (!$city && $tz && $tz ne 'auto' && $tz =~ m{/([^/]+)$}) {
        $city = $1;
        $city =~ tr/_/ /;
    }
    my $lang      = $env->{BOX_LANG}      || ($dinfo && $dinfo->{live_lang}) || $cenv->{BOX_LANG}    || 'auto';
    $lang = ($dinfo->{live_lang}) if ($lang eq 'auto' && $dinfo && $dinfo->{live_lang});
    my $hostname  = $env->{BOX_HOSTNAME}  || ($dinfo && $dinfo->{hostname})  || '';
    my $vol       = $env->{DATA_VOLUME}   || ($dinfo && $dinfo->{data_volume}) || ($nm eq 'default' ? 'desktop_config' : "desktop-${nm}_config");
    my $hw        = ($dinfo && $dinfo->{hw}) ? $dinfo->{hw} : '';
    my $disp_name = (defined($env->{BOX_DISPLAY_NAME}) && length($env->{BOX_DISPLAY_NAME})) ? $env->{BOX_DISPLAY_NAME} : $nm;

    my $inst_arg = $nm;
    if ($is_ext && $ef =~ m{/instances/([^/]+)/\.env$}) { $inst_arg = $1; }
    elsif ($is_ext) { $inst_arg = 'default'; }

    $ENV_REGISTRY{$id} = {
        id           => $id,
        name         => $nm,
        display_name => $disp_name,
        inst_arg     => $inst_arg,
        project      => $proj,
        workdir      => $wdir,
        env_file     => $ef,
        sb_path      => $sb_abs,
        desktop_port => $prt,
        is_ext       => $is_ext,
        compose_dir  => $dinfo && $dinfo->{workdir},
    };

    return {
        id                    => $id,
        name                  => $nm,
        display_name          => $disp_name,
        note                  => ($env->{BOX_NOTE} // ''),
        project               => $proj,
        is_external           => ($is_ext ? JSON::PP::true : JSON::PP::false),
        discovered_label      => ($disc_label // ''),
        status                => ($running ? 'running' : 'stopped'),
        desktop_port          => $prt,
        url                   => "http://127.0.0.1:$prt",
        settings              => env_settings({ %$env, %$pending }, $prt),
        settings_pending      => (keys %$pending ? JSON::PP::true : JSON::PP::false),
        proxy_mode            => $pmode,
        proxy_port            => $pport,
        proxy_node_url        => $node_url,
        proxy_node_url_masked => mask_node_url($node_url),
        proxy_sub_node        => ($env->{PROXY_SUB_NODE} // ''),
        proxy_wg_url          => $wg_url,
        proxy_wg_url_masked   => mask_node_url($wg_url),
        wg_enabled            => ($wg_on ? JSON::PP::true : JSON::PP::false),
        outlet_proto          => ($ob_proto || ($pmode eq 'port' ? 'socks5' : 'node')),
        outlet_endpoint       => $ob_ep,
        outlet_label          => $node_label,
        locked_ip             => $locked_ip,
        country               => $country,
        city                  => $city,
        timezone              => $tz,
        lang                  => $lang,
        hostname              => $hostname,
        hardware_model        => $hw,
        data_volume           => $vol,
        hostrun_enabled       => (($env->{HOSTRUN_ENABLED} // '1') ne '0' ? JSON::PP::true : JSON::PP::false),
        scale                 => ($env->{BOX_SCALE} || '2'),
    };
}

# .env 不存在，或还是从模板原样复制的（LICENSE_KEY 不算），说明默认环境从没配置过
sub env_untouched {
    return 1 unless f_exists("$ROOT/.env");
    return 0 unless f_exists("$ROOT/.env.example");
    my @t = map { my $x = read_file_utf8("$ROOT/$_"); $x =~ s/^#?LICENSE_KEY=[^\n]*\n?//mg; $x =~ s/\s+\z//; $x } ('.env', '.env.example');
    return $t[0] eq $t[1] ? 1 : 0;
}

# 和 mac/lib-instance.sh 的 default_configured 同一套标准（容器由调用处判断）
sub default_configured {
    return 1 if f_exists("$ROOT/proxy/sing-box.json");
    my ($env, $tpl) = (read_env_map("$ROOT/.env"), read_env_map("$ROOT/.env.example"));
    return 1 if length($env->{PROXY_NODE_URL} // '') || length($env->{PROXY_WG_URL} // '');
    my $vol = $env->{DATA_VOLUME} // '';
    return (length($vol) && $vol ne ($tpl->{DATA_VOLUME} // '')) ? 1 : 0;
}

sub build_state {
    my ($read_only) = @_;
    my $prefix = get_project_prefix();
    my ($author_rc) = run_bash_capture("cd " . shell_quote($ROOT) . " && . mac/lib-instance.sh && is_author");
    my $is_author = ($author_rc == 0) ? JSON::PP::true : JSON::PP::false;

    if (!$read_only && !f_exists("$ROOT/.env") && f_exists("$ROOT/.env.example")) {
        run_bash_capture("cd " . shell_quote($ROOT) . " && cp .env.example .env && chmod 600 .env");
    }

    my ($d_rc, $d_out) = run_bash_capture(q{perl -e 'my $p = fork; exec @ARGV if !$p; $SIG{ALRM} = sub { kill 9, $p; exit 124 }; alarm 5; waitpid $p, 0; exit $? >> 8' docker info --format '{{.NCPU}}|{{.MemTotal}}' 2>/dev/null});
    # 限时 5 秒（写法同 lib-instance.sh 的 docker_ready）：Docker 启动过程中 docker info 可能一直不返回。没启动时也可能正常返回，内容是 0|0
    my $docker_running = ($d_rc == 0 && $d_out =~ /^[1-9]\d*\|\d+/) ? 1 : 0;
    my $docker_installed = ($docker_running || docker_installed()) ? 1 : 0;
    my ($ncpu, $mem_gb) = (0, 0);
    if ($docker_running && $d_out =~ /^(\d+)\|(\d+)/) {
        $ncpu = int($1);
        $mem_gb = int(($2 + 536870912) / 1073741824);
    }

    my $def_env = read_env_map("$ROOT/.env");
    my $def_img = $def_env->{DESKTOP_IMAGE} || ($prefix eq 'goldcage-author' ? 'goldcage-author-desktop:local' : 'goldcage-desktop:latest');
    my $image_ready = 0;
    if ($docker_running) {
        my ($irc) = run_bash_capture("docker image inspect " . shell_quote($def_img) . " >/dev/null 2>&1 || docker image inspect goldcage-author-desktop:local >/dev/null 2>&1 || docker image inspect goldcage-desktop:latest >/dev/null 2>&1");
        $image_ready = ($irc == 0) ? 1 : 0;
    }

    my $discovered = $docker_running ? discover_docker_projects() : {};
    %ENV_REGISTRY = ();
    my %seen_projects;
    my %used_volumes;

    my @local_names = ('default');
    if (opendir(my $dh, fs_bytes("$ROOT/instances"))) {
        for my $raw_d (sort readdir($dh)) {
            my $d = dec_utf8($raw_d);
            next if $d =~ /^\./;
            push @local_names, $d if f_exists("$ROOT/instances/$d/.env");
        }
        closedir($dh);
    }

    my @instances;
    my ($run_cnt, $stop_cnt) = (0, 0);
    my $def_port_fallback = ($prefix eq 'goldcage-author') ? 3317 : 3000;

    for my $nm (@local_names) {
        my $proj = ($nm eq 'default') ? $prefix : "$prefix-$nm";
        my $dinfo = $discovered->{$proj} || ($nm eq 'default' ? $discovered->{claudebox} : undef);
        $seen_projects{$proj} = 1;
        $seen_projects{claudebox} = 1 if $nm eq 'default' && $discovered->{claudebox};

        my $ef = ($nm eq 'default') ? "$ROOT/.env" : "$ROOT/instances/$nm/.env";
        my $other_real = $#local_names + scalar(grep { !$seen_projects{$_} } keys %$discovered);
        # 全新下载、还没配置过：默认环境并不存在，不显示它，让页面引导「新建环境」（点它的「启动」只会报错）
        if ($nm eq 'default' && !default_configured() && !$dinfo && ($other_real > 0 || env_untouched())) {
            next;
        }

        my $disc_lbl = $dinfo ? '已匹配本机既有环境' : '';
        my $rec = build_instance_record($nm, $nm, ($dinfo ? $dinfo->{project} : $proj), $ROOT, $ef, $def_port_fallback, $docker_running, $dinfo, 0, $disc_lbl);
        $used_volumes{$rec->{data_volume}} = 1 if $rec->{data_volume};
        push @instances, $rec;
    }

    for my $proj (sort keys %$discovered) {
        next if $seen_projects{$proj};
        my $dinfo = $discovered->{$proj};
        my $wdir = $dinfo->{workdir} || $ROOT;
        my $ef = "$wdir/.env";
        my $disp = $proj;
        if ($proj =~ /^(?:goldcage-author|goldcage|claudebox)-(.+)$/) {
            my $sub = $1;
            if (f_exists("$wdir/instances/$sub/.env")) {
                $ef = "$wdir/instances/$sub/.env";
            }
        }
        my $id = "ext:$proj";
        my $rec = build_instance_record($id, $disp, $proj, $wdir, $ef, ($proj =~ /^goldcage-author/ ? 3317 : 3000), $docker_running, $dinfo, 1, '已自动发现既有安装环境');
        $used_volumes{$rec->{data_volume}} = 1 if $rec->{data_volume};
        unshift @instances, $rec if $rec->{status} eq 'running';
        push @instances, $rec    if $rec->{status} ne 'running';
    }

    for my $it (@instances) {
        if ($it->{status} eq 'running') { $run_cnt++; } else { $stop_cnt++; }
    }

    my @orphan_vols;
    if ($docker_running) {
        my ($vrc, $vout) = run_bash_capture("docker volume ls --format '{{.Name}}' 2>/dev/null");
        if ($vrc == 0) {
            for my $v (split /\r?\n/, $vout) {
                $v =~ s/^\s+|\s+$//g;
                next unless $v =~ /^(?:claudebox-home|desktop_config|goldcage-author-home|desktop-[A-Za-z0-9_-]+_config|goldcage-author-[A-Za-z0-9_-]+_config)$/;
                next if $used_volumes{$v};
                push @orphan_vols, $v;
            }
        }
    }

    return {
        ok             => JSON::PP::true,
        os             => 'mac',
        project_prefix => $prefix,
        author_mode    => $is_author,
        docker         => {
            installed   => ($docker_installed ? JSON::PP::true : JSON::PP::false),
            starting    => ($d_rc == 124 ? JSON::PP::true : JSON::PP::false),
            running     => ($docker_running ? JSON::PP::true : JSON::PP::false),
            arch        => (`sysctl -n hw.optional.arm64 2>/dev/null` =~ /1/ ? 'arm64' : 'amd64'),
            ncpu        => $ncpu,
            mem_gb      => $mem_gb,
            image_ready => ($image_ready ? JSON::PP::true : JSON::PP::false),
        },
        summary        => {
            total   => scalar(@instances),
            running => $run_cnt,
            stopped => $stop_cnt,
        },
        default_dirs   => host_default_dirs(),
        detected_port  => detect_local_proxy_port($prefix eq 'goldcage-author'),
        orphan_volumes => \@orphan_vols,
        instances      => \@instances,
    };
}

sub resolve_target_env {
    my ($key) = @_;
    build_state() unless %ENV_REGISTRY;
    if (exists $ENV_REGISTRY{$key}) {
        return $ENV_REGISTRY{$key};
    }
    my $prefix = get_project_prefix();
    return {
        id           => $key,
        name         => $key,
        display_name => $key,
        inst_arg     => $key,
        project      => ($key eq 'default' ? $prefix : "$prefix-$key"),
        workdir      => $ROOT,
        env_file     => ($key eq 'default' ? "$ROOT/.env" : "$ROOT/instances/$key/.env"),
        desktop_port => ($prefix eq 'goldcage-author' ? 3317 : 3000),
        is_ext       => 0,
    };
}

# 挑一个不和任何安装目录、数据卷冲突的标识；Docker 没运行时查不了，返回空串
sub generate_unique_slug {
    my ($input) = @_;
    $input //= '';
    $input =~ s/^\s+|\s+$//g;
    my ($rc, $out) = run_bash_capture("cd " . shell_quote($ROOT) . " && . mac/lib-instance.sh && docker_ready && printf 'SLUG=%s\\n' \"\$(pick_instance_name " . shell_quote($input) . ")\"");
    return ($rc == 0 && $out =~ /^SLUG=([a-z0-9][a-z0-9-]*)$/m) ? $1 : '';
}

# 装了没启动和根本没装要分开提示：没装时"请先启动"会让人无从下手
sub docker_installed {
    return 1 if grep { -d $_ } ('/Applications/Docker.app', ($ENV{HOME} // '') . '/Applications/Docker.app');
    return (grep { -x "$_/docker" } split /:/, $ENV{PATH}) ? 1 : 0;
}

sub handle_start_docker {
    return { ok => JSON::PP::false, error => '还没有安装 Docker Desktop，请先下载安装' } unless docker_installed();
    my ($rc, $out) = run_bash_capture("open -a Docker");
    return $rc == 0 ? { ok => JSON::PP::true } : { ok => JSON::PP::false, error => "没能打开 Docker Desktop，请从「应用程序」里手动打开：$out" };
}

sub need_docker_msg {
    return '还没有安装 Docker Desktop，请先下载安装并打开，再新建或认领环境' unless docker_installed();
    return '请先启动 Docker Desktop，再新建或认领环境（需要检查是否和已有环境冲突）';
}

sub ensure_default_dir_if_needed {
    my ($dir) = @_;
    return if !defined($dir) || ref($dir) || $dir eq '' || d_exists($dir);
    my $defs = host_default_dirs();
    for my $v (values %$defs) {
        if (length($v) && $dir eq $v) {
            eval { make_path(fs_bytes($dir)) };
            last;
        }
    }
}

sub handle_pick_folder {
    my ($body) = @_;
    my $cur   = ref($body) eq 'HASH' ? ($body->{current} // '') : '';
    my $label = ref($body) eq 'HASH' ? ($body->{label}   // '') : '';
    $cur =~ s/^\s+|\s+$//g;
    my $start = (length($cur) && $cur !~ /[\$"'#\\`:\p{Cc}]/ && d_exists($cur))
        ? $cur
        : dec_utf8($ENV{HOME} // '/Users');
    my $prompt = length($label) ? "选择要映射到隔离桌面的「$label」文件夹" : '选择要映射到隔离桌面的本机文件夹';
    my $jxa = q{
      function run(argv) {
        const app = Application.currentApplication();
        app.includeStandardAdditions = true;
        app.activate();
        const opts = { withPrompt: argv[0] };
        if (argv[1]) { try { opts.defaultLocation = Path(argv[1]); } catch (e) {} }
        try {
          let p = app.chooseFolder(opts).toString();
          if (p.length > 1) p = p.replace(/\/+$/, "");
          return "PICKED|" + p;
        } catch (e) {
          if (String(e).includes("-128") || /cancel/i.test(String(e))) return "CANCEL";
          return "ERR|" + String(e);
        }
      }
    };
    my ($rc, $out) = run_bash_capture('/usr/bin/osascript -l JavaScript -e ' . shell_quote($jxa) . ' ' . shell_quote($prompt) . ' ' . shell_quote($start));
    $out =~ s/\r?\n+\z//;
    if ($out =~ /^PICKED\|(.+)$/m) {
        my $picked = $1;
        my $err = settings_dir_error($picked);
        return { ok => JSON::PP::false, error => $err } if $err;
        return { ok => JSON::PP::true, path => $picked };
    }
    if ($out =~ /^CANCEL$/m) {
        return { ok => JSON::PP::true, cancelled => JSON::PP::true };
    }
    return { ok => JSON::PP::false, error => '未能打开系统文件夹选择窗口，也可直接粘贴文件夹路径' };
}

sub handle_open_dir {
    my ($body) = @_;
    my $dir = ref($body) eq 'HASH' ? ($body->{path} // '') : '';
    $dir =~ s/^\s+|\s+$//g;
    return { ok => JSON::PP::false, error => '目录路径为空' } unless length $dir;
    my $err = settings_dir_error($dir);
    return { ok => JSON::PP::false, error => $err } if $err;
    my ($rc, $out) = run_bash_capture('open -- ' . shell_quote($dir));
    return $rc == 0 ? { ok => JSON::PP::true } : { ok => JSON::PP::false, error => "无法在访达中打开：$out" };
}

sub settings_error {
    my ($msg, $errors) = @_;
    return { ok => JSON::PP::false, error => $msg, errors => ($errors // {}) };
}

sub settings_dir_error {
    my ($dir) = @_;
    return '请填写目录路径，不共享请留空' if !defined($dir) || ref($dir);
    return '' if $dir eq '';
    return '路径含有不支持的字符' if $dir =~ /[\$"'#\\`:\p{Cc}]/;
    return '请填写 /Users 或 /Volumes 下的完整路径' unless $dir =~ m{\A/(?:Users|Volumes)/.};
    return '找不到这个目录' unless d_exists($dir);
    # 符号链接和 .. 也不能指向主目录本身或允许范围之外。
    my $real = abs_path(fs_bytes($dir)) // '';
    return '目录必须位于 /Users 或 /Volumes 下' unless $real =~ m{\A/(?:Users|Volumes)/.};
    return '不能共享整个用户主目录' if $real eq (abs_path($ENV{HOME} // '') // '');
    return '';
}

sub settings_extra_ports {
    my ($value, $desktop, $errors) = @_;
    unless (encode_json($value) =~ /\A"/) {
        $errors->{extra_ports} = '请用逗号分隔端口，不需要请留空';
        return ();
    }
    $value =~ tr/，/,/;
    $value =~ s/\A +| +\z//g;
    $value =~ s/ *([,:]) */$1/g;
    $value =~ s/ +/,/g;
    my @items = split /,/, $value, -1;
    my (@ports, %seen);
    $errors->{extra_ports} = '最多添加 10 个端口' if @items > 10;
    for my $item (@items) {
        last if $errors->{extra_ports};
        unless ($item =~ /\A([0-9]{1,5})(?::([0-9]{1,5}))?\z/) {
            $errors->{extra_ports} = '请按 3777,8080:3000 的格式填写';
            last;
        }
        my ($h, $c) = (int($1), defined($2) ? int($2) : undef);
        if ($h < 1024 || $h > 65535) { $errors->{extra_ports} = '本机端口范围是 1024–65535'; }
        elsif (defined($c) && ($c < 1 || $c > 65535)) { $errors->{extra_ports} = '容器端口范围是 1–65535'; }
        elsif ($h == $desktop) { $errors->{extra_ports} = '额外端口不能与桌面端口相同'; }
        elsif ($seen{$h}++) { $errors->{extra_ports} = "本机端口 $h 重复了"; }
        else { push @ports, defined($c) ? "$h:$c" : "$h"; }
    }
    return @ports;
}

sub check_settings_ports {
    my ($target, $desktop, $extra, $errors) = @_;
    my @hosts = ($desktop, map { (split /:/)[0] } @$extra);
    my $cmd = ". mac/lib-instance.sh && instance_use " . shell_quote($target->{inst_arg})
            . " && settings_busy_ports " . join(' ', map { shell_quote($_) } @hosts);
    # 其他安装目录还可能有尚未登记到 Docker 的待生效端口。
    for my $other (values %ENV_REGISTRY) {
        next unless $other->{is_ext} && $other->{env_file} ne $target->{env_file};
        $cmd .= " && configured_ports " . shell_quote($other->{env_file});
    }
    my ($rc, $out) = run_bash_capture($cmd);
    return 0 if $rc;
    my %busy = map { $_ => 1 } split /\r?\n/, $out;
    for my $p (@hosts) {
        next unless $busy{$p};
        $errors->{$p == $desktop ? 'desktop_port' : 'extra_ports'} //= "端口 $p 已被占用，请换一个";
    }
    return 1;
}

sub stage_settings {
    my ($dir, @lines) = @_;
    my $path = fs_bytes("$dir/.settings-pending");
    return !-e $path || unlink($path) unless @lines;
    my ($fh, $tmp) = eval { tempfile('.settings-pending.XXXXXX', DIR => fs_bytes($dir)) };
    return 0 unless $fh;
    if (print($fh fs_bytes(join("\n", @lines) . "\n")) && close($fh) && rename($tmp, $path)) { return 1; }
    unlink($tmp);
    return 0;
}

sub handle_settings {
    my ($body) = @_;
    return settings_error('设置格式有误') unless ref($body) eq 'HASH';
    # 重新读取环境列表，不创建默认 .env，也不为未知名称推测路径。
    my $docker = build_state(1)->{docker};
    return settings_error('请先启动 Docker，再修改设置') unless $docker->{running};
    my $t = $ENV_REGISTRY{$body->{instance} // ''};
    return settings_error('找不到这个环境', { instance => '环境不存在' }) unless $t;
    return settings_error('不能在这里修改其他安装目录的环境', { instance => '请选择本地环境' }) if $t->{is_ext};
    return settings_error('找不到环境配置文件') unless f_exists($t->{env_file});

    my $env = read_env_map($t->{env_file});
    my $cur = env_settings($env, $t->{desktop_port});
    my ($mem, $scale, $quality, $port) = @$body{qw(mem_gb scale quality desktop_port)};
    my $max = $docker->{mem_gb};
    my %errors;
    $errors{mem_gb} = $max < 4 ? '请先把 Docker 的内存调到至少 4 GB' : "内存请填写 4 到 $max 之间的整数（GB）"
        unless encode_json($mem) =~ /\A[0-9]+\z/ && $mem >= 4 && $mem <= $max;
    $errors{scale} = '请选择 1 倍或 2 倍缩放' unless encode_json($scale) =~ /\A"[12]"\z/;
    $errors{quality} = '请选择标准或全彩画质' unless ($quality // '') =~ /\A(?:standard|full)\z/;
    $errors{desktop_port} = '桌面端口请填写 1024–65535 之间的整数'
        unless encode_json($port) =~ /\A[0-9]+\z/ && $port >= 1024 && $port <= 65535;
    my @extra = settings_extra_ports($body->{extra_ports}, $errors{desktop_port} ? 0 : $port, \%errors);
    my $cur_hr = (($env->{HOSTRUN_ENABLED} // '1') ne '0') ? 1 : 0;
    my $want_hr = exists($body->{hostrun_enabled}) ? ($body->{hostrun_enabled} ? 1 : 0) : $cur_hr;
    my @dirs;
    for my $field (@SHARED_DIRS) {
        next unless exists $body->{$field};
        ensure_default_dir_if_needed($body->{$field});
        my $err = settings_dir_error($body->{$field});
        $errors{$field} = $err if $err;
    }
    # 开关互通时也要记下目录选择：否则留空的目录会在下次启动时被填回默认路径
    if (!%errors && ($want_hr != $cur_hr
        || grep { exists($body->{$_}) && ($body->{$_} // '') ne ($cur->{$_} // '') } @SHARED_DIRS)) {
        @dirs = (map { uc($_) . '=' . ((exists($body->{$_}) ? $body->{$_} : $cur->{$_}) // '') } @SHARED_DIRS);
        push @dirs, 'BOX_DIRS_SET=1';
    }
    return settings_error('请检查填写的环境设置', \%errors) if %errors;
    return settings_error('无法检查 Docker 端口，请稍后重试') unless check_settings_ports($t, $port, \@extra, \%errors);
    return settings_error('请更换被占用的端口', \%errors) if %errors;

    my @lines;
    push @lines, "MEM_LIMIT=${mem}g" if $mem != $cur->{mem_gb};
    push @lines, "BOX_SCALE=$scale" if $scale ne $cur->{scale};
    push @lines, 'BOX_FULLCOLOR=' . ($quality eq 'full' ? 'true' : 'false') if $quality ne $cur->{quality};
    push @lines, "HOSTRUN_ENABLED=$want_hr" if $want_hr != $cur_hr;
    push @lines, "DESKTOP_PORT=$port" if $port != $cur->{desktop_port};
    my $extra = join(',', @extra);
    push @lines, "BOX_EXTRA_PORTS=$extra" if $extra ne $cur->{extra_ports};
    stage_settings(dirname($t->{env_file}), @lines, @dirs) or return settings_error('保存设置失败，请检查目录权限');
    return { ok => JSON::PP::true };
}

sub handle_rename {
    my ($body) = @_;
    my $t    = resolve_target_env($body->{instance} // 'default');
    my $disp = $body->{display_name} // '';
    my $note = $body->{note};
    $disp =~ s/^\s+|\s+$//g;
    $disp =~ s/[\r\n]+/ /g;
    return { ok => JSON::PP::false, error => '环境显示名称不能为空' } unless length $disp;

    my $ef = $t->{env_file};
    if (!f_exists($ef) && $t->{inst_arg} eq 'default' && f_exists("$t->{workdir}/.env.example")) {
        run_bash_capture("cd " . shell_quote($t->{workdir}) . " && cp .env.example .env && chmod 600 .env");
    }
    return { ok => JSON::PP::false, error => "找不到该环境的配置文件：$ef" } unless f_exists($ef);

    write_env_key($ef, 'BOX_DISPLAY_NAME', $disp) or return { ok => JSON::PP::false, error => '写入名称失败' };
    if (defined $note) {
        $note =~ s/[\r\n]+/ /g;
        write_env_key($ef, 'BOX_NOTE', $note);
    }
    return { ok => JSON::PP::true, display_name => $disp };
}

sub handle_parse_sub {
    my ($body) = @_;
    my $url = $body->{url} // '';
    return { ok => JSON::PP::false, error => '订阅链接不能为空' } unless length $url;
    my $script = "set -e; cd " . shell_quote($ROOT) . "; . mac/lib-instance.sh; "
               . "tmp=\$(mktemp); trap 'rm -f \"\$tmp\"' EXIT; "
               . "fetch_subscription_to_file " . shell_quote($url) . " \"\$tmp\" || { echo 'FETCH_FAIL'; exit 2; }; "
               . "perl proxy/render-singbox.pl --mode node --sub-file \"\$tmp\" --list";
    my ($rc, $out) = run_bash_capture($script);
    if ($rc != 0) {
        return { ok => JSON::PP::false, error => ($out =~ /FETCH_FAIL/ ? '拉取订阅链接失败，请检查链接或网络' : "订阅解析失败：$out") };
    }
    my @nodes;
    for my $ln (split /\r?\n/, $out) {
        next unless $ln =~ /\t/;
        my ($idx, $proto, $ep, $nm) = split /\t/, $ln, 4;
        push @nodes, { index => $idx, proto => $proto, endpoint => $ep, name => ($nm // '') };
    }
    return { ok => JSON::PP::false, error => '订阅中未解析出可用节点' } unless @nodes;
    return { ok => JSON::PP::true, nodes => \@nodes };
}

# 纯 Perl 标准库实现 RFC 7748 X25519 密钥对派生（零外部二进制依赖，兼容 macOS 自带 LibreSSL）
sub generate_x25519_keypair {
    open(my $ufh, '<:raw', '/dev/urandom') or die "无法读取 /dev/urandom: $!\n";
    my $raw = '';
    my $got = read($ufh, $raw, 32);
    close($ufh);
    die "读取随机数不足 32 字节\n" unless defined($got) && $got == 32;

    my @k = unpack('C32', $raw);
    $k[0]  &= 248;
    $k[31]  = ($k[31] & 127) | 64;
    my $priv_b64 = encode_base64(pack('C32', @k), '');

    my $P   = (Math::BigInt->bone() << 255) - 19;
    my $A24 = Math::BigInt->new(121665);
    my $x_1 = Math::BigInt->new(9);
    my $x_2 = Math::BigInt->bone();
    my $z_2 = Math::BigInt->bzero();
    my $x_3 = Math::BigInt->new(9);
    my $z_3 = Math::BigInt->bone();
    my $swap = 0;

    for (my $t = 254; $t >= 0; $t--) {
        my $k_t = ($k[$t >> 3] >> ($t & 7)) & 1;
        $swap ^= $k_t;
        if ($swap) {
            ($x_2, $x_3) = ($x_3, $x_2);
            ($z_2, $z_3) = ($z_3, $z_2);
        }
        $swap = $k_t;
        my $A  = ($x_2 + $z_2) % $P;
        my $AA = ($A * $A) % $P;
        my $B  = ($x_2 - $z_2) % $P; $B += $P if $B->is_neg();
        my $BB = ($B * $B) % $P;
        my $E  = ($AA - $BB) % $P;   $E += $P if $E->is_neg();
        my $C  = ($x_3 + $z_3) % $P;
        my $D  = ($x_3 - $z_3) % $P; $D += $P if $D->is_neg();
        my $DA = ($D * $A) % $P;
        my $CB = ($C * $B) % $P;
        my $sum = ($DA + $CB) % $P;
        $x_3 = ($sum * $sum) % $P;
        my $dif = ($DA - $CB) % $P;  $dif += $P if $dif->is_neg();
        $z_3 = ($x_1 * (($dif * $dif) % $P)) % $P;
        $x_2 = ($AA * $BB) % $P;
        $z_2 = ($E * (($AA + $A24 * $E) % $P)) % $P;
    }
    if ($swap) {
        ($x_2, $x_3) = ($x_3, $x_2);
        ($z_2, $z_3) = ($z_3, $z_2);
    }

    my $z_inv = $z_2->copy()->bmodpow($P - 2, $P);
    my $res   = ($x_2 * $z_inv) % $P;
    my $hex   = $res->as_hex();
    $hex =~ s/^0x//i;
    $hex = ('0' x (64 - length($hex))) . $hex if length($hex) < 64;
    my @pub = reverse map { hex($_) } ($hex =~ /(..)/g);
    my $pub_b64 = encode_base64(pack('C32', @pub), '');
    return ($priv_b64, $pub_b64);
}

sub handle_generate_warp {
    my ($body) = @_;
    $body = {} unless ref($body) eq 'HASH';
    my ($priv_b64, $pub_b64) = eval { generate_x25519_keypair() };
    return { ok => JSON::PP::false, error => "生成 WireGuard 密钥失败：$@" } unless $priv_b64 && $pub_b64;

    my $tos = strftime('%Y-%m-%dT%H:%M:%S.000Z', gmtime());
    my $payload = encode_json({
        key           => $pub_b64,
        install_id    => '',
        fcm_token     => '',
        tos           => $tos,
        model         => 'PC',
        serial_number => '',
        locale        => 'en_US',
    });
    my $reg_url = 'https://api.cloudflareclient.com/v0a2158/reg';
    my $curl_hdrs = "-H 'Content-Type: application/json' -H 'Accept: application/json' -H 'CF-Client-Version: a-6.10-2158' -H 'User-Agent: okhttp/3.12.1'";

    my $resp_raw = '';
    my $try_curl = sub {
        my ($extra) = @_;
        my ($rc, $out) = run_bash_capture("curl -fsSL -m 8 $extra -X POST $curl_hdrs --data " . shell_quote($payload) . " " . shell_quote($reg_url) . " 2>/dev/null");
        return ($rc == 0 && $out =~ /"config"\s*:/) ? $out : '';
    };

    # 1) 优先宿主机直连（含宿主机已开 TUN 模式）
    $resp_raw = $try_curl->('');

    # 2) 若直连受阻，借道表单当前填写的前置代理端口或前置独立节点
    if (!$resp_raw) {
        my $mode = $body->{mode} // '';
        if ($mode eq 'port' && defined($body->{port})) {
            my $p = $body->{port};
            $p =~ s/^\s+|\s+$//g; $p =~ s{^[A-Za-z0-9+.-]+://}{}; $p =~ s{/\z}{};
            my $px = ($p =~ /^\d{1,5}$/) ? "127.0.0.1:$p" : ($p =~ /^([A-Za-z0-9.-]+):(\d{1,5})$/ ? "$1:$2" : '');
            $px =~ s/^(?:host\.docker\.internal|localhost):/127.0.0.1:/i if $px;
            $resp_raw = $try_curl->('--socks5-hostname ' . shell_quote($px)) if $px;
        } elsif ($mode eq 'node' && length($body->{node_url} // '') && ($body->{node_url} !~ /\[Interface\]/i)) {
            my $nurl = $body->{node_url};
            my $subn = $body->{sub_node} // '';
            my $script = "set -e; cd " . shell_quote($ROOT) . "; . mac/lib-instance.sh; "
                       . "tmp_sb=\$(mktemp); trap 'stop_singbox_bridge; rm -f \"\$tmp_sb\"' EXIT; "
                       . "render_node_url_to_singbox " . shell_quote($nurl) . " " . shell_quote($subn) . " \"\$tmp_sb\" 0 >/dev/null 2>&1 || exit 2; "
                       . "start_singbox_bridge \"\$tmp_sb\" || exit 2; "
                       . "curl -fsSL -m 9 --socks5-hostname \"127.0.0.1:\$BRIDGE_PORT\" -X POST $curl_hdrs --data " . shell_quote($payload) . " " . shell_quote($reg_url) . " 2>/dev/null";
            my ($rc, $out) = run_bash_capture($script);
            $resp_raw = $out if $rc == 0 && $out =~ /"config"\s*:/;
        }
    }

    # 3) 尝试自动识别的本机 SOCKS5 代理端口
    if (!$resp_raw) {
        my $det = detect_local_proxy_port(get_project_prefix() eq 'goldcage-author');
        $resp_raw = $try_curl->('--socks5-hostname ' . shell_quote("127.0.0.1:$det")) if $det;
    }

    # 4) 尝试借道正在运行的隔离桌面容器隧道
    if (!$resp_raw) {
        my ($crc, $cid) = run_bash_capture(q{docker ps --filter "label=com.docker.compose.service=desktop" --format '{{.ID}}' 2>/dev/null | head -n1});
        $cid =~ s/\s+//g if defined $cid;
        if ($crc == 0 && length $cid) {
            my ($rc, $out) = run_bash_capture("docker exec " . shell_quote($cid) . " sh -c " . shell_quote("curl -fsSL -m 8 -X POST $curl_hdrs --data " . shell_quote($payload) . " " . shell_quote($reg_url)) . " 2>/dev/null");
            $resp_raw = $out if $rc == 0 && $out =~ /"config"\s*:/;
        }
    }

    return { ok => JSON::PP::false, error => '连接 Cloudflare 注册接口失败，请先打开本机代理或先在上方填好前置节点后再试' }
        unless length $resp_raw;

    my $data = eval { decode_json(fs_bytes($resp_raw)) };
    my $cfg  = (ref($data) eq 'HASH' && ref($data->{config}) eq 'HASH') ? $data->{config} : undef;
    return { ok => JSON::PP::false, error => 'Cloudflare 返回的数据格式异常，请稍后重试' } unless $cfg;

    my $v4 = $cfg->{interface}{addresses}{v4} // '';
    my $v6 = $cfg->{interface}{addresses}{v6} // '';
    return { ok => JSON::PP::false, error => 'Cloudflare 未返回有效的隧道内网地址' } unless length $v4;
    $v4 .= '/32'  unless $v4 =~ m{/};
    $v6 .= '/128' if length($v6) && $v6 !~ m{/};

    my $peer0 = (ref($cfg->{peers}) eq 'ARRAY' && @{ $cfg->{peers} }) ? $cfg->{peers}[0] : {};
    my $peer_pub = $peer0->{public_key} || 'bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=';
    my $ep_host  = $peer0->{endpoint}{host} || 'engage.cloudflareclient.com:2408';
    $ep_host =~ s/:0\z/:2408/;
    $ep_host .= ':2408' unless $ep_host =~ /:\d+\z/;

    my @reserved;
    if (length($cfg->{client_id} // '')) {
        my $cid_bytes = decode_base64($cfg->{client_id});
        if (length($cid_bytes) >= 3) {
            @reserved = unpack('C3', substr($cid_bytes, 0, 3));
        }
    }

    my $addr_line = length($v6) ? "$v4, $v6" : $v4;
    my $res_line  = (@reserved == 3) ? "Reserved = [" . join(', ', @reserved) . "]\n" : '';
    my $conf = "# Cloudflare-WARP\n"
             . "[Interface]\n"
             . "PrivateKey = $priv_b64\n"
             . "Address = $addr_line\n"
             . "DNS = 1.1.1.1\n"
             . "MTU = 1280\n\n"
             . "[Peer]\n"
             . "PublicKey = $peer_pub\n"
             . "Endpoint = $ep_host\n"
             . "AllowedIPs = 0.0.0.0/0, ::/0\n"
             . $res_line;

    return {
        ok       => JSON::PP::true,
        conf     => $conf,
        endpoint => $ep_host,
        address  => $v4,
    };
}

sub handle_precheck {
    my ($body) = @_;
    my $mode  = $body->{mode} // 'node';
    my $port  = $body->{port} // '7890';
    my $nurl  = $body->{node_url} // '';
    my $subn  = $body->{sub_node} // '';
    my $wgraw = $body->{wg_url} // '';
    $wgraw =~ s/^\s+|\s+$//g;

    my $script = "set -e; cd " . shell_quote($ROOT) . "; . mac/lib-instance.sh; "
               . "tmp_sb=\$(mktemp); tmp_wg=\$(mktemp); trap 'stop_singbox_bridge; rm -f \"\$tmp_sb\" \"\$tmp_wg\"' EXIT; "
               . "WG_URI=''; ";
    if (length $wgraw) {
        $script .= "printf '%s\\n' " . shell_quote($wgraw) . " >\"\$tmp_wg\"; "
                 . "if ! WG_URI=\$(perl proxy/render-singbox.pl --normalize-wg --wg-file \"\$tmp_wg\" 2>&1); then "
                 . "  echo \"ERR:\$WG_URI\"; exit 2; "
                 . "fi; ";
    }
    if ($mode eq 'node') {
        $script .= "if ! render_node_url_to_singbox " . shell_quote($nurl) . " " . shell_quote($subn) . " \"\$tmp_sb\" 0 \"\$WG_URI\" >/dev/null 2>\"\$tmp_wg.err\"; then "
                 . "  err_msg=\$(head -n1 \"\$tmp_wg.err\" 2>/dev/null || true); rm -f \"\$tmp_wg.err\"; "
                 . "  echo \"ERR:\${err_msg:-无法解析该节点或订阅链接}\"; exit 2; "
                 . "fi; rm -f \"\$tmp_wg.err\"; "
                 . "docker run --rm -i ghcr.io/sagernet/sing-box:latest check -c /dev/stdin <\"\$tmp_sb\" >/dev/null 2>&1 || { echo 'ERR:节点参数未通过 sing-box 校验'; exit 2; }; "
                 . "start_singbox_bridge \"\$tmp_sb\" || { echo 'ERR:无法启动测试容器（请确认 Docker Desktop 已运行）'; exit 2; }; "
                 . "TEST_PROXY=\"127.0.0.1:\$BRIDGE_PORT\"; SUMMARY=\"\$RENDERED_NODE_SUMMARY\"; ";
    } else {
        $script .= "ans=" . shell_quote($port) . "; ans=\"\${ans// /}\"; ans=\"\${ans#*://}\"; ans=\"\${ans%/}\"; "
                 . "if [[ \"\$ans\" =~ ^[0-9]{1,5}\$ ]]; then TEST_PROXY=\"127.0.0.1:\$ans\"; PORT_SPEC=\"host.docker.internal:\$ans\"; SUMMARY=\"本机端口 \$ans\"; "
                 . "elif [[ \"\$ans\" =~ ^([A-Za-z0-9.-]+):([0-9]{1,5})\$ ]]; then h=\"\${BASH_REMATCH[1]}\"; p=\"\${BASH_REMATCH[2]}\"; PORT_SPEC=\"\$h:\$p\"; [ \"\$h\" = host.docker.internal ] || [ \"\$h\" = localhost ] && h=127.0.0.1; TEST_PROXY=\"\$h:\$p\"; SUMMARY=\"\$h:\$p\"; "
                 . "else echo 'ERR:端口格式无效（填如 7890 或 IP:端口）'; exit 2; fi; ";
        if (length $wgraw) {
            $script .= "if ! render_port_to_singbox \"\$PORT_SPEC\" \"\$tmp_sb\" \"\$WG_URI\" >/dev/null 2>\"\$tmp_wg.err\"; then "
                     . "  err_msg=\$(head -n1 \"\$tmp_wg.err\" 2>/dev/null || true); rm -f \"\$tmp_wg.err\"; "
                     . "  echo \"ERR:\${err_msg:-无法生成端口 + WireGuard 链式配置}\"; exit 2; "
                     . "fi; rm -f \"\$tmp_wg.err\"; "
                     . "docker run --rm -i ghcr.io/sagernet/sing-box:latest check -c /dev/stdin <\"\$tmp_sb\" >/dev/null 2>&1 || { echo 'ERR:链式 WireGuard 配置未通过 sing-box 校验'; exit 2; }; "
                     . "start_singbox_bridge \"\$tmp_sb\" || { echo 'ERR:无法启动测试容器（请确认 Docker Desktop 已运行）'; exit 2; }; "
                     . "TEST_PROXY=\"127.0.0.1:\$BRIDGE_PORT\"; SUMMARY=\"\$RENDERED_NODE_SUMMARY\"; ";
        }
    }
    my $timeout_sec = length($wgraw) ? 12 : 9;
    my $timeout_msg = length($wgraw)
        ? ($mode eq 'port'
            ? 'WireGuard 三层隧道握手超时（当前本机代理端口未转发 UDP；部分软件如 Karing 的端口不支持 SOCKS5 UDP，若真机已开 TUN 模式可关闭叠加开关、改在上方「独立节点」里直接生成 WARP，或前置改用 vless/hy2 独立节点）'
            : 'WireGuard 三层隧道握手超时（请确认前置节点支持 UDP 转发，且海外 WireGuard 地址与密钥正确）')
        : '隧道连接超时或端口未连通（generate_204 未返回 204）';
    $script .= "code=\$(curl -s -o /dev/null -m $timeout_sec -w '%{http_code}' --socks5-hostname \"\$TEST_PROXY\" https://www.gstatic.com/generate_204 2>/dev/null || true); "
             . "[ \"\$code\" = 204 ] || { echo 'ERR:$timeout_msg'; exit 3; }; "
             . "instance_proxy_addr() { printf '%s' \"\$TEST_PROXY\"; }; "
             . "dc() { return 1; }; "
             . "probe_proxy_geoip || { echo 'ERR:已连通但未能读取出口 GeoIP'; exit 3; }; "
             . "lang=\$(compute_english_lang \"\$PROBED_CC\" \"\$PROBED_TZ\"); "
             . "unsup=0; is_claude_unsupported_cc \"\$PROBED_CC\" && unsup=1; "
             . "cn=\$(country_cn_name \"\$PROBED_CC\"); "
             . "printf 'OK|%s|%s|%s|%s|%s|%s|%s|%s\\n' \"\$SUMMARY\" \"\$PROBED_IP\" \"\$PROBED_CC\" \"\$cn\" \"\$PROBED_CITY\" \"\$PROBED_TZ\" \"\$lang\" \"\$unsup\"";

    my ($rc, $out) = run_bash_capture($script);
    if ($out =~ /OK\|([^\n]+)/) {
        my ($sum, $ip, $cc, $cn, $city, $tz, $lang, $unsup) = split /\|/, $1, 8;
        $unsup =~ s/\s+//g if defined $unsup;
        return {
            ok               => JSON::PP::true,
            reachable        => JSON::PP::true,
            summary          => $sum,
            ip               => $ip,
            country          => $cc,
            country_cn       => $cn,
            city             => $city,
            timezone         => $tz,
            lang             => $lang,
            claude_supported => (($unsup // '0') eq '1' ? JSON::PP::false : JSON::PP::true),
        };
    }
    my $err = '节点或代理未能连通';
    if ($out =~ /ERR:([^\r\n]+)/) { $err = $1; }
    return { ok => JSON::PP::false, reachable => JSON::PP::false, error => $err };
}

sub handle_create {
    my ($body) = @_;
    my $raw_title = $body->{display_name} // $body->{name} // '';
    $raw_title =~ s/^\s+|\s+$//g;
    $raw_title =~ s/[\r\n]+/ /g;
    return { ok => JSON::PP::false, error => '请输入环境名称（支持中文或英文）' } unless length $raw_title;

    my $req_slug = $body->{slug} // $body->{name} // '';
    $req_slug =~ s/^\s+|\s+$//g;
    my $name = generate_unique_slug($req_slug);
    return { ok => JSON::PP::false, error => need_docker_msg() } unless length $name;

    my $note  = $body->{note} // '';
    my $mode  = $body->{mode} // 'node';
    my $port  = $body->{port} // '7890';
    my $nurl  = $body->{node_url} // '';
    my $subn  = $body->{sub_node} // '';
    my $wgraw = $body->{wg_url} // '';
    my $hr    = $body->{hostrun} ? '1' : '0';
    $note =~ s/[\r\n]+/ /g;
    $wgraw =~ s/^\s+|\s+$//g;

    my $has_custom_dirs = (grep { exists $body->{$_} } @SHARED_DIRS) ? 1 : 0;
    my %create_dirs;
    if ($has_custom_dirs) {
        for my $field (@SHARED_DIRS) {
            my $val = $body->{$field} // '';
            $val =~ s/^\s+|\s+$//g;
            $val =~ s{/+\z}{} if length($val) > 1;
            ensure_default_dir_if_needed($val);
            my $err = settings_dir_error($val);
            return { ok => JSON::PP::false, error => "映射文件夹无效：$err", errors => { $field => $err } } if $err;
            $create_dirs{uc($field)} = $val;
        }
    }

    my $prep = "set -e; cd " . shell_quote($ROOT) . "; . mac/lib-instance.sh; "
             . "base_sb='proxy/sing-box.json'; [ -f \"\$base_sb\" ] || base_sb='proxy/sing-box.json.example'; "
             . "dir=\"instances/$name\"; mkdir -p \"\$dir\"; "
             . "copy_instance_env \"\$dir\"; cp \"\$base_sb\" \"\$dir/sing-box.json\"; "
             . "instance_use " . shell_quote($name) . "; "
             . "dp=\$(free_port); "
             . "set_env DESKTOP_PORT \"\$dp\"; "
             . "set_env BOX_HOSTNAME \"\$(unique_hostname)\"; "
             . "set_env BOX_DISPLAY_NAME " . shell_quote($raw_title) . "; "
             . "set_env BOX_NOTE " . shell_quote($note) . "; "
             . "set_env DATA_VOLUME " . shell_quote("desktop-${name}_config") . "; "
             . "set_env SINGBOX_CONFIG " . shell_quote("./instances/$name/sing-box.json") . "; "
             . "set_env DATA_DIR ''; "
             . "set_env HOSTRUN_ENABLED '$hr'; "
             . "set_env BOX_COUNTRY auto; set_env BOX_CITY ''; set_env BOX_TZ auto; set_env BOX_LANG auto; set_env BOX_LOCKED_IP ''; ";

    if ($has_custom_dirs) {
        for my $k (sort keys %create_dirs) {
            $prep .= "set_env $k " . shell_quote($create_dirs{$k}) . "; ";
        }
        $prep .= "set_env BOX_DIRS_SET 1; ";
    }

    if (length $wgraw) {
        $prep .= "wg_norm=\$(normalize_wg_to_uri " . shell_quote($wgraw) . ") || { echo 'WireGuard 配置格式无效'; exit 2; }; "
               . "set_env PROXY_WG_URL \"\$wg_norm\"; ";
    } else {
        $prep .= "set_env PROXY_WG_URL ''; ";
    }
    if ($mode eq 'node') {
        $prep .= "n_in=" . shell_quote($nurl) . "; "
               . "if printf '%s\\n' \"\$n_in\" | grep -qi '\\[Interface\\]'; then "
               . "  n_in=\$(normalize_wg_to_uri \"\$n_in\") || { echo 'WireGuard 节点配置格式无效'; exit 2; }; "
               . "fi; "
               . "set_env PROXY_MODE node; set_env PROXY_NODE_URL \"\$n_in\"; "
               . "set_env PROXY_SUB_NODE " . shell_quote($subn) . "; set_env PROXY_URL ''; ";
    } else {
        $prep .= "set_env PROXY_MODE port; set_env PROXY_PORT " . shell_quote($port) . "; "
               . "set_env PROXY_NODE_URL ''; set_env PROXY_SUB_NODE ''; ";
    }
    # 最后立即建好数据卷占位，防止别的安装目录取到同名标识
    $prep .= "sync_outlet_from_env; docker volume create --label \"goldcage.port=\$dp\" " . shell_quote("desktop-${name}_config") . " >/dev/null";

    my ($rc, $out) = run_bash_capture($prep);
    if ($rc != 0) {
        run_bash_capture("rm -rf " . shell_quote("$ROOT/instances/$name"));
        return { ok => JSON::PP::false, error => "创建环境配置失败：$out" };
    }

    my $task_cmd = "set -e; cd " . shell_quote($ROOT) . "; "
                 . "export AUTO_DEPLOY=1 NO_BROWSER=0 GC_PANEL=1; "
                 . ". mac/lib-instance.sh; ensure_docker; start_instance " . shell_quote($name);
    return { %{task_response($task_cmd)}, name => $name, display_name => $raw_title };
}

sub handle_adopt_volume {
    my ($body) = @_;
    my $vol       = $body->{volume} // '';
    my $raw_title = $body->{name}   // '';
    $raw_title =~ s/^\s+|\s+$//g;
    return { ok => JSON::PP::false, error => '数据卷名称无效' } unless $vol =~ /^[A-Za-z0-9_.-]+$/;
    return { ok => JSON::PP::false, error => '请输入环境名称' } unless length $raw_title;

    my ($vrc) = run_bash_capture("docker volume inspect " . shell_quote($vol) . " >/dev/null 2>&1");
    return { ok => JSON::PP::false, error => "找不到数据卷 $vol" } unless $vrc == 0;
    # 同一数据卷不能给两套环境用：可能是停着的容器，也可能只写在本目录某套配置里
    my ($urc, $uout) = run_bash_capture("cd " . shell_quote($ROOT) . "; docker ps -aq --filter " . shell_quote("volume=$vol") . "; grep -lxF " . shell_quote("DATA_VOLUME=$vol") . " .env instances/*/.env 2>/dev/null");
    return { ok => JSON::PP::false, error => "数据卷 $vol 已被另一套环境使用，不能重复认领" } if $uout =~ /\S/;

    my ($mrc, $mout) = run_bash_capture(
        "docker run --rm -v " . shell_quote("$vol:/cfg:ro") . " --entrypoint sh ghcr.io/sagernet/sing-box:latest -c "
        . shell_quote('[ -r /cfg/.region ] && . /cfg/.region; printf "%s|%s|%s|%s|%s\n" "$SAVED_COUNTRY" "$SAVED_CITY" "$SAVED_TZ" "$SAVED_LANG" "$SAVED_IP"')
    );
    $mout =~ s/\r?\n$//;
    my ($scc, $scity, $stz, $slang, $sip) = split /\|/, ($mout // ''), 5;

    if ($raw_title eq 'default') {
        my $cmd = "set -e; cd " . shell_quote($ROOT) . "; . mac/lib-instance.sh; "
                . "[ -f .env ] || { cp .env.example .env && chmod 600 .env; }; "
                . "ENV_FILE=.env; set_env DATA_VOLUME " . shell_quote($vol) . "; set_env DATA_DIR ''; "
                . ($scc   ? "set_env BOX_COUNTRY "   . shell_quote($scc)   . "; " : "")
                . ($scity ? "set_env BOX_CITY "      . shell_quote($scity) . "; " : "")
                . ($stz   ? "set_env BOX_TZ "        . shell_quote($stz)   . "; " : "")
                . ($slang ? "set_env BOX_LANG "      . shell_quote($slang) . "; " : "")
                . ($sip   ? "set_env BOX_LOCKED_IP " . shell_quote($sip)   . "; " : "")
                . "set_env BOX_NOTE " . shell_quote("认领自历史数据卷 $vol");
        my ($rc, $out) = run_bash_capture($cmd);
        return $rc == 0 ? { ok => JSON::PP::true } : { ok => JSON::PP::false, error => $out };
    }

    my $slug = generate_unique_slug($raw_title);
    return { ok => JSON::PP::false, error => need_docker_msg() } unless length $slug;
    my $prep = "set -e; cd " . shell_quote($ROOT) . "; . mac/lib-instance.sh; "
             . "base_sb='proxy/sing-box.json'; [ -f \"\$base_sb\" ] || base_sb='proxy/sing-box.json.example'; "
             . "dir=\"instances/$slug\"; mkdir -p \"\$dir\"; "
             . "copy_instance_env \"\$dir\"; cp \"\$base_sb\" \"\$dir/sing-box.json\"; "
             . "instance_use " . shell_quote($slug) . "; "
             . "dp=\$(free_port); set_env DESKTOP_PORT \"\$dp\"; "
             . "set_env BOX_HOSTNAME \"\$(unique_hostname)\"; "
             . "set_env BOX_DISPLAY_NAME " . shell_quote($raw_title) . "; "
             . "set_env DATA_VOLUME " . shell_quote($vol) . "; "
             . "set_env SINGBOX_CONFIG " . shell_quote("./instances/$slug/sing-box.json") . "; "
             . "set_env DATA_DIR ''; "
             . "set_env BOX_NOTE " . shell_quote("认领自历史数据卷 $vol") . "; "
             . "set_env BOX_COUNTRY "   . shell_quote($scc   || 'auto') . "; "
             . "set_env BOX_CITY "      . shell_quote($scity || '')     . "; "
             . "set_env BOX_TZ "        . shell_quote($stz   || 'auto') . "; "
             . "set_env BOX_LANG "      . shell_quote($slang || 'auto') . "; "
             . "set_env BOX_LOCKED_IP " . shell_quote($sip   || '');
    my ($rc, $out) = run_bash_capture($prep);
    return $rc == 0 ? { ok => JSON::PP::true } : { ok => JSON::PP::false, error => $out };
}

sub handle_update_outlet {
    my ($body) = @_;
    my $t    = resolve_target_env($body->{instance} // 'default');
    my $wdir = f_exists("$t->{workdir}/mac/lib-instance.sh") ? $t->{workdir} : $ROOT;
    my $inst = $t->{inst_arg};
    my $disp = $body->{display_name};
    my $note  = $body->{note} // '';
    my $mode  = $body->{mode} // 'node';
    my $port  = $body->{port} // '7890';
    my $nurl  = $body->{node_url} // '';
    my $subn  = $body->{sub_node} // '';
    my $wgraw = $body->{wg_url} // '';
    $note =~ s/[\r\n]+/ /g;
    $wgraw =~ s/^\s+|\s+$//g;

    my $upd = "set -e; cd " . shell_quote($wdir) . "; . mac/lib-instance.sh; "
            . "if [ " . shell_quote($inst) . " = default ] && [ ! -f .env ] && [ -f .env.example ]; then cp .env.example .env; chmod 600 .env; fi; "
            . "instance_use " . shell_quote($inst) . "; "
            . "PROJECT=" . shell_quote($t->{project}) . "; "
            . "old_spec=\"\$(current_proxy_env_spec)\"; "
            . "set_env BOX_NOTE " . shell_quote($note) . "; ";
    if (defined($disp) && length($disp)) {
        $disp =~ s/[\r\n]+/ /g;
        $upd .= "set_env BOX_DISPLAY_NAME " . shell_quote($disp) . "; ";
    }
    if (length $wgraw) {
        $upd .= "wg_norm=\$(normalize_wg_to_uri " . shell_quote($wgraw) . ") || { echo 'WireGuard 配置格式无效'; exit 2; }; "
              . "set_env PROXY_WG_URL \"\$wg_norm\"; ";
    } else {
        $upd .= "set_env PROXY_WG_URL ''; ";
    }
    if ($mode eq 'node') {
        $upd .= "n_in=" . shell_quote($nurl) . "; "
              . "if printf '%s\\n' \"\$n_in\" | grep -qi '\\[Interface\\]'; then "
              . "  n_in=\$(normalize_wg_to_uri \"\$n_in\") || { echo 'WireGuard 节点配置格式无效'; exit 2; }; "
              . "fi; "
              . "set_env PROXY_MODE node; set_env PROXY_NODE_URL \"\$n_in\"; set_env PROXY_SUB_NODE " . shell_quote($subn) . "; set_env PROXY_URL ''; ";
    } else {
        $upd .= "set_env PROXY_MODE port; set_env PROXY_PORT " . shell_quote($port) . "; set_env PROXY_NODE_URL ''; set_env PROXY_SUB_NODE ''; ";
    }
    # 缺少快照会触发老实例保护。写入不含 | 的标记，让同步重新生成配置。
    $upd .= 'ap_file=$(instance_proxy_applied_file); mkdir -p "$(dirname "$ap_file")"; '
          . 'printf "outlet-changed\n" > "$ap_file"; sync_outlet_from_env; '
          . "if [ -n \"\$(dc ps -q net 2>/dev/null)\" ]; then "
          . "  if probe_proxy_geoip && ! is_claude_unsupported_cc \"\$PROBED_CC\"; then "
          . "    cur_tz=\$(get_env BOX_TZ); "
          . "    if [ -n \"\$cur_tz\" ] && [ \"\$cur_tz\" != auto ]; then set_env BOX_LOCKED_IP \"\$PROBED_IP\"; fi; "
          . "  fi; "
          # 停着的环境换了出口：旧 IP 不再作数，下次启动按新出口重新锁定（地区和原来不一致时仍会先询问）
          . "elif [ \"\$(current_proxy_env_spec)\" != \"\$old_spec\" ]; then set_env BOX_LOCKED_IP ''; "
          . "fi";

    my ($rc, $out) = run_bash_capture($upd);
    if ($rc != 0) {
        return { ok => JSON::PP::false, error => "更新网络出口失败：$out" };
    }
    return { ok => JSON::PP::true, message => $out };
}

sub port_answers {
    my ($p) = @_;
    return system("curl -s -o /dev/null -m 2 http://127.0.0.1:" . int($p)) == 0;
}
sub handle_action {
    my ($body) = @_;
    if (($body->{action} // '') eq 'rebuild') {
        # 只接受本目录真实存在的配置，不回退到其他安装或猜测环境路径。
        my $name = $body->{instance} // '';
        my $target = $ENV_REGISTRY{$name} || {};
        return { ok => JSON::PP::false, error => '请在对应的安装目录重建环境' }
            if $name =~ /^ext:/ || $target->{is_ext}
            || ($target->{compose_dir} && (abs_path(fs_bytes($target->{compose_dir})) // '') ne $ROOT_RAW);
        my $path = $name eq 'default' ? '.env' : "instances/$name/.env";
        return { ok => JSON::PP::false, error => '找不到这个环境' }
            unless $name =~ /\A[A-Za-z0-9_][A-Za-z0-9_-]*\z/ && -f $path && (abs_path($path) // '') eq "$ROOT_RAW/$path";
        return task_response('GC_PANEL=1 AUTO_DEPLOY=1 /bin/bash mac/rebuild.command ' . shell_quote($name)
                             . ' && rm -f .launcher-image-stale');
    }
    my $t    = resolve_target_env($body->{instance} // 'default');
    my $wdir = f_exists("$t->{workdir}/mac/lib-instance.sh") ? $t->{workdir} : $ROOT;
    my $inst = $t->{inst_arg};
    my $proj = $t->{project};
    my $dprt = $t->{desktop_port} || ($proj =~ /^goldcage-author/ ? 3317 : 3000);
    my $act  = $body->{action} // '';

    if ($act eq 'start' || $act eq 'restart') {
        # 重启 = 先停止再走一遍启动流程（会重新核验出口 IP），已打开的桌面窗口直接刷新，不再多开一个
        my $stop = $act eq 'restart'
            ? "echo '正在停止...'; ( instance_use " . shell_quote($inst) . "; PROJECT=" . shell_quote($proj) . "; dc stop ); export GC_REUSE_WINDOW=1; " : '';
        # 用户在弹窗里确认接受的新出口 IP
        my $accept = ($body->{accept_ip} // '') =~ /^([0-9A-Fa-f.:]+)$/ ? $1 : '';
        my $task_cmd = "set -e; cd " . shell_quote($wdir) . "; "
                     . "export AUTO_DEPLOY=1 NO_BROWSER=0 GC_PANEL=1 GC_ACCEPT_IP=" . shell_quote($accept) . "; "
                     . ". mac/lib-instance.sh; "
                     # 其他目录的环境用它自己的（可能是旧的）脚本启动，别让它把本机的 GoldCage 应用改成指向那个目录
                     . ($t->{is_ext} ? "install_goldcage_app() { :; }; " : '')
                     . "ensure_docker; " . $stop
                     . "if [ " . shell_quote($inst) . " = default ] && [ ! -f proxy/sing-box.json ]; then sync_outlet_from_env; fi; "
                     # 统一用启动器自带的函数开窗，避免旧环境的脚本重复开窗
                     . "open_desktop() { GC_PORT=\$1; }; GC_PORT=''; "
                     . "start_instance " . shell_quote($inst) . "; "
                     . "if [ -n \"\$GC_PORT\" ]; then cd " . shell_quote($ROOT) . "; . mac/lib-instance.sh; open_desktop \"\$GC_PORT\"; fi";
        return task_response($task_cmd);
    }

    if ($act eq 'stop') {
        my ($rc, $out) = run_bash_capture("cd " . shell_quote($wdir) . " && . mac/lib-instance.sh && instance_use " . shell_quote($inst) . " && PROJECT=" . shell_quote($proj) . " && dc stop");
        return $rc == 0 ? { ok => JSON::PP::true } : { ok => JSON::PP::false, error => $out };
    }

    # open-check：仅做出口 IP 与地区安全核验并返回桌面 URL，通过后前端再调 open-window 打开独立应用窗口
    if ($act eq 'open') {
        # 核验一律用启动器自带的函数库：跨目录接入的老版本没有 probe_proxy_geoip，用它自己的库会每次都误报探测失败
        my $chk = "set -e; cd " . shell_quote($ROOT) . "; . mac/lib-instance.sh; cd " . shell_quote($wdir) . "; "
                . "instance_use " . shell_quote($inst) . "; PROJECT=" . shell_quote($proj) . "; "
                . "port=\$(get_env DESKTOP_PORT); port=\${port:-$dprt}; "
                . "locked=\$(get_env BOX_LOCKED_IP); "
                . "if probe_proxy_geoip; then "
                . "  unsup=0; is_claude_unsupported_cc \"\$PROBED_CC\" && unsup=1; "
                . "  printf 'GEO|%s|%s|%s|%s|%s|%s|%s\\n' \"\$port\" \"\$locked\" \"\$PROBED_IP\" \"\$PROBED_CC\" \"\$PROBED_CITY\" \"\$PROBED_TZ\" \"\$unsup\"; "
                . "else printf 'NOGEO|%s|%s\\n' \"\$port\" \"\$locked\"; fi";
        my ($rc, $out) = run_bash_capture($chk);
        # 必须锚定行首：否则 NOGEO（探测失败）会被当成 GEO 误判为核验通过
        if ($out =~ /^GEO\|([^\n]+)/m) {
            my ($prt, $locked, $ip, $cc, $city, $tz, $unsup) = split /\|/, $1, 7;
            $unsup =~ s/\s+//g if defined $unsup;
            if (($unsup // '0') eq '1') {
                return {
                    ok => JSON::PP::true, blocked => JSON::PP::true, reason => 'unsupported_region',
                    url => "http://127.0.0.1:$prt",
                    locked_ip => $locked, current_ip => $ip, current_country => $cc, current_city => $city, current_tz => $tz,
                };
            }
            if (length($locked) && length($ip) && $ip ne $locked) {
                return {
                    ok => JSON::PP::true, blocked => JSON::PP::true, reason => 'ip_changed',
                    url => "http://127.0.0.1:$prt",
                    locked_ip => $locked, current_ip => $ip, current_country => $cc, current_city => $city, current_tz => $tz,
                };
            }
            return { ok => JSON::PP::true, opened => JSON::PP::true, url => "http://127.0.0.1:$prt" };
        }
        if ($out =~ /^NOGEO\|(\d+)\|([^\r\n]*)/m) {
            my ($prt, $locked) = ($1, $2);
            return {
                ok => JSON::PP::true, blocked => JSON::PP::true, reason => 'probe_failed',
                url => "http://127.0.0.1:$prt",
                locked_ip => $locked, current_ip => '', current_country => '', current_city => '', current_tz => '',
            };
        }
        return { ok => JSON::PP::false, error => "校验出口状态失败：$out" };
    }

    if ($act eq 'accept-ip-and-open') {
        my $nip = $body->{new_ip} // '';
        my $ncc = $body->{country} // '';
        my $cmd = "set -e; cd " . shell_quote($wdir) . "; . mac/lib-instance.sh; instance_use " . shell_quote($inst) . "; "
                . "port=\$(get_env DESKTOP_PORT); port=\${port:-$dprt}; "
                . "if [ -n " . shell_quote($nip) . " ] && ! is_claude_unsupported_cc " . shell_quote($ncc) . "; then set_env BOX_LOCKED_IP " . shell_quote($nip) . "; fi; "
                . "printf 'PORT|%s\\n' \"\$port\"";
        my ($rc, $out) = run_bash_capture($cmd);
        my $prt = ($out =~ /PORT\|(\d+)/) ? $1 : $dprt;
        return { ok => JSON::PP::true, opened => JSON::PP::true, url => "http://127.0.0.1:$prt" };
    }

    # 用独立应用窗口打开桌面（无标签栏和地址栏）；网页自己弹出的窗口总会带一条地址栏。出口核验由前端先调 open 完成
    if ($act eq 'open-window') {
        my $cmd = "cd " . shell_quote($wdir) . " && . mac/lib-instance.sh && instance_use " . shell_quote($inst) . " && "
                . "port=\$(get_env DESKTOP_PORT) && printf 'PORT|%s\\n' \"\${port:-$dprt}\"";
        my ($rc, $out) = run_bash_capture($cmd);
        my $prt = ($out =~ /^PORT\|(\d+)/m) ? $1 : $dprt;
        if (!port_answers($prt)) {
            return { ok => JSON::PP::false, error => '桌面没有在运行，请先启动' };
        }
        ($rc, $out) = run_bash_capture("cd " . shell_quote($ROOT) . " && . mac/lib-instance.sh && NO_BROWSER=0 open_desktop $prt");
        return { ok => JSON::PP::false, error => "打开桌面窗口失败：$out" } if $rc != 0;
        return { ok => JSON::PP::true, launched => JSON::PP::true };
    }

    if ($act eq 'claude-terminal') {
        # 生成一次性可执行 .command 跳板脚本并用 macOS 原生 open 打开 Terminal.app（无需 Automation AppleEvents 弹窗授权也能 100% 唤起终端！）
        my $launcher_cmd = "$TASK_DIR/open-claude-$inst.command";
        my $content = "#!/bin/bash\n"
                    . "cd " . shell_quote($wdir) . " || exit 1\n"
                    . "exec ./mac/claude.command --instance " . shell_quote($inst) . "\n";
        if (open(my $cfh, '>:raw', fs_bytes($launcher_cmd))) {
            print $cfh fs_bytes($content);
            close($cfh);
            chmod(0755, fs_bytes($launcher_cmd));
        }
        my ($rc, $out) = run_bash_capture("open -a Terminal " . shell_quote($launcher_cmd));
        return $rc == 0 ? { ok => JSON::PP::true } : { ok => JSON::PP::false, error => $out };
    }

    if ($act eq 'box-check') {
        my ($rc, $out) = run_bash_capture("docker compose -p " . shell_quote($proj) . " --env-file " . shell_quote($t->{env_file}) . " -f " . shell_quote("$wdir/compose.yaml") . " exec -T -u root desktop /usr/local/bin/box-check");
        return $rc == 0 ? { ok => JSON::PP::true, output => $out } : { ok => JSON::PP::false, error => $out };
    }

    if ($act eq 'delete') {
        return { ok => JSON::PP::false, error => '其他安装目录的环境不支持在此直接删除' } if $t->{is_ext};
        return { ok => JSON::PP::false, error => '环境名校验不一致' } if ($body->{confirm_name} // '') ne $inst;
        my $del = "set -e; cd " . shell_quote($wdir) . "; . mac/lib-instance.sh; instance_use " . shell_quote($inst) . "; PROJECT=" . shell_quote($proj) . "; "
                . "docker_ready || { echo '请先启动 Docker，再删除环境'; exit 1; }; "
                . "vol=\$(get_env DATA_VOLUME); dc down >/dev/null 2>&1 || true; "
                # 容器或数据卷没删掉时不能删配置，否则剩下的东西就没有入口可管了
                . "[ -z \"\$(docker ps -aq --filter label=com.docker.compose.project=\$PROJECT)\" ] || { echo '容器没有关闭成功，环境没有删除，请重试'; exit 1; }; "
                . "if [ -n \"\$vol\" ] && docker volume inspect \"\$vol\" >/dev/null 2>&1; then docker volume rm \"\$vol\" >/dev/null || { echo '数据卷正在被占用，环境没有删除'; exit 1; }; fi; "
                . ($inst eq 'default'
                    # 默认环境的配置在项目根目录：恢复成没配置过的样子，只保留 LICENSE_KEY
                    ? "key=\$(get_env LICENSE_KEY); rm -f .env proxy/sing-box.json proxy/.proxy-applied .settings-pending .settings-old compose.ports.yaml; "
                      . "if [ -n \"\$key\" ]; then cp .env.example .env; chmod 600 .env; set_env LICENSE_KEY \"\$key\"; fi"
                    : "rm -rf " . shell_quote("$wdir/instances/$inst"));
        my ($rc, $out) = run_bash_capture($del);
        return $rc == 0 ? { ok => JSON::PP::true } : { ok => JSON::PP::false, error => $out };
    }

    return { ok => JSON::PP::false, error => "未知操作: $act" };
}

sub handle_task_status {
    my ($qs) = @_;
    my ($tid) = ($qs =~ /(?:^|&)id=([a-zA-Z0-9_]+)/);
    return { ok => JSON::PP::false, error => '缺少任务 id' } unless $tid;
    my $log_file  = "$TASK_DIR/$tid.log";
    my $code_file = "$TASK_DIR/$tid.exit";
    return { ok => JSON::PP::false, error => '任务不存在' } unless f_exists($log_file);
    my $log = read_file_utf8($log_file);
    my $running = task_running($tid);
    if (f_exists($code_file)) {
        my $ec = int(read_file_utf8($code_file) || 0);
        return { ok => JSON::PP::true, running => JSON::PP::false, exit_code => $ec, log => $log };
    }
    return { ok => JSON::PP::true, running => JSON::PP::false, exit_code => 1, log => "$log\n任务意外中断" } unless $running;
    return { ok => JSON::PP::true, running => JSON::PP::true, exit_code => 0, log => $log };
}

my $update_base = dec_utf8($ENV{GC_UPDATE_BASE} || 'https://github.com/jidouqie/goldcage');
$update_base =~ s{/+\z}{};
my $version_re = qr/\Av?([0-9]+\.[0-9]+\.[0-9]+)\z/;

sub newer_version {
    my ($latest, $current) = @_;
    return 0 unless defined $latest;
    my @old = split /\./, $current;
    for my $part (split /\./, $latest) {
        my $other = shift @old;
        return $part > $other if $part != $other;
    }
    return 0;
}

sub update_blocked {
    return '项目文件夹不可写，请检查权限和磁盘空间'
        if !-w '.' || -l '.update' || (!-d '.update' && !mkdir('.update', 0700)) || !-w '.update';
    return '' unless -e '.git';
    # 只看已跟踪的文件，不刷新索引，也不访问远程仓库。
    my ($rc, $out) = run_bash_capture('git --no-optional-locks -c core.fsmonitor=false status --porcelain --untracked-files=no');
    return '没有找到 git，无法自动更新' if $rc == 127 || ($rc && system('git --version >/dev/null 2>&1'));
    return '无法检查 Git 工作区，请手动更新' if $rc;
    return $out ? '这个文件夹有本地改动，请先处理改动，再用 git pull 更新' : '';
}

sub start_check {
    my ($needed) = @_;
    my $file = '.update/check.lock';
    # 进程退出自动解锁。超过一分钟仍未退出的检查作废，旧进程不能再发布结果。
    return 0 if -l $file;
    open(my $lock, '>>', $file) or return 0;
    unless (flock($lock, LOCK_EX | LOCK_NB)) {
        return 1 if time() - (stat($lock))[9] < 60;
        unlink($file) or return 0;
        return start_check($needed);
    }
    return 0 unless $needed;
    utime(undef, undef, $file);
    my $inode = (stat($lock))[1];
    return detach('/dev/null', sub { system('/bin/bash', 'mac/self-update.sh', 'check', $inode) });
}

sub update_info {
    my ($poll, $force) = @_;
    my $current = read_file_utf8('VERSION');
    chomp $current;
    $current = $current =~ $version_re ? $1 : '0.0.0';
    my $blocked = update_blocked();
    my $cache = '.update/check.json';
    my $result = eval { decode_json(fs_bytes(read_file_utf8($cache))) };
    $result = {} unless ref($result) eq 'HASH' && ($result->{base} // '') eq $update_base;
    my $latest = ($result->{latest} // '') =~ $version_re ? $1 : undef;
    my $checking = $poll && !-l '.update' && -d '.update'
        && start_check($force || !%$result || time() - ((stat($cache))[9] // 0) > 6 * 3600);
    my $error = $result->{error} // '';
    if ($poll && !-l '.update' && -f '.update/restart-error') {
        $error = read_file_utf8('.update/restart-error');
        unlink('.update/restart-error');
    }
    return {
        ok => JSON::PP::true, checking => $checking ? JSON::PP::true : JSON::PP::false,
        current => $current, latest => $latest, blocked => $blocked, error => $error,
        available => newer_version($latest, $current) ? JSON::PP::true : JSON::PP::false,
        release_url => $latest ? "$update_base/releases/tag/v$latest" : '',
        image_stale => -e '.launcher-image-stale' ? JSON::PP::true : JSON::PP::false,
    };
}

sub handle_update {
    my ($body) = @_;
    my ($version) = ref($body) eq 'HASH' ? ($body->{version} // '') =~ $version_re : ();
    return { ok => JSON::PP::false, error => '版本号无效' } unless defined $version;
    return { ok => JSON::PP::false, error => '请等当前任务完成后再更新' } if busy('');
    my $info = update_info(0);
    return { ok => JSON::PP::false, error => $info->{blocked} } if $info->{blocked};
    return { ok => JSON::PP::false, error => '请重新检查最新版本' }
        unless $info->{available} && $version eq $info->{latest};
    return task_response("/bin/bash mac/self-update.sh apply $version", 'update');
}

sub send_http {
    my ($client, $status, $ctype, $bytes) = @_;
    my $len = length($bytes);
    my $hdr = "HTTP/1.1 $status\r\n"
            . "Content-Type: $ctype\r\n"
            . "Content-Length: $len\r\n"
            . "Cache-Control: no-store\r\n"
            . "X-Content-Type-Options: nosniff\r\n"
            . "Connection: close\r\n\r\n";
    print $client $hdr, $bytes;
}

sub send_json {
    my ($client, $code, $obj) = @_;
    my $b = JSON::PP->new->utf8->encode($obj);
    send_http($client, $code, 'application/json; charset=utf-8', $b);
}

while ($client = $server->accept()) {
    eval {
        $client->autoflush(1);
        my $req_line = <$client>;
        return unless defined $req_line && $req_line =~ /^([A-Z]+)\s+(\S+)\s+HTTP\//;
        my ($method, $target) = ($1, $2);
        my ($path, $qs) = split /\?/, $target, 2;
        $qs //= '';

        my %headers;
        while (my $hline = <$client>) {
            $hline =~ s/\r?\n$//;
            last if $hline eq '';
            if ($hline =~ /^([^:]+):\s*(.*)$/) {
                $headers{lc($1)} = $2;
            }
        }

        my $body_raw = '';
        my $clen = int($headers{'content-length'} // 0);
        if ($clen > 0 && $clen < 1048576) {
            my $rem = $clen;
            while ($rem > 0) {
                my $chunk = '';
                my $n = read($client, $chunk, $rem);
                last unless $n;
                $body_raw .= $chunk;
                $rem -= $n;
            }
        }

        if ($method eq 'GET' && $path eq '/api/ping') {
            send_json($client, '200 OK', { ok => JSON::PP::true, pid => $$, version => $BOOT_VERSION });
            return;
        }

        if ($method eq 'GET' && ($path eq '/' || $path eq '/index.html')) {
            my $html = read_file_utf8("$ROOT/launcher/ui/index.html");
            my $inject = qq{<script>window.__GC_TOKEN__="$BOOT_TOKEN";</script>};
            $html =~ s#<head>#<head>$inject#;
            send_http($client, '200 OK', 'text/html; charset=utf-8', fs_bytes($html));
            return;
        }

        my $tok = $headers{'x-goldcage-token'} // '';
        if ($tok ne $BOOT_TOKEN) {
            send_json($client, '403 Forbidden', { ok => JSON::PP::false, error => 'Invalid launcher token' });
            return;
        }

        if ($method eq 'GET' && $path eq '/api/update-check') {
            send_json($client, '200 OK', update_info(1, $qs =~ /(?:^|&)force=1(?:&|$)/ ? 1 : 0));
            return;
        }
        if ($method eq 'GET' && $path eq '/api/state') {
            send_json($client, '200 OK', build_state());
            return;
        }
        if ($method eq 'GET' && $path eq '/api/task') {
            send_json($client, '200 OK', handle_task_status($qs));
            return;
        }

        if ($method eq 'POST') {
            my $jbody = {};
            if (length $body_raw) {
                $jbody = eval { decode_json($body_raw) } // {};
            }
            if ($path eq '/api/update') { send_json($client, '200 OK', handle_update($jbody)); return; }
            if (($path eq '/api/create' || $path eq '/api/restart-launcher'
                 || ($path eq '/api/action' && ($jbody->{action} // '') =~ /\A(?:start|restart|rebuild)\z/))
                && busy('update_')) {
                send_json($client, '200 OK', { ok => JSON::PP::false, error => '正在更新，请稍后再试' });
                return;
            }
            if ($path eq '/api/restart-launcher') {
                my $old = $$;
                # 用更新前的脚本守护重启，新版本自身损坏时也能恢复。
                my $helper = -f '.update/backup/pending' ? '.update/restart.sh' : 'mac/self-update.sh';
                my $ok = !-l '.update' && -f $helper && detach('/dev/null', sub {
                    exec '/bin/bash', $helper, 'restart', $old, $PORT;
                });
                send_json($client, '200 OK', $ok ? { ok => JSON::PP::true }
                          : { ok => JSON::PP::false, error => '无法重启启动器' });
                return;
            }
            if ($path eq '/api/rename')        { send_json($client, '200 OK', handle_rename($jbody)); return; }
            if ($path eq '/api/settings')      { send_json($client, '200 OK', handle_settings($jbody)); return; }
            if ($path eq '/api/pick-folder') {
                # 选择窗口可能开很久，交给子进程等结果并回复，主进程继续处理其他请求
                my $ok = respond_in_background(sub { send_json($client, '200 OK', handle_pick_folder($jbody)) });
                send_json($client, '200 OK', { ok => JSON::PP::false, error => '未能打开系统文件夹选择窗口，也可直接粘贴文件夹路径' }) unless $ok;
                return;
            }
            if ($path eq '/api/open-dir')      { send_json($client, '200 OK', handle_open_dir($jbody)); return; }
            if ($path eq '/api/generate-warp') { send_json($client, '200 OK', handle_generate_warp($jbody)); return; }
            if ($path eq '/api/parse-sub')     { send_json($client, '200 OK', handle_parse_sub($jbody)); return; }
            if ($path eq '/api/precheck')      { send_json($client, '200 OK', handle_precheck($jbody)); return; }
            if ($path eq '/api/start-docker')  { send_json($client, '200 OK', handle_start_docker()); return; }
            if ($path eq '/api/create')        { send_json($client, '200 OK', handle_create($jbody)); return; }
            if ($path eq '/api/adopt-volume')  { send_json($client, '200 OK', handle_adopt_volume($jbody)); return; }
            if ($path eq '/api/update-outlet') { send_json($client, '200 OK', handle_update_outlet($jbody)); return; }
            if ($path eq '/api/action')        { send_json($client, '200 OK', handle_action($jbody)); return; }
        }

        send_json($client, '404 Not Found', { ok => JSON::PP::false, error => 'Not found' });
    };
    close($client);
}
