# GoldCage 金丝笼 · 作者 jidouqie（全网同名「吉豆茄」）· github.com/jidouqie/goldcage · 禁止去除署名，见 LICENSE-KEEP-ATTRIBUTION
# 启动器只加载本地查询和调度函数。联网、替换和重启分别在独立进程里执行，不依赖 Docker。
param(
    [ValidateSet('check','apply','rollback','restart')][string]$Action,
    [string]$Version,
    [string]$CheckId,
    [int]$OldPid,
    [long]$OldStart,
    [int]$RestartPort
)

# 重启助手从 .update 运行，和 windows 目录同级，始终使用更新前的回滚代码。
$UpdateRoot = [IO.Path]::GetDirectoryName($PSScriptRoot)
$UpdateDir = Join-Path $UpdateRoot '.update'
$UpdateManaged = Join-Path $UpdateDir 'managed.txt'
$UpdateScript = $PSCommandPath
$UpdateBase = 'https://github.com/jidouqie/goldcage'
if ($env:GC_UPDATE_BASE) { $UpdateBase = $env:GC_UPDATE_BASE.TrimEnd('/') }
$UpdateCache = Join-Path $UpdateDir 'check.json'
$UpdateLock = Join-Path $UpdateDir 'check.lock'
$UpdateBackup = Join-Path $UpdateDir 'backup'
$UpdatePending = Join-Path $UpdateDir 'pending'
$UpdateError = Join-Path $UpdateDir 'restart-error.txt'
$ImageMarker = Join-Path $UpdateRoot '.launcher-image-stale'
$UpdateRequired = @('compose.yaml','launcher/server.pl','launcher/server.ps1','launcher/ui/index.html','mac/lib-instance.sh','windows/goldcage.ps1')
$UpdateIoError = '无法写入更新文件，请检查目录权限和磁盘空间，关闭占用文件的程序后重试'
$UpdateDirty = '这个文件夹有本地改动，请先处理改动，再用 git pull 更新'

function ConvertTo-UpdateVersion($Value) {
    if ($Value -is [string] -and $Value -cmatch '\Av?([0-9]+\.[0-9]+\.[0-9]+)\z') { return $Matches[1] }
    return ''
}

function Get-InstalledVersion {
    $path = Join-Path $UpdateRoot 'VERSION'
    if ([IO.File]::Exists($path)) {
        $v = ConvertTo-UpdateVersion ([IO.File]::ReadAllText($path).TrimEnd([char[]]"`r`n"))
        if ($v) { return $v }
    }
    return '0.0.0'
}

function Test-NewerVersion([string]$Latest, [string]$Current) {
    if (-not $Latest) { return $false }
    $a = $Latest.Split('.'); $b = $Current.Split('.')
    # 先比位数再比数字字符，避免整数溢出，也能正确判断 1.10 > 1.9。
    for ($i = 0; $i -lt 3; $i++) {
        $x = $a[$i].TrimStart('0'); $y = $b[$i].TrimStart('0')
        if ($x.Length -ne $y.Length) { return ($x.Length -gt $y.Length) }
        $cmp = [string]::CompareOrdinal($x, $y)
        if ($cmp -ne 0) { return ($cmp -gt 0) }
    }
    return $false
}

function Start-HiddenPowerShell([string]$ScriptPath, [string]$Arguments = '') {
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = Join-Path $PSHOME 'powershell.exe'
    $psi.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $ScriptPath + '" ' + $Arguments
    $psi.WorkingDirectory = $UpdateRoot
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    return [Diagnostics.Process]::Start($psi)
}

function Invoke-FileRetry([scriptblock]$Operation) {
    # 杀毒软件和正在退出的脚本可能短暂持有文件，不能先删目标再复制。
    for ($i = 0; ; $i++) {
        try { & $Operation; return }
        catch {
            if ($i -ge 15) { throw }
            Start-Sleep -Milliseconds 200
        }
    }
}

function Move-UpdateFile([string]$Source, [string]$Target, [bool]$Replace) {
    Invoke-FileRetry {
        if ($Replace) { [IO.File]::Replace($Source, $Target, [System.Management.Automation.Language.NullString]::Value) }
        else { [IO.File]::Move($Source, $Target) }
    }
}

function Write-UpdateText([string]$Path, [string]$Text) {
    $temp = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        [IO.File]::WriteAllText($temp, $Text)
        Move-UpdateFile $temp $Path ([IO.File]::Exists($Path))
    } finally { [IO.File]::Delete($temp) }
}

function Assert-NoLink([string]$Path) {
    try { $attrs = [IO.File]::GetAttributes($Path) }
    catch [IO.FileNotFoundException] { return }
    catch [IO.DirectoryNotFoundException] { return }
    if ($attrs -band [IO.FileAttributes]::ReparsePoint) { throw '更新路径中有链接，已停止更新' }
}

function Initialize-UpdateDir {
    Assert-NoLink $UpdateDir
    [void][IO.Directory]::CreateDirectory($UpdateDir)
}

function Get-UpdateProxies {
    # 首先绕过所有代理，再用系统代理，最后尝试各环境实际填写的端口。
    'direct'
    'system'
    $files = @(Join-Path $UpdateRoot '.env')
    $instances = Join-Path $UpdateRoot 'instances'
    if ([IO.Directory]::Exists($instances)) {
        foreach ($dir in (Get-ChildItem -LiteralPath $instances -Directory -ErrorAction SilentlyContinue)) {
            $files += Join-Path $dir.FullName '.env'
        }
    }
    $seen = @{}
    $quotes = [char[]]@('"',"'")
    foreach ($file in $files) {
        if (-not [IO.File]::Exists($file)) { continue }
        $mode = ''; $address = ''
        try {
            foreach ($line in [IO.File]::ReadAllLines($file)) {
                if ($line -match '^\s*PROXY_MODE\s*=\s*(.*)$') { $mode = $Matches[1].Trim().Trim($quotes) }
                if ($line -match '^\s*PROXY_PORT\s*=\s*(.*)$') { $address = $Matches[1].Trim().Trim($quotes) }
            }
        } catch { continue }
        if ($mode -and $mode -ne 'port') { continue }
        if ($address -match '\A(?:(\[[0-9a-f:]+\]|[a-z0-9_.-]+):)?([0-9]{1,5})\z') {
            $h = $Matches[1]; $p = [int]$Matches[2]
            if (-not $h -or $h -eq 'host.docker.internal') { $h = '127.0.0.1' }
            $url = "http://$($h):$p"
            if ($p -gt 0 -and $p -le 65535 -and -not $seen[$url]) { $seen[$url] = $true; $url }
        }
    }
}

function Invoke-ReleaseRequest([string]$Url, [string]$Destination = '') {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $total = [Diagnostics.Stopwatch]::StartNew()
    foreach ($proxy in (Get-UpdateProxies)) {
        $req = $null; $res = $null; $out = $null
        $clock = [Diagnostics.Stopwatch]::StartNew()
        try {
            $req = [Net.HttpWebRequest]::Create($Url)
            $req.UserAgent = 'GoldCage-Launcher'
            $req.AllowAutoRedirect = [bool]$Destination
            $req.Timeout = if ($Destination) { 300000 } else { 10000 }
            $req.ReadWriteTimeout = $req.Timeout
            $req.KeepAlive = $false
            if ($proxy -eq 'direct') { $req.Proxy = $null }
            elseif ($proxy -eq 'system') { $req.Proxy = [Net.WebRequest]::GetSystemWebProxy() }
            else { $req.Proxy = [Net.WebProxy]::new($proxy) }

            # 异步请求不遵守 HttpWebRequest.Timeout，要分别限制连接和整次传输。
            $response = $req.GetResponseAsync()
            # GitHub 要现场打包，经过代理时更慢，下载多等一会儿。
            if (-not $response.Wait($(if ($Destination) { 20000 } else { 5000 }))) { throw '连接超时' }
            $res = $response.Result
            if (-not $Destination) {
                $location = [string]$res.Headers['Location']
                if ([int]$res.StatusCode -ge 300 -and [int]$res.StatusCode -lt 400 -and
                    $location -cmatch '/releases/tag/(v?[0-9]+\.[0-9]+\.[0-9]+)\z') {
                    return (ConvertTo-UpdateVersion $Matches[1])
                }
                return ''
            }
            if ([int]$res.StatusCode -ne 200 -or ($Url -like 'https:*' -and $res.ResponseUri.Scheme -ne 'https')) { throw '下载失败' }
            $out = [IO.File]::Open($Destination, 'CreateNew', 'Write', 'None')
            $copy = $res.GetResponseStream().CopyToAsync($out)
            $left = 300000 - [int]$clock.ElapsedMilliseconds
            if ($left -le 0 -or -not $copy.Wait($left)) { throw '下载超时' }
            if ($res.ContentLength -ge 0 -and $out.Length -ne $res.ContentLength) { throw '下载不完整' }
            return
        } catch {
            if ($null -ne $req) { $req.Abort() }
            if ($null -ne $out) { $out.Dispose(); [IO.File]::Delete($Destination) }
            if (-not $Destination -and $total.ElapsedMilliseconds -ge 50000) { break }
        } finally {
            if ($null -ne $out) { $out.Dispose() }
            if ($null -ne $res) { $res.Dispose() }
        }
    }
    if ($Destination) { throw '下载更新失败，请检查网络、代理和磁盘空间' }
    throw '检查更新失败，请检查网络或代理'
}

function Read-UpdateCache {
    try {
        $data = [IO.File]::ReadAllText($UpdateCache) | ConvertFrom-Json -ErrorAction Stop
        if ($data.base -ceq $UpdateBase) { return $data }
    } catch { }
    return $null
}

function Test-UpdateChecking {
    return ([IO.File]::Exists($UpdateLock) -and ([DateTime]::UtcNow - [IO.File]::GetLastWriteTimeUtc($UpdateLock)).TotalSeconds -lt 60)
}

function New-CheckId {
    if (Test-UpdateChecking) { return '' }
    if ([IO.File]::Exists($UpdateLock)) { [IO.File]::Delete($UpdateLock) }
    $id = [guid]::NewGuid().ToString('N')
    $file = [IO.File]::Open($UpdateLock, 'CreateNew', 'Write', 'None')
    try { $file.Write([Text.Encoding]::ASCII.GetBytes($id), 0, $id.Length) } finally { $file.Dispose() }
    return $id
}

function Invoke-UpdateCheck([string]$Id) {
    Initialize-UpdateDir
    if (-not $Id) { $Id = New-CheckId }
    if (-not $Id -or [IO.File]::ReadAllText($UpdateLock) -ne $Id) { return }
    try {
        $result = @{ base = $UpdateBase; latest = $null; error = '' }
        try {
            $latest = Invoke-ReleaseRequest "$UpdateBase/releases/latest"
            if ($latest) { $result.latest = $latest }
        } catch { $result.error = '检查更新失败，请检查网络或代理' }
        # 超时后可能已有新进程接手，旧结果不能覆盖新缓存。
        if ([IO.File]::ReadAllText($UpdateLock) -eq $Id) {
            Write-UpdateText $UpdateCache ($result | ConvertTo-Json -Compress)
        }
    } finally {
        if ([IO.File]::Exists($UpdateLock) -and [IO.File]::ReadAllText($UpdateLock) -eq $Id) { [IO.File]::Delete($UpdateLock) }
    }
}

function Get-UpdateStatus([bool]$Force) {
    $ErrorActionPreference = 'Stop'
    try { $current = Get-InstalledVersion } catch { $current = '0.0.0' }
    $cache = Read-UpdateCache
    $result = @{
        ok = $true; checking = $false; current = $current; latest = $null; available = $false
        release_url = ''; blocked = ''; image_stale = [IO.File]::Exists($ImageMarker); error = [string]$cache.error
    }
    $latest = ConvertTo-UpdateVersion $cache.latest
    if ($latest) {
        $result.latest = $latest
        $result.available = Test-NewerVersion $latest $current
        $result.release_url = "$UpdateBase/releases/tag/v$latest"
    }
    try {
        Initialize-UpdateDir
        $result.checking = Test-UpdateChecking
        if (-not $result.checking -and ($Force -or $null -eq $cache -or
            ([DateTime]::UtcNow - [IO.File]::GetLastWriteTimeUtc($UpdateCache)).TotalHours -ge 6)) {
            $id = New-CheckId
            if ($id) {
                try { (Start-HiddenPowerShell $UpdateScript "-Action check -CheckId $id").Dispose() }
                catch { [IO.File]::Delete($UpdateLock); throw }
            }
            $result.checking = $true
        }
        if ([IO.File]::Exists($UpdateError)) {
            $result.error = [IO.File]::ReadAllText($UpdateError)
            [IO.File]::Delete($UpdateError)
        }
        $result.blocked = Get-UpdateBlocked
    } catch { $result.blocked = $UpdateIoError; $result.error = $UpdateIoError }
    return $result
}

function Get-UpdateRefusal($Requested) {
    $ErrorActionPreference = 'Stop'
    $v = ConvertTo-UpdateVersion $Requested
    if (-not $v) { return '版本号格式不正确' }
    $cache = Read-UpdateCache
    if ($v -cne (ConvertTo-UpdateVersion $cache.latest)) { return '请先检查更新，再选择最新版本' }
    if (-not (Test-NewerVersion $v (Get-InstalledVersion))) { return '当前已是最新版本' }
    return (Get-UpdateBlocked)
}

function Test-ProtectedFile([string]$Name) {
    return ($Name -match '(^|/)(\.env(\.local)?|instances|\.update|\.git|\.settings-[^/]*|\.launcher-[^/]*|compose\.(override|custom|ports)\.yaml)(/|$)' -or
        $Name -match '^(proxy/(sing-box\.json|\.proxy-applied)|launcher/(goldcage\.ico|GoldCageApp\.vbs))(/|$)')
}

function Assert-UpdateName([string]$Name) {
    # 只接受 ZIP 和 git 的相对路径。Windows 还会解析盘符、数据流、短文件名和尾部空格。
    foreach ($part in $Name.Split('/')) {
        if (-not $part -or $part -match '[\\:"<>|?*\x00-\x1f]|[. ]$|~[0-9]|^(CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9])(\.|$)') {
            throw '更新包包含不安全的路径'
        }
    }
}

function Get-UpdatePath([string]$Name, [string]$Base = $UpdateRoot) {
    Assert-UpdateName $Name
    if (Test-ProtectedFile $Name) { throw '更新不能覆盖本机配置' }
    $path = $Base
    foreach ($part in $Name.Split('/')) {
        $path = [IO.Path]::Combine($path, $part)
        Assert-NoLink $path
    }
    return $path
}

function Remove-UpdateTree([string]$Path) {
    # 不让旧暂存区里的目录联接把清理操作引到安装目录之外。
    Assert-NoLink $Path
    if (-not [IO.Directory]::Exists($Path)) { return }
    foreach ($dir in [IO.Directory]::GetDirectories($Path)) { Remove-UpdateTree $dir }
    foreach ($file in [IO.Directory]::GetFiles($Path)) {
        Assert-NoLink $file
        [IO.File]::Delete($file)
    }
    [IO.Directory]::Delete($Path)
}

function Expand-UpdateZip([string]$Archive, [string]$Stage, [string]$Requested) {
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead($Archive)
    try {
        $top = ''; $files = @{}; $seen = @{}
        foreach ($entry in $zip.Entries) {
            # 部分 .NET Framework 版本没有公开 ExternalAttributes，但保留了中央目录里的原始属性。
            $attrs = $entry.ExternalAttributes
            if ($null -eq $attrs) {
                $field = $entry.GetType().GetField('_externalFileAttr', [Reflection.BindingFlags]'Instance,NonPublic')
                if ($null -eq $field) { throw '无法确认更新包中是否有链接' }
                $attrs = $field.GetValue($entry)
            }
            if ((($attrs -shr 16) -band 0xf000) -eq 0xa000 -or ($attrs -band 0x400)) { throw '更新包中不能有链接' }
            $name = $entry.FullName
            $isDir = $name.EndsWith('/')
            if ($isDir) { $name = $name.Substring(0, $name.Length - 1) }
            Assert-UpdateName $name
            $pair = @($name -split '/', 2)
            if (-not $top) { $top = $pair[0] }
            if ($top -cne $pair[0] -or ($pair.Count -eq 1 -and -not $isDir)) { throw '更新包只能有一个顶层目录' }
            if ($seen.ContainsKey($name)) { throw '更新包中有重名文件' }
            $seen[$name] = $true
            if ($isDir -or (Test-ProtectedFile $pair[1])) { continue }
            $files[$pair[1]] = $entry
        }
        foreach ($name in ($UpdateRequired + 'VERSION')) {
            if (-not $files.ContainsKey($name) -or $files[$name].Length -eq 0) { throw "更新包缺少文件：$name" }
        }
        foreach ($name in $files.Keys) {
            $path = Get-UpdatePath $name $Stage
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
            [IO.Compression.ZipFileExtensions]::ExtractToFile($files[$name], $path)
        }
        $actual = [IO.File]::ReadAllText((Join-Path $Stage 'VERSION')).TrimEnd([char[]]"`r`n")
        if ($actual -cne $Requested) { throw '更新包的版本号不匹配' }
        return $files.Keys
    } finally { $zip.Dispose() }
}

function Get-UpdateHash([string]$Path) {
    $stream = Invoke-FileRetry { [IO.File]::OpenRead($Path) }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return [Convert]::ToBase64String($sha.ComputeHash($stream)) }
    finally { $stream.Dispose(); $sha.Dispose() }
}

function Get-ManagedFiles {
    # 上次更新实际装过的文件。旧 ZIP 没有这份记录，靠 Test-ProjectFile 判断。
    $managed = @{}
    if ([IO.File]::Exists($UpdateManaged)) {
        foreach ($name in [IO.File]::ReadAllLines($UpdateManaged)) { $managed[$name] = $true }
    }
    return $managed
}

function Test-ProjectFile([string]$Name) {
    # 与 mac/self-update.sh 的 project_path 一致：项目目录里的文件都可替换；
    # 根目录只认随项目发布的文件，用户自己放的同名文件不能覆盖。
    return ($Name -match '^(desktop|docs|launcher|mac|proxy|tools|windows)/' -or
        $Name -cmatch '^(VERSION|\.env\.example|\.gitattributes|\.gitignore|LICENSE(-[A-Z-]+)?|README\.md|compose(\.dmi)?\.yaml|compose\.custom\.yaml\.example|启动器-Mac\.command|启动器-Windows\.bat)$')
}

function Save-UpdatePlan($Plan) {
    Write-UpdateText (Join-Path $UpdateBackup 'plan.json') ($Plan | ConvertTo-Json -Depth 5 -Compress)
}

function Set-UpdatePending([string]$Requested) {
    # 用户手动关闭并重新打开后，旧的待重启记录不能让无关的重启退回更早版本。
    Write-UpdateText $UpdatePending "$($OldPid):$($OldStart):$Requested"
}

function Set-UpdateMarker($Plan) {
    if ($Plan.marker) {
        Assert-NoLink $ImageMarker
        [IO.File]::Open($ImageMarker, 'CreateNew', 'Write', 'None').Dispose()
    }
}

function Undo-FileUpdate($Plan) {
    $failed = $false
    # 只撤销确实换过的文件。某一项被占用时仍要尽量恢复其余文件。
    $items = @($Plan.files)
    for ($n = $items.Count - 1; $n -ge 0; $n--) {
        $item = $items[$n]
        try {
            $target = Get-UpdatePath $item.name
            $exists = [IO.File]::Exists($target)
            if ($exists -and (Get-UpdateHash $target) -cne $item.hash) {
                if ($item.old -and (Get-UpdateHash $target) -ceq $item.old) { continue }
                throw '更新后文件又被修改'
            }
            if ($item.old) {
                $copy = Get-UpdatePath $item.name (Join-Path $UpdateBackup 'files')
                Move-UpdateFile $copy $target $exists
                [IO.File]::SetAttributes($target, [IO.FileAttributes]$item.attrs)
            } elseif ($exists) {
                Invoke-FileRetry { [IO.File]::Delete($target) }
            }
        } catch { $failed = $true }
    }
    foreach ($name in ($Plan.dirs | Sort-Object Length -Descending)) {
        $dir = Get-UpdatePath $name
        if ([IO.Directory]::Exists($dir) -and [IO.Directory]::GetFileSystemEntries($dir).Length -eq 0) {
            [IO.Directory]::Delete($dir)
        }
    }
    if ($failed) { throw '部分文件无法还原，请关闭占用的程序后从 .update\backup 恢复' }
    $previous = Join-Path $UpdateBackup 'managed.txt'
    if ([IO.File]::Exists($previous)) {
        Move-UpdateFile $previous $UpdateManaged ([IO.File]::Exists($UpdateManaged))
    } elseif (-not $Plan.previous) { [IO.File]::Delete($UpdateManaged) }
}

function Undo-LauncherUpdate($Plan) {
    if ($null -eq $Plan) {
        Assert-NoLink $UpdateBackup
        $Plan = [IO.File]::ReadAllText((Join-Path $UpdateBackup 'plan.json')) | ConvertFrom-Json -ErrorAction Stop
    }
    if ($Plan.git) { Undo-GitUpdate $Plan }
    else { Undo-FileUpdate $Plan }
    if ($Plan.marker) { [IO.File]::Delete($ImageMarker) }
    [IO.File]::Delete($UpdatePending)
}

function Install-UpdateZip([string]$Requested) {
    $stage = Join-Path $UpdateDir 'new'
    $archive = Join-Path $UpdateDir "v$Requested.zip"
    Write-Host "正在下载 v$Requested…"
    Remove-UpdateTree $stage
    [void][IO.Directory]::CreateDirectory($stage)
    Assert-NoLink $archive
    [IO.File]::Delete($archive)
    try {
        Invoke-ReleaseRequest "$UpdateBase/archive/refs/tags/v$Requested.zip" $archive
        Write-Host '正在检查更新包…'
        $names = @(Expand-UpdateZip $archive $stage $Requested)
    } finally { [IO.File]::Delete($archive) }

    $managed = Get-ManagedFiles
    $plan = @{ files = @(); dirs = @(); previous = [IO.File]::Exists($UpdateManaged); marker = $false }
    $desktop = $false
    foreach ($name in $managed.Keys) {
        if ($name -like 'desktop/*' -and $name -notin $names -and [IO.File]::Exists((Get-UpdatePath $name))) { $desktop = $true }
    }

    # 所有旧文件都备份完才动安装目录。未出现在新包中的文件保留原样。
    Write-Host '正在备份原文件…'
    [IO.File]::Delete($UpdatePending)
    Remove-UpdateTree $UpdateBackup
    $copies = Join-Path $UpdateBackup 'files'
    [void][IO.Directory]::CreateDirectory($copies)
    if ($plan.previous) { [IO.File]::Copy($UpdateManaged, (Join-Path $UpdateBackup 'managed.txt')) }
    $ordered = @($names | Where-Object { $_ -ne 'VERSION' } | Sort-Object) + 'VERSION'
    foreach ($name in $ordered) {
        $target = Get-UpdatePath $name
        $source = Get-UpdatePath $name $stage
        $exists = [IO.File]::Exists($target)
        if ($exists -and -not $managed.ContainsKey($name) -and -not (Test-ProjectFile $name)) {
            if ($name -like 'desktop/*' -and (Get-UpdateHash $target) -cne (Get-UpdateHash $source)) { $desktop = $true }
            Write-Host "保留本机文件：$name"
            continue
        }
        $managed[$name] = $true
        $item = @{ name = $name; hash = Get-UpdateHash $source; old = ''; attrs = 0 }
        if ($exists) {
            $item.old = Get-UpdateHash $target
            if ($item.old -ceq $item.hash) { continue }
            $item.attrs = [int][IO.File]::GetAttributes($target)
            $copy = Get-UpdatePath $name $copies
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($copy))
            Invoke-FileRetry { [IO.File]::Copy($target, $copy) }
        } else {
            $dir = $name
            while ($dir.Contains('/')) {
                $dir = $dir.Substring(0, $dir.LastIndexOf('/'))
                if ([IO.Directory]::Exists((Get-UpdatePath $dir))) { break }
                if ($dir -notin $plan.dirs) { $plan.dirs += $dir }
            }
        }
        if ($name -like 'desktop/*') { $desktop = $true }
        $plan.files += $item
    }
    $plan.marker = $desktop -and -not [IO.File]::Exists($ImageMarker)
    Save-UpdatePlan $plan
    Write-Host '正在替换项目文件…'
    $done = @()
    $created = $false
    try {
        foreach ($item in $plan.files) {
            $target = Get-UpdatePath $item.name
            $source = Get-UpdatePath $item.name $stage
            $parent = [IO.Path]::GetDirectoryName($target)
            [void][IO.Directory]::CreateDirectory($parent)
            $temp = Join-Path $parent ([IO.Path]::GetRandomFileName())
            # 暂存区在同一卷。先移到目标旁边再原子替换，磁盘满时回滚也不必再复制一份。
            Move-UpdateFile $source $temp $false
            try {
                if ($item.old -and (Get-UpdateHash $target) -cne $item.old) { throw '文件已变化，请重试' }
                Move-UpdateFile $temp $target ([bool]$item.old)
                $done += $item
            } finally { [IO.File]::Delete($temp) }
        }
        Write-UpdateText $UpdateManaged ($managed.Keys -join "`n")
        Set-UpdateMarker $plan
        $created = $plan.marker
        Set-UpdatePending $Requested
    } catch {
        $plan.marker = $created
        Write-Host '更新中断，正在还原原文件…'
        $plan.files = $done
        Undo-LauncherUpdate $plan
        throw $UpdateIoError
    }
}

function Invoke-UpdateGit([string]$Arguments, [int]$TimeoutMs = 30000) {
    # 不经过 cmd.exe；路径由 WorkingDirectory 传入。-z 输出的文件名按 UTF-8 原样读取。
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = (Get-Command git.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
    $psi.Arguments = "--no-optional-locks $Arguments"
    $psi.WorkingDirectory = $UpdateRoot
    $psi.CreateNoWindow = $true; $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    $psi.EnvironmentVariables['GIT_TERMINAL_PROMPT'] = '0'
    $psi.EnvironmentVariables['GCM_INTERACTIVE'] = 'Never'
    $psi.EnvironmentVariables.Remove('GIT_SSL_NO_VERIFY')
    $p = [Diagnostics.Process]::Start($psi)
    try {
        $stdout = $p.StandardOutput.ReadToEndAsync()
        $stderr = $p.StandardError.ReadToEndAsync()
        if (-not $p.WaitForExit($TimeoutMs)) {
            try { $p.Kill() } catch { }
            throw 'git 操作超时，请稍后重试'
        }
        if ($p.ExitCode -ne 0) { throw 'git 操作失败，请检查本地仓库和磁盘空间' }
        return $stdout.Result.TrimEnd([char[]]"`r`n")
    } finally { $p.Dispose() }
}

function Get-UpdateBlocked {
    # 缓存还有效时也要检查目录是否变成了只读。探测文件随句柄关闭自动消失。
    try {
        Initialize-UpdateDir
        $probe = Join-Path $UpdateDir ([IO.Path]::GetRandomFileName())
        [IO.FileStream]::new($probe, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None, 4096, [IO.FileOptions]::DeleteOnClose).Dispose()
    } catch { return $UpdateIoError }
    if (-not (Test-Path -LiteralPath (Join-Path $UpdateRoot '.git'))) { return '' }
    if (-not (Get-Command git.exe -CommandType Application -ErrorAction SilentlyContinue)) { return '没有找到 git，无法自动更新' }
    try {
        if (Invoke-UpdateGit 'status --porcelain --untracked-files=no' 1500) { return $UpdateDirty }
    } catch { return '无法检查 git 仓库，请手动更新' }
    return ''
}

function Get-UpdateCommit([string]$Requested) {
    $origin = Invoke-UpdateGit 'remote get-url origin'
    foreach ($proxy in (Get-UpdateProxies)) {
        try {
            $url = ''
            if ($proxy -eq 'system') {
                $system = [Net.WebRequest]::GetSystemWebProxy()
                if (-not $system.IsBypassed([uri]$origin)) { $url = $system.GetProxy([uri]$origin).AbsoluteUri }
            } elseif ($proxy -ne 'direct') { $url = $proxy }
            $options = "-c http.sslVerify=true -c http.lowSpeedLimit=1 -c http.lowSpeedTime=5 -c http.proxy=$url -c remote.origin.proxy=$url"
            [void](Invoke-UpdateGit "$options fetch --no-tags origin refs/tags/v$Requested" 300000)
            return (Invoke-UpdateGit 'rev-parse --verify FETCH_HEAD^{commit}')
        } catch { }
    }
    throw '获取更新标签失败，请检查 origin、代理和磁盘空间'
}

function Undo-GitUpdate($Plan) {
    $head = Invoke-UpdateGit 'rev-parse HEAD'
    if ($head -eq $Plan.old) { return }
    # --keep 之外还要保护暂存区、刚提交的工作和本机忽略的文件。
    if ($head -ne $Plan.git -or (Invoke-UpdateGit 'status --porcelain --untracked-files=no')) { throw '更新后有新的本地改动，已保留改动，请手动还原' }
    $moved = @{}
    try {
        foreach ($item in $Plan.removed) {
            $path = Get-UpdatePath $item.name
            if ([IO.File]::Exists($path)) {
                if ((Get-UpdateHash $path) -cne $item.hash) { throw $UpdateDirty }
                $temp = Join-Path $UpdateDir ([IO.Path]::GetRandomFileName())
                [IO.File]::Move($path, $temp)
                $moved[$path] = $temp
            }
        }
        [void](Invoke-UpdateGit "reset --keep $($Plan.old)")
    } finally {
        foreach ($path in $moved.Keys) {
            if ([IO.File]::Exists($path)) { [IO.File]::Delete($moved[$path]) }
            else { [IO.File]::Move($moved[$path], $path) }
        }
    }
}

function Install-GitUpdate([string]$Requested) {
    Write-Host "正在从 origin 获取 v$Requested…"
    $old = Invoke-UpdateGit 'rev-parse HEAD'
    $new = Get-UpdateCommit $Requested
    try { [void](Invoke-UpdateGit "merge-base --is-ancestor $old $new") }
    catch { throw '无法快进合并，请先处理本地提交，再用 git pull 更新' }

    # merge 可能覆盖被忽略的文件，先逐项排除配置、目录联接和本机同名文件。
    $tree = @{}
    foreach ($line in (Invoke-UpdateGit "ls-tree -rlz $new").Split([char]0)) {
        if (-not $line) { continue }
        if ($line -notmatch '\A100[0-7]{3} blob ([0-9a-f]+) +([0-9]+)\t(.+)\z') { throw '更新中包含链接或不支持的文件' }
        $blob = $Matches[1]; $size = [long]$Matches[2]; $name = $Matches[3]
        Assert-UpdateName $name
        if ($tree.ContainsKey($name)) { throw '更新中有重名文件' }
        $tree[$name] = @{ size = $size; blob = $blob }
    }
    foreach ($name in ($UpdateRequired + 'VERSION')) {
        if (-not $tree[$name].size) { throw "更新版本缺少文件：$name" }
    }
    if ((Invoke-UpdateGit "show $($new):VERSION") -cne $Requested) { throw '更新标签的版本号不匹配' }
    $plan = @{ old = $old; git = $new; marker = $false; removed = @() }
    $paths = @()
    foreach ($name in (Invoke-UpdateGit "diff --name-only --no-renames -z $old $new").Split([char]0)) {
        if (-not $name) { continue }
        $path = Get-UpdatePath $name
        if ($name -like 'desktop/*' -and -not [IO.File]::Exists($ImageMarker)) { $plan.marker = $true }
        $paths += $name
    }
    foreach ($name in (Invoke-UpdateGit "diff --diff-filter=A --name-only --no-renames -z $old $new").Split([char]0)) {
        if ($name -and (Test-Path -LiteralPath (Get-UpdatePath $name))) { throw "本机已有同名文件，请先移走：$name" }
    }
    if ((Get-UpdateBlocked) -or (Invoke-UpdateGit 'rev-parse HEAD') -ne $old) { throw $UpdateDirty }
    Write-Host '正在备份原文件…'
    [IO.File]::Delete($UpdatePending)
    Remove-UpdateTree $UpdateBackup
    $copies = Join-Path $UpdateBackup 'files'
    [void][IO.Directory]::CreateDirectory($copies)
    foreach ($name in $paths) {
        $path = Get-UpdatePath $name
        if (-not [IO.File]::Exists($path)) { continue }
        $copy = Get-UpdatePath $name $copies
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($copy))
        [IO.File]::Copy($path, $copy)
        if (-not $tree.ContainsKey($name)) { $plan.removed += @{ name = $name; hash = Get-UpdateHash $copy } }
    }
    Save-UpdatePlan $plan
    Write-Host '正在快进合并…'
    $created = $false
    try {
        [void](Invoke-UpdateGit "merge --ff-only --no-overwrite-ignore $new")
        # 上游移除的文件留在本地，成为未跟踪文件。
        foreach ($item in $plan.removed) {
            $target = Get-UpdatePath $item.name
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
            [IO.File]::Copy((Get-UpdatePath $item.name $copies), $target)
        }
        Set-UpdateMarker $plan
        $created = $plan.marker
        Set-UpdatePending $Requested
    } catch {
        $plan.marker = $created
        if ((Invoke-UpdateGit 'rev-parse HEAD') -eq $old) {
            # Windows 文件占用可能让 git 在移动 HEAD 之前只检出了部分文件。
            # 仅撤销内容仍与目标提交相符的文件，保留同时发生的手工编辑。
            foreach ($name in $paths) {
                $target = Get-UpdatePath $name
                $copy = Get-UpdatePath $name $copies
                $exists = [IO.File]::Exists($target)
                if ($exists) {
                    if (-not $tree.ContainsKey($name)) { continue }
                    $hash = Invoke-UpdateGit ('hash-object -- "' + $name + '"')
                    if ($hash -ne $tree[$name].blob) { continue }
                }
                if ([IO.File]::Exists($copy)) { Move-UpdateFile $copy $target $exists }
                elseif ($exists) { Invoke-FileRetry { [IO.File]::Delete($target) } }
            }
        } else { Undo-LauncherUpdate $plan }
        throw '快进合并失败，请检查文件占用、磁盘空间和本地改动'
    }
}

function Start-LauncherRestart([int]$ServerPort) {
    $ErrorActionPreference = 'Stop'
    Initialize-UpdateDir
    $helper = Join-Path $UpdateDir 'restart.ps1'
    Write-UpdateText $helper ([string][char]0xfeff + $UpdateHelperSource)
    $stamp = [Diagnostics.Process]::GetCurrentProcess().StartTime.ToFileTimeUtc()
    $proc = Start-HiddenPowerShell $helper "-Action restart -OldPid $PID -OldStart $stamp -RestartPort $ServerPort"
    $proc.Dispose()
}

function Start-UpdatedDaemon {
    $server = Join-Path $UpdateRoot 'launcher\server.ps1'
    return (Start-HiddenPowerShell $server "-Daemon -NoBrowser -ListenPort $RestartPort")
}

function Test-UpdatedDaemon($Process) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($clock.ElapsedMilliseconds -lt 20000 -and -not $Process.HasExited) {
        $res = $null
        try {
            $req = [Net.HttpWebRequest]::Create("http://127.0.0.1:$RestartPort/api/ping")
            $req.Proxy = $null; $req.AllowAutoRedirect = $false
            $req.Timeout = 500; $req.ReadWriteTimeout = 500
            $res = $req.GetResponse()
            $reader = [IO.StreamReader]::new($res.GetResponseStream())
            $ping = $reader.ReadToEnd() | ConvertFrom-Json -ErrorAction Stop
            if ($ping.ok -and $ping.pid -eq $Process.Id -and $ping.pid -ne $OldPid) { return $true }
        } catch { }
        finally { if ($null -ne $res) { $res.Dispose() } }
        Start-Sleep -Milliseconds 200
    }
    return $false
}

function Invoke-LauncherRestart {
    # 先等旧服务发完响应自行退出。必须核对进程启动时间，防止误杀重用同一 PID 的程序。
    $state = [IO.File]::ReadAllText((Join-Path $UpdateRoot '.launcher-state')).Trim()
    if ($state -ne "$($OldPid):$RestartPort" -or $OldPid -le 0 -or $RestartPort -le 0) { throw '启动器状态已变化' }
    $old = Get-Process -Id $OldPid -ErrorAction SilentlyContinue
    if ($null -ne $old) {
        try {
            if ($old.StartTime.ToFileTimeUtc() -ne $OldStart) { throw '启动器进程已变化' }
            if (-not $old.WaitForExit(1500)) { $old.Kill(); $old.WaitForExit() }
        } catch {
            # 检查进程的同时，旧服务也可能正好自行退出。
            if (-not $old.HasExited) { throw }
        }
    }
    $new = $null
    $ready = $false
    try {
        $new = Start-UpdatedDaemon
        $ready = Test-UpdatedDaemon $new
    } catch { }
    if ($ready) {
        Invoke-FileRetry { [IO.File]::Delete($UpdatePending) }
        return
    }
    if ($null -ne $new -and -not $new.HasExited) { $new.Kill(); $new.WaitForExit() }
    $reason = '启动器重启失败，正在重试'
    $pending = ''
    try { $pending = [IO.File]::ReadAllText($UpdatePending) } catch { }
    if ($pending.StartsWith("$($OldPid):$($OldStart):") -or $pending.StartsWith('0:0:')) {
        try {
            Undo-LauncherUpdate
            $reason = '新版启动器未能启动，已自动恢复到更新前的版本'
        } catch { $reason = '新版启动器未能启动，自动还原失败，请检查 .update\backup' }
    }
    try { Write-UpdateText $UpdateError $reason }
    finally { (Start-UpdatedDaemon).Dispose() }
}

if ($MyInvocation.InvocationName -eq '.') {
    $UpdateHelperSource = [IO.File]::ReadAllText($UpdateScript)
    return
}

$ErrorActionPreference = 'Stop'
try {
    switch ($Action) {
        'check' { Invoke-UpdateCheck $CheckId }
        'restart' { Invoke-LauncherRestart }
        'rollback' { Initialize-UpdateDir; Undo-LauncherUpdate; Write-Host '已还原更新前的版本' }
        'apply' {
            try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }
            Initialize-UpdateDir
            $requested = ConvertTo-UpdateVersion $Version
            if (-not $requested -or -not (Test-NewerVersion $requested (Get-InstalledVersion))) { throw '更新版本号不正确' }
            $blocked = Get-UpdateBlocked
            if ($blocked) { throw $blocked }
            if (Test-Path -LiteralPath (Join-Path $UpdateRoot '.git')) { Install-GitUpdate $requested }
            else {
                try { Install-UpdateZip $requested }
                finally {
                    # 解压失败或磁盘满也应释放暂存区，清理失败则留给下次更新重试。
                    try { Remove-UpdateTree (Join-Path $UpdateDir 'new') } catch { }
                }
            }
            Write-Host "已更新到 v$requested，等待重启启动器"
        }
        default { throw '请指定更新操作' }
    }
    exit 0
} catch {
    if ($_.Exception -is [Management.Automation.RuntimeException] -and $_.Exception.Message -match '^[\u4e00-\u9fff]') {
        Write-Host $_.Exception.Message
    } else { Write-Host $UpdateIoError }
    exit 1
}
