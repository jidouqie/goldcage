#!/bin/bash
# GoldCage 金丝笼 · 作者 jidouqie（全网同名「吉豆茄」）· github.com/jidouqie/goldcage · 禁止去除署名，见 LICENSE-KEEP-ATTRIBUTION
# 只在临时项目里操作。发布站、启动器和 Git 仓库都在本机，不调用 Docker。
cd "$(dirname "$0")/.." || exit 1
exec python3 -B - <<'PY'
import contextlib
import fcntl
import http.client
import http.server
import io
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import tarfile
import tempfile
import threading
import time

source = Path.cwd()
check_url = '/api/update-check'
marker = '.launcher-image-stale'

def passed(title):
    print('通过  ' + title, flush=True)

def wait_for(fn, timeout=8):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        result = fn()
        if result:
            return result
        time.sleep(0.05)
    raise AssertionError('等待超时 ' + fn.__name__)

class Release(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path == base + '/releases/latest':
            self.send_response(302)
            self.send_header('Location', '/releases/tag/v2.0.0')
            self.end_headers()
        elif self.path == '/releases/latest':
            self.server.count += 1
            self.server.gate.wait(4)
            if self.server.target is None:
                self.send_error(503)
                return
            self.send_response(302)
            self.send_header('Location', self.server.target)
            self.end_headers()
        elif self.path == '/archive/refs/tags/' + self.server.target.split('/')[-1] + '.tar.gz':
            self.send_response(200)
            self.send_header('Content-Length', str(len(self.server.archive)))
            self.end_headers()
            self.wfile.write(self.server.archive)
        else:
            self.send_error(404)

def put(root, name, data, mode=0o644):
    path = root / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data if isinstance(data, bytes) else data.encode())
    path.chmod(mode)

def project(root, version):
    for name in ['mac/self-update.sh', 'launcher/server.pl']:
        put(root, name, (source / name).read_bytes(), 0o755)
    for name in ['compose.yaml', 'mac/lib-instance.sh', 'launcher/server.ps1', 'windows/goldcage.ps1',
                 'launcher/ui/index.html', 'desktop/Dockerfile', 'docs/文件 名.txt']:
        put(root, name, '原内容\n')
    put(root, 'VERSION', version + '\n')
    put(root, 'mac/rebuild.command', 'test ! -t 0 && test "$1" = work || exit 2\nsleep 0.6\ntest ! -e fail-rebuild\n', 0o755)

def package(root, extra=None):
    out = io.BytesIO()
    with tarfile.open(fileobj=out, mode='w:gz') as tar:
        tar.add(root, 'GoldCage-tag')
        if extra:
            tar.addfile(tarfile.TarInfo(extra))
    web.archive = out.getvalue()

def snapshot(root):
    return {str(p.relative_to(root)): (p.stat().st_mode & 0o777, p.read_bytes() if p.is_file() else None)
            for p in root.rglob('*') if p.relative_to(root).parts[0] not in
            ('.update', '.launcher-state', '.launcher-tasks', '.git')}

class Launcher:
    def __init__(self, root):
        self.root = root
        self.state = root / '.launcher-state'
        self.token = ''

    def api(self, path, body=None, auth=True):
        conn = http.client.HTTPConnection('127.0.0.1', self.port, timeout=3)
        try:
            headers = {'X-GoldCage-Token': self.token} if auth else {}
            conn.request('GET' if body is None else 'POST', path,
                         None if body is None else json.dumps(body).encode(), headers)
            response = conn.getresponse()
            assert response.status == (200 if auth else 403), (path, response.status)
            return json.loads(response.read())
        finally:
            conn.close()

    def connected(self):
        try:
            pid, port = map(int, self.state.read_text().split(':'))
            self.port = port
            return self.api('/api/ping')['pid'] == pid
        except (OSError, ValueError, http.client.HTTPException):
            return False

    def restart(self):
        old = self.api('/api/ping')['pid']
        port = self.port
        assert self.api('/api/restart-launcher', {}) == {'ok': True}
        def ready():
            return self.connected() and self.api('/api/ping')['pid'] != old and not (self.root / '.update/backup/pending').exists()
        wait_for(ready, 26)
        assert self.port == port
        assert self.state.read_text().strip() == str(self.api('/api/ping')['pid']) + ':' + str(port)
        assert (self.root / '.launcher-token').read_text().strip() == self.token

    def check(self, tag, available):
        web.target = '/releases/tag/' + tag if tag else '/releases'
        assert self.api(check_url + '?force=1')['checking']
        data = self.checked()
        latest = tag.lstrip('v') if tag and 'rc' not in tag else None
        assert data['latest'] == latest and data['available'] is available, data
        assert data['release_url'] == (base + '/releases/tag/v' + latest if latest else ''), data
        assert data['ok'] and data['error'] == '', data
        return data

    def checked(self):
        def poll():
            result = self.api(check_url)
            return result if not result['checking'] else None
        return wait_for(poll)

    def task(self, start, success=True):
        assert start['ok'] and start['task_id'], start
        def poll():
            status = self.api('/api/task?id=' + start['task_id'])
            return status if not status['running'] else None
        result = wait_for(poll, 15)
        assert result['ok'] and (result['exit_code'] == 0) is success, result
        return result['log']

    def update(self, version, success=True):
        return self.task(self.api('/api/update', {'version':version}), success)

@contextlib.contextmanager
def launch(root):
    app = Launcher(root)
    log = tmp / 'launcher.log'
    with log.open('wb') as output:
        proc = subprocess.Popen(['/usr/bin/perl', 'launcher/server.pl'], cwd=root, env=env,
                                stdin=subprocess.DEVNULL, stdout=output, stderr=output)
    try:
        wait_for(app.connected)
        app.token = (root / '.launcher-token').read_text().strip()
        yield app
    except Exception:
        print(log.read_text())
        raise
    finally:
        web.gate.set()
        if app.connected():
            pid = app.api('/api/ping')['pid']
            with contextlib.suppress(ProcessLookupError):
                os.kill(pid, signal.SIGTERM)
        if proc.poll() is None:
            proc.terminate()
        proc.wait(timeout=3)

def proxy_tests():
    # 同一个本地 HTTP 服务，直连返回错误，作为 HTTP 代理时返回有效跳转。
    root = tmp / '检查 代理'
    project(root, '1.0.0')
    web.target = None
    put(root, 'bin/scutil', '#!/bin/bash\nexit 0\n', 0o755)
    def check():
        subprocess.run(['/bin/bash', 'mac/self-update.sh', 'check'], cwd=root,
                       env=dict(env, PATH=str(root / 'bin') + ':' + env['PATH']),
                       capture_output=True, check=True)
        return json.loads((root / '.update/check.json').read_bytes())
    put(root, '.env', 'PROXY_MODE=node\nPROXY_PORT=%d\n' % web.server_port)
    result = check()
    assert result['error'] and result['latest'] is None
    passed('检查失败写入错误，忽略非端口模式')
    put(root, 'instances/work/.env', 'PROXY_MODE=\nPROXY_PORT=127.0.0.1:%d\n' % web.server_port)
    assert check()['latest'] == '2.0.0'
    passed('直连失败后尝试实例代理')
    put(root, 'bin/scutil', '#!/bin/bash\necho "  HTTPEnable : 1\n  HTTPProxy : 127.0.0.1\n  HTTPPort : %d"\n' % web.server_port, 0o755)
    (root / 'instances/work/.env').unlink()
    assert check()['latest'] == '2.0.0'
    passed('直连失败后尝试系统代理')

def archive_tests():
    root, release = tmp / '下载 副本', tmp / '发布 包'
    project(root, '1.9.0')
    project(release, '1.10.0')
    protected = ['.env', '.env.local', 'instances/work/.env', 'instances/work/个人文件', 'proxy/sing-box.json',
                 'proxy/.proxy-applied', 'compose.override.yaml', 'compose.ports.yaml', 'compose.custom.yaml',
                 '.settings-pending', '.launcher-token']
    for name in protected:
        put(root, name, 'a'*32 + '\n' if name == '.launcher-token' else '个人配置\r\n', 0o600)
    for name in protected + ['instances/new/.env', '.launcher-state', '.update/禁止', '.git/config', '.ENV']:
        put(release, name, '不能覆盖')
    put(root, '个人笔记', '保留')
    put(release, '个人笔记', '不能覆盖')
    put(release, '其他 资源/发行说明.md', '第一版')
    (root / 'compose.yaml').chmod(0o640)
    put(root, 'docs/旧文件', '保留')
    put(release, 'docs/文件 名.txt', '新内容')
    put(release, 'mac/新增.command', '#!/bin/bash\n', 0o755)
    put(release, 'compose.yaml', 'name: new\n')
    put(release, 'desktop/Dockerfile', 'FROM scratch\n')
    with launch(root) as app:
        for url, body in [(check_url,None), ('/api/update', {}), ('/api/restart-launcher',{}), ('/api/action',{'action':'rebuild'})]:
            assert not app.api(url, body, auth=False)['ok']
        passed('所有新增接口都校验令牌')
        web.target = '/releases/tag/v1.10.0'
        web.gate.clear()
        before = time.monotonic()
        for i in range(3):
            assert app.api(check_url + '?force=1')['checking']
        assert time.monotonic() - before < 1 and app.api('/api/ping')['ok']
        web.gate.set()
        result = app.checked()
        assert web.count == 1 and result['current'] == '1.9.0' and result['available'], (web.count, result)
        passed('后台检查立即返回，强制请求不重复启动，1.10.0 高于 1.9.0')
        assert not app.api(check_url)['checking']
        os.utime(root / '.update/check.json', (1, 1))
        with (root / '.update/check.lock').open('a') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            os.utime(lock.fileno(), (1, 1))
            assert app.api(check_url)['checking']
            assert app.checked()['available'] and web.count == 2
        passed('有效缓存不重复请求，过期缓存和超时锁会重新检查')
        for tag, title in [('v1.9.0','相同版本'), ('v1.8.9','旧版本'), (None,'尚未发布'), ('v1.10.0-rc1','非正式标签')]:
            app.check(tag, False)
            passed(title)
        (root / 'VERSION').unlink()
        assert app.check('v1.10.0', True)['current'] == '0.0.0'
        put(root, 'VERSION', '1.9.0\n')
        for version in ['1.11.0', '1.10.0\n', '../', '1.10', None]:
            assert not app.api('/api/update', {'version':version})['ok']
        passed('缺少 VERSION 使用 0.0.0，拒绝无效和未缓存的版本')
        saved = snapshot(root)
        if os.geteuid() != 0:
            root.chmod(0o555)
            try:
                assert app.api(check_url)['blocked'] and not app.api('/api/update', {'version':'1.10.0'})['ok']
                assert snapshot(root) == saved
            finally:
                root.chmod(0o755)
            passed('只读文件夹拒绝更新')
        put(release, 'VERSION', '1.10.1\n')
        package(release)
        log = app.update('1.10.0', False)
        assert '版本' in log, log
        assert snapshot(root) == saved
        passed('包内版本错误，原文件不变')
        put(release, 'VERSION', '1.10.0\n')
        web.archive = b'not a gzip'
        app.update('1.10.0', False)
        assert snapshot(root) == saved
        passed('损坏压缩包被拒绝')
        (release / 'launcher/server.ps1').write_bytes(b'')
        package(release)
        app.update('1.10.0', False)
        assert snapshot(root) == saved
        put(release, 'launcher/server.ps1', '原内容\n')
        passed('必需文件为空时拒绝更新')
        for extra in ['another/file', 'GoldCage-tag/../../escape']:
            package(release, extra)
            app.update('1.10.0', False)
            assert snapshot(root) == saved
        (release / 'link').symlink_to('compose.yaml')
        package(release)
        app.update('1.10.0', False)
        (release / 'link').unlink()
        assert snapshot(root) == saved
        passed('拒绝多顶层目录、越界路径和符号链接')
        put(root, 'zblock', '原文件')
        put(release, 'zblock/file.txt', '写到这里才会失败')
        failed_before = snapshot(root)
        package(release)
        log = app.update('1.10.0', False)
        assert '正在恢复' in log and snapshot(root) == failed_before, log
        (root / 'zblock').unlink()
        shutil.rmtree(release / 'zblock')
        passed('替换中途失败，恢复内容、权限、目录和镜像标记')
        package(release)
        (root / '.launcher-tasks/crash.log').touch()
        assert not app.api('/api/task?id=crash')['running']
        app.update('1.10.0')
        data = app.api(check_url)
        assert not data['available'] and data['current'] == '1.10.0' and data['image_stale'], data
        assert not app.api('/api/update', {'version':'1.10.0'})['ok']
        now = snapshot(root)
        for path in protected + ['个人笔记','docs/旧文件']:
            assert now[path] == saved[path], path
        assert not (root / '.git').exists() and not (root / 'instances/new').exists() and not (root / '.update/禁止').exists()
        assert now['mac/新增.command'][0] == 0o755 and now['docs/文件 名.txt'][1] == '新内容'.encode()
        assert (root / 'compose.yaml').read_text() == 'name: new\n'
        passed('崩溃日志不阻塞，更新保护配置、令牌和用户文件，保留执行权限，桌面变动提示重建')
        app.restart()
        assert app.api(check_url)['image_stale']
        passed('重启沿用原端口和令牌，进程号改变')
        assert not app.api('/api/action', {'action':'rebuild','instance':'ext:other'})['ok']
        put(root, 'fail-rebuild', '1')
        rebuild = {'action':'rebuild','instance':'work'}
        app.task(app.api('/api/action', rebuild), False)
        assert (root / marker).is_file()
        (root / 'fail-rebuild').unlink()
        app.check('v1.11.0', True)
        start = app.api('/api/action', rebuild)
        assert not app.api('/api/update', {'version':'1.11.0'})['ok']
        app.task(start)
        assert not (root / marker).exists()
        passed('模拟重建拒绝外部环境，运行中阻止更新，仅成功后清除标记')
        put(release, 'VERSION', '1.11.0\n')
        put(release, '其他 资源/发行说明.md', '第二版')
        package(release)
        app.update('1.11.0')
        assert not (root / marker).exists()
        assert (root / '其他 资源/发行说明.md').read_text() == '第二版'
        assert (root / '个人笔记').read_text() == '保留'
        app.restart()
        passed('桌面文件未变化时不提示重建')
        saved = snapshot(root)
        put(release, 'VERSION', '1.12.0\n')
        put(release, 'launcher/server.pl', 'exit 7;\n')
        put(release, 'mac/self-update.sh', 'exit 8\n')
        put(release, 'desktop/Dockerfile', 'bad\n')
        put(release, 'mac/新增 目录/新 脚本', 'added')
        put(release, 'docs/文件 名.txt', 'changed', 0o755)
        package(release)
        app.check('v1.12.0', True)
        app.update('1.12.0')
        app.restart()
        data = app.api(check_url)
        assert data['current'] == '1.11.0' and '恢复' in data['error'], data
        now = snapshot(root)
        assert now == saved, [p for p in saved.keys() | now.keys() if saved.get(p) != now.get(p)]
        passed('新启动器和更新脚本损坏，自动回滚后原服务可用并报告错误')

def git_tests():
    origin, clone = tmp / '上游 仓库', tmp / '用户 克隆'
    def git(directory, *args):
        return subprocess.check_output(['git', *args], env=env, cwd=directory, text=True).strip()
    def revision(directory, *parents):
        # 只在临时测试仓库构造提交对象，不操作工作区的 Git 历史。
        git(directory, 'add', 'VERSION', 'compose.yaml', 'launcher', 'mac', 'desktop', 'windows', 'docs')
        tree = git(directory, 'write-tree')
        oid = git(directory, 'commit-tree', tree, *parents, '-m', 'fixture')
        git(directory, 'update-ref', 'HEAD', oid)
        return oid
    project(origin, '1.0.0')
    git(origin, 'init', '-q')
    old = revision(origin)
    git(tmp, 'clone', '-q', '--no-hardlinks', str(origin), str(clone))
    put(origin, 'VERSION', '1.1.0\n')
    put(origin, 'desktop/Dockerfile', 'FROM scratch\n')
    put(origin, 'docs/追加.txt', '新文件')
    new = revision(origin, '-p', old)
    git(origin, 'tag', 'v1.1.0', new)
    put(clone, '.env', '不动\n')
    with launch(clone) as app:
        put(clone, 'compose.yaml', '本地修改\n')
        data = app.check('v1.1.0', True)
        assert data['blocked'] == '这个文件夹有本地改动，请先处理改动，再用 git pull 更新', data
        assert not app.api('/api/update', {'version':'1.1.0'})['ok']
        passed('Git 有跟踪文件改动时拒绝更新')
        put(clone, 'compose.yaml', '原内容\n')
        assert not app.api(check_url)['blocked']
        put(clone, '.git/info/exclude', 'docs/追加.txt\n')
        put(clone, 'docs/追加.txt', '本机文件')
        assert '冲突' in app.update('1.1.0', False)
        assert (clone / 'docs/追加.txt').read_text() == '本机文件' and git(clone, 'rev-parse', 'HEAD') == old
        (clone / 'docs/追加.txt').unlink()
        passed('Git 快进不会覆盖被忽略的本机文件')
        app.update('1.1.0')
        assert git(clone, 'rev-parse', 'HEAD') == new and (clone / marker).exists()
        assert (clone / '.env').read_text() == '不动\n'
        passed('干净克隆从本地 origin 拉取指定标签并快进')
        put(clone, 'compose.yaml', '保存我的工作\n')
        def rollback():
            return subprocess.run(['/bin/bash', 'mac/self-update.sh', 'rollback'], cwd=clone, env=env,
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        assert rollback().returncode != 0 and (clone / 'compose.yaml').read_text() == '保存我的工作\n'
        put(clone, 'compose.yaml', '原内容\n')
        result = rollback()
        assert result.returncode == 0 and git(clone, 'rev-parse', 'HEAD') == old and not (clone / marker).exists(), result
        passed('Git 回滚保护更新后的本地工作，干净时安全恢复旧提交')
        put(origin, 'VERSION', '1.2.0\n')
        put(origin, 'launcher/server.pl', 'sleep 60;\n')
        stuck = revision(origin, '-p', new)
        git(origin, 'tag', 'v1.2.0', stuck)
        app.check('v1.2.0', True)
        app.update('1.2.0')
        start = time.monotonic()
        app.restart()
        assert time.monotonic() - start >= 20
        assert git(clone, 'rev-parse', 'HEAD') == old and not (clone / marker).exists()
        assert '恢复' in app.api(check_url)['error']
        passed('Git 新服务无响应，等满 20 秒后自动恢复原提交和原服务')
        app.check('v1.1.0', True)
        put(clone, 'compose.yaml', '分叉\n')
        local = revision(clone, '-p', old)
        assert '快进' in app.update('1.1.0', False) and git(clone, 'rev-parse', 'HEAD') == local
        passed('Git 已分叉时拒绝快进')

signal.signal(signal.SIGTERM, lambda *_: exit(1))
with tempfile.TemporaryDirectory(prefix='.更新 测试-', dir=source) as folder:
    tmp = Path(folder)
    with http.server.ThreadingHTTPServer(('127.0.0.1', 0), Release) as web:
        web.gate, web.count = threading.Event(), 0
        web.gate.set()
        base = 'http://127.0.0.1:' + str(web.server_port)
        env = dict(PATH='/usr/bin:/bin:/usr/sbin:/sbin', HOME=str(tmp), TMPDIR=str(tmp), GC_UPDATE_BASE=base,
                   LAUNCHER_PORT='0', GIT_CONFIG_NOSYSTEM='1', GIT_AUTHOR_NAME='Test', GIT_COMMITTER_NAME='Test',
                   GIT_AUTHOR_EMAIL='test@example.invalid', GIT_COMMITTER_EMAIL='test@example.invalid')
        thread = threading.Thread(target=web.serve_forever, daemon=True)
        thread.start()
        try:
            archive_tests()
            git_tests()
            proxy_tests()
        finally:
            web.shutdown()
            thread.join()
PY
