# GoldCage 金丝笼 · 作者 jidouqie（全网同名「吉豆茄」）· github.com/jidouqie/goldcage · 禁止去除署名，见 LICENSE-KEEP-ATTRIBUTION
# GoldCage 启动器本地后台服务与原生窗口应用安装器（Windows 原生 PowerShell 5.1+，零外部依赖、免管理员权限）
# 用法：
#   powershell -NoProfile -ExecutionPolicy Bypass -File launcher\server.ps1              # 启动服务并打开独立 App 窗口 + 安装本机应用快捷方式
#   powershell -NoProfile -ExecutionPolicy Bypass -File launcher\server.ps1 -InstallOnly # 仅安装开始菜单与桌面 GoldCage 应用
#   powershell -NoProfile -ExecutionPolicy Bypass -File launcher\server.ps1 -UninstallApp # 卸载本机 GoldCage 应用（只移除快捷方式与登记，不删环境和数据；加 -NoBrowser 不弹提示）
#   powershell -NoProfile -ExecutionPolicy Bypass -File launcher\server.ps1 -Daemon      # 后台常驻监听模式
param(
    [switch]$Daemon,
    [switch]$InstallOnly,
    [switch]$UninstallApp,
    [switch]$NoBrowser,
    [switch]$InstallWsl,
    [int]$ListenPort = 3399
)

$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$Root = Split-Path -Parent $PSScriptRoot
Set-Location -LiteralPath $Root
$StateFile    = Join-Path $Root '.launcher-state'
$TaskDir      = Join-Path $Root '.launcher-tasks'
$RenderScript = Join-Path $Root 'proxy\render-singbox.ps1'
$GoldCagePs1  = Join-Path $Root 'windows\goldcage.ps1'
$UiHtmlPath   = Join-Path $Root 'launcher\ui\index.html'
# Claude 官方不支持的国家/地区，需与 windows\goldcage.ps1、mac/lib-instance.sh、region.sh 保持一致
$UnsupportedCountries = @('CN','HK','MO','RU','BY','IR','KP','CU','SY','VE','MM','AF','SD','SS','SO','LY','YE','ER','CF','CD','ML','NI')

if (-not (Test-Path -LiteralPath $TaskDir)) {
    [void][IO.Directory]::CreateDirectory($TaskDir)
}

# Windows 自带的 PowerShell 5.1 给外部程序传参时会吃掉参数里的双引号，要先转义成 \"；7.3 起已修正，不能重复转义
function ConvertTo-NativeArg([string]$s) {
    if ($PSVersionTable.PSVersion -ge [version]'7.3') { return $s }
    return ($s -replace '(\\*)"', '$1$1\"')
}

function Test-LocalPort([int]$P) {
    $c = New-Object Net.Sockets.TcpClient
    try { return ($c.ConnectAsync('127.0.0.1', $P).Wait(350) -and $c.Connected) } catch { return $false } finally { $c.Close() }
}

function Open-AppWindow {
    param([string]$Url, [string]$Size = '1160,800', $PanelService)
    $pf86 = ${env:ProgramFiles(x86)}
    $candidates = @(
        "$env:ProgramFiles\Google\Chrome\Application\chrome.exe",
        "$pf86\Google\Chrome\Application\chrome.exe",
        "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe",
        "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe",
        "$pf86\Microsoft\Edge\Application\msedge.exe"
    )
    foreach ($exe in $candidates) {
        if ($exe -and (Test-Path -LiteralPath $exe)) {
            $argList = @("--app=$Url", "--window-size=$Size")
            if ($PanelService) {
                $profDir = Join-Path $Root '.launcher-app-profile'
                # Start-Process 会用空格拼接参数，安装路径可能含空格。
                $argList += @(('--user-data-dir="' + $profDir + '"'), '--no-first-run', '--no-default-browser-check')
                try {
                    [void][IO.Directory]::CreateDirectory($profDir)
                    if ($panelKey) {
                        $spec = @{
                            Key = $panelKey; Browser = $exe; Arguments = $argList; ProfileDir = $profDir
                            Service = "$($PanelService.pid):$($PanelService.version)"
                        }
                        # 在双击启动器的主线程同步开窗，等窗口记录写完再释放安装目录的锁。
                        if (& $GoldCagePs1 -WindowPort ([uri]$Url).Port -LauncherWindow $spec -ErrorAction Stop) { return }
                    }
                } catch { }   # 窗口管理不可用时，仍按原参数直接启动浏览器。
            }
            Start-Process -FilePath $exe -ArgumentList $argList | Out-Null
            return
        }
    }
    Start-Process $Url | Out-Null
}

$WslMarker = Join-Path $Root '.launcher-wsl'

# Docker Desktop 靠 WSL 2 运行。Windows 自带的 System32\wsl.exe 只是安装入口，有它不等于装好了
function Test-WslInstalled {
    if ($script:WslOk) { return $true }
    $script:WslOk = (Test-Path -LiteralPath "$env:ProgramFiles\WSL\wsl.exe") -or
        [bool](Get-AppxPackage MicrosoftCorporationII.WindowsSubsystemForLinux -ErrorAction SilentlyContinue)
    return $script:WslOk
}

# Docker 也可以改用 Hyper-V 运行（专业版系统可选），这种情况不需要 WSL 2
function Test-DockerHyperV {
    foreach ($f in 'settings-store.json', 'settings.json') {
        $p = Join-Path $env:APPDATA "Docker\$f"
        if ((Test-Path -LiteralPath $p) -and (Get-Content -LiteralPath $p -Raw) -match '"wslEngineEnabled"\s*:\s*false') { return $true }
    }
    return $false
}

# BIOS 里关掉了虚拟化时，WSL 2 和 Docker 都跑不起来。虚拟机监控程序已在运行时第一项恒为 False，要两项一起看
function Test-VirtualizationOff {
    if ($null -eq $script:VirtOff) {
        $cpu = Get-CimInstance Win32_Processor -ErrorAction SilentlyContinue | Select-Object -First 1
        $sys = Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue
        $script:VirtOff = [bool]($cpu -and $sys -and $cpu.VirtualizationFirmwareEnabled -eq $false -and -not $sys.HypervisorPresent)
    }
    return $script:VirtOff
}

# ready / novirt（没开虚拟化）/ missing / reboot（刚装好，重启电脑后才生效）
function Get-WslStatus {
    if (Test-VirtualizationOff) { return 'novirt' }
    if (Test-Path -LiteralPath $WslMarker) {
        $boot = (Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue).LastBootUpTime
        if ($boot -and (Get-Item -LiteralPath $WslMarker -Force).LastWriteTime -gt $boot) { return 'reboot' }
        Remove-Item -LiteralPath $WslMarker -Force -ErrorAction SilentlyContinue
    }
    if ((Test-WslInstalled) -or (Test-DockerHyperV)) { return 'ready' }
    return 'missing'
}

# 在管理员窗口里安装 WSL 2（由启动器的「安装 WSL 2」按钮打开）
if ($InstallWsl) {
    $Host.UI.RawUI.WindowTitle = 'GoldCage · 安装 WSL 2'
    Write-Host "正在安装 WSL 2（Docker 运行需要的 Windows 组件），通常需要几分钟，请不要关闭这个窗口...`n" -ForegroundColor Cyan
    & wsl.exe --install --no-distribution
    if (-not (Test-WslInstalled)) {
        Write-Host "`n换一个下载来源再试一次...`n" -ForegroundColor Yellow
        & wsl.exe --install --no-distribution --web-download
    }
    if (Test-WslInstalled) {
        [IO.File]::WriteAllText($WslMarker, 'ok')
        Write-Host "`n✓ WSL 2 已装好。请保存手上的工作，重启电脑，然后打开桌面上的 GoldCage 继续。" -ForegroundColor Green
    } else {
        Write-Host "`n✗ WSL 2 没有装上，多半是网络问题。请打开代理软件的全局模式后，回到启动器再点一次「安装 WSL 2」。" -ForegroundColor Red
    }
    [void](Read-Host "`n按回车键关闭窗口")
    exit 0
}

function Ensure-GoldCageIcon {
    $icoPath = Join-Path $Root 'launcher\goldcage.ico'
    if (Test-Path -LiteralPath $icoPath) { return $icoPath }
    $pngPath = Join-Path $Root 'docs\assets\apple-touch-icon.png'
    if (-not (Test-Path -LiteralPath $pngPath)) { return '' }
    try {
        Add-Type -AssemblyName System.Drawing -ErrorAction Stop
        $pngBytes = [IO.File]::ReadAllBytes($pngPath)
        $bmp = [System.Drawing.Image]::FromFile($pngPath)
        $w = if ($bmp.Width -ge 256) { 0 } else { [byte]$bmp.Width }
        $h = if ($bmp.Height -ge 256) { 0 } else { [byte]$bmp.Height }
        $bmp.Dispose()
        $ms = New-Object IO.MemoryStream
        $bw = New-Object IO.BinaryWriter($ms)
        # ICONDIR (1 PNG-encoded Vista+ icon entry)
        $bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]1)
        $bw.Write([byte]$w); $bw.Write([byte]$h); $bw.Write([byte]0); $bw.Write([byte]0)
        $bw.Write([uint16]1); $bw.Write([uint16]32)
        $bw.Write([uint32]$pngBytes.Length)
        $bw.Write([uint32]22)
        $bw.Write($pngBytes)
        $bw.Flush()
        [IO.File]::WriteAllBytes($icoPath, $ms.ToArray())
        $bw.Close(); $ms.Close()
        return $icoPath
    } catch { return '' }
}

$UninstallKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\GoldCage'

function Get-AppShortcutPaths {
    $l = @()
    $desk = [Environment]::GetFolderPath('Desktop')
    $smenu = [Environment]::GetFolderPath('Programs')
    if ($desk)  { $l += (Join-Path $desk  'GoldCage.lnk') }
    if ($smenu) { $l += (Join-Path $smenu 'GoldCage.lnk') }
    return $l
}

# 安装本机应用：桌面与开始菜单快捷方式，并登记到「设置 → 应用 → 已安装的应用」（仅当前用户，免管理员权限）。成功返回 $true
function Install-WindowsGoldCageApp {
    $vbsPath = Join-Path $Root 'launcher\GoldCageApp.vbs'
    $psPath  = Join-Path $Root 'launcher\server.ps1'
    $vbs = @(
        'Set sh = CreateObject("WScript.Shell")',
        ('cmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File ""' + $psPath + '"""'),
        'sh.Run cmd, 0, False'
    ) -join "`r`n"
    [IO.File]::WriteAllText($vbsPath, $vbs, [Text.Encoding]::Unicode)   # UTF-16：任何系统语言下都能正确处理中文路径

    $ico = Ensure-GoldCageIcon
    $wsh = New-Object -ComObject WScript.Shell
    $made = 0
    foreach ($lnkPath in (Get-AppShortcutPaths)) {
        try {
            $sc = $wsh.CreateShortcut($lnkPath)
            $sc.TargetPath = "$env:SystemRoot\System32\wscript.exe"
            $sc.Arguments  = ('"' + $vbsPath + '"')
            $sc.WorkingDirectory = $Root
            $sc.Description = 'GoldCage 多环境隔离启动器'
            if ($ico) { $sc.IconLocation = "$ico,0" }
            $sc.Save()
            $made++
        } catch { }
    }

    try {
        $run = "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$psPath`" -UninstallApp"
        New-Item -Path $UninstallKey -Force | Out-Null
        $vals = @{
            DisplayName = 'GoldCage'; Publisher = 'jidouqie（吉豆茄）'; InstallLocation = $Root
            URLInfoAbout = 'https://github.com/jidouqie/goldcage'
            UninstallString = $run; QuietUninstallString = "$run -NoBrowser"
        }
        if ($ico) { $vals.DisplayIcon = $ico }
        foreach ($k in $vals.Keys) { New-ItemProperty -Path $UninstallKey -Name $k -Value $vals[$k] -PropertyType String -Force | Out-Null }
        foreach ($k in @('NoModify', 'NoRepair')) { New-ItemProperty -Path $UninstallKey -Name $k -Value 1 -PropertyType DWord -Force | Out-Null }
    } catch { }
    return ($made -gt 0)
}

# 只移除本机应用入口；容器、数据卷（登录状态）和项目文件夹都不动
function Uninstall-WindowsGoldCageApp {
    foreach ($f in (Get-AppShortcutPaths)) { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue }
    Remove-Item -LiteralPath (Join-Path $Root 'launcher\GoldCageApp.vbs') -Force -ErrorAction SilentlyContinue
    Remove-Item -Path $UninstallKey -Recurse -Force -ErrorAction SilentlyContinue
}

if ($InstallOnly) {
    if (Install-WindowsGoldCageApp) { exit 0 } else { exit 1 }
}

if ($UninstallApp) {
    Uninstall-WindowsGoldCageApp
    if (-not $NoBrowser) {
        Add-Type -AssemblyName System.Windows.Forms
        [void][System.Windows.Forms.MessageBox]::Show("GoldCage 应用入口已移除。`n`n环境、登录状态和项目文件夹都还在：$Root`n需要时双击 windows\launcher.bat 可重新安装。", 'GoldCage')
    }
    exit 0
}

function Get-PanelVersion {
    try { return [IO.File]::ReadAllText((Join-Path $Root 'VERSION')).Trim() } catch { return '' }
}

function Test-PanelUpdating {
    $ErrorActionPreference = 'Stop'
    if (-not (Test-Path -LiteralPath (Join-Path $Root '.update'))) { return $false }
    if (Test-Path -LiteralPath (Join-Path $Root '.update\pending')) { return $true }
    # 助手还原后会先清除 pending，再启动原版本。此时旧 PID 已经退出。
    $helper = '\s-File\s+"?' + [regex]::Escape($Root) + '\\(?:\.update\\restart|windows\\self-update)\.ps1"?\s+-Action\s+(?:apply|restart|rollback)\b'
    foreach ($proc in (Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe' AND (CommandLine LIKE '%restart.ps1%' OR CommandLine LIKE '%self-update.ps1%')")) {
        if ($proc.CommandLine -match $helper) { return $true }
    }
    return $false
}

function Test-OldPanelBusy([int]$ServiceId, [int]$ServicePort) {
    $ErrorActionPreference = 'Stop'
    try {
        if (Test-PanelUpdating) { return $true }
        # 早期版本没有任务 .pid，且任务进程可独立运行。用旧服务自己的接口确认未完成的日志。
        foreach ($log in (Get-ChildItem -LiteralPath $TaskDir -Filter '*.log' -File -Force)) {
            $id = $log.BaseName
            if (Test-Path -LiteralPath (Join-Path $TaskDir "$id.exit") -PathType Leaf) { continue }
            if ($id -notmatch '^[a-zA-Z0-9_]+$') { return $true }
            $token = [IO.File]::ReadAllText((Join-Path $Root '.launcher-token')).Trim()
            $task = Invoke-RestMethod -UseBasicParsing -TimeoutSec 2 -MaximumRedirection 0 -Headers @{ 'X-GoldCage-Token' = $token } -Uri "http://127.0.0.1:$ServicePort/api/task?id=$id"
            if ($task.ok -isnot [bool] -or -not $task.ok -or $task.running -isnot [bool] -or $task.running) { return $true }
        }
        # 隐藏控制台本身的 conhost 不执行面板任务。
        return [bool](Get-CimInstance Win32_Process -Filter "ParentProcessId = $ServiceId AND Name <> 'conhost.exe'")
    } catch { return $true }
}

function Test-LocalPanelProcess([int]$ServiceId) {
    $info = Get-CimInstance Win32_Process -Filter "ProcessId = $ServiceId" -ErrorAction SilentlyContinue
    $pattern = '^(?:"[^"]+"|\S+)(?:\s+-(?:NoProfile|NonInteractive|ExecutionPolicy\s+Bypass|WindowStyle\s+Hidden))*\s+-File\s+"?' +
        [regex]::Escape($PSCommandPath) + '"?\s+-Daemon(?:\s+-NoBrowser)?(?:\s+-ListenPort\s+\d+)?\s*$'
    return $info.Name -eq 'powershell.exe' -and $info.CommandLine -match $pattern
}

function Stop-OutdatedPanel([int]$ServiceId, [int]$ServicePort) {
    $ErrorActionPreference = 'Stop'
    $old = $null
    try {
        $old = [Diagnostics.Process]::GetProcessById($ServiceId)
        [void]$old.Handle   # 后续只操作这个进程句柄，避免 PID 被复用
        if (-not (Test-LocalPanelProcess $ServiceId)) { return $false }
        foreach ($attempt in 1,2) {
            if (Test-OldPanelBusy $ServiceId $ServicePort) {
                Write-Host '请在任务结束后再打开一次启动器，新版就会生效。'
                return $false
            }
            $check = Invoke-RestMethod -UseBasicParsing -TimeoutSec 1 -MaximumRedirection 0 -Uri "http://127.0.0.1:$ServicePort/api/ping"
            if (-not $check.ok -or [string]$check.pid -ne [string]$ServiceId) { return $false }
            if ([IO.File]::ReadAllText($StateFile).Trim() -ne "${ServiceId}:$ServicePort") { return $false }
            if ($attempt -eq 1) {
                [void]$old.CloseMainWindow()
                if ($old.WaitForExit(750)) { return $true }
            } else {
                # 隐藏的 PowerShell 通常没有主窗口，重新确认空闲后才结束它。
                $old.Kill()
                return $old.WaitForExit(2000)
            }
        }
    } catch { return $false }
    finally { if ($null -ne $old) { $old.Dispose() } }
}

function Start-Launcher {
    $appOk = Install-WindowsGoldCageApp
    for ($i = 0; $i -lt 60; $i++) {
        $st = ''
        if (Test-Path -LiteralPath $StateFile) {
            try { $st = [IO.File]::ReadAllText($StateFile).Trim() } catch { }
        }
        if ($st -match '^([1-9][0-9]{0,9}):([1-9][0-9]{0,4})$' -and [long]$Matches[1] -le [int]::MaxValue -and [int]$Matches[2] -le 65535) {
            $oldId = [int]$Matches[1]
            $oldPort = [int]$Matches[2]
            $ping = $null
            try {
                $ping = Invoke-RestMethod -UseBasicParsing -TimeoutSec 1 -MaximumRedirection 0 -Uri "http://127.0.0.1:$oldPort/api/ping"
            } catch { }
            if ($ping.ok) {
                $installed = Get-PanelVersion
                if ($installed -and $ping.version -cne $installed -and [string]$ping.pid -eq [string]$oldId -and
                    (Stop-OutdatedPanel $oldId $oldPort)) {
                    $ListenPort = $oldPort
                    continue
                }
                if (-not $NoBrowser) { Open-AppWindow "http://127.0.0.1:$oldPort" -PanelService $ping }
                Write-Host "✓ GoldCage 启动器已在运行：http://127.0.0.1:$oldPort" -ForegroundColor Green
                exit 0
            }
            # 服务忙时可能不回应 ping，但重启电脑后旧进程号也可能已被其他程序占用。
            if (Test-LocalPanelProcess $oldId) { Start-Sleep -Milliseconds 200; continue }
        }
        if (Test-PanelUpdating) { Start-Sleep -Milliseconds 800; continue }
        if ((Test-Path -LiteralPath $StateFile) -and [IO.File]::ReadAllText($StateFile).Trim() -ne $st) { continue }
        break
    }

    $daemonProc = $null; $why = ''
    try {
        if ($i -ge 60) { throw '启动器仍在忙，请稍后再试' }
        $daemonProc = Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -PassThru -ErrorAction Stop -ArgumentList @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $PSCommandPath + '"'), '-Daemon', '-ListenPort', "$ListenPort"
        )
        [void]$daemonProc.Handle   # 进程退出前保留句柄，便于读取退出码
    } catch { $why = $_.Exception.Message }

    for ($i = 0; $i -lt 110 -and $daemonProc; $i++) {
        if (Test-Path -LiteralPath $StateFile) {
            $st = (Get-Content -LiteralPath $StateFile -Raw -Encoding UTF8).Trim()
            if ($st -match '^(\d+):(\d+)$' -and $Matches[1] -eq [string]$daemonProc.Id) {
                $prt = [int]$Matches[2]
                try {
                    $ping = Invoke-RestMethod -UseBasicParsing -TimeoutSec 1 -Uri "http://127.0.0.1:$prt/api/ping"
                    if ($ping.ok) {
                        if (-not $NoBrowser) { Open-AppWindow "http://127.0.0.1:$prt" -PanelService $ping }
                        Write-Host "✓ GoldCage 启动器已启动：http://127.0.0.1:$prt" -ForegroundColor Green
                        if ($appOk) { Write-Host "✓ 已在桌面与开始菜单安装「GoldCage」应用，点击即可独立窗口操作 Claude" -ForegroundColor Green }
                        exit 0
                    }
                } catch { }
            }
        }
        if ($daemonProc.HasExited) { $why = "后台服务启动后就退出了（退出码 $($daemonProc.ExitCode)）"; break }
        Start-Sleep -Milliseconds 180
    }
    if (-not $why) { $why = '后台服务一直没有回应' }
    Write-Host "✗ 启动器本地服务未能就绪：$why" -ForegroundColor Red
    if (-not $NoBrowser) {
        # 双击启动时窗口是隐藏的，不弹窗用户就什么也看不到
        Add-Type -AssemblyName System.Windows.Forms
        [void][System.Windows.Forms.MessageBox]::Show("GoldCage 启动器没有打开成功：$why。`n`n可能是端口被占用，或被安全软件拦截。想看详细报错，请在 PowerShell 里运行：`n`npowershell -NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Daemon", 'GoldCage')
    }
    exit 1
}

if (-not $Daemon) {
    # 锁要覆盖读取 .launcher-state、启动服务和开窗，否则同时双击可能各起一个端口。
    $panelLock = $null
    try {
        $folder = [IO.Path]::GetFullPath($Root).TrimEnd('\').ToUpperInvariant()
        $hash = [Security.Cryptography.SHA256]::Create()
        try { $panelKey = [BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes($folder))).Replace('-', '') }
        finally { $hash.Dispose() }
        $panelLock = [Threading.Mutex]::new($false, "Local\GoldCage.Panel.$panelKey")
        try { [void]$panelLock.WaitOne() } catch [Threading.AbandonedMutexException] { }
    } catch {
        if ($panelLock) { $panelLock.Dispose() }
        $panelLock = $panelKey = $null
    }
    try { Start-Launcher }
    finally {
        if ($panelLock) { try { $panelLock.ReleaseMutex() } finally { $panelLock.Dispose() } }
    }
}

# ================= Daemon 模式：127.0.0.1 本地安全 HTTP/JSON 服务 =================
$LauncherVersion = Get-PanelVersion   # 只读一次，手动覆盖文件后仍报告启动时的版本
. (Join-Path $Root 'windows\self-update.ps1')
$TokenFile = Join-Path $Root '.launcher-token'
$BootToken = ''
if (Test-Path -LiteralPath $TokenFile) {
    $savedTok = (Get-Content -LiteralPath $TokenFile -Raw -Encoding UTF8).Trim()
    if ($savedTok -match '^[0-9a-f]{32}$') { $BootToken = $savedTok }
}
if (-not $BootToken) {
    $BootToken = ([guid]::NewGuid().ToString('N') + [guid]::NewGuid().ToString('N')).Substring(0, 32)
    [IO.File]::WriteAllText($TokenFile, "$BootToken`n", (New-Object Text.UTF8Encoding($false)))
}
$Listener = $null
$Port = $ListenPort
for ($try = 0; $try -lt 40; $try++) {
    try {
        $l = New-Object System.Net.Sockets.TcpListener([Net.IPAddress]::Loopback, $Port)
        $l.Start()
        $Listener = $l
        break
    } catch {
        # 面板重启时原窗口仍在轮询旧端口，不能悄悄换一个端口。
        if ($NoBrowser) { exit 1 }
        $Port++
    }
}
if (-not $Listener) { exit 1 }
# Windows 默认让子进程继承监听端口。任务和重启助手会因此占住它，更新后新服务绑不上原端口
try {
    Add-Type -Namespace GoldCage -Name Handle -MemberDefinition '[DllImport("kernel32.dll")] public static extern bool SetHandleInformation(IntPtr h, int mask, int flags);'
    [void][GoldCage.Handle]::SetHandleInformation($Listener.Server.Handle, 1, 0)
} catch { }
[IO.File]::WriteAllText($StateFile, "${PID}:$Port`n", (New-Object Text.UTF8Encoding($false)))

function New-JsonArr([object[]]$Items) {
    $l = New-Object System.Collections.Generic.List[object]
    foreach ($it in $Items) { [void]$l.Add($it) }
    return ,$l
}

function Read-EnvMap([string]$Path) {
    $m = @{}
    if (-not (Test-Path -LiteralPath $Path)) { return $m }
    foreach ($ln in (Get-Content -LiteralPath $Path -Encoding UTF8)) {
        if ($ln -match '^\s*#' -or $ln -notmatch '^([A-Za-z0-9_]+)=(.*)$') { continue }
        $m[$Matches[1]] = $Matches[2]
    }
    return $m
}

# 默认环境是否真的配置过（与 windows/goldcage.ps1 同一套标准，容器由调用处判断）
function Test-DefaultConfigured {
    if (Test-Path -LiteralPath (Join-Path $Root 'proxy\sing-box.json')) { return $true }
    $e = Read-EnvMap (Join-Path $Root '.env'); $t = Read-EnvMap (Join-Path $Root '.env.example')
    return [bool]($e['PROXY_NODE_URL'] -or $e['PROXY_WG_URL'] -or ($e['DATA_VOLUME'] -and $e['DATA_VOLUME'] -ne $t['DATA_VOLUME']))
}

# .env 不存在，或还是从模板原样复制的（自动写入的 LICENSE_KEY、BOX_SCALE 不算）
function Test-EnvUntouched {
    $e = Read-EnvMap (Join-Path $Root '.env'); $t = Read-EnvMap (Join-Path $Root '.env.example')
    foreach ($k in $e.Keys) { if ($k -notin @('LICENSE_KEY', 'BOX_SCALE') -and $e[$k] -ne $t[$k]) { return $false } }
    return $true
}

function Write-EnvKey([string]$Path, [string]$Key, [string]$Val) {
    $lines = New-Object System.Collections.Generic.List[string]
    if (Test-Path -LiteralPath $Path) {
        foreach ($l in (Get-Content -LiteralPath $Path -Encoding UTF8)) { $lines.Add($l) }
    }
    $done = $false
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if (-not $done -and $lines[$i] -match "^#?$Key=") { $lines[$i] = "$Key=$Val"; $done = $true }
    }
    if (-not $done) { $lines.Add("$Key=$Val") }
    [IO.File]::WriteAllText($Path, (($lines -join "`n") + "`n"), (New-Object Text.UTF8Encoding($false)))
}

function Mask-NodeUrl([string]$u) {
    if (-not $u) { return '' }
    $m = $u
    if ($m -match '^([A-Za-z0-9+.\-]+://)([^@#\?]+)@(.+)$') { $m = "$($Matches[1])***@$($Matches[3])" }
    elseif ($m -match '^(?i)(vmess://)(.{10}).+$') { return "$($Matches[1])$($Matches[2])..." }
    elseif ($m -match '^(?i)(https?://[^/\?]+)(/.*)$') { return "$($Matches[1])/***" }
    $m = [regex]::Replace($m, '(?i)((?:[?&])(?:presharedkey|pre_shared_key|psk|privatekey|private_key)=)[^&#]+', '${1}***')
    return $m
}

# 从桌面容器内实测出口；三个来源依次尝试，拿到有效 IP 与国家才算成功，全部失败返回 $null
function Get-DesktopExit([string]$Project, [string]$EnvFile) {
    foreach ($u in @('https://ipinfo.io/json', 'https://ipwho.is/', 'https://get.geojs.io/v1/ip/geo.json')) {
        try {
            $raw = (& docker compose -p $Project --env-file $EnvFile -f compose.yaml exec -T desktop curl -fsSL -m 5 $u 2>$null) -join "`n"
            if (-not $raw) { continue }
            $go = $raw | ConvertFrom-Json -ErrorAction Stop
            $cc = if ($go.country_code) { [string]$go.country_code } else { [string]$go.country }
            $cc = $cc.ToUpperInvariant()
            $tz = if ($go.timezone.id) { [string]$go.timezone.id } else { [string]$go.timezone }
            if ([string]$go.ip -and $cc -match '^[A-Z]{2}$') {
                return @{ ip = [string]$go.ip; cc = $cc; tz = $tz; city = [string]$go.city }
            }
        } catch { }
    }
    return $null
}

# ---------- 多开防冲突 ----------
# 标识是否已被占用：本目录的配置、任何目录的同名 compose 项目、同名数据卷（卷同名会共用一份登录数据）
function Test-InstanceNameTaken([string]$Name) {
    if (Test-Path -LiteralPath (Join-Path (Join-Path $Root 'instances') $Name)) { return $true }
    docker volume inspect "desktop-${Name}_config" *> $null
    if ($LASTEXITCODE -eq 0) { return $true }
    return [bool](docker ps -aq --filter "label=com.docker.compose.project=$(Get-ProjectPrefix)-$Name" 2>$null)
}

# Docker Desktop 的安装位置：默认装给所有用户，也可以只装给当前用户
function Get-DockerDesktopExe {
    return @("$env:ProgramFiles\Docker\Docker\Docker Desktop.exe", "$env:LOCALAPPDATA\Programs\DockerDesktop\Docker Desktop.exe") |
        Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
}

# 启动器开着的时候才装 Docker：本进程的 PATH 还是旧的，找不到 docker 命令，这里补上（子进程会继承）
function Update-DockerPath {
    if (Get-Command docker -ErrorAction SilentlyContinue) { return }
    $exe = Get-DockerDesktopExe
    if (-not $exe) { return }
    $bin = Join-Path (Split-Path -Parent $exe) 'resources\bin'
    if (Test-Path -LiteralPath $bin) { $env:PATH = "$env:PATH;$bin" }
}

# 单线程服务访问 Docker 要限时。边读边等待，批量 inspect 时不能让输出管道写满。
function Invoke-DockerRead([string]$Arguments, [int]$TimeoutMs) {
    if ($TimeoutMs -le 0) { throw [TimeoutException]::new() }
    $cmd = Get-Command docker.exe -ErrorAction Stop | Select-Object -First 1
    $psi = New-Object Diagnostics.ProcessStartInfo $cmd.Source, $Arguments
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    $p = [Diagnostics.Process]::Start($psi)
    try {
        $output = $p.StandardOutput.ReadToEndAsync()
        if (-not $p.WaitForExit($TimeoutMs)) {
            try { $p.Kill() } catch { }
            throw [TimeoutException]::new()
        }
        if ($p.ExitCode -ne 0) { throw 'Docker 查询失败' }
        return $output.Result.Trim()
    } finally { $p.Dispose() }
}

# 返回「核数|内存字节」；没启动返回空串；超时返回 starting
function Get-DockerInfo([int]$TimeoutMs = 5000) {
    try {
        $out = Invoke-DockerRead 'info --format "{{.NCPU}}|{{.MemTotal}}"' $TimeoutMs
        # Docker 没启动时也可能正常返回，内容是 0|0
        if ($out -match '^[1-9]\d*\|\d+$') { return $out }
    } catch [TimeoutException] { return 'starting' } catch { }
    return ''
}

# 装了没启动和根本没装要分开提示
function Test-DockerInstalled {
    return [bool]((Get-Command docker -ErrorAction SilentlyContinue) -or (Get-DockerDesktopExe))
}

function Get-NeedDockerMessage {
    if (-not (Test-DockerInstalled)) { return '还没有安装 Docker Desktop，请先下载安装并打开，再新建或认领环境' }
    return '请先启动 Docker Desktop，再新建或认领环境（需要检查是否和已有环境冲突）'
}

# work → work-2 → work-3；中文等不能当标识的用 env-2、env-3…；Docker 没运行时查不了，返回空串
function Get-UniqueInstanceName([string]$Wanted) {
    if ((Get-DockerInfo) -notmatch '\|') { return '' }
    if ($Wanted -cmatch '^[a-z0-9][a-z0-9\-]{0,15}$' -and $Wanted -notin @('default', 'all')) {
        $base = $Wanted; $nm = $Wanted; $idx = 2
    } else {
        $base = 'env'; $nm = 'env-2'; $idx = 3
    }
    while (Test-InstanceNameTaken $nm) { $nm = "$base-$idx"; $idx++ }
    return $nm
}

function Get-LocalEnvFiles {
    $files = @(Join-Path $Root '.env')
    $dir = Join-Path $Root 'instances'
    if (Test-Path -LiteralPath $dir) { $files += @(Get-ChildItem -LiteralPath $dir -Directory | ForEach-Object { Join-Path $_.FullName '.env' }) }
    return @($files | Where-Object { Test-Path -LiteralPath $_ })
}

# 当前环境已经持有的端口可以继续用，但别的环境即使停着也优先保留。
function Get-PortUsage([string]$OwnFile = '', [string[]]$Projects = @(), [string]$Volume = '') {
    $used = @{}; $own = @{}; $found = $false; $others = $false
    $defaultPort = if ((Get-ProjectPrefix) -eq 'goldcage-author') { 3317 } else { 3000 }
    foreach ($f in (Get-LocalEnvFiles)) {
        $isOwn = $f -eq $OwnFile
        if (-not $isOwn) { $others = $true }
        $ports = if ($isOwn) { $own } else { $used }
        foreach ($path in @($f, (Join-Path (Split-Path -Parent $f) '.settings-pending'))) {
            if ($isOwn -and $path -ne $f) { continue }
            $map = Read-EnvMap $path
            if ($map.DESKTOP_PORT -match '^[0-9]{1,5}$') { $ports[[int]$map.DESKTOP_PORT] = $true }
            elseif ($path -eq $f) { $ports[$defaultPort] = $true }
            foreach ($pair in (($map.BOX_EXTRA_PORTS -replace ' *: *', ':') -split '[,， ]+')) {
                if ($pair -match '^([0-9]{1,5})(?::[0-9]{1,5})?$') { $ports[[int]$Matches[1]] = $true }
            }
        }
    }

    # 批量检查容器（含已停止的）和数据卷。只拼接来自 Docker 且格式已核实的标识。
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $ids = Invoke-DockerRead 'ps -aq' 3000
    if ($ids) {
        if ($ids -notmatch '\A[0-9a-f]+(?:\r?\n[0-9a-f]+)*\z') { throw '容器标识无效' }
        $fmt = '{{with .Config.Labels}}{{index . \"com.docker.compose.project\"}}|{{index . \"com.docker.compose.service\"}}|' +
               '{{index . \"com.docker.compose.project.working_dir\"}}{{else}}||{{end}}|' +
               '{{range .Mounts}}{{if and (eq .Destination \"/config\") (eq .Type \"volume\")}}{{.Name}}{{end}}{{end}}|' +
               '{{range .HostConfig.PortBindings}}{{range .}}{{.HostPort}} {{end}}{{end}}{{range .NetworkSettings.Ports}}{{range .}}{{.HostPort}} {{end}}{{end}}'
        $lines = Invoke-DockerRead ('inspect -f "' + $fmt + '" ' + ($ids -replace '\r?\n', ' ')) (3000 - $timer.ElapsedMilliseconds)
        foreach ($line in ($lines -split '\r?\n')) {
            $pj, $service, $workDir, $data, $bindings = $line -split '\|', 5
            $isOwn = $pj -in $Projects
            if ($service -in @('desktop','net') -and $pj -match '^(goldcage|claudebox)(-|$)') {
                if ($isOwn) {
                    $found = $true
                    if ($service -eq 'desktop' -and $data -and -not $Volume) { $Volume = $data }
                } else { $others = $true }
            }
            $ports = if ($isOwn) { $own } else { $used }
            foreach ($m in [regex]::Matches($bindings, '[0-9]+')) { $ports[[int]$m.Value] = $true }
        }
    }
    if (-not $Volume -and $Projects.Count) {
        $Volume = if ($Projects -contains 'claudebox') { 'desktop_config' } else { "desktop-$(Split-Path -Leaf (Split-Path -Parent $OwnFile))_config" }
    }
    $vols = Invoke-DockerRead 'volume ls -q --filter label=goldcage.port' (3000 - $timer.ElapsedMilliseconds)
    if ($vols) {
        if ($vols -notmatch '\A[A-Za-z0-9][A-Za-z0-9_.-]*(?:\r?\n[A-Za-z0-9][A-Za-z0-9_.-]*)*\z') { throw '数据卷名称无效' }
        $lines = Invoke-DockerRead ('volume inspect -f "{{.Name}}|{{index .Labels \"goldcage.port\"}}" ' + ($vols -replace '\r?\n', ' ')) (3000 - $timer.ElapsedMilliseconds)
        foreach ($line in ($lines -split '\r?\n')) {
            if ($line -notmatch '^([^|]+)\|([0-9]{1,5})$') { continue }
            $p = [int]$Matches[2]
            if ($Matches[1] -ceq $Volume) { $own[$p] = $true } else { $used[$p] = $true }
        }
    }
    foreach ($ep in [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners()) {
        if (-not $own.ContainsKey($ep.Port)) { $used[$ep.Port] = $true }
    }
    return @{ used = $used; found = $found; others = $others }
}

function Get-FreeDesktopPort {
    $used = (Get-PortUsage).used
    $p = 3101
    while ($used.ContainsKey($p)) { $p++ }
    return $p
}

function Get-ProjectPrefix {
    $cy = Join-Path $Root 'compose.yaml'
    if (Test-Path -LiteralPath $cy) {
        $raw = Get-Content -LiteralPath $cy -Raw -Encoding UTF8
        if ($raw -match '(?m)^name:\s*([A-Za-z0-9_\-]+)') { return $Matches[1] }
    }
    return 'goldcage'
}

function Get-HostDefaultDirs {
    $prof = ($env:USERPROFILE -replace '\\', '/').TrimEnd('/')
    $deskRaw = [Environment]::GetFolderPath('Desktop')
    $desk = if ($deskRaw -and (Test-Path -LiteralPath $deskRaw -PathType Container)) { ($deskRaw -replace '\\', '/').TrimEnd('/') } else { '' }
    $dlRaw = Join-Path $env:USERPROFILE 'Downloads'
    $dl = if (Test-Path -LiteralPath $dlRaw -PathType Container) { ($dlRaw -replace '\\', '/').TrimEnd('/') } else { '' }
    $code = if (Test-Path -LiteralPath 'D:\') { 'D:/code' } else { "$prof/code" }
    return [ordered]@{
        code_dir      = $code
        desktop_dir   = $desk
        downloads_dir = $dl
        skills_dir    = "$prof/.agents/skills"
    }
}

function Test-LocalSocksPort([int]$P) {
    $c = New-Object Net.Sockets.TcpClient
    try {
        if (-not ($c.ConnectAsync('127.0.0.1', $P).Wait(150) -and $c.Connected)) { return $false }
        $s = $c.GetStream()
        $s.WriteTimeout = 150
        $s.ReadTimeout  = 180
        $s.Write([byte[]](5, 1, 0), 0, 3)
        $buf = New-Object byte[] 2
        $n = $s.Read($buf, 0, 2)
        return ($n -eq 2 -and $buf[0] -eq 5 -and ($buf[1] -eq 0 -or $buf[1] -eq 2))
    } catch { return $false } finally { $c.Close() }
}

function Get-DetectedLocalProxyPort([bool]$PreferAuthor = $false) {
    $cands = New-Object System.Collections.Generic.List[int]
    if ($PreferAuthor) { [void]$cands.Add(3066) }
    try {
        $ie = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction SilentlyContinue
        if ($ie -and $ie.ProxyServer) {
            foreach ($m in [regex]::Matches([string]$ie.ProxyServer, ':([0-9]{2,5})')) {
                $p = [int]$m.Groups[1].Value
                if ($p -ge 1 -and $p -le 65535 -and -not $cands.Contains($p)) { [void]$cands.Add($p) }
            }
        }
    } catch { }
    foreach ($p in @(7890, 7897, 7891, 10808, 10809, 20170, 1080, 3066)) {
        if (-not $cands.Contains($p)) { [void]$cands.Add($p) }
    }
    foreach ($p in $cands) {
        if (Test-LocalSocksPort $p) { return "$p" }
    }
    return ''
}

function New-X25519KeyPair {
    Add-Type -AssemblyName System.Numerics -ErrorAction Stop
    $k = New-Object byte[] 32
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($k) } finally { $rng.Dispose() }
    $k[0]  = [byte]($k[0] -band 248)
    $k[31] = [byte](($k[31] -band 127) -bor 64)
    $privB64 = [Convert]::ToBase64String($k)

    $P   = ([System.Numerics.BigInteger]::One -shl 255) - 19
    $A24 = [System.Numerics.BigInteger]::new(121665)
    $x1  = [System.Numerics.BigInteger]::new(9)
    $x2  = [System.Numerics.BigInteger]::One
    $z2  = [System.Numerics.BigInteger]::Zero
    $x3  = [System.Numerics.BigInteger]::new(9)
    $z3  = [System.Numerics.BigInteger]::One
    $swap = 0

    for ($t = 254; $t -ge 0; $t--) {
        $kt = ([int]$k[$t -shr 3] -shr ($t -band 7)) -band 1
        $swap = $swap -bxor $kt
        if ($swap -ne 0) {
            $tmp = $x2; $x2 = $x3; $x3 = $tmp
            $tmp = $z2; $z2 = $z3; $z3 = $tmp
        }
        $swap = $kt
        $A  = ($x2 + $z2) % $P
        $AA = ($A * $A) % $P
        $B  = ($x2 - $z2) % $P; if ($B.Sign -lt 0) { $B += $P }
        $BB = ($B * $B) % $P
        $E  = ($AA - $BB) % $P; if ($E.Sign -lt 0) { $E += $P }
        $C  = ($x3 + $z3) % $P
        $D  = ($x3 - $z3) % $P; if ($D.Sign -lt 0) { $D += $P }
        $DA = ($D * $A) % $P
        $CB = ($C * $B) % $P
        $sum = ($DA + $CB) % $P
        $x3 = ($sum * $sum) % $P
        $dif = ($DA - $CB) % $P; if ($dif.Sign -lt 0) { $dif += $P }
        $z3 = ($x1 * (($dif * $dif) % $P)) % $P
        $x2 = ($AA * $BB) % $P
        $z2 = ($E * (($AA + $A24 * $E) % $P)) % $P
    }
    if ($swap -ne 0) {
        $tmp = $x2; $x2 = $x3; $x3 = $tmp
        $tmp = $z2; $z2 = $z3; $z3 = $tmp
    }
    $zInv = [System.Numerics.BigInteger]::ModPow($z2, $P - 2, $P)
    $res  = ($x2 * $zInv) % $P
    if ($res.Sign -lt 0) { $res += $P }
    $le = $res.ToByteArray()
    $pub = New-Object byte[] 32
    [Array]::Copy($le, 0, $pub, 0, [Math]::Min(32, $le.Length))
    return @{ priv = $privB64; pub = [Convert]::ToBase64String($pub) }
}

function Invoke-GenerateWarp($Body) {
    try { $kp = New-X25519KeyPair }
    catch { return @{ ok = $false; error = "生成 WireGuard 密钥失败：$($_.Exception.Message)" } }

    $tos = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
    $payloadObj = [ordered]@{
        key           = $kp.pub
        install_id    = ''
        fcm_token     = ''
        tos           = $tos
        model         = 'PC'
        serial_number = ''
        locale        = 'en_US'
    }
    $payload = $payloadObj | ConvertTo-Json -Compress
    $regUrl = 'https://api.cloudflareclient.com/v0a2158/reg'
    $curl = Join-Path $env:SystemRoot 'System32\curl.exe'
    $tmpPayload = Join-Path ([IO.Path]::GetTempPath()) ("gc-warp-" + [guid]::NewGuid().ToString('N') + ".json")
    [IO.File]::WriteAllText($tmpPayload, $payload, (New-Object Text.UTF8Encoding($false)))

    $respRaw = ''
    $bName = ''; $tmpMix = ''
    try {
        $baseArgs = @('-fsSL', '-m', '8', '-X', 'POST',
            '-H', 'Content-Type: application/json',
            '-H', 'Accept: application/json',
            '-H', 'CF-Client-Version: a-6.10-2158',
            '-H', 'User-Agent: okhttp/3.12.1',
            '--data-binary', "@$tmpPayload", $regUrl)

        # 1) 直连或本机 TUN
        $out = (& $curl @baseArgs 2>$null) -join "`n"
        if ($LASTEXITCODE -eq 0 -and $out -match '"config"\s*:') { $respRaw = $out }

        # 2) 借道表单当前填写的前置代理
        if (-not $respRaw -and $Body) {
            $bMode = [string]$Body.mode
            if ($bMode -eq 'port' -and $Body.port) {
                $cp = (([string]$Body.port).Trim() -replace '^[A-Za-z0-9]+://', '').TrimEnd('/')
                $px = if ($cp -match '^\d{1,5}$') { "127.0.0.1:$cp" } elseif ($cp -match '^([^:]+):(\d{1,5})$') {
                    $h = if ($Matches[1] -in @('localhost','host.docker.internal')) { '127.0.0.1' } else { $Matches[1] }
                    "${h}:$($Matches[2])"
                } else { '' }
                if ($px) {
                    $out = (& $curl '--socks5-hostname' $px @baseArgs 2>$null) -join "`n"
                    if ($LASTEXITCODE -eq 0 -and $out -match '"config"\s*:') { $respRaw = $out }
                }
            } elseif ($bMode -eq 'node' -and $Body.node_url -and ([string]$Body.node_url -notmatch '(?i)\[Interface\]')) {
                $tmpMix = Join-Path ([IO.Path]::GetTempPath()) ("gc-warpsb-" + [guid]::NewGuid().ToString('N') + ".json")
                $bp = 18940; while ($bp -lt 18995 -and (Test-LocalPort $bp)) { $bp++ }
                $nurl = [string]$Body.node_url; $subn = [string]$Body.sub_node
                $rOk = $false
                if ($nurl -match '^(?i)https?://.+/.+') {
                    $stmp = "$tmpMix.sub"
                    & $curl -fsSL -m 10 -A 'sing-box/1.14' $nurl -o $stmp 2>$null
                    $sel = if ($subn) { $subn } else { '1' }
                    & powershell -NoProfile -ExecutionPolicy Bypass -File $RenderScript -Mode node -SubFile $stmp -Select $sel -MixedOnly 1080 -Out $tmpMix *> $null
                    $rOk = ($LASTEXITCODE -eq 0)
                    Remove-Item -LiteralPath $stmp -Force -ErrorAction SilentlyContinue
                } else {
                    & powershell -NoProfile -ExecutionPolicy Bypass -File $RenderScript -Mode node -Uri $nurl -MixedOnly 1080 -Out $tmpMix *> $null
                    $rOk = ($LASTEXITCODE -eq 0)
                }
                if ($rOk -and (Test-Path -LiteralPath $tmpMix)) {
                    $bName = "goldcage-warp-$PID-" + (Get-Random -Minimum 1000 -Maximum 9999)
                    $mSrc = ($tmpMix -replace '\\', '/')
                    docker run -d --rm --name $bName --add-host "host.docker.internal:host-gateway" -p "127.0.0.1:${bp}:1080" -v "${mSrc}:/etc/sing-box/config.json:ro" ghcr.io/sagernet/sing-box:latest run -c /etc/sing-box/config.json *> $null
                    for ($w = 0; $w -lt 25; $w++) { if (Test-LocalSocksPort $bp) { break }; Start-Sleep -Milliseconds 200 }
                    $out = (& $curl '--socks5-hostname' "127.0.0.1:$bp" @baseArgs 2>$null) -join "`n"
                    if ($LASTEXITCODE -eq 0 -and $out -match '"config"\s*:') { $respRaw = $out }
                }
            }
        }

        # 3) 尝试自动识别的本机 SOCKS5 端口
        if (-not $respRaw) {
            $det = Get-DetectedLocalProxyPort ((Get-ProjectPrefix) -eq 'goldcage-author')
            if ($det) {
                $out = (& $curl '--socks5-hostname' "127.0.0.1:$det" @baseArgs 2>$null) -join "`n"
                if ($LASTEXITCODE -eq 0 -and $out -match '"config"\s*:') { $respRaw = $out }
            }
        }
    } finally {
        if ($bName) { try { docker rm -f $bName *> $null } catch { } }
        if ($tmpMix) { Remove-Item -LiteralPath $tmpMix -Force -ErrorAction SilentlyContinue }
        Remove-Item -LiteralPath $tmpPayload -Force -ErrorAction SilentlyContinue
    }

    if (-not $respRaw) {
        return @{ ok = $false; error = '连接 Cloudflare 注册接口失败，请先打开本机代理或先在上方填好前置节点后再试' }
    }
    try {
        $data = $respRaw | ConvertFrom-Json -ErrorAction Stop
        $cfg = $data.config
        if (-not $cfg) { throw '缺少 config 字段' }
        $v4 = [string]$cfg.interface.addresses.v4
        $v6 = [string]$cfg.interface.addresses.v6
        if (-not $v4) { throw '缺少内网地址' }
        if ($v4 -notmatch '/') { $v4 = "$v4/32" }
        if ($v6 -and $v6 -notmatch '/') { $v6 = "$v6/128" }
        $peer0 = if ($cfg.peers -and @($cfg.peers).Count -gt 0) { $cfg.peers[0] } else { $null }
        $peerPub = if ($peer0 -and $peer0.public_key) { [string]$peer0.public_key } else { 'bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=' }
        $epHost = if ($peer0 -and $peer0.endpoint -and $peer0.endpoint.host) { [string]$peer0.endpoint.host } else { 'engage.cloudflareclient.com:2408' }
        $epHost = $epHost -replace ':0$', ':2408'
        if ($epHost -notmatch ':\d+$') { $epHost = "${epHost}:2408" }
        $resLine = ''
        if ($cfg.client_id) {
            $cidBytes = [Convert]::FromBase64String([string]$cfg.client_id)
            if ($cidBytes.Length -ge 3) {
                $resLine = "Reserved = [$($cidBytes[0]), $($cidBytes[1]), $($cidBytes[2])]`n"
            }
        }
        $addrLine = if ($v6) { "$v4, $v6" } else { $v4 }
        $conf = "# Cloudflare-WARP`n[Interface]`nPrivateKey = $($kp.priv)`nAddress = $addrLine`nDNS = 1.1.1.1`nMTU = 1280`n`n[Peer]`nPublicKey = $peerPub`nEndpoint = $epHost`nAllowedIPs = 0.0.0.0/0, ::/0`n$resLine"
        return @{ ok = $true; conf = $conf; endpoint = $epHost; address = $v4 }
    } catch {
        return @{ ok = $false; error = "解析 Cloudflare WARP 配置失败：$($_.Exception.Message)" }
    }
}

function Ensure-DefaultDirIfNeeded($Value) {
    if ($Value -isnot [string] -or -not $Value.Trim()) { return }
    $norm = $Value.Trim().Replace('\', '/').TrimEnd('/')
    $defs = Get-HostDefaultDirs
    foreach ($v in $defs.Values) {
        if ($v -and $norm -ieq $v) {
            try { New-Item -ItemType Directory -Force -Path $norm -ErrorAction SilentlyContinue | Out-Null } catch { }
            break
        }
    }
}

function Get-EnvSettings($Map, [int]$DefaultPort) {
    $mem = 8   # compose.yaml 的 MEM_LIMIT 缺省值
    if ($Map.MEM_LIMIT -match '^([0-9]+)([gm])$') {
        $mem = [int]$Matches[1]
        if ($Matches[2] -eq 'm') { $mem = [int]($mem / 1024) }
    }
    return [ordered]@{
        mem_gb          = $mem
        scale           = $(if ($Map.BOX_SCALE -eq '1') { '1' } else { '2' })
        quality         = $(if ($Map.BOX_FULLCOLOR -eq 'true') { 'full' } else { 'standard' })
        hostrun_enabled = ($Map.HOSTRUN_ENABLED -ne '0')
        skills_dir      = [string]$Map.SKILLS_DIR
        desktop_dir     = [string]$Map.DESKTOP_DIR
        downloads_dir   = [string]$Map.DOWNLOADS_DIR
        code_dir        = [string]$Map.CODE_DIR
        desktop_port    = $(if ($Map.DESKTOP_PORT) { [int]$Map.DESKTOP_PORT } else { $DefaultPort })
        extra_ports     = [string]$Map.BOX_EXTRA_PORTS
    }
}

function ConvertTo-SharedDir {
    param($Value)
    if ($Value -isnot [string] -or $Value -match '[\p{Cc}$"''#\x60]') { throw '目录不能包含特殊符号或控制字符' }
    $dir = $Value.Trim().Replace('\', '/')
    if (-not $dir) { return '' }
    if ($dir -notmatch '^[A-Za-z]:/[^:]*$') { throw '请填写完整的目录路径，例如 D:/code' }
    try { $dir = [IO.Path]::GetFullPath($dir).Replace('\', '/').TrimEnd('/') }
    catch { throw '目录路径无效' }
    if ($dir.Length -le 2 -or $dir -eq $env:USERPROFILE.Replace('\', '/').TrimEnd('/')) {
        throw '不能共享整个磁盘或用户主目录'
    }
    if (-not [IO.Directory]::Exists($dir)) { throw '找不到这个目录，请检查路径' }
    return $dir
}

function ConvertTo-ExtraPorts($Value, $DesktopPort, $Used) {
    if ($Value -isnot [string]) { throw '请填写端口号，多个端口用逗号分隔' }
    $raw = $Value.Trim(' ') -replace ' *: *', ':' -replace ' *[,，] *', ',' -replace ' +', ','
    if (-not $raw) { return '' }
    $pairs = $raw -split ','
    if ($pairs.Count -gt 10) { throw '最多可以添加 10 个端口' }
    $extra = @(); $seen = @{}
    foreach ($pair in $pairs) {
        if ($pair -notmatch '\A([0-9]{1,5})(?::([0-9]{1,5}))?\z') { throw '请按 3777,8080:3000 的格式填写' }
        $hp = [int]$Matches[1]
        $target = $Matches[2]
        $cp = if ($target) { [int]$target } else { $hp }
        if ($hp -lt 1024 -or $hp -gt 65535 -or $cp -lt 1 -or $cp -gt 65535) { throw '本机端口范围为 1024 到 65535，容器端口范围为 1 到 65535' }
        if ($hp -eq $DesktopPort -or $seen[$hp]) { throw "本机端口 $hp 与桌面端口或其他端口重复" }
        if ($Used.ContainsKey($hp)) { throw "端口 $hp 已被占用" }
        $seen[$hp] = $true
        if ($target) { $extra += "${hp}:$cp" } else { $extra += "$hp" }
    }
    return ($extra -join ',')
}

function Save-Settings($Request) {
    $ErrorActionPreference = 'Stop'
    $name = $Request.instance
    if ($name -is [string] -and ($name -like 'ext:*' -or $Request.is_external)) {
        return @{ ok = $false; error = '请到创建这个环境的文件夹里修改设置'; errors = @{} }
    }
    if ($name -isnot [string] -or $name -cnotmatch '\A[a-zA-Z0-9][a-zA-Z0-9_-]*\z') {
        return @{ ok = $false; error = '找不到这个环境'; errors = @{} }
    }
    $dir = if ($name -eq 'default') { $Root } else { Join-Path $Root "instances\$name" }
    $ef = Join-Path $dir '.env'
    if (-not (Test-Path -LiteralPath $ef -PathType Leaf)) {
        return @{ ok = $false; error = '找不到这个环境'; errors = @{} }
    }
    Update-DockerPath
    if ((Get-DockerInfo 2000) -notmatch '^[0-9]+\|([0-9]+)$') {
        return @{ ok = $false; error = '请先启动 Docker，再修改设置'; errors = @{} }
    }
    $maxGb = [int]([math]::Round(([double]$Matches[1]) / 1GB))
    $em = Read-EnvMap $ef
    $prefix = Get-ProjectPrefix
    $projects = @("$prefix-$name")
    if ($name -eq 'default') { $projects = @($prefix, 'claudebox') }
    try { $usage = Get-PortUsage $ef $projects $em.DATA_VOLUME }
    catch { return @{ ok = $false; error = '无法检查端口占用，请确认 Docker 已启动后重试'; errors = @{} } }
    # 与 /api/state 一样，忽略启动器自动复制、从没配置过的默认模板。
    if ($name -eq 'default' -and -not $usage.found -and -not (Test-DefaultConfigured) -and ($usage.others -or (Test-EnvUntouched))) {
        return @{ ok = $false; error = '找不到这个环境'; errors = @{} }
    }

    $defaultPort = if ($prefix -eq 'goldcage-author') { 3317 } else { 3000 }
    $active = Get-EnvSettings $em $defaultPort
    $changes = [ordered]@{}; $errors = @{}
    $mem = $Request.mem_gb
    if (($mem -isnot [int] -and $mem -isnot [long]) -or $mem -lt 4 -or $mem -gt $maxGb) {
        $errors.mem_gb = if ($maxGb -lt 4) { '请先给 Docker 分配至少 4 GB 内存' } else { "请填写 4 到 $maxGb 之间的整数" }
    } elseif ($mem -ne $active.mem_gb) { $changes.MEM_LIMIT = "${mem}g" }
    if ($Request.scale -isnot [string] -or $Request.scale -cnotmatch '\A[12]\z') { $errors.scale = '请选择 1 倍或 2 倍' }
    elseif ($Request.scale -ne $active.scale) { $changes.BOX_SCALE = $Request.scale }
    if ($Request.quality -isnot [string] -or $Request.quality -cnotmatch '\A(standard|full)\z') { $errors.quality = '请选择标准或全彩画质' }
    elseif ($Request.quality -ne $active.quality) { $changes.BOX_FULLCOLOR = if ($Request.quality -eq 'full') { 'true' } else { 'false' } }

    $dp = $Request.desktop_port
    if (($dp -isnot [int] -and $dp -isnot [long]) -or $dp -lt 1024 -or $dp -gt 65535) {
        $errors.desktop_port = '桌面端口必须是 1024 到 65535 之间的整数'
        $dp = 0
    } elseif ($usage.used.ContainsKey([int]$dp)) { $errors.desktop_port = "端口 $dp 已被占用" }
    elseif ($dp -ne $active.desktop_port) { $changes.DESKTOP_PORT = "$dp" }

    try {
        $normalized = ConvertTo-ExtraPorts $Request.extra_ports $dp $usage.used
        if ($normalized -ne $active.extra_ports) { $changes.BOX_EXTRA_PORTS = $normalized }
    } catch { $errors.extra_ports = $_.Exception.Message }

    $curHr = ($em.HOSTRUN_ENABLED -ne '0')
    if ($null -ne $Request.hostrun_enabled) {
        $wantHr = [bool]$Request.hostrun_enabled
        if ($wantHr -ne $curHr) { $changes.HOSTRUN_ENABLED = $(if ($wantHr) { '1' } else { '0' }) }
    }

    $dirs = [ordered]@{}; $changed = $false
    foreach ($field in @('skills_dir','desktop_dir','downloads_dir','code_dir')) {
        if (-not $Request.PSObject.Properties[$field]) { continue }
        try {
            Ensure-DefaultDirIfNeeded $Request.$field
            $value = ConvertTo-SharedDir $Request.$field
            $dirs[$field.ToUpperInvariant()] = $value
            if ($value -ne $active[$field].Replace('\', '/').TrimEnd('/')) { $changed = $true }
        } catch { $errors[$field] = $_.Exception.Message }
    }
    # 开关互通时也要记下目录选择：否则留空的目录会在下次启动时被填回默认路径
    if ($changed -or ($dirs.Count -and $changes.Contains('HOSTRUN_ENABLED'))) {
        foreach ($key in $dirs.Keys) { $changes[$key] = $dirs[$key] }
        $changes.BOX_DIRS_SET = '1'
    }
    if ($errors.Count) { return @{ ok = $false; error = '请检查标出的设置'; errors = $errors } }

    $pending = Join-Path $dir '.settings-pending'
    if ($changes.Count) {
        $lines = foreach ($key in $changes.Keys) { "$key=$($changes[$key])" }
        $tmp = "$pending.$([guid]::NewGuid().ToString('N')).tmp"
        try {
            [IO.File]::WriteAllText($tmp, (($lines -join "`n") + "`n"), (New-Object Text.UTF8Encoding($false)))
            if ([IO.File]::Exists($pending)) { [IO.File]::Replace($tmp, $pending, [NullString]::Value) }
            else { [IO.File]::Move($tmp, $pending) }
        } finally { [IO.File]::Delete($tmp) }
    } else { [IO.File]::Delete($pending) }
    return @{ ok = $true }
}

function Get-LauncherState {
    $prefix = Get-ProjectPrefix
    $defEnvPath = Join-Path $Root '.env'
    $exPath     = Join-Path $Root '.env.example'
    if (-not (Test-Path -LiteralPath $defEnvPath) -and (Test-Path -LiteralPath $exPath)) {
        Copy-Item -LiteralPath $exPath -Destination $defEnvPath
    }
    $defMap = Read-EnvMap $defEnvPath

    $author = $false
    if ($defMap['LICENSE_KEY']) {
        $sha = [Security.Cryptography.SHA256]::Create()
        $bytes = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes("goldcage:" + $defMap['LICENSE_KEY']))
        $hex = -join ($bytes | ForEach-Object { $_.ToString('x2') })
        if ($hex -eq '76e07f789a5074dc0fb094b45fc53f34887083f9656dc41f3f199ed703e89a4d') { $author = $true }
    }

    $dRun = $false; $dStarting = $false; $ncpu = 0; $memGb = 0; $imgReady = $false
    Update-DockerPath
    if (Get-Command docker -ErrorAction SilentlyContinue) {
        try {
            $di = Get-DockerInfo
            if ($di -eq 'starting') { $dStarting = $true }
            if ($di -match '^(\d+)\|(\d+)$') {
                $dRun = $true
                $ncpu = [int]$Matches[1]
                $memGb = [int]([math]::Round(([double]$Matches[2]) / 1GB))
                $imgName = if ($defMap['DESKTOP_IMAGE']) { $defMap['DESKTOP_IMAGE'] } elseif ($prefix -eq 'goldcage-author') { 'goldcage-author-desktop:local' } else { 'goldcage-desktop:latest' }
                docker image inspect $imgName *> $null
                if ($LASTEXITCODE -eq 0) { $imgReady = $true }
            }
        } catch { }
    }

    $names = @('default')
    $instDir = Join-Path $Root 'instances'
    if (Test-Path -LiteralPath $instDir -PathType Container) {
        foreach ($d in (Get-ChildItem -LiteralPath $instDir -Directory | Sort-Object Name)) {
            if (Test-Path -LiteralPath (Join-Path $d.FullName '.env')) { $names += $d.Name }
        }
    }

    $instList = New-Object System.Collections.Generic.List[object]
    $usedVols = @{}
    $seenProjs = @{}
    $discProjs = @{}

    if ($dRun) {
        try {
            $psLines = @(docker ps -a --format (ConvertTo-NativeArg '{{.ID}}|{{.State}}|{{.Label "com.docker.compose.project"}}|{{.Label "com.docker.compose.service"}}|{{.Label "com.docker.compose.project.working_dir"}}') 2>$null)
            foreach ($ln in $psLines) {
                $sp = $ln -split '\|', 5
                if ($sp.Count -lt 5) { continue }
                $cid = $sp[0]; $cst = $sp[1]; $pj = $sp[2]; $svc = $sp[3]; $wd = $sp[4]
                if ($pj -notmatch '^(goldcage|claudebox)(-[A-Za-z0-9_\-]+)?$') { continue }
                if ($svc -notin @('desktop', 'net')) { continue }
                if (-not $discProjs.ContainsKey($pj)) { $discProjs[$pj] = @{ project = $pj; workdir = $wd; running = $false } }
                if ($wd -and -not $discProjs[$pj].workdir) { $discProjs[$pj].workdir = $wd }
                if ($svc -eq 'desktop') {
                    $discProjs[$pj].desktop_cid = $cid
                    if ($cst -eq 'running') { $discProjs[$pj].running = $true }
                    try {
                        $ins = (docker inspect $cid 2>$null | ConvertFrom-Json)[0]
                        foreach ($m in $ins.Mounts) { if ($m.Destination -eq '/config') { $discProjs[$pj].data_volume = $(if ($m.Name) { [string]$m.Name } else { [string]$m.Source }) } }
                        if ($cst -eq 'running') {
                            $meta = (docker exec $cid sh -c (ConvertTo-NativeArg 'v=""; p=""; [ -r /config/.identity ] && { v=$(grep -E "^VENDOR=" /config/.identity | head -n1 | cut -d= -f2- | sed "s/\\\\ / /g"); p=$(grep -E "^PRODUCT=" /config/.identity | head -n1 | cut -d= -f2- | sed "s/\\\\ / /g"); }; [ -r /config/.region ] && . /config/.region 2>/dev/null; [ -z "$SAVED_TZ" ] && [ -r /etc/timezone ] && SAVED_TZ=$(cat /etc/timezone); printf "%s|%s|%s|%s|%s|%s\n" "${v}${p:+ $p}" "$SAVED_IP" "$SAVED_COUNTRY" "$SAVED_CITY" "$SAVED_TZ" "$SAVED_LANG"') 2>$null) -join ''
                            $mp = $meta -split '\|', 6
                            if ($mp.Count -ge 6) {
                                $discProjs[$pj].hw = ($mp[0] -replace '\\ ', ' '); $discProjs[$pj].ip = $mp[1]; $discProjs[$pj].cc = $mp[2]
                                $discProjs[$pj].city = $mp[3]; $discProjs[$pj].tz = $mp[4]; $discProjs[$pj].lang = $mp[5]
                            }
                        }
                    } catch { }
                } elseif ($svc -eq 'net') {
                    try {
                        $ins = (docker inspect $cid 2>$null | ConvertFrom-Json)[0]
                        $discProjs[$pj].hostname = [string]$ins.Config.Hostname
                        $p3000 = $ins.NetworkSettings.Ports.'3000/tcp'
                        if ($p3000 -and $p3000[0].HostPort) { $discProjs[$pj].host_port = [int]$p3000[0].HostPort }
                        foreach ($m in $ins.Mounts) { if ($m.Destination -eq '/etc/sing-box/config.json' -and $m.Source) { $discProjs[$pj].sb_path = [string]$m.Source } }
                    } catch { }
                }
            }
        } catch { }
    }

    $runCnt = 0; $stopCnt = 0
    $defPort = if ($prefix -eq 'goldcage-author') { 3317 } else { 3000 }

    foreach ($nm in $names) {
        $proj = if ($nm -eq 'default') { $prefix } else { "$prefix-$nm" }
        $dinfo = if ($discProjs.ContainsKey($proj)) { $discProjs[$proj] } elseif ($nm -eq 'default' -and $discProjs.ContainsKey('claudebox')) { $discProjs['claudebox'] } else { $null }
        $seenProjs[$proj] = $true
        if ($nm -eq 'default' -and $discProjs.ContainsKey('claudebox')) { $seenProjs['claudebox'] = $true }

        $ef = if ($nm -eq 'default') { $defEnvPath } else { Join-Path $instDir "$nm\.env" }
        # 默认环境没配置过（.env 还是模板原样，或者只有其他环境）：不显示它，让页面引导「新建环境」
        if ($nm -eq 'default' -and -not $dinfo -and -not (Test-DefaultConfigured) -and ($names.Count -gt 1 -or $discProjs.Count -gt 0 -or (Test-EnvUntouched))) { continue }
        $em = Read-EnvMap $ef
        $prt = if ($em['DESKTOP_PORT']) { [int]$em['DESKTOP_PORT'] } elseif ($dinfo -and $dinfo.host_port) { [int]$dinfo.host_port } else { $defPort }
        $isUp = [bool]($dinfo -and $dinfo.running)   # 只看自己的容器：端口有响应可能是别的程序占着
        if ($isUp) { $runCnt++ } else { $stopCnt++ }

        $sbRel = if ($em['SINGBOX_CONFIG']) { $em['SINGBOX_CONFIG'] } elseif ($nm -eq 'default') { './proxy/sing-box.json' } else { "./instances/$nm/sing-box.json" }
        $sbAbs = if ($dinfo -and $dinfo.sb_path -and (Test-Path -LiteralPath $dinfo.sb_path)) { $dinfo.sb_path } else { Join-Path $Root (($sbRel -replace '^\./', '') -replace '/', '\') }
        $obProto = ''; $obEp = ''; $baseProto = ''
        if (Test-Path -LiteralPath $sbAbs) {
            try {
                $j = Get-Content -LiteralPath $sbAbs -Raw -Encoding UTF8 | ConvertFrom-Json
                if ($j.outbounds -and @($j.outbounds).Count -gt 0) {
                    $ob = $j.outbounds[0]
                    $baseProto = [string]$ob.type
                    $srv = [string]$ob.server
                    $sp = if ($ob.server_port) { "$($ob.server_port)" } elseif ($ob.server_ports) { ($ob.server_ports -join ',') } else { '' }
                    $obEp = if ($srv -eq 'host.docker.internal') { "127.0.0.1:$sp" } elseif ($srv) { "${srv}:$sp" } else { '' }
                    $obProto = $baseProto
                }
                if ($j.endpoints -and @($j.endpoints).Count -gt 0) {
                    $wge = @($j.endpoints | Where-Object { $_.tag -eq 'upstream-proxy' } | Select-Object -First 1)[0]
                    if (-not $wge) { $wge = $j.endpoints[-1] }
                    if ($wge -and ([string]$wge.type).ToLowerInvariant() -eq 'wireguard') {
                        $p0 = if ($wge.peers -and @($wge.peers).Count -gt 0) { $wge.peers[0] } else { $null }
                        $wsrv = if ($p0) { [string]$p0.address } else { '' }
                        $wprt = if ($p0) { "$($p0.port)" } else { '' }
                        $wep = if ($wsrv -eq 'host.docker.internal') { "127.0.0.1:$wprt" } elseif ($wsrv) { "${wsrv}:$wprt" } else { '' }
                        if ($wge.detour -and $baseProto) {
                            $obProto = "wireguard+$baseProto"
                            $obEp = if ($wep -and $obEp) { "$wep (经 $obEp)" } elseif ($wep) { $wep } else { $obEp }
                        } else {
                            $obProto = 'wireguard'; $baseProto = 'wireguard'; $obEp = $wep
                        }
                    }
                }
            } catch { }
        }

        $pmode = if ($em['PROXY_MODE']) { $em['PROXY_MODE'] } elseif ($em['PROXY_NODE_URL']) { 'node' } elseif ($baseProto -and $baseProto -ne 'socks') { 'node' } else { 'port' }
        $pport = if ($em['PROXY_PORT']) { $em['PROXY_PORT'] } elseif ($baseProto -eq 'socks' -and $obEp -match '(?:^|经\s*)127\.0\.0\.1:(\d+)') { $Matches[1] } elseif ($prefix -eq 'goldcage-author') { '3066' } else { '7890' }
        $nurl  = [string]$em['PROXY_NODE_URL']
        $wgurl = [string]$em['PROXY_WG_URL']
        if ($pmode -ne 'custom' -and $em.ContainsKey('PROXY_MODE') -and -not $wgurl) {
            if ($obProto -match '^(?i)wireguard\+(.+)$') {
                $obProto = $Matches[1]
                if ($obEp -match '\(经\s*([^)]+)\)') { $obEp = $Matches[1] }
            } elseif ($pmode -eq 'port' -and $obProto -ne 'socks') {
                $obProto = 'socks'
                $obEp = if ($pport -match ':') { $pport } else { "127.0.0.1:$pport" }
            } elseif ($pmode -eq 'node' -and $obProto -eq 'wireguard' -and $nurl -notmatch '^(?i)(wireguard|wg)://' -and $nurl -notmatch '(?i)\[Interface\]') {
                $obProto = if ($nurl -match '^([A-Za-z0-9+.\-]+)://' -and $Matches[1] -notmatch '^(?i)https?$') { $Matches[1].ToLowerInvariant() } else { 'node' }
                $obEp = ''
            }
        }
        $wgOn = if ($pmode -ne 'custom' -and $em.ContainsKey('PROXY_MODE')) { [bool]$wgurl } else { ([bool]$wgurl -or ($obProto -match '\+')) }
        $nlabel = ''
        foreach ($candUrl in @($wgurl, $nurl)) {
            if ($candUrl -match '#(.+)$') {
                try { $nlabel = [Uri]::UnescapeDataString(($Matches[1] -replace '\+', ' ')) } catch { $nlabel = $Matches[1] }
                if ($nlabel) { break }
            }
        }
        $volName = if ($em['DATA_VOLUME']) { $em['DATA_VOLUME'] } elseif ($dinfo -and $dinfo.data_volume) { $dinfo.data_volume } elseif ($nm -eq 'default') { 'desktop_config' } else { "desktop-${nm}_config" }
        $usedVols[$volName] = $true

        $pending = Read-EnvMap (Join-Path (Split-Path -Parent $ef) '.settings-pending')
        $settingsMap = $em.Clone()
        foreach ($key in $pending.Keys) { $settingsMap[$key] = $pending[$key] }
        $instList.Add([ordered]@{
            id                    = $nm
            name                  = $nm
            display_name          = $(if ($em['BOX_DISPLAY_NAME']) { [string]$em['BOX_DISPLAY_NAME'] } else { $nm })
            note                  = [string]$em['BOX_NOTE']
            project               = $(if ($dinfo) { $dinfo.project } else { $proj })
            is_external           = $false
            discovered_label      = $(if ($dinfo) { '已匹配本机既有环境' } else { '' })
            status                = $(if ($isUp) { 'running' } else { 'stopped' })
            desktop_port          = $prt
            url                   = "http://127.0.0.1:$prt"
            proxy_mode            = $pmode
            proxy_port            = $pport
            proxy_node_url        = $nurl
            proxy_node_url_masked = (Mask-NodeUrl $nurl)
            proxy_sub_node        = [string]$em['PROXY_SUB_NODE']
            proxy_wg_url          = $wgurl
            proxy_wg_url_masked   = (Mask-NodeUrl $wgurl)
            wg_enabled            = $wgOn
            outlet_proto          = $(if ($obProto) { $obProto } elseif ($pmode -eq 'port') { 'socks5' } else { 'node' })
            outlet_endpoint       = $obEp
            outlet_label          = $nlabel
            locked_ip             = $(if ($em['BOX_LOCKED_IP']) { $em['BOX_LOCKED_IP'] } elseif ($dinfo) { [string]$dinfo.ip } else { '' })
            country               = $(if ($em['BOX_COUNTRY'] -and $em['BOX_COUNTRY'] -ne 'auto') { $em['BOX_COUNTRY'] } elseif ($dinfo -and $dinfo.cc) { [string]$dinfo.cc } else { 'auto' })
            city                  = $(if ($em['BOX_CITY']) { $em['BOX_CITY'] } elseif ($dinfo) { [string]$dinfo.city } else { '' })
            timezone              = $(if ($em['BOX_TZ'] -and $em['BOX_TZ'] -ne 'auto') { $em['BOX_TZ'] } elseif ($dinfo -and $dinfo.tz) { [string]$dinfo.tz } else { 'auto' })
            lang                  = $(if ($em['BOX_LANG'] -and $em['BOX_LANG'] -ne 'auto') { $em['BOX_LANG'] } elseif ($dinfo -and $dinfo.lang) { [string]$dinfo.lang } else { 'auto' })
            hostname              = $(if ($em['BOX_HOSTNAME']) { $em['BOX_HOSTNAME'] } elseif ($dinfo) { [string]$dinfo.hostname } else { '' })
            hardware_model        = $(if ($dinfo) { [string]$dinfo.hw } else { '' })
            data_volume           = $volName
            hostrun_enabled       = ($em['HOSTRUN_ENABLED'] -ne '0')
            scale                 = $(if ($em['BOX_SCALE']) { $em['BOX_SCALE'] } else { '2' })
            settings              = Get-EnvSettings $settingsMap $prt
            settings_pending      = ($pending.Count -gt 0)
        })
    }

    $orphans = New-Object System.Collections.Generic.List[object]
    if ($dRun) {
        try {
            foreach ($v in @(docker volume ls --format '{{.Name}}' 2>$null)) {
                $vt = "$v".Trim()
                if ($vt -match '^(claudebox-home|desktop_config|goldcage-author-home|desktop-[A-Za-z0-9_\-]+_config|goldcage-author-[A-Za-z0-9_\-]+_config)$' -and -not $usedVols.ContainsKey($vt)) {
                    $orphans.Add($vt)
                }
            }
        } catch { }
    }

    return [ordered]@{
        ok             = $true
        os             = 'windows'
        project_prefix = $prefix
        author_mode    = $author
        docker         = [ordered]@{ installed = ($dRun -or (Test-DockerInstalled)); running = $dRun; starting = $dStarting; wsl = $(if ($dRun) { 'ready' } else { Get-WslStatus }); arch = $(if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'arm64' } else { 'amd64' }); ncpu = $ncpu; mem_gb = $memGb; image_ready = $imgReady }
        summary        = [ordered]@{ total = $instList.Count; running = $runCnt; stopped = $stopCnt }
        default_dirs   = (Get-HostDefaultDirs)
        detected_port  = (Get-DetectedLocalProxyPort ($prefix -eq 'goldcage-author'))
        orphan_volumes = $orphans
        instances      = $instList
    }
}

# 某套环境的桌面容器是否在运行（默认环境含改名前的 claudebox 项目）
function Test-DesktopRunning([string]$Name) {
    try {
        Update-DockerPath
        if (-not (Get-Command docker -ErrorAction SilentlyContinue)) { return $false }
        $projects = if ($Name -eq 'default') { @((Get-ProjectPrefix), 'claudebox') } else { @("$(Get-ProjectPrefix)-$Name") }
        foreach ($pj in $projects) {
            if (docker ps -q --filter "label=com.docker.compose.project=$pj" --filter 'label=com.docker.compose.service=desktop' 2>$null) { return $true }
        }
    } catch { }
    return $false
}

function Test-LocalRebuild([string]$Name) {
    if ($Name -cnotmatch '\A[a-z0-9][a-z0-9-]*\z' -or $Name -eq 'all') { return $false }
    try {
        $dir = $Root
        $prefix = Get-ProjectPrefix
        $projects = @($prefix, 'claudebox')
        if ($prefix -ne 'goldcage') { $projects += 'goldcage' }
        if ($Name -ne 'default') {
            $dir = Join-Path $Root 'instances'
            Assert-NoLink $dir
            $dir = Join-Path $dir $Name
            Assert-NoLink $dir
            $projects = @("$prefix-$Name")
            if ($prefix -ne 'goldcage') { $projects += "goldcage-$Name" }
        }
        $file = Join-Path $dir '.env'
        Assert-NoLink $file
        if (-not [IO.File]::Exists($file)) { return $false }
        # 同名 compose 项目可能由另一个安装目录创建，不能只凭本地 .env 就重建。
        Update-DockerPath
        if (Get-Command docker.exe -ErrorAction SilentlyContinue) {
            foreach ($project in $projects) {
                $argsText = 'ps -a --filter label=com.docker.compose.project=' + $project + ' --format "{{.Label \"com.docker.compose.project.working_dir\"}}"'
                $dirs = Invoke-DockerRead $argsText 3000
                foreach ($wd in ($dirs -split '\r?\n')) {
                    if ($wd -and [IO.Path]::GetFullPath($wd).TrimEnd('\') -ne $Root.TrimEnd('\')) { return $false }
                }
            }
        }
        return $true
    } catch { return $false }
}

# 任务运行时日志正被写入，必须允许共享读写才能打开
function Read-SharedText([string]$Path) {
    $fs = New-Object IO.FileStream($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try { return (New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8, $true)).ReadToEnd() } finally { $fs.Dispose() }
}

function Test-LauncherTask([string]$Id, [switch]$UpdateOnly) {
    # 光看 .exit 会被崩溃遗留的任务卡住，光看 PID 又可能认错重用该 PID 的进程。
    if ([IO.File]::Exists((Join-Path $TaskDir "$Id.exit"))) { return $false }
    try {
        $info = [IO.File]::ReadAllText((Join-Path $TaskDir "$Id.pid")).Split(':')
        if ($UpdateOnly -and $info[2] -ne 'update') { return $false }
        $proc = [Diagnostics.Process]::GetProcessById([int]$info[0])
        try { return (-not $proc.HasExited -and $proc.StartTime.ToFileTimeUtc() -eq [long]$info[1]) }
        finally { $proc.Dispose() }
    } catch { return $false }
}

function Test-LauncherBusy([switch]$UpdateOnly) {
    foreach ($file in (Get-ChildItem -LiteralPath $TaskDir -Filter '*.pid' -File)) {
        if (Test-LauncherTask $file.BaseName -UpdateOnly:$UpdateOnly) { return $true }
    }
    return $false
}

function Start-LauncherTask([string[]]$PsArgs, [switch]$IsUpdate) {
    $ErrorActionPreference = 'Stop'
    $tid = "t_" + [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() + "_" + (Get-Random -Minimum 1000 -Maximum 9999)
    $logFile  = Join-Path $TaskDir "$tid.log"
    $exitFile = Join-Path $TaskDir "$tid.exit"
    $pidFile  = Join-Path $TaskDir "$tid.pid"
    $runner   = Join-Path $TaskDir "$tid.ps1"
    $quoted   = ($PsArgs | ForEach-Object { "'" + ($_ -replace "'", "''") + "'" }) -join ' '
    $body = @(
        "[Console]::OutputEncoding = [Text.Encoding]::UTF8",
        "Set-Location -LiteralPath '$($Root -replace "'", "''")'",
        "& powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass $quoted *>&1 | Out-File -LiteralPath '$($logFile -replace "'", "''")' -Encoding UTF8 -Width 4096",
        "`$ec = `$LASTEXITCODE; if (`$null -eq `$ec) { `$ec = 1 }",
        "`$exitFile = '$($exitFile -replace "'", "''")'",
        '[IO.File]::WriteAllText("$exitFile.tmp", [string]$ec)',
        '[IO.File]::Move("$exitFile.tmp", $exitFile)',
        "[IO.File]::Delete('$($pidFile -replace "'", "''")')"
    ) -join "`r`n"
    [IO.File]::WriteAllText($runner, $body, [Text.Encoding]::UTF8)
    [IO.File]::WriteAllText($logFile, '')   # 先占位：任务进程要一两秒才写日志，期间查询不能回「任务不存在」
    $proc = Start-HiddenPowerShell $runner
    try {
        $kind = if ($IsUpdate) { 'update' } else { 'desktop' }
        [IO.File]::WriteAllText($pidFile, "$($proc.Id):$($proc.StartTime.ToFileTimeUtc()):$kind")
    } catch {
        if (-not $proc.HasExited) { $proc.Kill() }
        throw
    } finally { $proc.Dispose() }
    return $tid
}

function Send-HttpResponse {
    param($Stream, [string]$Status, [string]$ContentType, [byte[]]$BodyBytes)
    $hdr = "HTTP/1.1 $Status`r`nContent-Type: $ContentType`r`nContent-Length: $($BodyBytes.Length)`r`nCache-Control: no-store`r`nX-Content-Type-Options: nosniff`r`nConnection: close`r`n`r`n"
    $hdrBytes = [Text.Encoding]::ASCII.GetBytes($hdr)
    $Stream.Write($hdrBytes, 0, $hdrBytes.Length)
    if ($BodyBytes.Length -gt 0) { $Stream.Write($BodyBytes, 0, $BodyBytes.Length) }
    $Stream.Flush()
}

function Send-JsonResponse {
    param($Stream, [string]$Status, $Obj)
    $json = $Obj | ConvertTo-Json -Depth 12 -Compress
    Send-HttpResponse $Stream $Status 'application/json; charset=utf-8' ([Text.Encoding]::UTF8.GetBytes($json))
}

$Pickers = @()
$env:GC_PANEL = '1'   # 任务由面板发起：启动被拦下时输出 GC_BLOCKED 行，由页面弹窗询问

while ($true) {
    $client = $null
    try {
        if ($Pickers.Count) {
            $Pickers = @(foreach ($job in $Pickers) {
                if (-not $job.Async.IsCompleted) { $job; continue }
                try { [void]$job.Worker.EndInvoke($job.Async) } catch { }
                finally { $job.Worker.Dispose() }
            })
            # 空闲时也回收已完成的后台任务。
            if ($Pickers.Count -and -not $Listener.Server.Poll(250000, [Net.Sockets.SelectMode]::SelectRead)) { continue }
        }
        $client = $Listener.AcceptTcpClient()
        $stream = $client.GetStream()
        $stream.ReadTimeout = 15000
        $ms = New-Object IO.MemoryStream
        $buf = New-Object byte[] 4096
        $headerEnd = -1
        while ($headerEnd -lt 0) {
            $n = $stream.Read($buf, 0, $buf.Length)
            if ($n -le 0) { break }
            $ms.Write($buf, 0, $n)
            $arr = $ms.ToArray()
            for ($i = 0; $i -le $arr.Length - 4; $i++) {
                if ($arr[$i] -eq 13 -and $arr[$i+1] -eq 10 -and $arr[$i+2] -eq 13 -and $arr[$i+3] -eq 10) {
                    $headerEnd = $i + 4; break
                }
            }
        }
        if ($headerEnd -lt 0) { $client.Close(); continue }
        $allBytes = $ms.ToArray()
        $hdrText = [Text.Encoding]::ASCII.GetString($allBytes, 0, $headerEnd)
        $hdrLines = $hdrText -split "`r`n"
        if ($hdrLines[0] -notmatch '^([A-Z]+)\s+(\S+)\s+HTTP/') { $client.Close(); continue }
        $method = $Matches[1]; $target = $Matches[2]
        $qIdx = $target.IndexOf('?')
        $path = if ($qIdx -ge 0) { $target.Substring(0, $qIdx) } else { $target }
        $qs   = if ($qIdx -ge 0) { $target.Substring($qIdx + 1) } else { '' }

        $headers = @{}
        for ($i = 1; $i -lt $hdrLines.Count; $i++) {
            $ci = $hdrLines[$i].IndexOf(':')
            if ($ci -gt 0) { $headers[$hdrLines[$i].Substring(0, $ci).Trim().ToLowerInvariant()] = $hdrLines[$i].Substring($ci + 1).Trim() }
        }
        $clen = if ($headers['content-length']) { [int]$headers['content-length'] } else { 0 }
        $alreadyBody = $allBytes.Length - $headerEnd
        while ($alreadyBody -lt $clen -and $clen -lt 1048576) {
            $n = $stream.Read($buf, 0, [Math]::Min($buf.Length, $clen - $alreadyBody))
            if ($n -le 0) { break }
            $ms.Write($buf, 0, $n)
            $alreadyBody += $n
        }
        $finalBytes = $ms.ToArray()
        $bodyText = if ($clen -gt 0) { [Text.Encoding]::UTF8.GetString($finalBytes, $headerEnd, [Math]::Min($clen, $finalBytes.Length - $headerEnd)) } else { '' }

        if ($method -eq 'GET' -and $path -eq '/api/ping') {
            Send-JsonResponse $stream '200 OK' @{ ok = $true; pid = $PID; version = $LauncherVersion }
            $client.Close(); continue
        }
        if ($method -eq 'GET' -and ($path -eq '/' -or $path -eq '/index.html')) {
            $html = [IO.File]::ReadAllText($UiHtmlPath, [Text.Encoding]::UTF8)
            $html = $html.Replace('<head>', "<head><script>window.__GC_TOKEN__=""$BootToken"";</script>")
            Send-HttpResponse $stream '200 OK' 'text/html; charset=utf-8' ([Text.Encoding]::UTF8.GetBytes($html))
            $client.Close(); continue
        }

        if ($headers['x-goldcage-token'] -ne $BootToken) {
            Send-JsonResponse $stream '403 Forbidden' @{ ok = $false; error = 'Invalid launcher token' }
            $client.Close(); continue
        }

        if ($method -eq 'GET' -and $path -eq '/api/update-check') {
            Send-JsonResponse $stream '200 OK' (Get-UpdateStatus ($qs -match '(?:^|&)force=1(?:&|$)'))
            $client.Close(); continue
        }
        if ($method -eq 'GET' -and $path -eq '/api/state') {
            Send-JsonResponse $stream '200 OK' (Get-LauncherState)
            $client.Close(); continue
        }
        if ($method -eq 'GET' -and $path -eq '/api/task') {
            $tid = if ($qs -match '(?:^|&)id=([A-Za-z0-9_]+)') { $Matches[1] } else { '' }
            $lf = Join-Path $TaskDir "$tid.log"; $ef = Join-Path $TaskDir "$tid.exit"
            if (-not $tid -or -not (Test-Path -LiteralPath $lf)) {
                Send-JsonResponse $stream '200 OK' @{ ok = $false; error = '任务不存在' }
            } else {
                $lg = Read-SharedText $lf
                $running = Test-LauncherTask $tid
                if (Test-Path -LiteralPath $ef) {
                    $ec = [int](([IO.File]::ReadAllText($ef)).Trim())
                    Send-JsonResponse $stream '200 OK' @{ ok = $true; running = $false; exit_code = $ec; log = $lg }
                } elseif (-not $running) {
                    Send-JsonResponse $stream '200 OK' @{ ok = $true; running = $false; exit_code = 1; log = "$lg`n任务意外退出，请重试" }
                } else {
                    Send-JsonResponse $stream '200 OK' @{ ok = $true; running = $true; exit_code = 0; log = $lg }
                }
            }
            $client.Close(); continue
        }

        if ($method -eq 'POST') {
            if ($path -eq '/api/update' -or $path -eq '/api/restart-launcher') {
                try {
                    $reason = ''
                    if (Test-LauncherBusy) { $reason = '有任务正在运行，请稍后再试' }
                    elseif ($path -eq '/api/update') {
                        $request = $bodyText | ConvertFrom-Json -ErrorAction SilentlyContinue
                        $reason = Get-UpdateRefusal $request.version
                    }
                    if ($reason) {
                        $result = @{ ok = $false; error = $reason }
                    } elseif ($path -eq '/api/update') {
                        $v = ConvertTo-UpdateVersion $request.version
                        $stamp = [Diagnostics.Process]::GetCurrentProcess().StartTime.ToFileTimeUtc()
                        $tid = Start-LauncherTask @('-File', $UpdateScript, '-Action', 'apply', '-Version', $v, '-OldPid', "$PID", '-OldStart', "$stamp") -IsUpdate
                        $result = @{ ok = $true; task_id = $tid }
                    } else {
                        Start-LauncherRestart $Port
                        $result = @{ ok = $true }
                    }
                } catch { $result = @{ ok = $false; error = $UpdateIoError } }
                Send-JsonResponse $stream '200 OK' $result
                $client.Close()
                if ($result.ok -and $path -eq '/api/restart-launcher') { $Listener.Stop(); break }
                continue
            }
            if ($path -eq '/api/settings') {
                try { $result = Save-Settings ($bodyText | ConvertFrom-Json -ErrorAction Stop) }
                catch { $result = @{ ok = $false; error = '无法保存设置，请检查环境文件和目录权限'; errors = @{} } }
                Send-JsonResponse $stream '200 OK' $result
                $client.Close(); continue
            }

            $jb = if ($bodyText) { $bodyText | ConvertFrom-Json } else { [pscustomobject]@{} }

            if ($path -eq '/api/pick-folder') {
                $cur = if ($jb.current) { ([string]$jb.current).Trim().Replace('/', '\') } else { '' }
                $lbl = if ($jb.label)   { "选择要映射到隔离桌面的「$([string]$jb.label)」文件夹" } else { '选择要映射到隔离桌面的本机文件夹' }
                $startDir = if ($cur -and (Test-Path -LiteralPath $cur -PathType Container)) { $cur } else { $env:USERPROFILE }
                $pickerCode = @"
Add-Type -AssemblyName System.Windows.Forms
`$owner = New-Object System.Windows.Forms.Form
`$owner.TopMost = `$true; `$owner.ShowInTaskbar = `$false; `$owner.Opacity = 0
`$owner.StartPosition = 'CenterScreen'; `$owner.Size = New-Object System.Drawing.Size(1,1)
`$owner.Show(); `$owner.Activate()
`$dlg = New-Object System.Windows.Forms.FolderBrowserDialog
`$dlg.Description = '$($lbl -replace "'", "''")'
`$dlg.SelectedPath = '$($startDir -replace "'", "''")'
`$dlg.ShowNewFolderButton = `$true
`$res = `$dlg.ShowDialog(`$owner)
`$owner.Close()
if (`$res -eq [System.Windows.Forms.DialogResult]::OK -and `$dlg.SelectedPath) {
    Write-Output ("PICKED|" + `$dlg.SelectedPath)
} else {
    Write-Output "CANCEL"
}
"@
                $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($pickerCode))
                # 选择窗口可能开很久，放到后台线程里等结果并回复，主循环继续处理其他请求
                $worker = [powershell]::Create()
                [void]$worker.AddScript({
                    param($client, $stream, $enc, $defs)
                    try {
                        foreach ($name in $defs.Keys) { Set-Item -LiteralPath "function:$name" -Value ([scriptblock]::Create($defs[$name])) -ErrorAction Stop }
                        $pOut = (& powershell.exe -NoProfile -STA -WindowStyle Hidden -EncodedCommand $enc 2>$null) -join "`n"
                        if ($pOut -match '(?m)^PICKED\|(.+)$') {
                            try { $reply = @{ ok = $true; path = (ConvertTo-SharedDir ($Matches[1].Trim())) } }
                            catch { $reply = @{ ok = $false; error = $_.Exception.Message } }
                        } elseif ($pOut -match '(?m)^CANCEL$') {
                            $reply = @{ ok = $true; cancelled = $true }
                        } else {
                            $reply = @{ ok = $false; error = '未能打开系统文件夹选择窗口，也可直接粘贴文件夹路径' }
                        }
                        Send-JsonResponse $stream '200 OK' $reply
                    } catch { } finally { $client.Close() }
                }.ToString())
                $defs = @{}
                foreach ($name in @('ConvertTo-SharedDir', 'Send-HttpResponse', 'Send-JsonResponse')) { $defs[$name] = (Get-Command $name).Definition }
                foreach ($arg in @($client, $stream, $enc, $defs)) { [void]$worker.AddArgument($arg) }
                try { $async = $worker.BeginInvoke() } catch { $worker.Dispose(); throw }
                $Pickers += @{ Worker = $worker; Async = $async }
                $client = $null; continue
            }

            if ($path -eq '/api/open-dir') {
                try {
                    $norm = ConvertTo-SharedDir ([string]$jb.path)
                    if (-not $norm) { throw '目录路径为空' }
                    Start-Process -FilePath 'explorer.exe' -ArgumentList ($norm -replace '/', '\') | Out-Null
                    Send-JsonResponse $stream '200 OK' @{ ok = $true }
                } catch {
                    Send-JsonResponse $stream '200 OK' @{ ok = $false; error = $_.Exception.Message }
                }
                $client.Close(); continue
            }

            if ($path -eq '/api/generate-warp') {
                Send-JsonResponse $stream '200 OK' (Invoke-GenerateWarp $jb)
                $client.Close(); continue
            }

            if (($path -in @('/api/create','/api/update-outlet') -or
                ($path -eq '/api/action' -and $jb.action -in @('start','restart','rebuild'))) -and (Test-LauncherBusy -UpdateOnly)) {
                Send-JsonResponse $stream '200 OK' @{ ok = $false; error = '正在更新启动器，请稍后再试' }
                $client.Close(); continue
            }

            if ($path -eq '/api/parse-sub') {
                $subTmp = Join-Path ([IO.Path]::GetTempPath()) ("gc-sub-" + [guid]::NewGuid().ToString('N') + ".txt")
                $curl = Join-Path $env:SystemRoot 'System32\curl.exe'
                & $curl -fsSL -m 12 -A 'sing-box/1.14' ([string]$jb.url) -o $subTmp 2>$null
                $lines = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $RenderScript -Mode node -SubFile $subTmp -List 2>$null | Where-Object { $_ })
                Remove-Item -LiteralPath $subTmp -Force -ErrorAction SilentlyContinue
                if ($lines.Count -eq 0) {
                    Send-JsonResponse $stream '200 OK' @{ ok = $false; error = '无法拉取或解析该订阅链接' }
                } else {
                    $nodes = New-Object System.Collections.Generic.List[object]
                    foreach ($l in $lines) {
                        $p = $l -split "`t", 4
                        $nodes.Add(@{ index = $p[0]; proto = $p[1]; endpoint = $p[2]; name = $p[3] })
                    }
                    Send-JsonResponse $stream '200 OK' @{ ok = $true; nodes = $nodes }
                }
                $client.Close(); continue
            }

            if ($path -eq '/api/precheck') {
                $mode = [string]$jb.mode; $prt = [string]$jb.port; $nurl = [string]$jb.node_url; $subn = [string]$jb.sub_node
                $wgRaw = if ($jb.wg_url) { ([string]$jb.wg_url).Trim() } else { '' }
                $curl = Join-Path $env:SystemRoot 'System32\curl.exe'
                $testProxy = ''; $summary = ''; $bName = ''; $tmpMix = ''; $tmpWg = ''; $tmpPri = ''; $reached = $false
                try {
                    $wgArgs = @()
                    if ($wgRaw) {
                        $tmpWg = Join-Path ([IO.Path]::GetTempPath()) ("gc-pcwg-" + [guid]::NewGuid().ToString('N') + ".conf")
                        [IO.File]::WriteAllText($tmpWg, $wgRaw, (New-Object Text.UTF8Encoding($false)))
                        $normCheck = (& powershell -NoProfile -ExecutionPolicy Bypass -File $RenderScript -NormalizeWg -WgFile $tmpWg 2>&1) -join ' '
                        if ($LASTEXITCODE -ne 0) { throw $normCheck }
                        $wgArgs = @('-WgFile', $tmpWg)
                    }
                    if ($mode -eq 'node') {
                        $tmpMix = Join-Path ([IO.Path]::GetTempPath()) ("gc-pc-" + [guid]::NewGuid().ToString('N') + ".json")
                        $bp = 18940; while ($bp -lt 18995 -and (Test-LocalPort $bp)) { $bp++ }
                        if ($nurl -match '^(?i)https?://.+/.+') {
                            $stmp = "$tmpMix.sub"
                            & $curl -fsSL -m 12 -A 'sing-box/1.14' $nurl -o $stmp 2>$null
                            $sel = if ($subn) { $subn } else { '1' }
                            $sumRaw = (& powershell -NoProfile -ExecutionPolicy Bypass -File $RenderScript -Mode node -SubFile $stmp -Select $sel @wgArgs -MixedOnly 1080 -Out $tmpMix 2>&1) -join ''
                            $rEc = $LASTEXITCODE
                            Remove-Item -LiteralPath $stmp -Force -ErrorAction SilentlyContinue
                            if ($rEc -ne 0) { throw $sumRaw }
                        } elseif ($nurl -match '(?i)\[Interface\]' -and $nurl -match '(?i)\[Peer\]') {
                            $tmpPri = "$tmpMix.pri"
                            [IO.File]::WriteAllText($tmpPri, $nurl, (New-Object Text.UTF8Encoding($false)))
                            $sumRaw = (& powershell -NoProfile -ExecutionPolicy Bypass -File $RenderScript -Mode node -SubFile $tmpPri @wgArgs -MixedOnly 1080 -Out $tmpMix 2>&1) -join ''
                            if ($LASTEXITCODE -ne 0) { throw $sumRaw }
                        } else {
                            $sumRaw = (& powershell -NoProfile -ExecutionPolicy Bypass -File $RenderScript -Mode node -Uri $nurl @wgArgs -MixedOnly 1080 -Out $tmpMix 2>&1) -join ''
                            if ($LASTEXITCODE -ne 0) { throw $sumRaw }
                        }
                        if (-not $sumRaw) { throw '无法解析该节点或订阅链接' }
                        $sp = $sumRaw -split "`t", 3
                        $summary = "$($sp[2]) ($($sp[0]) · $($sp[1]))"
                        $bName = "goldcage-pc-$PID-" + (Get-Random -Minimum 1000 -Maximum 9999)
                        $mSrc = ($tmpMix -replace '\\', '/')
                        docker run -d --rm --name $bName --add-host "host.docker.internal:host-gateway" -p "127.0.0.1:${bp}:1080" -v "${mSrc}:/etc/sing-box/config.json:ro" ghcr.io/sagernet/sing-box:latest run -c /etc/sing-box/config.json *> $null
                        if ($LASTEXITCODE -ne 0) { $bName = ''; throw '无法启动测试容器，请检查 Docker 和端口占用' }
                        for ($w = 0; $w -lt 25; $w++) { if (Test-LocalPort $bp) { break }; Start-Sleep -Milliseconds 200 }
                        $testProxy = "127.0.0.1:$bp"
                    } else {
                        $cleanP = ($prt.Trim() -replace '^[A-Za-z0-9]+://', '').TrimEnd('/')
                        $portSpec = ''
                        if ($cleanP -match '^(\d{1,5})$') { $testProxy = "127.0.0.1:$($Matches[1])"; $portSpec = "host.docker.internal:$($Matches[1])"; $summary = "本机端口 $($Matches[1])" }
                        elseif ($cleanP -match '^([^:]+):(\d{1,5})$') { $h = $Matches[1]; $portSpec = "${h}:$($Matches[2])"; if ($h -in @('localhost','host.docker.internal')) { $h = '127.0.0.1' }; $testProxy = "${h}:$($Matches[2])"; $summary = $testProxy }
                        else { throw '端口格式无效' }
                        if ($wgRaw) {
                            $tmpMix = Join-Path ([IO.Path]::GetTempPath()) ("gc-pc-" + [guid]::NewGuid().ToString('N') + ".json")
                            $bp = 18940; while ($bp -lt 18995 -and (Test-LocalPort $bp)) { $bp++ }
                            $sumRaw = (& powershell -NoProfile -ExecutionPolicy Bypass -File $RenderScript -Mode port -Port $portSpec @wgArgs -MixedOnly 1080 -Out $tmpMix 2>&1) -join ''
                            if ($LASTEXITCODE -ne 0 -or -not $sumRaw) { throw $(if ($sumRaw) { $sumRaw } else { '无法生成端口 + WireGuard 链式配置' }) }
                            $sp = $sumRaw -split "`t", 3
                            $summary = "$($sp[2]) ($($sp[0]) · $($sp[1]))"
                            $bName = "goldcage-pc-$PID-" + (Get-Random -Minimum 1000 -Maximum 9999)
                            $mSrc = ($tmpMix -replace '\\', '/')
                            docker run -d --rm --name $bName --add-host "host.docker.internal:host-gateway" -p "127.0.0.1:${bp}:1080" -v "${mSrc}:/etc/sing-box/config.json:ro" ghcr.io/sagernet/sing-box:latest run -c /etc/sing-box/config.json *> $null
                            if ($LASTEXITCODE -ne 0) { $bName = ''; throw '无法启动测试容器，请检查 Docker 和端口占用' }
                            for ($w = 0; $w -lt 25; $w++) { if (Test-LocalPort $bp) { break }; Start-Sleep -Milliseconds 200 }
                            $testProxy = "127.0.0.1:$bp"
                        }
                    }
                    $toSec = if ($wgRaw) { '12' } else { '9' }
                    $code = & $curl -s -o NUL -m $toSec -w '%{http_code}' --socks5-hostname $testProxy 'https://www.gstatic.com/generate_204' 2>$null
                    if ($code -ne '204') {
                        $wgErrMsg = if ($mode -eq 'port') {
                            'WireGuard 三层隧道握手超时（当前本机代理端口未转发 UDP；部分软件如 Karing 的端口不支持 SOCKS5 UDP，若真机已开 TUN 模式可关闭叠加开关、改在上方「独立节点」里直接生成 WARP，或前置改用 vless/hy2 独立节点）'
                        } else {
                            'WireGuard 三层隧道握手超时（请确认前置节点支持 UDP 转发，且海外 WireGuard 地址与密钥正确）'
                        }
                        throw $(if ($wgRaw) { $wgErrMsg } else { '隧道连接超时或端口未连通' })
                    }
                    $reached = $true
                    $gRaw = (& $curl -fsSL -m 6 --socks5-hostname $testProxy 'https://ipinfo.io/json' 2>$null) -join "`n"
                    if (-not $gRaw) { $gRaw = (& $curl -fsSL -m 6 --socks5-hostname $testProxy 'https://get.geojs.io/v1/ip/geo.json' 2>$null) -join "`n" }
                    $go = $gRaw | ConvertFrom-Json
                    $ip = [string]$go.ip
                    if (-not $go.ip) { throw '没有查到出口 IP 的归属地，请稍后重试' }
                    $cc = $(if ($go.country -and $go.country.Length -eq 2) { [string]$go.country } else { [string]$go.country_code }).ToUpperInvariant()
                    if ($cc -cnotmatch '^[A-Z]{2}$') { throw '没有查到出口 IP 的归属地，请稍后重试' }
                    $tz = [string]$go.timezone
                    $ct = if ($go.city -and $go.region -and $go.city -ne $go.region) { "$($go.city), $($go.region)" } else { [string]$go.city }
                    $unsup = ($cc -in $UnsupportedCountries)
                    $lang = if ($cc -in @('US','GB','SG','AU','CA','HK','IE','NZ')) { "en_${cc}.UTF-8" } elseif ($tz -match '^Europe/') { 'en_GB.UTF-8' } else { 'en_US.UTF-8' }
                    Send-JsonResponse $stream '200 OK' @{
                        ok = $true; reachable = $true; summary = $summary; ip = $ip; country = $cc; country_cn = $cc;
                        city = $ct; timezone = $tz; lang = $lang; claude_supported = (-not $unsup)
                    }
                } catch {
                    Send-JsonResponse $stream '200 OK' @{
                        ok = $false; reachable = $reached
                        error = $(if ($reached) { "出口可以连通，但读取 IP 信息失败：$($_.Exception.Message)" } else { $_.Exception.Message })
                    }
                } finally {
                    if ($bName) { try { docker rm -f $bName *> $null } catch { } }
                    if ($tmpMix) { Remove-Item -LiteralPath $tmpMix -Force -ErrorAction SilentlyContinue }
                    if ($tmpWg)  { Remove-Item -LiteralPath $tmpWg  -Force -ErrorAction SilentlyContinue }
                    if ($tmpPri) { Remove-Item -LiteralPath $tmpPri -Force -ErrorAction SilentlyContinue }
                }
                $client.Close(); continue
            }

            if ($path -eq '/api/adopt-volume') {
                $vol = [string]$jb.volume; $nm = ([string]$jb.name).Trim()
                $slug = if ($nm -and $nm -ne 'default') { Get-UniqueInstanceName $nm } else { $nm }
                $err = ''
                if ($vol -notmatch '^[A-Za-z0-9_.\-]+$') { $err = '数据卷名称无效' }
                elseif (-not $nm) { $err = '请输入环境名称' }
                elseif (-not $slug) { $err = (Get-NeedDockerMessage) }
                elseif ((docker ps -aq --filter "volume=$vol" 2>$null) -or @(Get-LocalEnvFiles | Where-Object { (Read-EnvMap $_)['DATA_VOLUME'] -eq $vol }).Count -gt 0) {
                    $err = "数据卷 $vol 已被另一套环境使用，不能重复认领"
                }
                if ($err) {
                    Send-JsonResponse $stream '200 OK' @{ ok = $false; error = $err }
                    $client.Close(); continue
                }
                if ($nm -eq 'default') {
                    Write-EnvKey (Join-Path $Root '.env') 'DATA_VOLUME' $vol
                    Write-EnvKey (Join-Path $Root '.env') 'BOX_NOTE' "认领自历史数据卷 $vol"
                } else {
                    try { $port = Get-FreeDesktopPort }
                    catch {
                        Send-JsonResponse $stream '200 OK' @{ ok = $false; error = '无法检查端口占用，请确认 Docker 已启动后重试' }
                        $client.Close(); continue
                    }
                    $dir = Join-Path $Root "instances\$slug"
                    New-Item -ItemType Directory -Force -Path $dir | Out-Null
                    $base = [IO.File]::ReadAllLines((Join-Path $Root '.env')) -notmatch '^(BOX_EXTRA_PORTS|BOX_DIRS_SET)='
                    [IO.File]::WriteAllText((Join-Path $dir '.env'), (($base -join "`n") + "`n"), (New-Object Text.UTF8Encoding($false)))
                    $baseSb = if (Test-Path -LiteralPath (Join-Path $Root 'proxy\sing-box.json')) { Join-Path $Root 'proxy\sing-box.json' } else { Join-Path $Root 'proxy\sing-box.json.example' }
                    Copy-Item -LiteralPath $baseSb -Destination (Join-Path $dir 'sing-box.json') -Force
                    Write-EnvKey (Join-Path $dir '.env') 'DATA_VOLUME' $vol
                    Write-EnvKey (Join-Path $dir '.env') 'SINGBOX_CONFIG' "./instances/$slug/sing-box.json"
                    Write-EnvKey (Join-Path $dir '.env') 'DESKTOP_PORT' "$port"
                    Write-EnvKey (Join-Path $dir '.env') 'BOX_DISPLAY_NAME' $nm
                    # 不沿用默认环境的身份与地区：主机名首次启动时生成，地区按出口重新锁定
                    foreach ($k in @('BOX_HOSTNAME', 'DATA_DIR', 'BOX_CITY', 'BOX_LOCKED_IP')) { Write-EnvKey (Join-Path $dir '.env') $k '' }
                    foreach ($k in @('BOX_COUNTRY', 'BOX_TZ', 'BOX_LANG')) { Write-EnvKey (Join-Path $dir '.env') $k 'auto' }
                    Write-EnvKey (Join-Path $dir '.env') 'BOX_NOTE' "认领自历史数据卷 $vol"
                }
                Send-JsonResponse $stream '200 OK' @{ ok = $true }
                $client.Close(); continue
            }

            if ($path -eq '/api/rename') {
                $inst = [string]$jb.instance
                $disp = ([string]$jb.display_name).Trim()
                if (-not $disp) {
                    Send-JsonResponse $stream '200 OK' @{ ok = $false; error = '环境名称不能为空' }
                } else {
                    $ef = if ($inst -eq 'default') { Join-Path $Root '.env' } else { Join-Path $Root "instances\$inst\.env" }
                    Write-EnvKey $ef 'BOX_DISPLAY_NAME' $disp
                    if ($null -ne $jb.note) { Write-EnvKey $ef 'BOX_NOTE' ([string]$jb.note) }
                    Send-JsonResponse $stream '200 OK' @{ ok = $true; display_name = $disp }
                }
                $client.Close(); continue
            }

            if ($path -eq '/api/start-docker') {
                $exe = Get-DockerDesktopExe
                try {
                    if (-not $exe) { throw '没有找到 Docker Desktop，请先下载安装，或从开始菜单手动打开' }
                    Start-Process -FilePath $exe | Out-Null
                    Send-JsonResponse $stream '200 OK' @{ ok = $true }
                } catch { Send-JsonResponse $stream '200 OK' @{ ok = $false; error = $_.Exception.Message } }
                $client.Close(); continue
            }

            if ($path -eq '/api/install-wsl') {
                try {
                    Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -InstallWsl" | Out-Null
                    Send-JsonResponse $stream '200 OK' @{ ok = $true }
                } catch { Send-JsonResponse $stream '200 OK' @{ ok = $false; error = '没有得到管理员许可，WSL 2 没有安装。请再点一次，并在系统弹窗里点「是」' } }
                $client.Close(); continue
            }

            if ($path -eq '/api/create') {
                $rawTitle = if ($jb.display_name) { ([string]$jb.display_name).Trim() } else { ([string]$jb.name).Trim() }
                $nm = Get-UniqueInstanceName $rawTitle
                if (-not $nm) {
                    Send-JsonResponse $stream '200 OK' @{ ok = $false; error = (Get-NeedDockerMessage) }
                    $client.Close(); continue
                }
                $hasCustomDirs = $false
                $customDirs = @{}
                $dirErrs = @{}
                foreach ($field in @('skills_dir','desktop_dir','downloads_dir','code_dir')) {
                    if ($jb.PSObject.Properties[$field]) {
                        $hasCustomDirs = $true
                        try {
                            Ensure-DefaultDirIfNeeded ([string]$jb.$field)
                            $customDirs[$field.ToUpperInvariant()] = ConvertTo-SharedDir ([string]$jb.$field)
                        } catch { $dirErrs[$field] = $_.Exception.Message }
                    }
                }
                if ($dirErrs.Count -gt 0) {
                    $firstErr = ($dirErrs.Values | Select-Object -First 1)
                    Send-JsonResponse $stream '200 OK' @{ ok = $false; error = "映射文件夹无效：$firstErr"; errors = $dirErrs }
                    $client.Close(); continue
                }
                $tArgs = @('-File', $GoldCagePs1, '-Action', 'new-instance', '-Instance', $nm, '-Auto')
                if (-not $jb.hostrun -and -not $hasCustomDirs) { $tArgs += '-PureIsolation' }
                $wgNorm = ''
                if ($jb.wg_url -and ([string]$jb.wg_url).Trim()) {
                    $tmpWg = Join-Path ([IO.Path]::GetTempPath()) ("gc-crwg-" + [guid]::NewGuid().ToString('N') + ".conf")
                    [IO.File]::WriteAllText($tmpWg, ([string]$jb.wg_url).Trim(), (New-Object Text.UTF8Encoding($false)))
                    $wgNorm = ((& powershell -NoProfile -ExecutionPolicy Bypass -File $RenderScript -NormalizeWg -WgFile $tmpWg 2>&1) -join '').Trim()
                    $wgEc = $LASTEXITCODE
                    Remove-Item -LiteralPath $tmpWg -Force -ErrorAction SilentlyContinue
                    if ($wgEc -ne 0 -or -not $wgNorm.StartsWith('wireguard://')) {
                        Send-JsonResponse $stream '200 OK' @{ ok = $false; error = $(if ($wgNorm) { $wgNorm } else { 'WireGuard 配置格式无效' }) }
                        $client.Close(); continue
                    }
                    $tArgs += @('-Wg', $wgNorm)
                }
                if ($jb.mode -eq 'node') {
                    $nodeVal = [string]$jb.node_url
                    if ($nodeVal -match '(?i)\[Interface\]' -and $nodeVal -match '(?i)\[Peer\]') {
                        $tmpPri = Join-Path ([IO.Path]::GetTempPath()) ("gc-crpri-" + [guid]::NewGuid().ToString('N') + ".conf")
                        [IO.File]::WriteAllText($tmpPri, $nodeVal, (New-Object Text.UTF8Encoding($false)))
                        $nodeVal = ((& powershell -NoProfile -ExecutionPolicy Bypass -File $RenderScript -NormalizeWg -WgFile $tmpPri 2>&1) -join '').Trim()
                        $pEc = $LASTEXITCODE
                        Remove-Item -LiteralPath $tmpPri -Force -ErrorAction SilentlyContinue
                        if ($pEc -ne 0 -or -not $nodeVal.StartsWith('wireguard://')) {
                            Send-JsonResponse $stream '200 OK' @{ ok = $false; error = $(if ($nodeVal) { $nodeVal } else { 'WireGuard 节点配置格式无效' }) }
                            $client.Close(); continue
                        }
                    }
                    $tArgs += @('-Node', $nodeVal)
                    if ($jb.sub_node) { $tArgs += @('-SubNode', [string]$jb.sub_node) }
                } else {
                    $tArgs += @('-Proxy', [string]$jb.port)
                }
                # 名称和备注由新建脚本自己写入，避免两个进程同时改 .env
                $env:GC_NEW_DISPLAY_NAME = $rawTitle; $env:GC_NEW_NOTE = [string]$jb.note
                $env:GC_NEW_HOSTRUN = $(if ($jb.hostrun) { '1' } else { '0' })
                if ($hasCustomDirs) {
                    $env:GC_NEW_DIRS_SET = '1'
                    $env:GC_NEW_CODE_DIR = $customDirs['CODE_DIR']
                    $env:GC_NEW_DESKTOP_DIR = $customDirs['DESKTOP_DIR']
                    $env:GC_NEW_DOWNLOADS_DIR = $customDirs['DOWNLOADS_DIR']
                    $env:GC_NEW_SKILLS_DIR = $customDirs['SKILLS_DIR']
                }
                $tid = Start-LauncherTask $tArgs
                foreach ($ev in @('GC_NEW_DISPLAY_NAME','GC_NEW_NOTE','GC_NEW_HOSTRUN','GC_NEW_DIRS_SET','GC_NEW_CODE_DIR','GC_NEW_DESKTOP_DIR','GC_NEW_DOWNLOADS_DIR','GC_NEW_SKILLS_DIR')) {
                    Set-Item -Path "Env:$ev" -Value $null -ErrorAction SilentlyContinue
                }
                # 等配置写好再返回，下一次新建才能看到这套占用的标识和端口
                $ef = Join-Path $Root "instances\$nm\.env"
                for ($i = 0; $i -lt 60; $i++) {
                    if ((Read-EnvMap $ef)['DATA_VOLUME'] -eq "desktop-${nm}_config") { break }
                    if (Test-Path -LiteralPath (Join-Path $TaskDir "$tid.exit")) { break }   # 任务已失败退出，不必再等
                    Start-Sleep -Milliseconds 250
                }
                Send-JsonResponse $stream '200 OK' @{ ok = $true; name = $nm; display_name = $rawTitle; task_id = $tid }
                $client.Close(); continue
            }

            if ($path -eq '/api/update-outlet') {
                $inst = [string]$jb.instance
                $ef = if ($inst -eq 'default') { Join-Path $Root '.env' } else { Join-Path $Root "instances\$inst\.env" }
                $wgNorm = ''
                if ($jb.wg_url -and ([string]$jb.wg_url).Trim()) {
                    $tmpWg = Join-Path ([IO.Path]::GetTempPath()) ("gc-upwg-" + [guid]::NewGuid().ToString('N') + ".conf")
                    [IO.File]::WriteAllText($tmpWg, ([string]$jb.wg_url).Trim(), (New-Object Text.UTF8Encoding($false)))
                    $wgNorm = ((& powershell -NoProfile -ExecutionPolicy Bypass -File $RenderScript -NormalizeWg -WgFile $tmpWg 2>&1) -join '').Trim()
                    $wgEc = $LASTEXITCODE
                    Remove-Item -LiteralPath $tmpWg -Force -ErrorAction SilentlyContinue
                    if ($wgEc -ne 0 -or -not $wgNorm.StartsWith('wireguard://')) {
                        Send-JsonResponse $stream '200 OK' @{ ok = $false; error = $(if ($wgNorm) { $wgNorm } else { 'WireGuard 配置格式无效' }) }
                        $client.Close(); continue
                    }
                }
                $nodeVal = [string]$jb.node_url
                if ($jb.mode -eq 'node' -and $nodeVal -match '(?i)\[Interface\]' -and $nodeVal -match '(?i)\[Peer\]') {
                    $tmpPri = Join-Path ([IO.Path]::GetTempPath()) ("gc-uppri-" + [guid]::NewGuid().ToString('N') + ".conf")
                    [IO.File]::WriteAllText($tmpPri, $nodeVal, (New-Object Text.UTF8Encoding($false)))
                    $nodeVal = ((& powershell -NoProfile -ExecutionPolicy Bypass -File $RenderScript -NormalizeWg -WgFile $tmpPri 2>&1) -join '').Trim()
                    $pEc = $LASTEXITCODE
                    Remove-Item -LiteralPath $tmpPri -Force -ErrorAction SilentlyContinue
                    if ($pEc -ne 0 -or -not $nodeVal.StartsWith('wireguard://')) {
                        Send-JsonResponse $stream '200 OK' @{ ok = $false; error = $(if ($nodeVal) { $nodeVal } else { 'WireGuard 节点配置格式无效' }) }
                        $client.Close(); continue
                    }
                }
                if ($jb.display_name) { Write-EnvKey $ef 'BOX_DISPLAY_NAME' ([string]$jb.display_name).Trim() }
                Write-EnvKey $ef 'BOX_NOTE' ([string]$jb.note)
                $outletOf = { $m = Read-EnvMap $ef; (@('PROXY_MODE', 'PROXY_PORT', 'PROXY_NODE_URL', 'PROXY_SUB_NODE', 'PROXY_WG_URL') | ForEach-Object { [string]$m[$_] }) -join '|' }
                $oldOutlet = & $outletOf
                Write-EnvKey $ef 'PROXY_WG_URL' $wgNorm
                if ($jb.mode -eq 'node') {
                    Write-EnvKey $ef 'PROXY_MODE' 'node'
                    Write-EnvKey $ef 'PROXY_NODE_URL' $nodeVal
                    Write-EnvKey $ef 'PROXY_SUB_NODE' ([string]$jb.sub_node)
                    Write-EnvKey $ef 'PROXY_URL' ''
                } else {
                    $pRaw = ([string]$jb.port).Trim()
                    Write-EnvKey $ef 'PROXY_MODE' 'port'
                    Write-EnvKey $ef 'PROXY_PORT' $pRaw
                    Write-EnvKey $ef 'PROXY_NODE_URL' ''
                    Write-EnvKey $ef 'PROXY_SUB_NODE' ''
                    if ($wgNorm) {
                        Write-EnvKey $ef 'PROXY_URL' ''
                    } else {
                        $ph = 'host.docker.internal'; $pp = $pRaw
                        if ($pRaw -match '^([^:]+):(\d+)$') {
                            $ph = $Matches[1]; $pp = $Matches[2]
                            if ($ph -in @('127.0.0.1', 'localhost')) { $ph = 'host.docker.internal' }
                        }
                        Write-EnvKey $ef 'PROXY_URL' "http://${ph}:$pp"
                    }
                }
                $em = Read-EnvMap $ef
                $sbRel = if ($em['SINGBOX_CONFIG']) { $em['SINGBOX_CONFIG'] } elseif ($inst -eq 'default') { './proxy/sing-box.json' } else { "./instances/$inst/sing-box.json" }
                $sbAbsUpd = Join-Path $Root (($sbRel -replace '^\./','') -replace '/','\')
                # 缺少快照会触发老实例保护。停止时重绘后也保留标记，直到 Sync-OutletFromEnv 写入新快照。
                try {
                    $apDir = Split-Path -Parent $sbAbsUpd
                    $apFile = Join-Path $apDir '.proxy-applied'
                    [void][IO.Directory]::CreateDirectory($apDir)
                    [IO.File]::WriteAllText($apFile, "outlet-changed`n", (New-Object Text.UTF8Encoding($false)))
                } catch {
                    Send-JsonResponse $stream '200 OK' @{ ok = $false; error = "无法写入出口更新标记：$($_.Exception.Message)" }
                    $client.Close(); continue
                }
                $isRunning = Test-DesktopRunning $inst
                # 停止状态下也立即同步重绘本地 sing-box.json（避免关闭 WG 后旧 sing-box.json 里仍残留 endpoints）
                if (-not $isRunning) {
                    try {
                        $rWg = if ($wgNorm) { @('-Wg', $wgNorm) } else { @() }
                        if ($jb.mode -ne 'node') {
                            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $RenderScript -Mode port -Port ([string]$jb.port) @rWg -Out $sbAbsUpd *> $null
                        } elseif ($nodeVal -and $nodeVal -notmatch '^(?i)https?://.+/.+') {
                            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $RenderScript -Mode node -Uri $nodeVal @rWg -Out $sbAbsUpd *> $null
                        }
                    } catch { }
                }
                if ($isRunning) {
                    # 运行中：立即切换。用户主动换的出口，新 IP 直接作为锁定记录（不支持的地区仍会拦下）
                    $env:GC_ACCEPT_IP = 'any'
                    $tid = Start-LauncherTask @('-File', $GoldCagePs1, '-Action', 'start', '-Instance', $inst, '-Auto')
                    $env:GC_ACCEPT_IP = $null
                    Send-JsonResponse $stream '200 OK' @{ ok = $true; task_id = $tid }
                } else {
                    # 停着的只保存。换了出口就让旧 IP 作废，下次启动按新出口重新锁定
                    if ((& $outletOf) -ne $oldOutlet) { Write-EnvKey $ef 'BOX_LOCKED_IP' '' }
                    Send-JsonResponse $stream '200 OK' @{ ok = $true }
                }
                $client.Close(); continue
            }

            if ($path -eq '/api/action') {
                $inst = [string]$jb.instance; $act = [string]$jb.action; $same = [bool]$jb.same_window
                if ($act -eq 'rebuild') {
                    if (-not (Test-LocalRebuild $inst)) {
                        $result = @{ ok = $false; error = '请确认 Docker 已启动，并在创建该环境的安装目录中重建' }
                    } else {
                        try {
                            $tid = Start-LauncherTask @('-File', $GoldCagePs1, '-Action', 'rebuild', '-Instance', $inst, '-Auto')
                            $result = @{ ok = $true; task_id = $tid }
                        } catch { $result = @{ ok = $false; error = '无法启动重建任务，请检查目录权限和磁盘空间' } }
                    }
                    Send-JsonResponse $stream '200 OK' $result
                    $client.Close(); continue
                }
                $prefix = Get-ProjectPrefix
                $proj = if ($inst -eq 'default') { $prefix } else { "$prefix-$inst" }
                $ef = if ($inst -eq 'default') { Join-Path $Root '.env' } else { Join-Path $Root "instances\$inst\.env" }
                $em = Read-EnvMap $ef
                $prt = if ($em['DESKTOP_PORT']) { $em['DESKTOP_PORT'] } elseif ($prefix -eq 'goldcage-author') { '3317' } else { '3000' }

                if ($act -eq 'start' -or $act -eq 'restart') {
                    # 重启 = 先停止再走一遍启动流程（会重新核验出口 IP）
                    if ($act -eq 'restart') { & docker compose -p $proj --env-file $ef -f compose.yaml stop *> $null }
                    if ($act -eq 'restart' -and (Test-DesktopRunning $inst)) {
                        Send-JsonResponse $stream '200 OK' @{ ok = $false; error = '桌面没有停止成功，请稍后再试，或先重启 Docker' }
                        $client.Close(); continue
                    }
                    # accept_ip：用户在弹窗里确认接受的新出口 IP
                    $env:GC_ACCEPT_IP = if ([string]$jb.accept_ip -match '^[0-9A-Fa-f.:]+$') { [string]$jb.accept_ip } else { $null }
                    $tid = Start-LauncherTask @('-File', $GoldCagePs1, '-Action', 'start', '-Instance', $inst, '-Auto')
                    $env:GC_ACCEPT_IP = $null
                    Send-JsonResponse $stream '200 OK' @{ ok = $true; task_id = $tid }
                } elseif ($act -eq 'stop') {
                    & docker compose -p $proj --env-file $ef -f compose.yaml stop *> $null
                    Send-JsonResponse $stream '200 OK' @{ ok = $true }
                } elseif ($act -eq 'open') {
                    $geo = Get-DesktopExit $proj $ef
                    $locked = [string]$em['BOX_LOCKED_IP']
                    if ($geo) {
                        $ip = $geo.ip; $cc = $geo.cc; $tz = $geo.tz; $ct = $geo.city
                        if ($cc -in $UnsupportedCountries) {
                            Send-JsonResponse $stream '200 OK' @{ ok = $true; blocked = $true; reason = 'unsupported_region'; url = "http://127.0.0.1:$prt"; locked_ip = $locked; current_ip = $ip; current_country = $cc; current_city = $ct; current_tz = $tz }
                        } elseif ($locked -and $ip -and $ip -ne $locked) {
                            Send-JsonResponse $stream '200 OK' @{ ok = $true; blocked = $true; reason = 'ip_changed'; url = "http://127.0.0.1:$prt"; locked_ip = $locked; current_ip = $ip; current_country = $cc; current_city = $ct; current_tz = $tz }
                        } else {
                            Send-JsonResponse $stream '200 OK' @{ ok = $true; opened = $true; url = "http://127.0.0.1:$prt" }
                        }
                    } else {
                        Send-JsonResponse $stream '200 OK' @{ ok = $true; blocked = $true; reason = 'probe_failed'; url = "http://127.0.0.1:$prt"; locked_ip = $locked; current_ip = ''; current_country = ''; current_city = ''; current_tz = '' }
                    }
                } elseif ($act -eq 'accept-ip-and-open') {
                    if ($jb.new_ip -and ([string]$jb.country) -notin $UnsupportedCountries) {
                        Write-EnvKey $ef 'BOX_LOCKED_IP' ([string]$jb.new_ip)
                    }
                    Send-JsonResponse $stream '200 OK' @{ ok = $true; opened = $true; url = "http://127.0.0.1:$prt" }
                } elseif ($act -eq 'open-window') {
                    # 出口核验由前端先调 open 完成。等锁和识别新窗口都在后台进行。
                    try {
                        $worker = [powershell]::Create()
                        [void]$worker.AddScript({
                            param($client, $stream, $file, $prt, $defs)
                            try {
                                foreach ($name in $defs.Keys) { Set-Item -LiteralPath "function:$name" -Value ([scriptblock]::Create($defs[$name])) -ErrorAction Stop }
                                try {
                                    # 主线程在等网络请求，开窗所需的消息循环放到独立进程。
                                    & powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File $file -WindowPort $prt *> $null
                                    if ($LASTEXITCODE -ne 0) { throw "开窗进程退出码为 $LASTEXITCODE" }
                                    $reply = @{ ok = $true; launched = $true }
                                } catch {
                                    $reply = @{ ok = $false; error = "打开桌面窗口失败：$($_.Exception.Message)" }
                                }
                                Send-JsonResponse $stream '200 OK' $reply
                            } finally { $client.Close() }
                        }.ToString())
                        $defs = @{}
                        foreach ($name in @('Send-HttpResponse', 'Send-JsonResponse')) { $defs[$name] = (Get-Command $name).Definition }
                        foreach ($arg in @($client, $stream, $GoldCagePs1, $prt, $defs)) { [void]$worker.AddArgument($arg) }
                        try { $async = $worker.BeginInvoke() } catch { $worker.Dispose(); throw }
                        $Pickers += @{ Worker = $worker; Async = $async }
                        $client = $null; continue
                    } catch { }
                    try {
                        Open-AppWindow "http://127.0.0.1:$prt" '1440,900'
                        Send-JsonResponse $stream '200 OK' @{ ok = $true; launched = $true }
                    } catch {
                        Send-JsonResponse $stream '200 OK' @{ ok = $false; error = "打开桌面窗口失败：$($_.Exception.Message)" }
                    }
                } elseif ($act -eq 'claude-terminal') {
                    Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoExit', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $GoldCagePs1 + '"'), '-Action', 'claude', '-Instance', $inst) | Out-Null
                    Send-JsonResponse $stream '200 OK' @{ ok = $true }
                } elseif ($act -eq 'box-check') {
                    $out = (& docker compose -p $proj --env-file $ef -f compose.yaml exec -T -u root desktop /usr/local/bin/box-check 2>&1) -join "`n"
                    if ([string]::IsNullOrWhiteSpace($out)) {
                        Send-JsonResponse $stream '200 OK' @{ ok = $false; error = '未收到自检报告，请确认桌面已启动后重试' }
                    } elseif ($LASTEXITCODE -ne 0) {
                        Send-JsonResponse $stream '200 OK' @{ ok = $false; error = $out }
                    } else {
                        Send-JsonResponse $stream '200 OK' @{ ok = $true; output = $out }
                    }
                } elseif ($act -eq 'delete') {
                    if (([string]$jb.confirm_name) -ne $inst) {
                        Send-JsonResponse $stream '200 OK' @{ ok = $false; error = '环境名确认不一致' }
                    } elseif ((Get-DockerInfo) -notmatch '\|') {
                        Send-JsonResponse $stream '200 OK' @{ ok = $false; error = '请先启动 Docker，再删除环境' }
                    } else {
                        & docker compose -p $proj --env-file $ef -f compose.yaml down *> $null
                        if ($inst -eq 'default' -and (docker ps -aq --filter 'label=com.docker.compose.project=claudebox' 2>$null)) { & docker compose -p claudebox --env-file $ef -f compose.yaml down *> $null }
                        if ($em['DATA_VOLUME']) { docker volume rm $em['DATA_VOLUME'] *> $null }
                        # 容器或数据卷没删掉时不能删配置，否则剩下的东西就没有入口可管了
                        $left = [bool](docker ps -aq --filter "label=com.docker.compose.project=$proj" 2>$null)
                        if (-not $left -and $em['DATA_VOLUME']) { docker volume inspect $em['DATA_VOLUME'] *> $null; $left = ($LASTEXITCODE -eq 0) }
                        if ($left) {
                            Send-JsonResponse $stream '200 OK' @{ ok = $false; error = '容器或数据卷没有删除成功，配置已保留，请重试' }
                            $client.Close(); continue
                        }
                        if ($inst -eq 'default') {
                            # 默认环境的配置在项目根目录：恢复成没配置过的样子，只保留 LICENSE_KEY
                            foreach ($f in @('.env', '.settings-pending', '.settings-old', 'compose.ports.yaml', 'proxy\sing-box.json', 'proxy\.proxy-applied')) { Remove-Item -LiteralPath (Join-Path $Root $f) -Force -ErrorAction SilentlyContinue }
                            if ($em['LICENSE_KEY']) {
                                Copy-Item -LiteralPath (Join-Path $Root '.env.example') -Destination $ef -Force
                                Write-EnvKey $ef 'LICENSE_KEY' $em['LICENSE_KEY']
                            }
                        } else {
                            Remove-Item -LiteralPath (Join-Path $Root "instances\$inst") -Recurse -Force -ErrorAction SilentlyContinue
                        }
                        Send-JsonResponse $stream '200 OK' @{ ok = $true }
                    }
                }
                $client.Close(); continue
            }
        }

        Send-JsonResponse $stream '404 Not Found' @{ ok = $false; error = 'Not found' }
        $client.Close()
    } catch {
        if ($client) { try { $client.Close() } catch { } }
    }
}
