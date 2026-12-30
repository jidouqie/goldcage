#!/bin/bash
# GoldCage 金丝笼 · 作者 jidouqie（全网同名「吉豆茄」）· github.com/jidouqie/goldcage · 禁止去除署名，见 LICENSE-KEEP-ATTRIBUTION
# check | apply <版本> | rollback | restart <旧进程号> <端口>
# 从 mac/ 或保存在 .update/ 的旧副本启动。用系统 Perl 处理文件名、原子替换和回滚。
cd "$(dirname "$0")/.." || exit 1
exec /usr/bin/perl - "$@" <<'PERL'
use strict;
use warnings;
use utf8;
use File::Basename qw(dirname);
use File::Compare qw(compare);
use File::Copy qw(copy);
use File::Find qw(find);
use File::Path qw(make_path remove_tree);
use File::Temp qw(tempfile);
use Fcntl qw(:flock);
use JSON::PP qw(encode_json decode_json);
use POSIX qw(:sys_wait_h);
use Time::HiRes qw(time sleep);
binmode STDOUT, ':utf8';
binmode STDERR, ':utf8';
$| = 1;

my $base = $ENV{GC_UPDATE_BASE} || 'https://github.com/jidouqie/goldcage';
$base =~ s{/+\z}{};
my $backup = '.update/backup';
my $marker = '.launcher-image-stale';
my @required = qw(compose.yaml launcher/server.pl launcher/server.ps1 launcher/ui/index.html mac/lib-instance.sh windows/goldcage.ps1);
my $io_error = "写入失败，请检查文件夹权限和磁盘空间\n";
my $bad_archive = "更新包损坏或内容不完整\n";
my $unsafe = "更新包包含不安全的路径或链接\n";

sub read_bytes {
    my ($path) = @_;
    open(my $fh, '<:raw', $path) or return '';
    local $/;
    return <$fh> // '';
}

# 临时文件与目标在同一目录。即使磁盘写满，正在使用的脚本也不会被截断。
sub atomic_write {
    my ($path, $bytes, $source) = @_;
    my ($fh, $tmp) = tempfile('.gc-XXXXXXXX', DIR => dirname($path));
    my $ok;
    if (defined $source) {
        $ok = copy($source, $fh) && chmod((stat($source))[2] & 0777, $tmp);
    } else {
        utf8::encode($bytes) if utf8::is_utf8($bytes);
        $ok = print $fh $bytes;
    }
    unless (close($fh) && $ok && rename($tmp, $path)) {
        unlink $tmp;
        die $io_error;
    }
}

sub capture {
    open(my $fh, '-|', @_) or return undef;
    local $/;
    my $out = <$fh> // '';
    return close($fh) ? $out : undef;
}

# 不执行用户的 .env。端口模式既可能是混合端口，也可能只支持 SOCKS。
sub proxies {
    my @list;
    my $settings = capture('scutil', '--proxy') // '';
    my %sys = $settings =~ /^\s*(\w+)\s+:\s+(\S+)/mg;
    for my $kind (qw(HTTPS HTTP SOCKS)) {
        next unless ($sys{$kind . 'Enable'} // 0) eq '1';
        my ($host, $port) = @sys{$kind . 'Proxy', $kind . 'Port'};
        next unless $host && $port && $port =~ /^\d+$/;
        push @list, ($kind eq 'SOCKS' ? 'socks5h' : 'http') . "://$host:$port";
    }
    for my $path ('.env', glob('instances/*/.env')) {
        next unless -f $path;
        my %env = read_bytes($path) =~ /^[ \t]*(PROXY_MODE|PROXY_PORT)[ \t]*=[ \t]*["']?([^"'\s#]*)/mg;
        next if length($env{PROXY_MODE} // '') && $env{PROXY_MODE} ne 'port';
        next unless ($env{PROXY_PORT} // '') =~ /\A(?:([a-zA-Z0-9._-]+|\[[0-9a-fA-F:]+\]):)?([0-9]{1,5})\z/;
        my ($host, $port) = ($1 || '127.0.0.1', $2);
        next if $port < 1 || $port > 65535;
        push @list, "http://$host:$port", "socks5h://$host:$port";
    }
    my %seen;
    return grep { !$seen{$_}++ } @list;
}

sub try_routes {
    my ($try) = @_;
    local %ENV = %ENV;
    delete @ENV{qw(http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY no_proxy NO_PROXY GIT_SSL_NO_VERIFY)};
    return 1 if $try->('');
    for my $proxy (proxies()) { return 1 if $try->($proxy); }
    return 0;
}

sub download {
    my ($url, $file) = @_;
    my $redirect;
    my $ok = try_routes(sub {
        my ($proxy) = @_;
        my @curl = ('curl', '-q', '-fsS', '--connect-timeout', 5, '--proxy', $proxy,
                    '--proto', '=https,http', '--proto-redir', $base =~ /^https:/i ? '=https' : '=https,http');
        if ($file) {
            return system(@curl, '-L', '--max-time', 300, '-o', $file, '--', $url) == 0;
        }
        # 只读跳转地址，不再加载整个发布页面。未发布时 GitHub 会跳到发布列表。
        $redirect = capture(@curl, '--max-time', 10, '-o', '/dev/null', '-w', '%{redirect_url}', '--', $url);
        return defined $redirect;
    });
    die "下载失败，请检查网络、代理和磁盘空间\n" unless $ok;
    return $redirect;
}

sub check {
    my ($inode) = @_;
    my $result = { base => $base, latest => undef, error => '' };
    eval {
        local $SIG{ALRM} = sub { die "超时\n" };
        alarm 58;
        my $target = download("$base/releases/latest");
        $result->{latest} = $1 if $target =~ m{/releases/tag/v?([0-9]+\.[0-9]+\.[0-9]+)\z};
    };
    alarm 0;
    $result->{error} = '检查更新失败，请检查网络和代理' if $@;
    return if defined $inode && ((stat('.update/check.lock'))[1] // '') ne $inode;
    atomic_write('.update/check.json', encode_json($result));
}

# macOS 默认不区分大小写，不能用 .ENV 等变体绕过保护。
sub protected {
    my ($path) = @_;
    utf8::decode($path);
    return $path =~ m{\A(?:
        \.env(?:\.local)? | instances | proxy/(?:sing-box\.json|\.proxy-applied)
        | compose\.(?:override|custom|ports)\.yaml | \.settings-[^/]* | \.launcher-[^/]*
        | \.update | \.git | launcher/(?:goldcage\.ico|GoldCageApp\.vbs) | HANDOFF\.md | 作者版
        | tools/input-repro/snap[^/]*\.txt
    )(?:/|\z)}ix || $path =~ /(?:\.bak|\.log|\.tar\.gz|\.DS_Store|Thumbs\.db)\z/i;
}

# ZIP 没有 Git 的文件清单。项目目录之外的同名个人文件，只有此前由更新器安装过才可替换。
sub project_path {
    my ($path) = @_;
    utf8::decode($path);
    return $path =~ m{\A(?:desktop|docs|launcher|mac|proxy|tools|windows)/}
        || $path =~ m{\A(?:VERSION|\.env\.example|\.gitattributes|\.gitignore|LICENSE(?:-[A-Z-]+)?
            |README\.md|compose(?:\.dmi)?\.yaml|compose\.custom\.yaml\.example|启动器-Mac\.command|启动器-Windows\.bat)\z}x;
}

sub safe_path {
    my ($path) = @_;
    die $unsafe if $path =~ m{(?:\A|/)\.{0,2}(?:/|\z)|[\\\x00-\x1f]} || protected($path);
    # 也检查用户目录里原本就有的链接，防止把文件写到安装目录之外。
    for (my $p = $path; $p ne '.'; $p = dirname($p)) {
        die $unsafe if -l $p;
    }
}

sub unpack_release {
    my ($version) = @_;
    print "正在下载 v$version…\n";
    my ($fh, $tar) = tempfile('release-XXXXXXXX', DIR => '.update', UNLINK => 1);
    close $fh;
    download("$base/archive/refs/tags/v$version.tar.gz", $tar);
    print "正在校验更新包…\n";
    local $ENV{COPYFILE_DISABLE} = 1;
    # 从 Finder 启动时可能没有语言环境，tar 会把中文文件名显示为反斜线转义。
    local $ENV{LC_ALL} = 'en_US.UTF-8';
    # 解压前检查全部条目，拒绝绝对路径、上级目录、软硬链接和特殊设备。
    system('gzip', '-t', $tar) == 0 or die $bad_archive;
    my $names = capture('tar', '-tzf', $tar) // die $bad_archive;
    my $types = capture('tar', '-tvzf', $tar) // die $bad_archive;
    die $unsafe if $types =~ /^[^d-]/m;
    my %tops;
    for my $name (split /\n/, $names) {
        $name =~ s{/\z}{};
        die $unsafe if $name =~ m{(?:\A|/)\.{0,2}(?:/|\z)|[\\\x00-\x1f]};
        $tops{(split '/', $name)[0]} = 1;
    }
    die $bad_archive unless keys(%tops) == 1;
    my ($top) = keys %tops;
    my $dir = ".update/new/$top";
    die $unsafe if -l '.update/new';
    remove_tree('.update/new');
    mkdir('.update/new', 0700) or die $io_error;
    system('tar', '-xzf', $tar, '-C', '.update/new', '--no-same-owner', '--no-same-permissions') == 0
        or die "解压失败，请检查更新包和磁盘空间\n";
    die $bad_archive unless -d $dir && !-l $dir;
    my @files;
    find({ no_chdir => 1, wanted => sub {
        my $file = $File::Find::name;
        die $unsafe if -l $file;
        return if -d $file;
        die $unsafe unless -f $file && (stat($file))[3] == 1;
        my $path = substr($file, length($dir) + 1);
        return if protected($path);
        safe_path($path);
        push @files, $path;
    }}, $dir);
    for my $path (@required) {
        die $bad_archive unless -f "$dir/$path" && -s "$dir/$path";
    }
    die "更新包的版本号不匹配\n" unless (grep { $_ eq 'VERSION' } @files)
        && read_bytes("$dir/VERSION") =~ /\A\Q$version\E\n?\z/;
    return ($dir, sort @files);
}

# 先把旧文件和新增清单全部落盘，再开始替换。回滚时直接移回旧文件，磁盘写满也能恢复。
sub prepare_backup {
    my ($plan) = @_;
    atomic_write('.update/restart.sh', undef, 'mac/self-update.sh');
    atomic_write("$backup/plan.json", encode_json($plan));
    atomic_write("$backup/pending", "1\n");
    if ($plan->{mark}) {
        atomic_write($marker, "1\n");
    }
}

sub restore_files {
    my ($plan, $done) = @_;
    for my $path (@$done) {
        # 清单保存的是文件系统原始字节，JSON 解码后去掉字符标志，避免中文路径被再次编码。
        utf8::downgrade($path);
        safe_path($path);
        if ($plan->{added}{$path}) {
            unlink($path) or die $io_error if -e $path;
        } else {
            rename("$backup/files/$path", $path) or die $io_error;
        }
    }
    # 只删除本次新建且仍为空的目录。
    for my $dir (sort { length($b) <=> length($a) } keys %{$plan->{dirs}}) {
        utf8::downgrade($dir);
        safe_path($dir);
        rmdir $dir;
    }
}

sub apply_archive {
    my ($version) = @_;
    my ($dir, @all) = unpack_release($version);
    my @paths;
    my $plan = { added => {}, dirs => {}, paths => \@paths };
    my $previous = eval { decode_json(read_bytes("$backup/plan.json")) } || {};
    print "正在备份原文件…\n";
    remove_tree($backup);
    mkdir($backup, 0700) or die $io_error;
    for my $path (@all) {
        unless (project_path($path)) {
            next if -e $path && !$previous->{extra}{$path};
            $plan->{extra}{$path} = 1;
        }
        die $unsafe if -e $path && !-f $path;
        if (-f $path) {
            next if $path ne 'VERSION' && compare("$dir/$path", $path) == 0
                && ((stat("$dir/$path"))[2] & 0777) == ((stat($path))[2] & 0777);
            make_path(dirname("$backup/files/$path"));
            atomic_write("$backup/files/$path", undef, $path);
        } else {
            $plan->{added}{$path} = 1;
            for (my $p = dirname($path); !-d $p; $p = dirname($p)) {
                $plan->{dirs}{$p} = 1;
            }
        }
        $plan->{mark} = 1 if $path =~ m{^desktop/} && !-e $marker && !-l $marker;
        push @paths, $path unless $path eq 'VERSION';
    }
    push @paths, 'VERSION';
    my @done;
    eval {
        prepare_backup($plan);
        print "正在替换项目文件…\n";
        for my $path (@paths) {
            safe_path($path);
            make_path(dirname($path));
            atomic_write($path, undef, "$dir/$path");
            push @done, $path;
        }
    };
    if ($@) {
        print "替换失败，正在恢复原文件…\n";
        restore_files($plan, \@done);
        unlink $marker if $plan->{mark};
        unlink "$backup/pending";
        die $io_error;
    }
}

sub git {
    my $out = capture('git', '--no-optional-locks', @_);
    die "无法读取 Git 仓库，请检查 git 和项目目录\n" unless defined $out;
    chomp $out;
    return $out;
}

sub clean_tree {
    die "这个文件夹有本地改动，请先处理改动，再用 git pull 更新\n"
        if length git('status', '--porcelain', '--untracked-files=no');
}

sub fetch_tag {
    my ($version) = @_;
    local $ENV{GIT_TERMINAL_PROMPT} = 0;
    my $ok = try_routes(sub {
        my ($proxy) = @_;
        # fetch 会再启动网络子进程，超时要一起结束，避免下一次尝试与它争用 FETCH_HEAD。
        my $pid = fork();
        die "无法启动 git\n" unless defined $pid;
        if (!$pid) {
            POSIX::setpgid(0, 0);
            exec 'git', '-c', "http.proxy=$proxy", '-c', "remote.origin.proxy=$proxy",
                 '-c', 'http.sslVerify=true', '-c', 'http.lowSpeedLimit=1', '-c', 'http.lowSpeedTime=5',
                 'fetch', '--no-tags', '--no-recurse-submodules', 'origin', "refs/tags/v$version" or POSIX::_exit(1);
        }
        my $end = time() + 300;
        while (waitpid($pid, WNOHANG) == 0) {
            if (time() >= $end) {
                kill 'KILL', -$pid;
                waitpid($pid, 0);
                return 0;
            }
            sleep 0.1;
        }
        return $? == 0;
    });
    die "拉取版本失败，请检查网络、代理和磁盘空间\n" unless $ok;
    return git('rev-parse', '--verify', 'FETCH_HEAD^{commit}');
}

# 快进和恢复都先检查目标路径。即使用户文件被 .gitignore 忽略，也不允许覆盖。
sub git_paths {
    my ($from, $to) = @_;
    my @paths = split /\0/, git('diff', '--no-renames', '--name-only', '-z', $from, $to);
    for my $path (@paths) {
        safe_path($path);
        my $parent = dirname($path);
        $parent = dirname($parent) until -e $parent;
        die $io_error unless -d $parent && -w $parent;
    }
    for my $added (split /\0/, git('diff', '--no-renames', '--diff-filter=A', '--name-only', '-z', $from, $to)) {
        die "本地文件与更新冲突，请先移走同名文件\n" if -e $added;
    }
    return @paths;
}

sub apply_git {
    my ($version) = @_;
    clean_tree();
    my $old = git('rev-parse', 'HEAD');
    print "正在从 origin 拉取 v$version…\n";
    my $new = fetch_tag($version);
    die "本地提交与新版本已分叉，无法快进更新，请手动处理\n"
        if $old eq $new || system('git', 'merge-base', '--is-ancestor', $old, $new) != 0;
    die "更新包的版本号不匹配\n" unless git('show', "$new:VERSION") eq $version;
    my %sizes;
    for my $entry (split /\0/, git('ls-tree', '-rlz', $new)) {
        die $unsafe unless $entry =~ /\A100[0-7]{3} blob \w+\s+(\d+)\t(.+)\z/;
        $sizes{$2} = $1;
    }
    for my $path (@required) { die $bad_archive unless $sizes{$path}; }
    my $plan = { old => $old, new => $new };
    my $bytes = 0;
    for my $path (git_paths($old, $new)) {
        $bytes += $sizes{$path} // 0;
        $plan->{mark} = 1 if $path =~ m{^desktop/} && !-e $marker && !-l $marker;
    }
    my ($free) = (capture('df', '-Pk', '.') // '') =~ /^\S+\s+\d+\s+\d+\s+(\d+)/m;
    die $io_error if defined $free && $free * 1024 < $bytes + 1048576;
    clean_tree();
    die "本地提交已变化，请重新检查更新\n" if git('rev-parse', 'HEAD') ne $old;
    remove_tree($backup);
    mkdir($backup, 0700) or die $io_error;
    prepare_backup($plan);
    print "正在快进更新项目文件…\n";
    if (system('git', 'merge', '--ff-only', '--no-edit', '--no-overwrite-ignore', $new) != 0) {
        if (git('rev-parse', 'HEAD') eq $new) {
            rollback();
        } else {
            unlink $marker if $plan->{mark};
            unlink "$backup/pending";
        }
        die "无法快进更新，请检查本地改动、文件夹权限和磁盘空间\n";
    }
}

sub rollback {
    die "没有待恢复的更新\n" unless -f "$backup/pending";
    my $plan = decode_json(read_bytes("$backup/plan.json"));
    if ($plan->{old}) {
        # --keep 会拒绝覆盖用户在更新之后做的修改，不能用 --hard。
        clean_tree();
        die "本地提交已变化，请手动恢复\n" if git('rev-parse', 'HEAD') ne $plan->{new};
        git_paths($plan->{new}, $plan->{old});
        system('git', 'reset', '--keep', $plan->{old}) == 0 or die "无法安全恢复原提交\n";
    } else {
        restore_files($plan, $plan->{paths});
    }
    unlink $marker if $plan->{mark};
    unlink "$backup/pending" or die $io_error;
    print "已恢复原版本\n";
}

sub start_launcher {
    my ($port) = @_;
    my $pid = fork();
    return 0 unless defined $pid;
    if (!$pid) {
        $ENV{LAUNCHER_PORT} = $port;
        $ENV{GC_RESTART} = 1;
        open(STDIN, '<', '/dev/null');
        exec '/usr/bin/perl', 'launcher/server.pl' or POSIX::_exit(1);
    }
    my $end = time() + 20;
    while (time() < $end) {
        sleep 0.15;
        return 0 if waitpid($pid, WNOHANG) != 0;
        my $reply = capture('curl', '-q', '-fs', '--noproxy', '*', '-m', 1, "http://127.0.0.1:$port/api/ping");
        my $data = eval { decode_json($reply // '') };
        return 1 if ref($data) eq 'HASH' && $data->{ok} && ($data->{pid} // 0) == $pid;
    }
    kill 'KILL', $pid;
    waitpid($pid, 0);
    return 0;
}

sub restart {
    my ($old, $port) = @_;
    die "启动器参数有误\n" unless $old =~ /\A[0-9]+\z/ && $old > 1 && $port =~ /\A[0-9]+\z/;
    # 先让旧服务发完响应；再次核对状态文件，避免误停别的进程。
    sleep 0.25;
    die "启动器已变化\n" unless read_bytes('.launcher-state') eq "$old:$port\n";
    kill 'TERM', $old or die "无法停止旧启动器\n";
    sleep 0.2;
    if (start_launcher($port)) {
        unlink "$backup/pending";
        return;
    }
    my $error = '启动器重启失败，请重新打开启动器';
    if (-f "$backup/pending") {
        if (eval { rollback(); 1 }) {
            $error = '新版启动器未能启动，已自动恢复原版本';
            # 磁盘写满时也要先把原服务拉起来。
            eval { atomic_write('.update/restart-error', $error) };
            return if start_launcher($port);
            $error = '已恢复原版本，请重新打开启动器';
        } else {
            $error = '新版启动器未能启动，自动恢复失败，请检查备份';
        }
    }
    atomic_write('.update/restart-error', $error);
    die "$error\n";
}

my $action = shift // '';
eval {
    die $io_error if -l '.update' || (!-d '.update' && !mkdir('.update', 0700)) || !-w '.update';
    if ($action eq 'check') {
        check(@ARGV);
    } else {
        die $io_error if -l '.update/write.lock' || -l $backup;
        open(my $lock, '>>', '.update/write.lock') or die $io_error;
        flock($lock, LOCK_EX | LOCK_NB) or die "正在更新，请稍后再试\n";
        if ($action eq 'apply') {
            my ($version) = ($ARGV[0] // '') =~ /\Av?([0-9]+\.[0-9]+\.[0-9]+)\z/;
            die "版本号无效\n" unless $version;
            die $io_error unless -w '.';
            if (-e '.git') { apply_git($version); }
            else { apply_archive($version); }
            print "项目文件已更新，请重启启动器\n";
        } elsif ($action eq 'rollback') {
            rollback();
        } elsif ($action eq 'restart') {
            restart(@ARGV);
        } else {
            die "未知更新操作\n";
        }
    }
};
if ($@) {
    my $error = $@;
    print STDERR ($error =~ /[\x{4e00}-\x{9fff}]/ ? $error : $io_error);
    exit 1;
}
PERL
