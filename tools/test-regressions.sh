#!/bin/bash
# GoldCage 金丝笼 · 作者 jidouqie（全网同名「吉豆茄」）· github.com/jidouqie/goldcage · 禁止去除署名，见 LICENSE-KEEP-ATTRIBUTION
# 只复制待测脚本。清空继承的环境，避免使用真实的实例配置、代理和 SSH 设置。
set -eu
if [ "${1:-}" != --isolated ]; then
  exec /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/bash "$0" --isolated
fi
cd "$(dirname "$0")/.."
src="$PWD"
work="$(mktemp -d "$src/.regressions.测试 目录.XXXXXXXX")"
title="准备临时项目"

cleanup() {
  local rc=$? pid
  trap - EXIT INT HUP TERM
  set +e
  # 选择目录会派生孙进程。只清理本次 nohup 创建的独立进程组和本 shell 的后台任务。
  {
    if [ -f "$work/servers" ]; then
      while read -r pid; do kill -KILL -- "-$pid"; done < "$work/servers"
    fi
    for pid in $(jobs -p); do kill -KILL "$pid"; done
    wait
  } 2>/dev/null
  if [ "$rc" -ne 0 ]; then
    echo "失败  $title" >&2
    if [ -s "$work/launcher.log" ]; then cat "$work/launcher.log" >&2; fi
  fi
  rm -rf "$work" || rc=1
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 1' INT HUP TERM
passed() { echo "通过  $title"; }
die() { echo "$*" >&2; exit 1; }

cd "$work"
export HOME="$work/home" TMPDIR="$work" PATH="$work/bin:$PATH" NO_BROWSER=1
mkdir -p "$HOME/.ssh" bin mac launcher proxy
cp "$src"/mac/lib-{dirs,instance}.sh mac/
cp "$src/proxy/render-singbox.pl" proxy/
cp "$src/desktop/root/usr/local/bin/hostrun" bin/
for cmd in ssh docker open nc; do
  printf '#!/bin/bash\nexit 97\n' > "bin/$cmd"
  chmod +x "bin/$cmd"
done

title="撤销共享只清理快捷方式和空目录，保留用户文件"
awk '/^mapped_count=0$/ { block=1 }
     block && /^# arm64/ { end=1; exit }
     block { print }
     END { if (!end) exit 1 }' "$src/desktop/root/usr/local/bin/box-launchers" > shared.sh
H="$HOME"
APPS="$H/.local/share/applications"
SHARED_HUB="$H/Shared"
GTK_DIR="$H/.config/gtk-3.0"
GTK_BM="$GTK_DIR/bookmarks"
mkdir -p "$SHARED_HUB" "$H/Desktop" "$APPS"
is_host_mounted() { return 1; }
echo notes > "$SHARED_HUB/notes"
echo code > "$SHARED_HUB/Code"
ln -s /workspace/Desktop "$SHARED_HUB/Desktop"
ln -s /workspace/Downloads "$SHARED_HUB/Downloads"
ln -s /skills "$SHARED_HUB/Skills"
. ./shared.sh
for name in notes Code; do
  [[ -f "$SHARED_HUB/$name" && ! -L "$SHARED_HUB/$name" ]] || die "误删了 $name"
done
[[ $(<"$SHARED_HUB/notes") == notes && $(<"$SHARED_HUB/Code") == code ]]
for name in Desktop Downloads Skills; do
  [[ ! -L "$SHARED_HUB/$name" && ! -e "$SHARED_HUB/$name" ]] || die "未清理 $name"
done
rm "$SHARED_HUB/notes" "$SHARED_HUB/Code"
ln -s /workspace/code "$SHARED_HUB/Code"
. ./shared.sh
[[ ! -e "$SHARED_HUB" && ! -L "$SHARED_HUB" ]]
mkdir "$SHARED_HUB"
. ./shared.sh
[[ ! -e "$SHARED_HUB" && ! -L "$SHARED_HUB" ]]
passed

title="加载实例库后不再向子进程传递 Compose 环境变量"
export DATA_DIR="$HOME/old data" CODE_DIR="$HOME/code" PROXY_URL=http://127.0.0.1:1234
# 记录实际执行的 unset 参数，仍由 Bash 完成清理。
unset() { printf '%s\n' "$@" >> mac-unset; builtin unset "$@"; }
. mac/lib-instance.sh
builtin unset -f unset
perl -e 'die "inherited $_\n" for grep { exists $ENV{$_} } qw(DATA_DIR CODE_DIR PROXY_URL)'

title="关闭互通只撤销本环境的授权和密钥，可重复执行"
INSTANCE=test
ENV_FILE="$work/test.env"
echo HOSTRUN_ENABLED=0 > "$ENV_FILE"
export TEST_CONFIG="$work/container"
mkdir -p "$TEST_CONFIG/.ssh"
dc() {
  [[ $# == 8 && $1 == exec && $5 == desktop && $6 == bash && $7 == -c ]] || return 97
  local config='$TEST_CONFIG'
  /bin/bash -c "${8//\/config/$config}"
}
key="$TEST_CONFIG/.ssh/id_host"
ak="$HOME/.ssh/authorized_keys"
ssh-keygen -q -t ed25519 -N '' -C personal -f "$key"
ssh-keygen -q -t ed25519 -N '' -C hostrun:test -f "$work/other"
read -r type blob comment < "$key.pub"
# 同一把钥匙的普通授权和同名环境的另一把钥匙都要保留。
{
  echo '# hostrun:other'
  cat "$key.pub"
  echo
  cat other.pub
} > keep
cp keep "$ak"
echo "restrict $type $blob hostrun:test" >> "$ak"
chmod 600 "$ak"
check_revoked() {
  [[ ! -e "$key" && ! -e "$key.pub" ]] || die "容器密钥仍在"
  perl -0777 -e '
    die "authorized_keys mode\n" unless ((stat $ARGV[0])[2] & 07777) == 0600;
    my $got = <>;
    die "authorized_keys contents\n" unless $got eq <>;
  ' "$ak" keep
}
# 故意直接调用，不能放在 if 或 || 里，否则 Bash 会在函数内部忽略 set -e。
ensure_hostrun >/dev/null
check_revoked
perl -e 'utime 1000000000, 1000000000, @ARGV or die $!' "$ak"
ensure_hostrun >/dev/null
check_revoked
perl -e 'die "authorized_keys rewritten\n" unless (stat $ARGV[0])[9] == 1000000000' "$ak"
rm "$ak"
ssh-keygen -q -t ed25519 -N '' -C test -f "$key"
ensure_hostrun >/dev/null
[[ ! -e "$ak" && ! -e "$key" && ! -e "$key.pub" ]]
passed

title="两端清理全部 Compose 变量，只有旧绑定挂载才补写空的 DATA_DIR"
perl -0777 - "$src/compose.yaml" mac-unset "$src/windows/goldcage.ps1" <<'PERL'
use strict;
use warnings;
my ($yaml, $mac, $ps) = (scalar <>, scalar <>, scalar <>);
my %used = map { $_ => 1 } $yaml =~ /\$\{([A-Za-z_]\w*)/g;
my ($win) = $ps =~ /^foreach\s*\(\$k in \('([^']+)' -split ' '\)\)\s*\{\s*(?:if \(-not \$WindowPort\) \{\s*)?Remove-Item -LiteralPath "Env:\$k"/m;
die "missing Compose or Windows variables\n" unless %used && $win;
for my $list ($mac, $win) {
    my %got = map { $_ => 1 } split ' ', $list;
    die "missing $_\n" for grep { !$got{$_} } keys %used;
    die "unexpected $_\n" for grep { !$used{$_} } keys %got;
}
PERL
project_containers() {
  [[ $* == *service=desktop* ]] || return 97
  echo "$container_id"
}
docker() {
  [[ $1 == inspect && $3 == *'/config'* && $3 == *'.Type'* && $4 == fixture ]] || return 97
  echo "$mount_type"
}
check_data_dir() {
  local container_id="$1" mount_type="$2"
  echo "DATA_DIR=$3" > "$ENV_FILE"
  keep_shell_data_dir 2>data.log
  [[ $(<"$ENV_FILE") == "DATA_DIR=$4" ]] || die "DATA_DIR 不符（容器 $1，挂载 $2，原值 $3）"
}
check_data_dir fixture bind '' "$HOME/old data"
check_data_dir fixture bind "$HOME/explicit" "$HOME/explicit"
check_data_dir fixture volume '' ''
check_data_dir '' bind '' ''
passed

title="Clash 行内 WireGuard 的 reserved 数组只属于当前节点"
perl - <<'PERL'
use strict;
use warnings;
use JSON::PP qw(decode_json encode_json);
use MIME::Base64 qw(encode_base64);
open my $rng, '<:raw', '/dev/urandom' or die $!;
sub key {
    read($rng, my $bytes, 32) == 32 or die $!;
    return encode_base64($bytes, '');
}
my ($priv, $pub) = (key(), key());
my $wg = "type: wireguard, ip: 10.0.0.2/32, private-key: $priv, public-key: $pub";
open my $fh, '>', 'clash.yaml' or die $!;
print $fh <<YAML;
proxies:
  - { name: before, type: socks5, server: before.test, port: 8001 }
  - { name: with, $wg, reserved: [9, 8, 7], server: with.test, port: 8002 }
  - { name: plain, $wg, server: plain.test, port: 8003 }
  - { name: after, type: http, server: after.test, port: 8004 }
YAML
close $fh or die $!;
for my $i (1..4) {
    open my $out, '-|', $^X, 'proxy/render-singbox.pl', '--sub-file', 'clash.yaml', '--select', $i or die $!;
    my $cfg = decode_json(do { local $/; <$out> });
    close $out or die "render $i\n";
    if ($i == 1 || $i == 4) {
        my $ob = $cfg->{outbounds}[0];
        my ($type, $host) = $i == 1 ? ('socks', 'before.test') : ('http', 'after.test');
        die "neighbor $i\n" unless $ob->{type} eq $type && $ob->{server} eq $host
            && $ob->{server_port} == 8000+$i && !exists $ob->{reserved};
        next;
    }
    my $ep = $cfg->{endpoints}[0];
    my $peer = $ep->{peers}[0];
    die "WireGuard $i\n" unless $ep->{type} eq 'wireguard' && $ep->{private_key} eq $priv
        && $peer->{public_key} eq $pub && $peer->{port} == 8000+$i
        && $peer->{address} eq ($i == 2 ? 'with.test' : 'plain.test');
    die "reserved $i\n" unless ($i == 2 ? encode_json($peer->{reserved}) eq '[9,8,7]' : !exists $peer->{reserved});
}
PERL
passed

title="选择文件夹时仍可立即 ping，取消后服务和状态文件保留，拒绝不存在的目录"
# 在副本中替换系统选择器和依赖 Docker 的两个函数，其余请求走真实 HTTP 和文件读写。
awk '
  /^\$ENV\{PATH\} =/ { next }
  /^sub (build_state|check_settings_ports) / { sub(/^sub /, "sub unused_"); stubs++ }
  { picker += gsub("/usr/bin/osascript", "./bin/picker"); print }
  END { if (stubs != 2 || !picker) exit 1 }
' "$src/launcher/server.pl" > launcher/server.pl
cat >> launcher/server.pl <<'PERL'

sub build_state {
    $ENV_REGISTRY{test} = { env_file => "$ROOT/settings.env", desktop_port => 3000 };
    return { docker => { running => 1, mem_gb => 16 } };
}
sub check_settings_ports { return 1 }
PERL
cat > bin/picker <<'PERL'
#!/usr/bin/perl
if (-e 'pick-missing') {
    print "PICKED|$ENV{HOME}/missing\n";
} else {
    open my $flag, '>', 'picking' or die $!;
    close $flag;
    sleep 3;
    print "CANCEL\n";
}
PERL
chmod +x bin/picker
cp "$src/VERSION" .
awk '/^launcher_action\(\)/,/^open_or_reload_launcher_window\(\)/ {
  if (/^open_or_reload_launcher_window/) exit
  gsub("/tmp/goldcage-launcher.log", "launcher.log"); print
}' "$src/mac/launcher.command" > start.sh
. ./start.sh
export LAUNCHER_PORT=0
# 若恢复信号失效，避免跟着启动器重试满 60 轮。
perl -e 'my $parent = getppid; sleep 60; kill "TERM", $parent if getppid == $parent' &
nohup() {
  exec /usr/bin/perl -MPOSIX -e '
    POSIX::setsid() or die $!;
    open my $log, ">>", "servers" or die $!;
    print $log "$$\n";
    close $log or die $!;
    exec @ARGV or die $!;
  ' "$@"
}
curl() { /usr/bin/curl -q --noproxy '*' --max-redirs 0 "$@"; }
check_server() {
  local pid port
  IFS=: read -r pid port < .launcher-state
  [[ $pid == "$server" && $LAUNCHER_URL == "http://127.0.0.1:$port" && $(<servers) == "$pid" ]]
  kill -0 "$pid"
  curl -fsS -m 1 "$LAUNCHER_URL/api/ping" > ping.json
  perl -MJSON::PP -e 'my $r = decode_json(<STDIN>); die "ping\n" unless $r->{ok} && $r->{pid} == shift' \
    "$server" < ping.json
}
stop_server() {
  kill -TERM -- "-$server"
  wait "$server" 2>/dev/null || [ "$?" -eq 143 ]
  : > servers
}
start_or_reuse_launcher </dev/null
server=$!
check_server
post=(/usr/bin/curl -q --noproxy '*' -fsS -m 7 -H "X-GoldCage-Token: $(<.launcher-token)" -H 'Content-Type: application/json')
"${post[@]}" -d '{}' "$LAUNCHER_URL/api/pick-folder" > pick.json &
request=$!
for i in {1..100}; do
  [ ! -f picking ] || break
  sleep 0.05
done
[[ -f picking && ! -s pick.json ]] || die "未等到选择窗口"
check_server
[[ ! -s pick.json ]] || die "ping 时选择请求已结束"
wait "$request"
perl -MJSON::PP -e 'my $r = decode_json(<>); die "cancel\n" unless $r->{ok} && $r->{cancelled}' pick.json
check_server
: > pick-missing
"${post[@]}" -d '{}' "$LAUNCHER_URL/api/pick-folder" > missing.json
perl -MJSON::PP -e 'my $r = decode_json(<>); die "missing\n" unless encode_json($r->{ok}) eq "false" && $r->{error}' missing.json
passed

title="面板切换出口重绘端口配置，老实例首次同步保留原节点"
(
  mkdir -p instances/outlet
  sb=instances/outlet/sing-box.json
  applied=instances/outlet/.proxy-applied
  printf 'SINGBOX_CONFIG=%s\nPROXY_MODE=port\nPROXY_PORT=7890\n' "$sb" > instances/outlet/.env
  instance_use outlet
  node=trojan://test@node.test:443
  perl proxy/render-singbox.pl --mode node --uri "$node" > trojan.json
  cp trojan.json "$sb"
  sync_outlet_from_env
  cmp trojan.json "$sb"
  [[ $(<"$applied") == 'port|443||' ]] || die "老实例未按原节点端口补记快照"

  update_port() {
    "${post[@]}" -d '{"instance":"outlet","mode":"port","port":"'"$1"'"}' "$LAUNCHER_URL/api/update-outlet" > outlet.json
  }
  check_port_switch() {
    record_proxy_applied
    update_port "$1"
    perl -0777 -MJSON::PP -e '
      my $port = shift;
      my $r = decode_json(scalar <>);
      die encode_json($r) unless $r->{ok};
      my $cfg = decode_json(scalar <>);
      my $ob = $cfg->{outbounds}[0];
      die "expected plain SOCKS on $port\n" unless !exists $cfg->{endpoints}
          && $ob->{type} eq "socks" && $ob->{server} eq "host.docker.internal" && $ob->{server_port} == $port;
    ' "$1" outlet.json "$sb"
    [[ $(get_env PROXY_PORT) == "$1" && $(<"$applied") == "port|$1||" ]] || die "端口或快照未更新为 $1"
  }

  # 同端口关闭 WireGuard、节点改默认端口、其他端口改默认端口。
  key="$(perl -MMIME::Base64 -e 'print encode_base64("x" x 32, "")')"
  wg="wireguard://$key@wg.test:51820?address=10.0.0.2/32&publickey=$key"
  set_env PROXY_PORT 7897
  set_env PROXY_WG_URL "$wg"
  perl proxy/render-singbox.pl --mode port --port 7897 --wg "$wg" > "$sb"
  check_port_switch 7897
  set_env PROXY_MODE node
  set_env PROXY_NODE_URL "$node"
  cp trojan.json "$sb"
  check_port_switch 7890
  set_env PROXY_PORT 7897
  perl proxy/render-singbox.pl --mode port --port 7897 > "$sb"
  check_port_switch 7890

  # 标记写不进去时必须报错，不能继续同步。
  cp "$sb" before.json
  mv "$applied" saved-spec
  mkdir "$applied"
  update_port 7897
  perl -MJSON::PP -e 'my $r = decode_json(<>); die "marker write\n" unless !$r->{ok} && $r->{error}' outlet.json
  cmp before.json "$sb"
)
perl -0777 - "$src/launcher/server.pl" "$src/launcher/server.ps1" <<'PERL'
use strict;
use warnings;
my ($mac) = <> =~ /^(sub handle_update_outlet .*?^\})/ms;
my ($win) = <> =~ m!if \(\$path -eq '/api/update-outlet'\) (.*?^            \})!ms;
my ($marker) = ($mac // '') =~ /printf "([\w-]+)\\n" > "\$ap_file"/;
die "Mac outlet marker\n" unless $marker && $mac !~ /rm -f.*(?:instance_proxy_applied_file|\$ap_file|\.proxy-applied)/;
die "Windows outlet marker\n" unless $win && $win =~ /WriteAllText\(\$apFile, "\Q$marker\E`n"/
    && $win !~ /Remove-Item.*(?:\$apFile|\.proxy-applied)/;
PERL
passed

title="短暂无响应复用原启动器，进程已退出才重新启动"
old_url="$LAUNCHER_URL"
kill -STOP "$server"
perl -e 'sleep 3; kill "CONT", shift or die $!' "$server" &
resume=$!
LAUNCHER_URL=
start_or_reuse_launcher </dev/null
[[ $LAUNCHER_URL == "$old_url" && $! == "$resume" ]] || die "启动了第二个服务"
check_server
wait "$resume"
stop_server
echo "$server:${old_url##*:}" > .launcher-state
dead=$server
LAUNCHER_URL=
start_or_reuse_launcher </dev/null
server=$!
[[ $server != "$dead" ]]
check_server
passed

title="编译器占位程序必须配合有效的开发工具目录"
if [ -e /usr/bin/clang ]; then
  xcode-select() { echo "$HOME"; return 1; }
  if have_clang; then die "xcode-select 失败仍判定可用"; fi
  xcode-select() { echo "$HOME/missing"; }
  if have_clang; then die "开发工具目录不存在仍判定可用"; fi
  xcode-select() { echo "$HOME"; }
  have_clang
  passed
else
  echo "跳过  没有 /usr/bin/clang"
fi

title="hostrun 拒绝把 -H 当作 -d 的任务名"
rc=0
HOST_HOME="$HOME" VM_NAME=test /bin/bash bin/hostrun -d -H echo hi > hostrun.log 2>&1 || rc=$?
[[ $rc == 1 && $(<hostrun.log) == *'-d 后面要紧跟任务名'* ]] || die "hostrun ($rc) $(<hostrun.log)"
passed

title="hostrun 只在确认 Windows 引擎过旧时重试，用户命令返回 98 时不重复执行"
(
  mkdir win-bin
  export PATH="$work/win-bin:$PATH" HOST_OS=windows HOST_HOME=C:/Users/test VM_NAME=test SHARE_ROOT="$work"
  export REPO="$src/desktop/root/opt/claude-vm-hostrun"
  cat > win-bin/ssh <<'SH'
#!/bin/bash
ps=$(perl -MEncode -MMIME::Base64 -e '
  die "encoded command\n" unless length($ARGV[0]) < 2048 && $ARGV[0] =~ /-EncodedCommand (\S+)/;
  print decode("UTF-16LE", decode_base64($1));
' "${!#}") || exit 97
if [[ $ps == *'& $__f @__a'* ]]; then
  echo command >> win.calls
  if [ -f win.cmd ]; then
    [[ $(<win.cmd) == "$ps" ]] || exit 97
    [ "$SCENARIO" != retry98 ] || exit 98
    exit 0
  fi
  printf '%s\n' "$ps" > win.cmd
  [ "$SCENARIO" != normal ] || exit 0
  exit 98
fi
echo probe >> win.calls
# 探测必须使用同一段检查代码，到检查结束就退出，不调用引擎。
[[ $1 == -n && $ps == *'exit 98 }; exit 0' && $(<win.cmd) == "${ps%exit 0}"* ]] || exit 97
case "$SCENARIO" in
  user98) exit 0 ;;
  probe_error) exit 255 ;;
  stale) exit 98 ;;
esac
[ -f win.batch ] || exit 98
[ "$SCENARIO" != recheck_error ] || exit 255
exit 0
SH
  cat > win-bin/sftp <<'SH'
#!/bin/bash
echo sftp >> win.calls
cat > win.batch
file=$(awk -F'"' '/^put / && $4 ~ /^\.config\/claude-vm-hostrun\/hostjob\.ps1\.tmp\./ { print $2 }' win.batch)
cmp "$file" "$REPO/scripts/hostjob.ps1" &&
grep -q '^rename .* "\.config/claude-vm-hostrun/hostjob\.ps1"$' win.batch && [ "$SCENARIO" != fail ]
SH
  printf '#!/bin/bash\necho scp >> win.calls\nexit 1\n' > win-bin/scp
  chmod +x win-bin/*
  win_run() {
    export SCENARIO="$1"; shift
    rm -f win.cmd win.calls win.batch
    rc=0
    /bin/bash bin/hostrun "$@" >win.out 2>win.err || rc=$?
  }
  win_run normal --ls
  [[ $rc == 0 && $(<win.calls) == command ]] || die "正常调用多余探测"
  win_run update --ls
  [[ $rc == 0 && $(<win.calls) == $'command\nprobe\nsftp\nprobe\ncommand' ]] || die "引擎更新失败：$(<win.err)"
  head -n 5 "$REPO/scripts/hostjob.ps1" | grep -qx '# hostjob-protocol: 2'
  perl -e '
    my $ps = <>;
    die "protocol check: $ps\n" unless $ps =~ /Get-Content .*?-TotalCount 5\b/
        && $ps =~ /hostjob-protocol: .*?\[int\]\$Matches\[1\]/
        && $ps =~ /-lt 2\) \{ exit 98 \}.*?& \$__f/;
  ' win.cmd
  # -n 跳过标准输入采集，兼容没有 /proc 的 macOS。
  win_run user98 -H -n 'exit 98'
  [[ $rc == 98 && $(<win.calls) == $'command\nprobe' && ! -s win.err ]] || die "用户退出码 98 被误判：$(<win.err)"
  win_run retry98 -H -n 'exit 98'
  [[ $rc == 98 && $(<win.calls) == $'command\nprobe\nsftp\nprobe\ncommand' && ! -s win.err ]] || die "更新后未保留用户退出码 98"
  win_run stale -H -n echo ok
  [[ $rc != 0 && $(<win.calls) == $'command\nprobe\nsftp\nprobe' && $(<win.err) == *协议版本过低* ]] || die "重试异常：$(<win.err)"
  win_run fail --ls
  [[ $rc != 0 && $(<win.calls) == $'command\nprobe\nsftp\nscp' && $(<win.err) == *自动部署*失败* ]] || die "上传异常：$(<win.err)"
  win_run probe_error --ls
  [[ $rc == 255 && $(<win.calls) == $'command\nprobe' ]] || die "探测失败后仍部署"
  win_run recheck_error --ls
  [[ $rc == 255 && $(<win.calls) == $'command\nprobe\nsftp\nprobe' ]] || die "复查失败后仍执行命令"
  win_run probe_error --heal
  [[ $rc == 2 && $(<win.calls) == $'command\nprobe' ]] || die "heal_list 失败未返回 2"
)
passed

title="切换互通同时保存四个空目录，原样保存不暂存设置"
save_settings() {
  local enabled=false
  if [ "$1" = 1 ]; then enabled=true; fi
  "${post[@]}" -d '{"instance":"test","mem_gb":8,"scale":"2","quality":"standard","desktop_port":3000,
    "extra_ports":"","skills_dir":"","desktop_dir":"","downloads_dir":"","code_dir":"","hostrun_enabled":'"$enabled"'}' \
    "$LAUNCHER_URL/api/settings" > saved.json
  perl -MJSON::PP -e 'my $r = decode_json(<>); die encode_json($r) unless $r->{ok}' saved.json
}
for want in 0 1; do
  echo "HOSTRUN_ENABLED=$((1-want))" > settings.env
  save_settings "$want"
  perl -e '
    my $want = shift;
    my @expected = ("HOSTRUN_ENABLED=$want", qw(BOX_DIRS_SET=1 SKILLS_DIR= DESKTOP_DIR= DOWNLOADS_DIR= CODE_DIR=));
    chomp(my @got = <>);
    die "settings: @got\n" unless join("\n", sort @got) eq join("\n", sort @expected);
  ' "$want" .settings-pending
  save_settings "$((1-want))"
  [[ ! -s .settings-pending ]] || die "原样保存仍有待生效设置"
done
stop_server
passed

title="旧端口已关闭且进程号被占用时立即启动，保留无关进程"
sleep 30 &
unrelated=$!
echo "$unrelated:${LAUNCHER_URL##*:}" > .launcher-state
before=$SECONDS
start_or_reuse_launcher </dev/null
server=$!
[[ $((SECONDS - before)) -lt 6 ]] || die "错误地等待了无关进程"
check_server
kill -0 "$unrelated"
kill "$unrelated"
wait "$unrelated" 2>/dev/null || :
stop_server
passed

title="状态文件损坏时启动新服务"
echo 'broken' > .launcher-state
start_or_reuse_launcher </dev/null
server=$!
check_server
stop_server
passed

title="没有版本号的旧服务使用相对路径，不能误停其他目录的服务或状态文件里的无关进程"
mv launcher/server.pl launcher/current.pl
sed 's/, version => \$BOOT_VERSION//' launcher/current.pl > launcher/server.pl
nohup /usr/bin/perl launcher/server.pl >launcher.log 2>&1 &
server=$!
for i in {1..50}; do
  if [[ -s .launcher-state && $(<.launcher-state) == "$server:"* ]]; then break; fi
  sleep 0.1
done
mv launcher/current.pl launcher/server.pl
IFS=: read -r old_pid old_port < .launcher-state
old_url="http://127.0.0.1:$old_port"
LAUNCHER_URL="$old_url"
check_server
perl -MJSON::PP -e 'die "legacy ping\n" if exists decode_json(<>)->{version}' ping.json
mkdir -p another/launcher another/.launcher-tasks
cp launcher/server.pl another/launcher/
cp VERSION .launcher-state another/
(
  cd another
  start_or_reuse_launcher </dev/null
  [[ $LAUNCHER_URL == "$old_url" && $(<.launcher-state) == "$server:${old_url##*:}" ]]
)
check_server
sleep 30 &
unrelated=$!
echo "$unrelated:${old_url##*:}" > .launcher-state
start_or_reuse_launcher </dev/null
kill -0 "$unrelated"
[[ $(<.launcher-state) == "$unrelated:${old_url##*:}" ]]
kill "$unrelated"
wait "$unrelated" 2>/dev/null || :
echo "$server:${old_url##*:}" > .launcher-state
check_server
passed

title="旧服务仍在重建时保留服务和任务，任务结束后再切换"
echo 'for i in {1..120}; do [ ! -f finish ] || exit 0; sleep 0.1; done; exit 1' > mac/rebuild.command
: > .env
"${post[@]}" -d '{"action":"rebuild","instance":"default"}' "$LAUNCHER_URL/api/action" > task.json
task="$(perl -MJSON::PP -e 'print decode_json(<>)->{task_id}' task.json)"
[[ -n $task && -f .launcher-tasks/$task.log && ! -f .launcher-tasks/$task.exit ]]
start_or_reuse_launcher </dev/null > busy.txt
check_server
[[ $(<busy.txt) == *任务结束* && ! -f .launcher-tasks/$task.exit ]]
: > finish
for i in {1..50}; do
  [ ! -f ".launcher-tasks/$task.exit" ] || break
  sleep 0.1
done
[[ $(<".launcher-tasks/$task.exit") == 0 ]]
passed

check_replacement() {
  local previous="$server" token
  token="$(<.launcher-token)"
  start_or_reuse_launcher </dev/null
  server=$!
  [[ $server != "$previous" && $LAUNCHER_URL == "$old_url" && $(<.launcher-token) == "$token" ]]
  if kill -0 "$previous" 2>/dev/null; then die "旧进程没有退出"; fi
  [[ $(<servers) == "$previous"$'\n'"$server" ]]
  echo "$server" > servers
  check_server
  perl -MJSON::PP -e 'die "version\n" unless decode_json(<STDIN>)->{version} eq shift' "$(<VERSION)" < ping.json
}

title="任务状态不明时保留服务，确认只是中断日志后允许替换"
: > .launcher-tasks/crash.log
mv .launcher-token token.saved
start_or_reuse_launcher </dev/null > busy.txt
check_server
[[ $(<busy.txt) == *任务结束* ]]
mv token.saved .launcher-token
passed

title="缺少版本号的服务在原端口替换，版本相同的服务复用"
check_replacement
start_or_reuse_launcher </dev/null > reuse.txt
[[ ! -s reuse.txt ]]
check_server
passed

title="读取启动时的版本，面板更新等待重启期间不抢占，手动升级后原端口替换"
echo 9.8.7 > VERSION
check_server
perl -MJSON::PP -e 'die "version changed\n" unless decode_json(<STDIN>)->{version} eq shift' "$(<"$src/VERSION")" < ping.json
mkdir -p .update/backup
: > .update/backup/pending
start_or_reuse_launcher </dev/null > busy.txt
check_server
rm .update/backup/pending
check_replacement
stop_server
passed

title="回滚助手占用写锁且旧进程已退出时，等助手拉起服务"
nohup /usr/bin/perl -MFcntl=:flock -e '
  open my $lock, ">>", ".update/write.lock" or die $!;
  flock($lock, LOCK_EX) or die $!;
  open my $flag, ">", "rolling-back" or die $!;
  close $flag;
  sleep 1;
  exec "/usr/bin/perl", "launcher/server.pl" or die $!;
' >launcher.log 2>&1 &
server=$!
for i in {1..50}; do [ ! -f rolling-back ] || break; sleep 0.1; done
[[ -f rolling-back ]]
start_or_reuse_launcher </dev/null
check_server
stop_server
passed
