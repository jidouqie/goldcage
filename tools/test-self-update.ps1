# GoldCage 金丝笼 · 作者 jidouqie（全网同名「吉豆茄」）· github.com/jidouqie/goldcage · 禁止去除署名，见 LICENSE-KEEP-ATTRIBUTION
# Windows PowerShell 5.1：powershell -NoProfile -ExecutionPolicy Bypass -File tools\test-self-update.ps1
# 只在独立的临时安装目录运行，发布站点也在本机，不需要 Docker 或外网。
$ErrorActionPreference = 'Stop'
$source = [IO.Path]::GetDirectoryName($PSScriptRoot)
$scratch = Join-Path $PSScriptRoot ("测试 [GoldCage] " + [guid]::NewGuid().ToString('N'))
$oldBase = $env:GC_UPDATE_BASE
$site = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
$daemon = $null; $app = $null; $token = ''; $lock = $null

function Assert-Test($Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Invoke-Panel([string]$Path, [string]$Body = '') {
    $params = @{ Uri = "http://127.0.0.1:$port/api/$Path"; TimeoutSec = 3; UseBasicParsing = $true }
    if ($token) { $params.Headers = @{ 'X-GoldCage-Token' = $token } }
    if ($Body) { $params.Method = 'POST'; $params.Body = $Body; $params.ContentType = 'application/json' }
    return (Invoke-RestMethod @params)
}

function Wait-Panel([int]$Previous = 0) {
    for ($i = 0; $i -lt 150; $i++) {
        try {
            $ping = Invoke-Panel 'ping'
            if ($ping.ok -and $ping.pid -ne $Previous) { return $ping.pid }
        } catch { }
        Start-Sleep -Milliseconds 200
    }
    throw '面板没有按时启动'
}

function Send-Release([string]$Path, [byte[]]$Bytes) {
    for ($i = 0; $i -lt 150 -and -not $site.Pending(); $i++) { Start-Sleep -Milliseconds 100 }
    Assert-Test ($site.Pending()) "没有收到请求：$Path"
    $client = $site.AcceptTcpClient()
    try {
        $stream = $client.GetStream()
        $stream.ReadTimeout = 3000
        $reader = [IO.StreamReader]::new($stream)
        Assert-Test ($reader.ReadLine().StartsWith("GET $Path ")) '发布请求路径不对'
        while ($reader.ReadLine()) { }
        $status = "200 OK"
        if (-not $Bytes) { $status = "302 Found`r`nLocation: /releases/tag/v1.10.0" }
        $header = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 $status`r`nContent-Length: $($Bytes.Length)`r`nConnection: close`r`n`r`n")
        $stream.Write($header, 0, $header.Length)
        if ($Bytes) { $stream.Write($Bytes, 0, $Bytes.Length) }
    } finally { $client.Close() }
}

function Invoke-TestInstall([byte[]]$Bytes) {
    $job = Invoke-Panel 'update' '{"version":"1.10.0"}'
    Assert-Test ($job.ok -and $job.task_id) "任务未启动：$($job.error)"
    Assert-Test (-not (Invoke-Panel 'update' '{"version":"1.10.0"}').ok) '重复更新没有被拒绝'
    Send-Release '/archive/refs/tags/v1.10.0.zip' $Bytes
    for ($i = 0; $i -lt 150; $i++) {
        $task = Invoke-Panel "task?id=$($job.task_id)"
        if ($task.ok -and -not $task.running) { return $task }
        Start-Sleep -Milliseconds 100
    }
    throw '更新任务超时'
}

try {
    $site.Start()
    $env:GC_UPDATE_BASE = "http://127.0.0.1:$($site.LocalEndpoint.Port)"
    foreach ($name in @('launcher','windows','desktop')) { [void][IO.Directory]::CreateDirectory((Join-Path $scratch $name)) }
    foreach ($name in @('windows\self-update.ps1','launcher\server.ps1')) {
        [IO.File]::Copy((Join-Path $source $name), (Join-Path $scratch $name))
    }
    . (Join-Path $scratch 'windows\self-update.ps1')
    Assert-Test ($UpdateRoot -eq $scratch) '测试目录不正确'
    Assert-Test (Test-NewerVersion '1.10.0' '1.9.0') '数字比较错误'
    Assert-Test (-not (ConvertTo-UpdateVersion "1.2.3`n")) '版本号包含换行'
    foreach ($bad in @('../file','a\..\file','C:/file','x/../file','x/.','x/file:stream')) {
        $accepted = $true
        try { Assert-UpdateName $bad } catch { $accepted = $false }
        Assert-Test (-not $accepted) "路径校验失败：$bad"
    }
    foreach ($name in @('.env','my-notes.txt','compose.yaml','desktop\Dockerfile')) {
        [IO.File]::WriteAllText((Join-Path $scratch $name), 'old')
    }
    $bind = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $bind.Start(); $port = $bind.LocalEndpoint.Port; $bind.Stop()
    $daemon = Start-HiddenPowerShell (Join-Path $scratch 'launcher\server.ps1') "-Daemon -NoBrowser -ListenPort $port"
    Assert-Test ((Wait-Panel) -eq $daemon.Id) '启动器进程不正确'
    $token = [IO.File]::ReadAllText((Join-Path $scratch '.launcher-token')).Trim()
    $status = Invoke-Panel 'update-check?force=1'
    Assert-Test ($status.checking -and $status.current -eq '0.0.0') '首次检查没有立即返回'
    Assert-Test (Invoke-Panel 'update-check?force=1').checking '检查状态不正确'
    Send-Release '/releases/latest' ([byte[]]@())
    for ($i = 0; $i -lt 60; $i++) {
        $status = Invoke-Panel 'update-check'
        if (-not $status.checking) { break }
        Start-Sleep -Milliseconds 100
    }
    Assert-Test ($status.available -and $status.latest -eq '1.10.0' -and -not $site.Pending()) '检查结果不正确或重复发起了检查'
    Assert-Test (-not (Invoke-Panel 'update' '{"version":"1.9.0"}').ok) '非最新版本没有被拒绝'

    Add-Type -AssemblyName System.IO.Compression
    $data = [IO.MemoryStream]::new()
    $zip = [IO.Compression.ZipArchive]::new($data, [IO.Compression.ZipArchiveMode]::Create, $true)
    foreach ($name in ($UpdateRequired + @('VERSION','.env','my-notes.txt','instances/test/.env','desktop/Dockerfile','new/file.txt','windows/self-update.ps1'))) {
        $writer = [IO.StreamWriter]::new($zip.CreateEntry("release/$name").Open())
        # 故意让新版服务和更新脚本都无法启动，回滚只能靠旧助手。
        if ($name -eq 'VERSION') { $writer.Write("1.10.0`n") }
        elseif ($name -like '*.ps1') { $writer.Write('exit 1') }
        else { $writer.Write('new') }
        $writer.Dispose()
    }
    $zip.Dispose()
    $bytes = $data.ToArray(); $data.Dispose()
    $lock = [IO.File]::Open((Join-Path $scratch 'desktop\Dockerfile'), 'Open', 'Read', 'Read')
    $task = Invoke-TestInstall $bytes
    $lock.Dispose(); $lock = $null
    Assert-Test ($task.exit_code -ne 0 -and [IO.File]::ReadAllText((Join-Path $scratch 'compose.yaml')) -eq 'old') '锁定文件后没有立即还原'
    $task = Invoke-TestInstall $bytes
    Assert-Test ($task.exit_code -eq 0) $task.log
    $status = Invoke-Panel 'update-check'
    Assert-Test (-not $status.available -and $status.image_stale -and $status.current -eq '1.10.0') '更新后状态不正确'
    foreach ($name in @('.env','my-notes.txt')) {
        Assert-Test ([IO.File]::ReadAllText((Join-Path $scratch $name)) -eq 'old') "覆盖了本机文件：$name"
    }
    Assert-Test (-not [IO.Directory]::Exists((Join-Path $scratch 'instances'))) '写入了环境目录'
    Assert-Test (Invoke-Panel 'restart-launcher' '{}').ok '重启请求失败'
    $newId = Wait-Panel $daemon.Id
    $status = Invoke-Panel 'update-check'
    Assert-Test ($status.ok -and [IO.File]::ReadAllText((Join-Path $scratch '.launcher-state')).Trim() -eq "$($newId):$port") '重启后的进程不正确'
    $app = [Diagnostics.Process]::GetProcessById($newId)
    Assert-Test ($status.current -eq '0.0.0' -and $status.error -match '已自动恢复' -and -not $status.image_stale) '自动还原失败'
    Assert-Test (-not [IO.Directory]::Exists((Join-Path $scratch 'new'))) '没有移除新增文件'
    Assert-Test ([IO.File]::ReadAllText((Join-Path $scratch 'desktop\Dockerfile')) -eq 'old') '没有恢复旧文件'
    Write-Host '更新、文件占用和重启回滚测试通过'
} finally {
    if ($null -ne $lock) { $lock.Dispose() }
    $site.Stop()
    foreach ($proc in @($daemon,$app)) {
        if ($null -ne $proc -and -not $proc.HasExited) { $proc.Kill(); $proc.WaitForExit() }
    }
    $env:GC_UPDATE_BASE = $oldBase
    if ([IO.Directory]::Exists($scratch)) {
        if (Get-Command Invoke-FileRetry -ErrorAction SilentlyContinue) { Invoke-FileRetry { [IO.Directory]::Delete($scratch, $true) } }
        else { [IO.Directory]::Delete($scratch, $true) }
    }
}
