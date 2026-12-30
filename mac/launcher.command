#!/bin/bash
# GoldCage 金丝笼 · 作者 jidouqie（全网同名「吉豆茄」）· github.com/jidouqie/goldcage · 禁止去除署名，见 LICENSE-KEEP-ATTRIBUTION
# 双击启动 GoldCage 可视化启动器（多环境隔离管理面板），并在本机 /Applications 安装原生 GoldCage.app
cd "$(dirname "$0")/.." || exit 1
# shellcheck source=lib-instance.sh
. mac/lib-instance.sh

# 旧版没有版本号，也没有任务列表。只在确认是本目录的空闲服务后才发 TERM。
launcher_action() {
  /usr/bin/perl - "$@" <<'PERL'
use strict;
use JSON::PP qw(decode_json);
use Cwd qw(getcwd);
use Fcntl qw(:flock);

sub result { print $_[0]; exit }
sub read_line {
    open my $fh, '<', $_[0] or return '';
    my $s = <$fh> // '';
    $s =~ s/^\s+|\s+$//g;
    return $s;
}
sub capture {
    open my $fh, '-|', @_ or return '';
    local $/;
    my $s = <$fh>;
    return close($fh) ? $s : '';
}

sub is_local_launcher {
    my ($pid) = @_;
    # 从 Dock 打开时环境可能没有语言设置，ps 和 lsof 会把中文路径转义成不同的形式。
    $ENV{LC_ALL} = 'en_US.UTF-8';
    my $cmd = capture('ps', '-ww', '-p', $pid, '-o', 'command=');
    my $root = getcwd();
    return 0 unless $cmd =~ m{\A(?:/usr/bin/)?perl[0-9.]* (?:\Q$root/\E|\./)?launcher/server\.pl$};
    my $cwd = capture('lsof', '-a', '-p', $pid, '-d', 'cwd', '-Fn');
    return $cwd =~ /^n\Q$root\E$/m;
}

my ($pid, $port, $reply) = @ARGV;
if (length $reply) {
    my $ping = eval { decode_json($reply) };
    result('reuse') unless ref($ping) eq 'HASH' && $ping->{ok} && ($ping->{pid} // '') eq $pid && $pid > 1;
    my $version = read_line('VERSION');
    result('reuse') if !length($version) || ($ping->{version} // '') eq $version;
    result('reuse') unless is_local_launcher($pid);

    # 双重 fork 后任务已不是服务的直接子进程。向旧服务查询没有退出码的日志，不能只看进程树。
    opendir my $dir, '.launcher-tasks' or result('busy');
    while (my $file = readdir $dir) {
        next unless $file =~ /\A(.+)\.log\z/;
        my $id = $1;
        next if -f ".launcher-tasks/$id.exit";
        my $token = read_line('.launcher-token');
        result('busy') unless $id =~ /\A[a-zA-Z0-9_]+\z/ && $token =~ /\A[0-9a-f]{32}\z/;
        my $task = eval { decode_json(capture('curl', '-qfs', '--noproxy', '*', '-m', 2,
            '-H', "X-GoldCage-Token: $token", "http://127.0.0.1:$port/api/task?id=$id")) };
        result('busy') unless ref($task) eq 'HASH' && $task->{ok} && JSON::PP::is_bool($task->{running}) && !$task->{running};
    }
    # 查任务期间服务可能已经变化或开始处理另一个请求，停前再次核对。
    my $check = eval { decode_json(capture('curl', '-qfs', '--noproxy', '*', '-m', 1,
        "http://127.0.0.1:$port/api/ping")) };
    result('busy') unless ref($check) eq 'HASH' && $check->{ok} && ($check->{pid} // '') eq $pid;
    # pgrep 只有退出码 1 表示确认没有子进程。
    capture('pgrep', '-P', $pid);
    result('busy') unless $? == (1 << 8);
} elsif ($pid && is_local_launcher($pid)) {
    result('retry');
}

# 更新助手切换或回滚时旧 PID 可能已经退出。沿用它的写锁，等它自己在原端口启动。
my $defer = length($reply) ? 'busy' : 'wait';
my $lock;
if (-e '.update/write.lock') {
    open($lock, '<', '.update/write.lock') && flock($lock, LOCK_SH | LOCK_NB) or result($defer);
}
result($defer) if -e '.update/backup/pending';
result('start') unless length $reply;
result('wait') unless read_line('.launcher-state') eq "$pid:$port";
result(kill('TERM', $pid) ? 'replace' : 'reuse');
PERL
}

start_or_reuse_launcher() {
  local state_file="$PWD/.launcher-state" state pid port ping action="" _ start_port="${LAUNCHER_PORT:-3399}"
  # 服务一次只处理一个请求。短暂无响应就等它，不覆盖仍在使用的状态文件。
  for _ in $(seq 1 60); do
    state="" pid="" port="" ping=""
    if [ -s "$state_file" ]; then state="$(<"$state_file")"; fi
    if [[ $state =~ ^([1-9][0-9]{0,9}):([1-9][0-9]{0,4})$ && ${BASH_REMATCH[1]} -le 2147483647 && ${BASH_REMATCH[2]} -le 65535 ]]; then
      pid="${BASH_REMATCH[1]}" port="${BASH_REMATCH[2]}"
      LAUNCHER_URL="http://127.0.0.1:$port"
      ping="$(curl -qfs --noproxy '*' -m 1 "$LAUNCHER_URL/api/ping" 2>/dev/null)" || ping=""
    fi
    action="$(launcher_action "$pid" "$port" "$ping")" || fail "无法检查启动器状态"
    case "$action" in
      reuse) return 0 ;;
      busy) echo "请在任务结束后再打开一次启动器，新版就会生效。"; return 0 ;;
      retry) sleep 0.2 ;;
      wait) sleep 0.8 ;;
      start)
        if [ -f "$state_file" ] && [ "$(<"$state_file")" != "$state" ]; then continue; fi
        break ;;
      replace)
        for _ in {1..20}; do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
        if kill -0 "$pid" 2>/dev/null; then return 0; fi
        start_port="$port" ;;  # 再读一次状态和更新锁，避免与重启助手同时启动
    esac
  done
  [ "$action" = start ] || fail "启动器仍在忙，请稍后再试"

  LAUNCHER_PORT="$start_port" nohup /usr/bin/perl "$PWD/launcher/server.pl" >/tmp/goldcage-launcher.log 2>&1 &
  local started=$!
  for _ in $(seq 1 30); do
    if [ -f "$state_file" ]; then
      IFS=: read -r pid port <"$state_file" || :
      if [ "$pid" = "$started" ] && [ -n "$port" ] && curl -qfs --noproxy '*' -m 1 "http://127.0.0.1:${port}/api/ping" >/dev/null 2>&1; then
        LAUNCHER_URL="http://127.0.0.1:${port}"
        return 0
      fi
    fi
    sleep 0.15
  done
  fail "启动器本地服务未能就绪，请查看 /tmp/goldcage-launcher.log"
}

open_or_reload_launcher_window() {
  local url="$1" browser
  if browser="$(chrome_browser)"; then
    if ! focus_chrome_window "$url" reload "$browser"; then
      open -na "$browser" --args "--app=${url}" "--window-size=1160,800"
    fi
  else
    open "${url}"
  fi
}

cleanup_legacy_desktop_apps </dev/null >/dev/null 2>&1 &
start_or_reuse_launcher
install_goldcage_app

# 原生独立应用已就绪时直接唤起 GoldCage.app（独立进程与菜单栏，不再套用浏览器窗口）；仅在无编译器回退小程序时才借用浏览器窗口
if [ "${NO_BROWSER:-0}" != "1" ]; then
  if [ -x "${GOLDCAGE_APP_PATH:-}/Contents/MacOS/GoldCage" ]; then
    if [ "${GC_FROM_APP:-0}" != "1" ]; then
      open -a "$GOLDCAGE_APP_PATH" 2>/dev/null || open_or_reload_launcher_window "${LAUNCHER_URL}"
    fi
  elif [ "${GC_FROM_APP:-0}" = "1" ] || ! open "$GOLDCAGE_APP_PATH" 2>/dev/null; then
    open_or_reload_launcher_window "${LAUNCHER_URL}"
  fi
fi

echo "✓ GoldCage 启动器已就绪：${LAUNCHER_URL}"
echo "✓ 本机应用已安装：${GOLDCAGE_APP_PATH:-/Applications/GoldCage.app}（右键程序坞里的图标 → 选项 → 在程序坞中保留，以后一点就开）"
