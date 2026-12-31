# GoldCage 金丝笼 · 作者 jidouqie（全网同名「吉豆茄」）· github.com/jidouqie/goldcage · 禁止去除署名，见 LICENSE-KEEP-ATTRIBUTION
# GoldCage Windows 控制脚本（由 start.bat / new-instance.bat / config.bat / rebuild.bat / hostrun.bat / claude.bat / stop.bat / check.bat / update.bat 调用）
#   -Action start       ：已在运行就直接检查出口与宿主机互通并打开窗口；否则启动（支持多实例选择）
#   -Action new-instance：新建一套独立隔离实例（独立端口、独立数据卷、独立 VPN 节点/出口 IP、独立硬件身份）
#   -Action claude      ：直接在本机原生终端启动容器内的官方 Claude Code CLI（无需打开网页远程桌面）
#   -Action shell       ：直接在本机原生终端进入容器内清洗过环境变量的交互式 bash
#   -Action config      ：修改网络出口（切换 VPN 节点/订阅链接，或切回本机代理端口）及共享目录 / hostrun 配置
#   -Action rebuild     ：拉取最新的基础镜像并重建桌面镜像，然后重启（由 rebuild.bat 调用）
#   -Action hostrun     ：一键开启/修复 Windows OpenSSH Server、授权容器公钥并刷新 hostrun（由 hostrun.bat 调用）
#   -Action stop        ：停止指定（或全部）实例
#   -Action check       ：运行容器内 box-check 自检与真机信息对比
#   -Action update      ：升级容器里的 Claude 桌面版、Claude Code 和 Chrome（由 update.bat 调用）
#   修订：qGfMmHo-LjKCFXmV22SXjxnX
param(
    [ValidateSet('start', 'new-instance', 'config', 'rebuild', 'hostrun', 'claude', 'shell', 'stop', 'check', 'update')][string]$Action = 'start',
    [string]$Instance = '',
    [switch]$Auto,
    [string]$Proxy = '',
    [string]$Node = '',
    [string]$SubNode = '',
    [string]$Wg = '',
    [switch]$PureIsolation,
    [Parameter(DontShow=$true)][ValidateRange(1,65535)][int]$WindowPort,
    [Parameter(ValueFromRemainingArguments = $true)][string[]]$PassArgs = @(),
    [Parameter(DontShow=$true)][hashtable]$LauncherWindow
)

$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
# docker compose 里系统环境变量的优先级高于 .env。DATA_DIR 这类通用名字可能是别的软件设的，
# 会把容器数据写进它的目录，所以 compose.yaml 用到的变量只认 .env。
$ShellDataDir = $env:DATA_DIR
foreach ($k in ('BOX_CITY BOX_COUNTRY BOX_FPS BOX_FULLCOLOR BOX_HOSTNAME BOX_LANG BOX_LOCKED_IP BOX_SCALE BOX_TZ BOX_VIDEO_CRF CODE_DIR DATA_DIR DATA_VOLUME DESKTOP_DIR DESKTOP_IMAGE DESKTOP_PORT DOWNLOADS_DIR LICENSE_KEY MEM_LIMIT PROXY_URL SELKIES_USE_CSS_SCALING SINGBOX_CONFIG SKILLS_DIR UI_TITLE' -split ' ')) {
    if (-not $WindowPort) { Remove-Item -LiteralPath "Env:$k" -ErrorAction SilentlyContinue }
}
$CallerPwd = (Get-Location).Path
$Root = Split-Path -Parent $PSScriptRoot
Set-Location -LiteralPath $Root
$script:CurrentInstance = 'default'
$script:ProjectName = 'goldcage'
$DefaultProject = $script:ProjectName
$EnvFile = Join-Path $Root '.env'
$InstancesDir = Join-Path $Root 'instances'
$RenderScript = Join-Path $Root 'proxy\render-singbox.ps1'
$script:BridgeContainer = ''
$script:BridgeJson = ''
$script:BridgePort = 0

# 默认环境是否真的配置过：有出口配置、填过节点、认领过数据卷，或者已经有容器（与 mac/lib-instance.sh 一致）
function Test-DefaultConfigured {
    if (Test-Path -LiteralPath (Join-Path $Root 'proxy\sing-box.json')) { return $true }
    $de = Join-Path $Root '.env'; $tp = Join-Path $Root '.env.example'
    if (Test-Path -LiteralPath $de) {
        $lines = @(Get-Content -LiteralPath $de -Encoding UTF8)
        if (@($lines | Where-Object { $_ -match '^PROXY_(NODE|WG)_URL=.' }).Count -gt 0) { return $true }
        $vol = $lines | Where-Object { $_ -match '^DATA_VOLUME=.' } | Select-Object -Last 1
        if ($vol -and (Test-Path -LiteralPath $tp) -and @(Get-Content -LiteralPath $tp -Encoding UTF8) -notcontains $vol) { return $true }
    }
    return [bool](Get-ProjectContainers $DefaultProject $true)
}

# 某个 compose 项目的容器 ID；默认环境连同改名前的 claudebox 项目一起查
function Get-ProjectContainers([string]$Project, [bool]$WithLegacy, [string[]]$Filters = @(), [bool]$RequireStatus = $false) {
    $projects = @($Project); if ($WithLegacy) { $projects += 'claudebox' }
    $extra = @(); foreach ($f in $Filters) { $extra += @('--filter', $f) }
    foreach ($pj in $projects) {
        docker ps -aq --filter "label=com.docker.compose.project=$pj" @extra 2>$null
        if ($RequireStatus -and $LASTEXITCODE -ne 0) { Fail '无法确认桌面是否已停止，请检查 Docker 后重试' }
    }
}

# 当前环境的某个服务是否在运行。只认自己的容器：端口上有响应可能是别的程序占着
function Test-ServiceRunning([string]$Service, [bool]$RequireStatus = $false) {
    return [bool](Get-ProjectContainers $script:ProjectName ($script:CurrentInstance -eq 'default') @("label=com.docker.compose.service=$Service", 'status=running') $RequireStatus)
}

# 已有的环境。只用启动器新建过环境的人没有默认环境，这时不列 default
function Get-InstanceList {
    $list = New-Object System.Collections.Generic.List[string]
    if (Test-Path -LiteralPath $InstancesDir -PathType Container) {
        foreach ($d in (Get-ChildItem -LiteralPath $InstancesDir -Directory | Sort-Object Name)) {
            if (Test-Path -LiteralPath (Join-Path $d.FullName '.env')) { $list.Add($d.Name) }
        }
    }
    if ($list.Count -eq 0 -or (Test-DefaultConfigured)) { $list.Insert(0, 'default') }
    return $list
}

function Use-Instance([string]$Name) {
    $n = if ($Name) { $Name.Trim() } else { 'default' }
    $script:CurrentInstance = $n
    if ($n -eq 'default') {
        $script:EnvFile = Join-Path $Root '.env'
        $script:ProjectName = 'goldcage'
    } else {
        $script:EnvFile = Join-Path $InstancesDir "$n\.env"
        $script:ProjectName = "goldcage-$n"
    }
    if (-not (Test-Path -LiteralPath $script:EnvFile)) {
        Fail "找不到实例 $n 的配置文件：$($script:EnvFile)"
    }
}

function Select-Instance([string]$Given, [bool]$AllowAll = $false) {
    if ($Given) { return $Given }
    $all = @(Get-InstanceList)
    if ($all.Count -le 1 -or $Auto) { return $all[0] }
    Write-Host ""
    Write-Host "已有实例：" -ForegroundColor Cyan
    for ($i = 0; $i -lt $all.Count; $i++) {
        $nm = $all[$i]
        $ef = if ($nm -eq 'default') { Join-Path $Root '.env' } else { Join-Path $InstancesDir "$nm\.env" }
        $prt = '3000'
        if (Test-Path -LiteralPath $ef) {
            $pl = Get-Content -LiteralPath $ef -Encoding UTF8 | Where-Object { $_ -match '^DESKTOP_PORT=' } | Select-Object -Last 1
            if ($pl) { $pv = $pl.Substring(13).Trim(); if ($pv) { $prt = $pv } }
        }
        $st = if (Test-PortLocal ([int]$prt)) { '运行中' } else { '已停止' }
        Write-Host ("  {0}) {1,-14} http://127.0.0.1:{2}  ({3})" -f ($i + 1), $nm, $prt, $st)
    }
    if ($AllowAll) { Write-Host ("  a) 全部实例") }
    $sel = (Read-Host "请选择编号（直接回车选 1）").Trim()
    if (-not $sel) { return $all[0] }
    if ($AllowAll -and $sel -match '^[aA]$') { return 'all' }
    $idx = 0
    if ([int]::TryParse($sel, [ref]$idx) -and $idx -ge 1 -and $idx -le $all.Count) { return $all[$idx - 1] }
    if ($all.Contains($sel)) { return $sel }
    Fail "没有这个选项：$sel"
}

# Windows 自带的 PowerShell 5.1 给外部程序传参时会吃掉参数里的双引号，要先转义成 \"；7.3 起已修正，不能重复转义
function ConvertTo-NativeArg([string]$s) {
    if ($PSVersionTable.PSVersion -ge [version]'7.3') { return $s }
    return ($s -replace '(\\*)"', '$1$1\"')
}

# .env 也可能被手工编辑。只用校验过的数字生成本机回环端口映射。
function Update-PortsFile([string]$Path) {
    $desktopPort = Get-EnvValue 'DESKTOP_PORT'
    if (-not $desktopPort) { $desktopPort = '3000' }
    $entries = @(); $seen = @{}
    foreach ($pair in ((Get-EnvValue 'BOX_EXTRA_PORTS') -split '[,，]')) {
        if ($pair -notmatch '\A *([0-9]{1,5})(?: *: *([0-9]{1,5}))? *\z') { continue }
        $hp = [int]$Matches[1]
        $cp = if ($Matches[2]) { [int]$Matches[2] } else { $hp }
        if ($hp -lt 1024 -or $hp -gt 65535 -or $cp -lt 1 -or $cp -gt 65535) { continue }
        if ($hp -eq $desktopPort -or $seen[$hp]) { continue }
        $seen[$hp] = $true
        $entries += "      - `"127.0.0.1:${hp}:$cp`""
        if ($entries.Count -ge 10) { break }
    }
    if ($entries.Count) {
        $lines = @('services:', '  net:', '    ports:') + $entries
        Write-SettingsFile $Path $lines
    } else { [IO.File]::Delete($Path) }
}

# 以前已经被系统的 DATA_DIR 带偏的环境：登录数据就在那个目录里，记进 .env 继续用，不能换成空数据卷
function Save-ShellDataDir {
    if (-not $ShellDataDir -or (Get-EnvValue 'DATA_DIR')) { return }
    $cid = Get-ProjectContainers $script:ProjectName ($script:CurrentInstance -eq 'default') @('label=com.docker.compose.service=desktop') | Select-Object -First 1
    if (-not $cid) { return }
    $mounts = (docker inspect -f '{{json .Mounts}}' $cid 2>$null) -join '' | ConvertFrom-Json
    if (-not ($mounts | Where-Object { $_.Destination -eq '/config' -and $_.Type -eq 'bind' })) { return }
    Set-EnvValue 'DATA_DIR' ($ShellDataDir -replace '\\', '/')
    Write-Host "  ⚠ 这套环境的数据一直存在 $ShellDataDir（来自系统环境变量 DATA_DIR），已写入 .env 继续使用。" -ForegroundColor Yellow
    Write-Host "    如果这个目录属于别的软件，请停止环境后把数据移到单独的目录，再修改 .env 里的 DATA_DIR。" -ForegroundColor Yellow
}

function Invoke-Compose {
    if ($args[0] -in @('up', 'run')) { Save-ShellDataDir }
    $files = @('-p', $script:ProjectName, '--env-file', $script:EnvFile, '-f', 'compose.yaml')
    if (Test-Path -LiteralPath (Join-Path $Root 'compose.override.yaml')) { $files += @('-f', 'compose.override.yaml') }
    if (Test-Path -LiteralPath (Join-Path $Root 'compose.custom.yaml'))   { $files += @('-f', 'compose.custom.yaml') }
    $portsFile = Join-Path (Split-Path -Parent $script:EnvFile) 'compose.ports.yaml'
    if ($args[0] -eq 'up') { Update-PortsFile $portsFile }
    if (Test-Path -LiteralPath $portsFile) { $files += @('-f', $portsFile) }
    & docker compose @files @args
}

function Fail($msg) {
    Write-Host ""
    Write-Host "✗ $msg" -ForegroundColor Red
    if (-not $Auto) { Read-Host "按回车关闭" | Out-Null }
    exit 1
}

# ---------- .env 读写（保持 UTF-8 无 BOM、LF 换行，docker compose 才能正确读取）----------
function Get-EnvLines { return @(Get-Content -LiteralPath $EnvFile -Encoding UTF8) }

function Get-EnvValue([string]$Key) {
    $line = Get-EnvLines | Where-Object { $_ -match "^$Key=" } | Select-Object -Last 1
    if ($null -eq $line) { return $null }          # 没有配置过
    return $line.Substring($Key.Length + 1)        # 可能是空字符串
}

function Set-EnvValue([string]$Key, [string]$Value) {
    $lines = [System.Collections.Generic.List[string]]::new()
    foreach ($l in Get-EnvLines) { $lines.Add($l) }
    # 设置应用时保留了模板注释，以最后一条有效配置为准。
    $index = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match "^$Key=" -or ($index -lt 0 -and $lines[$i] -match "^#$Key=")) { $index = $i }
    }
    if ($index -lt 0) { $lines.Add("$Key=$Value") } else { $lines[$index] = "$Key=$Value" }
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [IO.File]::WriteAllText($EnvFile, (($lines -join "`n") + "`n"), $utf8NoBom)
}

# 先写完整文件再替换，避免启动中断时只写进一部分设置。
function Write-SettingsFile([string]$Path, [string[]]$Lines) {
    $tmp = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        [IO.File]::WriteAllText($tmp, (($Lines -join "`n") + "`n"), (New-Object Text.UTF8Encoding($false)))
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($tmp, $Path, [NullString]::Value) }
        else { [IO.File]::Move($tmp, $Path) }
    } finally { [IO.File]::Delete($tmp) }
}

# 应用时保留原来的有效行；回退时 !KEY 表示删掉新增的行，模板里的注释始终不动。
function Set-SettingsFromFile([string]$Path, [string]$Backup = '') {
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.AddRange([IO.File]::ReadAllLines($EnvFile))
    $before = @()
    if ($Backup -and [IO.File]::Exists($Backup)) { $before = @([IO.File]::ReadAllLines($Backup)) }
    $originalCount = $before.Count
    foreach ($entry in [IO.File]::ReadAllLines($Path)) {
        $remove = $entry.StartsWith('!')
        if ($remove -and -not $Backup) { $key = $entry.Substring(1) }
        elseif ($entry -cmatch '^([A-Z_]+)=') { $key = $Matches[1] }
        else { continue }
        if ($key -cnotin @('MEM_LIMIT','BOX_SCALE','BOX_FULLCOLOR','HOSTRUN_ENABLED','DESKTOP_PORT','BOX_EXTRA_PORTS','SKILLS_DIR','DESKTOP_DIR','DOWNLOADS_DIR','CODE_DIR','BOX_DIRS_SET')) {
            continue
        }
        $previous = "!$key"
        for ($i = $lines.Count - 1; $i -ge 0; $i--) {
            if ($lines[$i] -cnotmatch "^$key=") { continue }
            $previous = $lines[$i]
            if ($remove) { $lines.RemoveAt($i) } else { $lines[$i] = $entry }
            break
        }
        if (-not $remove -and $previous -eq "!$key") { $lines.Add($entry) }
        # 上次可能被出口校验拦下，原值不能覆盖。之后又改了其他项时，只补上新增的键。
        if ($Backup -and $before -cnotcontains "!$key" -and -not ($before -cmatch "^$key=")) { $before += $previous }
    }
    if ($before.Count -gt $originalCount) { Write-SettingsFile $Backup $before }
    if (-not $Backup -or $before.Count) { Write-SettingsFile $EnvFile $lines.ToArray() }
}

# ---------- 目录询问 ----------
function Clean-Path([string]$p) {
    $p = $p.Trim().Trim('"').Trim("'").Trim()
    $p = $p -replace '\\', '/'
    if ($p.Length -gt 3) { $p = $p.TrimEnd('/') }
    return $p
}

function Ask-Dir([string]$Key, [string]$Desc, [string]$Default, [bool]$AllowEmpty, [bool]$Force, [string[]]$Note = @(), [bool]$WarnUser = $true) {
    $cur = Get-EnvValue $Key
    $curExists = ($cur) -and (Test-Path -LiteralPath $cur -PathType Container)
    $curIsInternal = ($null -ne $cur) -and ($cur -eq '') -and $AllowEmpty

    if (-not $Force) {
        if ($curExists -or $curIsInternal) { return }
    }

    $keep = $Default
    if ($curExists) { $keep = $cur }
    elseif ($curIsInternal) { $keep = '-' }

    # 需要提问时才显示说明（已经设置过就直接返回，不打印）
    foreach ($line in $Note) { Write-Host "  $line" -ForegroundColor DarkGray }
    while ($true) {
        Write-Host ""
        Write-Host "【$Desc】" -ForegroundColor Cyan
        if ($keep -eq '-') { Write-Host "  直接回车使用：不挂载真机目录（使用容器内部存储或空占位）" } else { Write-Host "  直接回车使用：$keep" }
        if ($AllowEmpty) { Write-Host "  输入 - 表示不放在真机" }
        Write-Host "  也可以把文件夹直接拖进这个窗口"
        $ans = Clean-Path (Read-Host "  请输入目录路径")
        if ($ans -eq '') { $ans = $keep }

        if ($ans -eq '-' -and $AllowEmpty) {
            Set-EnvValue $Key ''
            Write-Host "  已设置：不挂载真机目录" -ForegroundColor Green
            return
        }
        if ($ans -notmatch '^[A-Za-z]:/.+') {
            Write-Host "  ✗ 请输入完整路径，例如 D:/code（不能直接用盘符根目录）" -ForegroundColor Yellow
            continue
        }
        if ($WarnUser) {
            $user = $env:USERNAME
            $profileDir = ($env:USERPROFILE -replace '\\', '/')
            if (($ans -like "$profileDir*") -or ($user -and $ans -match "/$([regex]::Escape($user))(/|$)")) {
                Write-Host "  ⚠ 这个路径里含有本机用户名（$user），容器里能看到挂载路径，用户名会因此暴露。" -ForegroundColor Yellow
                $yn = Read-Host "  仍然使用？(y/N)"
                if ($yn -notmatch '^[yY]') { continue }
            }
        }
        try {
            New-Item -ItemType Directory -Force -Path $ans -ErrorAction Stop | Out-Null
        } catch {
            Write-Host "  ✗ 无法创建这个目录，请换一个" -ForegroundColor Yellow
            continue
        }
        Set-EnvValue $Key $ans
        Write-Host "  已设置：$ans" -ForegroundColor Green
        return
    }
}

function Setup-HostrunDirs([bool]$Force) {
    if ((Get-EnvValue 'BOX_DIRS_SET') -eq '1') {
        if (-not $Force) { return }
        Set-EnvValue 'BOX_DIRS_SET' ''
    }
    $hr = Get-EnvValue 'HOSTRUN_ENABLED'
    $curCode = Get-EnvValue 'CODE_DIR'
    $curSkills = Get-EnvValue 'SKILLS_DIR'

    if (-not $Force) {
        if ($hr -eq '0') { return }
        if ($curCode -and (Test-Path -LiteralPath $curCode -PathType Container) -and
            $curSkills -and (Test-Path -LiteralPath $curSkills -PathType Container)) {
            if (-not $hr) { Set-EnvValue 'HOSTRUN_ENABLED' '1' }
            return
        }
    }

    Write-Host ""
    Write-Host "【宿主机算力与目录互通（hostrun，Windows 测试版，默认开启）】" -ForegroundColor Cyan
    Write-Host "  开启后自动启用 Windows 自带 OpenSSH 并打通容器到真机的免密 SSH："
    Write-Host "  · 编译、独显转码（ffmpeg）、全局工具和 Skill 都交回真机满血运行（大脑在笼子，身体在真机）"
    Write-Host "  · 自动映射真机的 ~/.agents/skills、桌面、下载和代码目录到容器 /skills 与 /workspace/*"
    Write-Host "  （注：开启后容器对真机有完整命令权限；若需要完全不碰真机的纯隔离模式，请输入 n）" -ForegroundColor DarkGray
    $ans = Read-Host "  是否开启宿主机互通？(Y/n，直接回车默认开启)"
    if ($ans -match '^[nN]') {
        Set-EnvValue 'HOSTRUN_ENABLED' '0'
        Set-EnvValue 'SKILLS_DIR' ''
        Set-EnvValue 'DESKTOP_DIR' ''
        Set-EnvValue 'DOWNLOADS_DIR' ''
        Set-EnvValue 'CODE_DIR' ''
        Write-Host "  已设为：纯隔离模式（不挂载真机工作目录、不开启 SSH 互通）" -ForegroundColor Yellow
        return
    }

    Set-EnvValue 'HOSTRUN_ENABLED' '1'
    $profileNorm = ($env:USERPROFILE -replace '\\', '/').TrimEnd('/')
    $defSkills = if ($curSkills) { $curSkills } else { "$profileNorm/.agents/skills" }
    New-Item -ItemType Directory -Force -Path $defSkills -ErrorAction SilentlyContinue | Out-Null
    Set-EnvValue 'SKILLS_DIR' $defSkills

    $curDesk = Get-EnvValue 'DESKTOP_DIR'
    if (-not $curDesk) {
        $deskRaw = [Environment]::GetFolderPath('Desktop')
        if ($deskRaw -and (Test-Path -LiteralPath $deskRaw -PathType Container)) {
            Set-EnvValue 'DESKTOP_DIR' (($deskRaw -replace '\\', '/').TrimEnd('/'))
        }
    }
    $curDl = Get-EnvValue 'DOWNLOADS_DIR'
    if (-not $curDl) {
        $dlRaw = Join-Path $env:USERPROFILE 'Downloads'
        if (Test-Path -LiteralPath $dlRaw -PathType Container) {
            Set-EnvValue 'DOWNLOADS_DIR' (($dlRaw -replace '\\', '/').TrimEnd('/'))
        }
    }

    $defCode = if ($curCode) { $curCode } elseif (Test-Path -LiteralPath 'D:\') { 'D:/code' } else { "$profileNorm/code" }
    $codeNote = @('提示：如果电脑有 D 盘等非系统盘，把代码目录放在独立盘上更整洁（如 D:/code）。')
    Ask-Dir 'CODE_DIR' '宿主机代码工作目录（容器内挂载为 /workspace/code，供 Claude 与 hostrun 直接读写编译）' $defCode $true $Force $codeNote $false

    Write-Host "  ✓ 共享目录映射已就绪：" -ForegroundColor Green
    Write-Host "    /skills              ⇔ $(Get-EnvValue 'SKILLS_DIR')"
    if (Get-EnvValue 'DESKTOP_DIR')   { Write-Host "    /workspace/Desktop   ⇔ $(Get-EnvValue 'DESKTOP_DIR')" }
    if (Get-EnvValue 'DOWNLOADS_DIR') { Write-Host "    /workspace/Downloads ⇔ $(Get-EnvValue 'DOWNLOADS_DIR')" }
    if (Get-EnvValue 'CODE_DIR')      { Write-Host "    /workspace/code      ⇔ $(Get-EnvValue 'CODE_DIR')" }
}

function Setup-Dirs([bool]$Force) {
    if ($Auto) {
        if ($null -eq (Get-EnvValue 'DATA_DIR')) { Set-EnvValue 'DATA_DIR' '' }
        if ($PureIsolation) {
            Set-EnvValue 'HOSTRUN_ENABLED' '0'
            Set-EnvValue 'SKILLS_DIR' ''
            Set-EnvValue 'DESKTOP_DIR' ''
            Set-EnvValue 'DOWNLOADS_DIR' ''
            Set-EnvValue 'CODE_DIR' ''
            Write-Host "  ✓ 自动配置：纯隔离模式（HOSTRUN_ENABLED=0）" -ForegroundColor Green
            return
        }
        if ((Get-EnvValue 'BOX_DIRS_SET') -eq '1') {
            foreach ($k in @('SKILLS_DIR','DESKTOP_DIR','DOWNLOADS_DIR','CODE_DIR')) {
                $dv = Get-EnvValue $k
                if ($dv) { New-Item -ItemType Directory -Force -Path $dv -ErrorAction SilentlyContinue | Out-Null }
            }
            return
        }
        if ((Get-EnvValue 'HOSTRUN_ENABLED') -eq '0') {
            Set-EnvValue 'SKILLS_DIR' ''
            Set-EnvValue 'DESKTOP_DIR' ''
            Set-EnvValue 'DOWNLOADS_DIR' ''
            Set-EnvValue 'CODE_DIR' ''
            Write-Host "  ✓ 自动配置：纯隔离模式（HOSTRUN_ENABLED=0）" -ForegroundColor Green
        } else {
            Set-EnvValue 'HOSTRUN_ENABLED' '1'
            $profileNorm = ($env:USERPROFILE -replace '\\', '/').TrimEnd('/')
            $curSkills = Get-EnvValue 'SKILLS_DIR'
            $defSkills = if ($curSkills) { $curSkills } else { "$profileNorm/.agents/skills" }
            New-Item -ItemType Directory -Force -Path $defSkills -ErrorAction SilentlyContinue | Out-Null
            Set-EnvValue 'SKILLS_DIR' $defSkills
            if (-not (Get-EnvValue 'DESKTOP_DIR')) {
                $deskRaw = [Environment]::GetFolderPath('Desktop')
                if ($deskRaw -and (Test-Path -LiteralPath $deskRaw -PathType Container)) { Set-EnvValue 'DESKTOP_DIR' (($deskRaw -replace '\\', '/').TrimEnd('/')) }
            }
            if (-not (Get-EnvValue 'DOWNLOADS_DIR')) {
                $dlRaw = Join-Path $env:USERPROFILE 'Downloads'
                if (Test-Path -LiteralPath $dlRaw -PathType Container) { Set-EnvValue 'DOWNLOADS_DIR' (($dlRaw -replace '\\', '/').TrimEnd('/')) }
            }
            $curCode = Get-EnvValue 'CODE_DIR'
            $defCode = if ($curCode) { $curCode } elseif (Test-Path -LiteralPath 'D:\') { 'D:/code' } else { "$profileNorm/code" }
            New-Item -ItemType Directory -Force -Path $defCode -ErrorAction SilentlyContinue | Out-Null
            Set-EnvValue 'CODE_DIR' $defCode
            Write-Host "  ✓ 自动配置共享目录：/skills ⇔ $defSkills | /workspace/code ⇔ $defCode" -ForegroundColor Green
        }
        return
    }
    $note = @(
        '说明：Windows 上把用户数据放在真机文件夹，可能出现 SSH 私钥权限报错、Chrome 偶尔变慢；',
        '      放在 Docker 内部存储最稳定（会占用 Docker 虚拟磁盘 1-2 GB）。'
    )
    $hrCur = Get-EnvValue 'HOSTRUN_ENABLED'
    $warnData = ($hrCur -eq '0')
    Ask-Dir 'DATA_DIR' '用户数据目录（Chrome 资料、Claude 登录状态，建议直接回车放 Docker 内部存储）' '-' $true $Force $note $warnData
    Setup-HostrunDirs $Force
}

function Get-EnglishLangForRegion([string]$Country, [string]$Tz) {
    $cc = if ($Country) { $Country.Trim().ToUpperInvariant() } else { '' }
    if ($cc -eq 'UK') { $cc = 'GB' }
    if ($cc -in @('US','GB','SG','AU','CA','HK','IE','NZ','PH','ZA','DK','BW','SC','ZW')) {
        return "en_${cc}.UTF-8"
    }
    if ($Tz -match '^(Europe|Africa|Indian|Australia)/') { return 'en_GB.UTF-8' }
    if ($cc -in @('AT','DE','FR','NL','CH','BE','LU','SE','NO','FI','IT','ES','PT','PL','CZ','HU','RO','GR','IN','MY','TH','ID','VN','AE','IL','TR')) {
        return 'en_GB.UTF-8'
    }
    return 'en_US.UTF-8'
}

function Test-ClaudeUnsupportedCountry([string]$Country) {
    if (-not $Country) { return $false }
    $cc = $Country.Trim().ToUpperInvariant()
    return ($cc -in @('CN','HK','MO','RU','BY','IR','KP','CU','SY','VE','MM','AF','SD','SS','SO','LY','YE','ER','CF','CD','ML','NI'))
}

function Get-CountryCnName([string]$Country) {
    $map = @{
        'CN'='中国大陆'; 'HK'='中国香港'; 'MO'='中国澳门'; 'RU'='俄罗斯'; 'BY'='白俄罗斯';
        'IR'='伊朗'; 'KP'='朝鲜'; 'CU'='古巴'; 'SY'='叙利亚'; 'VE'='委内瑞拉'; 'MM'='缅甸'; 'AF'='阿富汗';
        'SD'='苏丹'; 'SS'='南苏丹'; 'SO'='索马里'; 'LY'='利比亚'; 'YE'='也门'; 'ER'='厄立特里亚';
        'CF'='中非'; 'CD'='刚果（金）'; 'ML'='马里'; 'NI'='尼加拉瓜'
    }
    $cc = if ($Country) { $Country.Trim().ToUpperInvariant() } else { '' }
    if ($map.ContainsKey($cc)) { return $map[$cc] }
    return $cc
}

function Get-InstanceSingBoxPath {
    $rel = Get-EnvValue 'SINGBOX_CONFIG'
    if (-not $rel) { $rel = './proxy/sing-box.json' }
    $cleanRel = ($rel -replace '^\./', '') -replace '/', '\'
    return (Join-Path $Root $cleanRel)
}

function Get-ProxyAppliedFile {
    $sb = Get-InstanceSingBoxPath
    return (Join-Path (Split-Path -Parent $sb) '.proxy-applied')
}

function Get-CurrentProxyEnvSpec {
    $wg = Get-EnvValue 'PROXY_WG_URL'
    $extra = if ($wg) { "|$wg" } else { '' }
    return "{0}|{1}|{2}|{3}{4}" -f (Get-EnvValue 'PROXY_MODE'), (Get-EnvValue 'PROXY_PORT'), (Get-EnvValue 'PROXY_NODE_URL'), (Get-EnvValue 'PROXY_SUB_NODE'), $extra
}

function Save-ProxyAppliedSpec {
    $f = Get-ProxyAppliedFile
    $dir = Split-Path -Parent $f
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [IO.File]::WriteAllText($f, ((Get-CurrentProxyEnvSpec) + "`n"), (New-Object Text.UTF8Encoding($false)))
}

function Stop-SingBoxBridge {
    if ($script:BridgeContainer) {
        try { docker rm -f $script:BridgeContainer *> $null } catch { }
        $script:BridgeContainer = ''
    }
    if ($script:BridgeJson -and (Test-Path -LiteralPath $script:BridgeJson)) {
        Remove-Item -LiteralPath $script:BridgeJson -Force -ErrorAction SilentlyContinue
        $script:BridgeJson = ''
    }
    $script:BridgePort = 0
}

function Start-SingBoxBridge([string]$SbPath) {
    Stop-SingBoxBridge
    if (-not (Test-Path -LiteralPath $SbPath)) { return $false }
    $p = 18910
    while ($p -lt 18999 -and (Test-PortLocal $p)) { $p++ }
    $tmpJson = Join-Path ([IO.Path]::GetTempPath()) ("gc-sb-bridge-" + [guid]::NewGuid().ToString('N') + ".json")
    try {
        $cfg = Get-Content -LiteralPath $SbPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $mixedList = New-Object System.Collections.Generic.List[object]
        $mixedList.Add([ordered]@{ type = 'mixed'; tag = 'mixed-in'; listen = '0.0.0.0'; listen_port = 1080 })
        $cfg.inbounds = $mixedList
        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        [IO.File]::WriteAllText($tmpJson, (($cfg | ConvertTo-Json -Depth 16) + "`n"), $utf8NoBom)
    } catch {
        Remove-Item -LiteralPath $tmpJson -Force -ErrorAction SilentlyContinue
        return $false
    }
    $cname = "goldcage-bridge-$PID-" + (Get-Random -Minimum 1000 -Maximum 9999)
    $mountSrc = ($tmpJson -replace '\\', '/')
    docker run -d --rm --name $cname --add-host "host.docker.internal:host-gateway" -p "127.0.0.1:${p}:1080" -v "${mountSrc}:/etc/sing-box/config.json:ro" ghcr.io/sagernet/sing-box:latest run -c /etc/sing-box/config.json *> $null
    if ($LASTEXITCODE -ne 0) {
        Remove-Item -LiteralPath $tmpJson -Force -ErrorAction SilentlyContinue
        return $false
    }
    $script:BridgeContainer = $cname
    $script:BridgeJson = $tmpJson
    $script:BridgePort = $p
    for ($i = 0; $i -lt 25; $i++) {
        if (Test-PortLocal $p) { return $true }
        Start-Sleep -Milliseconds 200
    }
    Stop-SingBoxBridge
    return $false
}

function Get-ConfiguredProxyAddr {
    $sb = Get-InstanceSingBoxPath
    if (-not (Test-Path -LiteralPath $sb)) { return $null }
    try {
        $cfg = Get-Content -LiteralPath $sb -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($cfg.endpoints -and @($cfg.endpoints).Count -gt 0) { return $null }
        $out = $cfg.outbounds | Select-Object -First 1
        if (-not $out -or $out.type -ne 'socks' -or -not $out.server_port -or $out.username) { return $null }
        $h = [string]$out.server
        if (-not $h -or $h -eq 'host.docker.internal') { $h = '127.0.0.1' }
        return "${h}:$($out.server_port)"
    } catch { return $null }
}

# 启动器发起的启动没有终端可以回答问题：留一行机器可读的原因，让面板弹窗询问
function Write-PanelBlocked([string]$Reason, [string]$Ip, [string]$Cc, [string]$City, [string]$Tz) {
    if ($env:GC_PANEL -eq '1') { Write-Host ("GC_BLOCKED|{0}|{1}|{2}|{3}|{4}|{5}" -f $Reason, (Get-EnvValue 'BOX_LOCKED_IP'), $Ip, $Cc, $City, $Tz) }
}
# 用户已在面板里确认接受的出口 IP；any 表示用户刚在面板里主动更换了出口
function Test-PanelAccepted([string]$Ip) {
    return ($env:GC_ACCEPT_IP -and ($env:GC_ACCEPT_IP -eq 'any' -or $env:GC_ACCEPT_IP -eq $Ip))
}

function Stop-AndBlockStartup([string]$Message) {
    try {
        $cid = (Invoke-Compose ps -q desktop 2>$null)
        if ($cid) {
            Invoke-Compose stop desktop *> $null
            Write-Host "  （已同步暂停后台桌面容器，防止后台请求经未确认的出口发出；数据完全保留）" -ForegroundColor Yellow
        }
    } catch { }
    Fail $Message
}

function Test-ValidCityTz([string]$Tz) {
    if (-not $Tz) { return $false }
    $t = $Tz.Trim()
    if ($t -match '^(UTC|GMT|Universal|Zulu|Factory|localtime|Etc/|SystemV/)') { return $false }
    return ($t -match '^[A-Za-z_]+/[A-Za-z0-9_/\+\-]+$')
}

function Get-TzFromSubdivision([string]$Country, [string]$RegionName, [string]$City) {
    $cc = if ($Country) { $Country.Trim().ToUpperInvariant() } else { '' }
    $key = ("$City,$RegionName").ToLowerInvariant()
    switch ($cc) {
        'US' {
            if ($key -match 'honolulu|hawaii') { return 'Pacific/Honolulu' }
            if ($key -match 'anchorage|fairbanks|juneau|alaska') { return 'America/Anchorage' }
            if ($key -match 'phoenix|tucson|scottsdale|mesa|arizona') { return 'America/Phoenix' }
            if ($key -match 'denver|boulder|colorado|salt lake|utah|albuquerque|new mexico|boise|idaho|montana|wyoming') { return 'America/Denver' }
            if ($key -match 'chicago|illinois|dallas|richardson|plano|houston|austin|san antonio|texas|minneapolis|minnesota|st\. louis|kansas city|missouri|new orleans|louisiana|milwaukee|wisconsin|nashville|memphis|tennessee|oklahoma|iowa|arkansas|alabama|mississippi|nebraska') { return 'America/Chicago' }
            if ($key -match 'indianapolis|indiana') { return 'America/Indiana/Indianapolis' }
            if ($key -match 'detroit|michigan') { return 'America/Detroit' }
            if ($key -match 'new york|manhattan|brooklyn|buffalo|new jersey|newark|clifton|secaucus|piscataway|ashburn|reston|virginia|miami|orlando|tampa|jacksonville|florida|atlanta|georgia|boston|massachusetts|philadelphia|pittsburgh|pennsylvania|washington, d|district of columbia|charlotte|raleigh|north carolina|south carolina|columbus|cleveland|ohio|baltimore|maryland|connecticut|delaware|maine|new hampshire|rhode island|vermont|west virginia') { return 'America/New_York' }
            if ($key -match 'los angeles|san jose|san francisco|fremont|santa clara|sunnyvale|mountain view|palo alto|san diego|sacramento|irvine|california|seattle|spokane|washington|portland|hillsboro|oregon|las vegas|reno|nevada') { return 'America/Los_Angeles' }
        }
        'CA' {
            if ($key -match 'vancouver|victoria|british columbia') { return 'America/Vancouver' }
            if ($key -match 'calgary|edmonton|alberta') { return 'America/Edmonton' }
            if ($key -match 'regina|saskatoon|saskatchewan') { return 'America/Regina' }
            if ($key -match 'winnipeg|manitoba') { return 'America/Winnipeg' }
            if ($key -match 'halifax|nova scotia|new brunswick|prince edward') { return 'America/Halifax' }
            if ($key -match 'st\. john|newfoundland') { return 'America/St_Johns' }
            if ($key -match 'toronto|ottawa|ontario|montreal|quebec') { return 'America/Toronto' }
        }
        'AU' {
            if ($key -match 'perth|western australia') { return 'Australia/Perth' }
            if ($key -match 'brisbane|gold coast|queensland') { return 'Australia/Brisbane' }
            if ($key -match 'adelaide|south australia') { return 'Australia/Adelaide' }
            if ($key -match 'darwin|northern territory') { return 'Australia/Darwin' }
            if ($key -match 'hobart|tasmania') { return 'Australia/Hobart' }
            if ($key -match 'melbourne|victoria') { return 'Australia/Melbourne' }
            if ($key -match 'sydney|new south wales|canberra|capital territory') { return 'Australia/Sydney' }
        }
    }
    return ''
}

function Format-GeoCityLabel([string]$City, [string]$RegionName) {
    $c = if ($City) { ($City -replace '[''"`\\\$|;#\r\n]', '').Trim() } else { '' }
    $r = if ($RegionName) { ($RegionName -replace '[''"`\\\$|;#\r\n]', '').Trim() } else { '' }
    if ($c -and $r -and ($c -ne $r)) { return "$c, $r" }
    if ($c) { return $c }
    return $r
}

# 出口 IP 安全守卫与初始城市级时区永久锁定：
# 1) 首次构建/初始化时通过多源 GeoIP 识别代理出口 IP 实际所在的【具体城市】并匹配该城市所属 IANA 时区（语言保持纯英文），绝不按国家一刀切，且永久锁定不再变动；
# 2) 若出口 IP 属于 Claude 官方不支持地区（CN/HK/MO/RU 等），立即警告并阻断；
# 3) 后续每次启动/打开时，若检测到出口 IP 与上次锁定的 BOX_LOCKED_IP 不一致，先阻断启动并警告，用户确认接受风险后才打开（容器内部环境保持锁定不变）。
function Test-AndLockRegionIp {
    $curTz    = Get-EnvValue 'BOX_TZ'
    $curCc    = Get-EnvValue 'BOX_COUNTRY'
    $curCity  = Get-EnvValue 'BOX_CITY'
    $curLang  = Get-EnvValue 'BOX_LANG'
    $lockedIp = Get-EnvValue 'BOX_LOCKED_IP'

    $proxy = Get-ConfiguredProxyAddr
    $curl  = Join-Path $env:SystemRoot 'System32\curl.exe'
    $ip = ''; $cc = ''; $tz = ''; $cityLabel = ''
    $startedBridge = $false
    $desktopRunning = $false
    try {
        $dcid = (Invoke-Compose ps -q desktop 2>$null)
        if ($dcid -and ((docker inspect -f '{{.State.Running}}' $dcid 2>$null) -eq 'true')) {
            $desktopRunning = $true
        }
    } catch { }

    if (-not $desktopRunning -and -not $proxy) {
        $sbPath = Get-InstanceSingBoxPath
        if (Start-SingBoxBridge $sbPath) {
            $proxy = "127.0.0.1:$($script:BridgePort)"
            $startedBridge = $true
        }
    }

    if ($desktopRunning -or ($proxy -and (Test-Path -LiteralPath $curl))) {
        $cands = New-Object System.Collections.Generic.List[object]
        $sources = @(
            @{ id = 1; url = 'https://ipinfo.io/json' },
            @{ id = 2; url = 'https://ipwho.is/' },
            @{ id = 3; url = 'https://get.geojs.io/v1/ip/geo.json' }
        )
        foreach ($src in $sources) {
            try {
                $raw = if ($desktopRunning) {
                    (Invoke-Compose exec -T desktop curl -fsSL -m 5 $src.url 2>$null) -join "`n"
                } else {
                    (& $curl -fsSL -m 5 --socks5-hostname $proxy $src.url 2>$null) -join "`n"
                }
                if (-not $raw) { continue }
                $obj = $raw | ConvertFrom-Json
                $sIp = ''; $sCc = ''; $sTz = ''; $sCity = ''; $sReg = ''
                if ($src.id -eq 1) {
                    $sIp = [string]$obj.ip; $sCc = [string]$obj.country; $sTz = [string]$obj.timezone; $sCity = [string]$obj.city; $sReg = [string]$obj.region
                } elseif ($src.id -eq 2) {
                    if ($obj.success -ne $true) { continue }
                    $sIp = [string]$obj.ip; $sCc = [string]$obj.country_code; $sTz = [string]$obj.timezone.id; $sCity = [string]$obj.city; $sReg = [string]$obj.region
                } else {
                    $sIp = [string]$obj.ip; $sCc = [string]$obj.country_code; $sTz = [string]$obj.timezone; $sCity = [string]$obj.city; $sReg = [string]$obj.region
                }
                if (-not $sIp -or -not $sCc) { continue }
                $sCc = $sCc.Trim().ToUpperInvariant()
                if ($sCc -eq 'UK') { $sCc = 'GB' }
                if ($sCc -notmatch '^[A-Z]{2}$') { continue }
                if (-not (Test-ValidCityTz $sTz)) {
                    $sTz = Get-TzFromSubdivision $sCc $sReg $sCity
                }
                if (-not (Test-ValidCityTz $sTz)) { continue }
                $cands.Add([pscustomobject]@{
                    Ip      = $sIp.Trim()
                    Cc      = $sCc
                    Tz      = $sTz.Trim()
                    Loc     = (Format-GeoCityLabel $sCity $sReg)
                    HasCity = (-not [string]::IsNullOrWhiteSpace($sCity))
                })
            } catch { }
        }

        if ($cands.Count -gt 0) {
            # 第一优先级：解析出了具体城市（HasCity=true）的候选里按 (国家+城市时区) 多数投票选出共识结果
            $best = $null; $bestVotes = 0
            foreach ($c in ($cands | Where-Object { $_.HasCity })) {
                $v = @($cands | Where-Object { $_.Cc -eq $c.Cc -and $_.Tz -eq $c.Tz }).Count
                if ($v -gt $bestVotes) { $bestVotes = $v; $best = $c }
            }
            if (-not $best) {
                foreach ($c in $cands) {
                    $v = @($cands | Where-Object { $_.Cc -eq $c.Cc -and $_.Tz -eq $c.Tz }).Count
                    if ($v -gt $bestVotes) { $bestVotes = $v; $best = $c }
                }
            }
            if ($best) {
                $ip = $best.Ip; $cc = $best.Cc; $tz = $best.Tz; $cityLabel = $best.Loc
            }
        }
    }
    if ($startedBridge) { Stop-SingBoxBridge }

    if (-not $ip -or -not $cc -or -not $tz) {
        Write-Host ""
        Write-Host "  ⚠ 警告：未能通过代理探测到当前出口 IP（代理软件可能未启动、端口未通或节点超时）！" -ForegroundColor Yellow
        if ($Auto) { Write-PanelBlocked 'probe_failed'; Stop-AndBlockStartup "无法验证代理出口 IP，已自动阻断启动" }
        $ans = Read-Host "  是否仍要强制继续启动？(y/N，直接回车取消并阻断)"
        if ($ans -notmatch '^[yY]') {
            Stop-AndBlockStartup "已阻断启动，请确认代理节点正常后再试"
        }
        return
    }

    $cc = $cc.Trim().ToUpperInvariant()
    if ($cc -eq 'UK') { $cc = 'GB' }
    $probedPlace = if ($cityLabel) { "$cityLabel, $cc" } else { $cc }
    $unsupported = Test-ClaudeUnsupportedCountry $cc

    if ($unsupported) {
        $cnName = Get-CountryCnName $cc
        Write-Host ""
        Write-Host "  🚨 严重警告：检测到当前代理出口 IP（$ip · $probedPlace $cnName）属于 Claude 官方不受支持的地区！" -ForegroundColor Red
        Write-Host "     （不支持地区含中国大陆 CN、香港 HK、澳门 MO、俄罗斯 RU 等，详见 anthropic.com/supported-countries）" -ForegroundColor Yellow
        Write-Host "     使用该出口极易导致无法登录或触发账号风控封禁（常见原因：选了香港节点，或代理未开全局模式导致分流直连）。" -ForegroundColor Yellow
        if ($Auto) { Write-PanelBlocked 'unsupported_region' $ip $cc $cityLabel $tz; Stop-AndBlockStartup "检测到不受支持的代理出口地区（$cc），已自动阻断启动。请提醒用户切换至美国、新加坡、英国、日本、欧盟等受支持地区节点并开启全局模式" }
        $ans = (Read-Host "  已阻断本次启动。如你明确知晓并接受风险仍要强制打开，请输入 yes（直接回车取消）").Trim()
        if ($ans -ne 'yes') {
            Stop-AndBlockStartup "已取消启动。请切换至美国、新加坡、英国、日本、欧盟等受支持地区节点并开启全局模式后重试"
        }
    }

    # 情况 A：首次构建/初始化（环境尚未锁定）→ 按出口 IP 所在具体城市匹配城市时区与英文地区并永久锁定
    if (-not $curTz -or $curTz -eq 'auto') {
        $lang = Get-EnglishLangForRegion $cc $tz
        Set-EnvValue 'BOX_COUNTRY' $cc
        Set-EnvValue 'BOX_CITY' $cityLabel
        Set-EnvValue 'BOX_TZ' $tz
        Set-EnvValue 'BOX_LANG' $lang
        if (-not $unsupported) { Set-EnvValue 'BOX_LOCKED_IP' $ip }
        Write-Host "  ✓ 已按代理出口 IP 所在城市（$ip · $probedPlace）匹配并永久锁定环境：城市时区 $tz，地区/语言 $lang（纯英文，后续不再变动）" -ForegroundColor Green
        return
    }

    # 情况 B：环境已构建锁定 → 绝不修改 BOX_TZ / BOX_COUNTRY / BOX_LANG
    if (-not $curLang -or $curLang -eq 'auto') {
        $curLang = Get-EnglishLangForRegion $curCc $curTz
        Set-EnvValue 'BOX_LANG' $curLang
    }
    if (-not $curCc -or $curCc -eq 'auto') {
        $curCc = if ($curLang -match '^en_([A-Z]{2})\.') { $Matches[1] } else { 'US' }
        Set-EnvValue 'BOX_COUNTRY' $curCc
    }
    $lockedPlace = if ($curCity) { "$curCity, $curCc" } else { $curCc }

    if (-not $lockedIp) {
        if (($cc -ne $curCc) -or ($tz -ne $curTz)) {
            Write-Host ""
            Write-Host "  ⚠ 警告：当前代理出口位置（$ip · $probedPlace / $tz）与本实例锁定的环境（$lockedPlace / $curTz）不一致！" -ForegroundColor Yellow
            Write-Host "    （为保护账号指纹稳定，已构建好的容器内部环境 $curTz 不会被修改）" -ForegroundColor DarkGray
            if (Test-PanelAccepted $ip) { $ans = 'y' }
            elseif ($Auto) {
                Write-PanelBlocked 'ip_changed' $ip $cc $cityLabel $tz
                Stop-AndBlockStartup "出口城市时区（$cc / $tz）与实例锁定环境（$curCc / $curTz）不一致，已自动阻断"
            } else { $ans = Read-Host "  是否接受此次出口风险并继续打开？(y/N，直接回车取消并阻断)" }
            if ($ans -notmatch '^[yY]') {
                Stop-AndBlockStartup "已阻断启动。请切回 $lockedPlace（$curTz）代理节点后再启动"
            }
        } elseif (-not $curCity -and $cityLabel -and ($cc -eq $curCc) -and ($tz -eq $curTz)) {
            $curCity = $cityLabel
            Set-EnvValue 'BOX_CITY' $curCity
            $lockedPlace = "$curCity, $curCc"
        }
        if (-not $unsupported) { Set-EnvValue 'BOX_LOCKED_IP' $ip }
        Write-Host "  ✓ 代理出口校验通过并已锁定基准 IP：$ip（环境保持 $lockedPlace / $curTz / $curLang 不变）" -ForegroundColor Green
        return
    }

    if ($ip -ne $lockedIp) {
        Write-Host ""
        Write-Host "  ⚠ 警告：检测到代理出口 IP 已发生变化，已先阻断本次启动以保护账号安全！" -ForegroundColor Yellow
        Write-Host "    · 原锁定出口 IP：$lockedIp（锁定环境：$lockedPlace · $curTz · $curLang）" -ForegroundColor Cyan
        Write-Host "    · 当前新出口 IP：$ip（当前城市位置：$probedPlace · $tz）" -ForegroundColor Yellow
        Write-Host "    （注：若确认继续，容器内部已构建好的地区与城市时区 $curTz 仍将保持锁定不变）" -ForegroundColor DarkGray
        if (Test-PanelAccepted $ip) { $ans = 'y' }
        elseif ($Auto) {
            Write-PanelBlocked 'ip_changed' $ip $cc $cityLabel $tz
            Stop-AndBlockStartup "代理出口 IP 已变化（$lockedIp → $ip），已自动阻断；请切回原节点，或在启动器里点「启动」并确认接受新 IP"
        } else { $ans = Read-Host "  是否接受本次 IP 变更风险并继续打开？(y/N，直接回车取消并阻断)" }
        if ($ans -notmatch '^[yY]') {
            Stop-AndBlockStartup "已阻断启动。请切回原代理节点（$lockedIp）后再重新启动"
        }
        if (-not $unsupported) { Set-EnvValue 'BOX_LOCKED_IP' $ip }
        Write-Host "  ✓ 已确认接受新出口 IP（$ip），容器环境保持 $lockedPlace / $curTz / $curLang 不变" -ForegroundColor Green
        return
    }

    if (-not $curCity -and $cityLabel -and ($cc -eq $curCc) -and ($tz -eq $curTz)) {
        $curCity = $cityLabel
        Set-EnvValue 'BOX_CITY' $curCity
        $lockedPlace = "$curCity, $curCc"
    }
    Write-Host "  ✓ 代理出口 IP 校验一致：$ip（$lockedPlace · $curTz）" -ForegroundColor Green
}

function Test-PortLocal([int]$Port) {
    $c = New-Object Net.Sockets.TcpClient
    try { return ($c.ConnectAsync('127.0.0.1', $Port).Wait(1200) -and $c.Connected) } catch { return $false } finally { $c.Close() }
}

function Add-KeyLine([string]$Path, [string]$KeyLine) {
    $utf8NoBom = New-Object Text.UTF8Encoding($false)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
    $existing = @()
    if (Test-Path -LiteralPath $Path) {
        $existing = @([IO.File]::ReadAllLines($Path, $utf8NoBom))
    }
    foreach ($l in $existing) {
        if ($l.Trim() -eq $KeyLine.Trim()) { return $false }
    }
    $list = New-Object System.Collections.Generic.List[string]
    foreach ($l in $existing) { if ($l.Trim() -ne '') { $list.Add($l) } }
    $list.Add($KeyLine.Trim())
    [IO.File]::WriteAllText($Path, (($list -join "`n") + "`n"), $utf8NoBom)
    return $true
}

function Remove-KeyLine {
    param([string]$Path, [string]$Blob)
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $utf8NoBom = New-Object Text.UTF8Encoding($false)
    $lines = @([IO.File]::ReadAllLines($Path, $utf8NoBom))
    # 只删带 hostrun: 标记的行，不碰用户自己的公钥
    $keep = @($lines | Where-Object {
        -not ($_.Contains('hostrun:') -and $_ -cmatch '^\s*(?:(?:[^\s"]|"(?:\\.|[^"\\])*")+\s+)?ssh-\S+\s+(\S+)' -and $Matches[1] -ceq $Blob)
    })
    if ($keep.Count -eq $lines.Count) { return }
    $text = if ($keep.Count) { ($keep -join "`n") + "`n" } else { '' }
    [IO.File]::WriteAllText($Path, $text, $utf8NoBom)
}

# 互通关闭后收回授权：先从本机授权文件删掉这套环境的公钥，再删容器里的私钥。
# 其余配置保留，重新打开互通时会生成新密钥并沿用原来的选项。
function Revoke-Hostrun {
    $keyPath = 'a=host; e=/config/.config/claude-vm-hostrun/env; [ ! -f "$e" ] || a=$(. "$e" >/dev/null 2>&1; printf %s "${HOST_ALIAS:-host}"); k=/config/.ssh/id_$a'
    $readKey = ConvertTo-NativeArg ($keyPath + '; [ ! -f "$k" ] || ssh-keygen -y -P "" -f "$k"')
    $pub = @(Invoke-Compose exec -T -u abc desktop bash -c $readKey 2>$null) | Where-Object { $_ -cmatch '^ssh-\S+ [A-Za-z0-9+/=]+(?:\s|$)' } | Select-Object -First 1
    if (-not $pub) { return }
    $blob = ($pub.Trim() -split '\s+')[1]
    $userAk = Join-Path $env:USERPROFILE '.ssh\authorized_keys'
    try { Remove-KeyLine $userAk $blob }
    catch { Write-Host "  ! 没能从 $userAk 删除这套环境的公钥，请手动删除含 hostrun: 的对应行" -ForegroundColor Yellow }

    # 管理员用户的授权文件要提权才能改：还能登录就说明公钥在那里
    # 不复用已有的 ControlMaster 连接，否则删掉授权后也可能探测成功。
    $probe = ConvertTo-NativeArg ($keyPath + '; ssh -n -S none -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=4 -- "$a" echo ok')
    $still = @(Invoke-Compose exec -T -u abc desktop bash -c $probe 2>$null) -match '^ok'
    if ($still) {
        $admAk = Join-Path $env:ProgramData 'ssh\administrators_authorized_keys'
        $removed = $false
        if (-not ($Action -eq 'rebuild' -and $env:GC_PANEL -eq '1')) {
            $code = "`$ErrorActionPreference = 'Stop'`nfunction Remove-KeyLine {`n$((Get-Command Remove-KeyLine).Definition)`n}`ntry { Remove-KeyLine '$($admAk.Replace("'", "''"))' '$blob'; exit 0 } catch { exit 1 }"
            $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($code))
            Write-Host '  正在收回容器的登录授权，请在弹出的 Windows 管理员授权框中点击「是」...' -ForegroundColor Yellow
            try {
                $proc = Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $enc) -Verb RunAs -Wait -PassThru -ErrorAction Stop
                $removed = ($proc.ExitCode -eq 0)
            } catch { }
        }
        if (-not $removed) { Write-Host "  ! $admAk 里还留着这套环境的公钥（容器里的私钥会被删除）。建议用管理员身份删掉其中含 $($blob.Substring([Math]::Max(0, $blob.Length - 12))) 的那一行" -ForegroundColor Yellow }
    }
    Invoke-Compose exec -T -u abc desktop bash -c (ConvertTo-NativeArg ($keyPath + '; rm -f -- "$k" "$k.pub"')) *> $null
    if ($LASTEXITCODE -eq 0) { Write-Host '  ✓ 宿主机互通已关闭，容器的 SSH 密钥已删除' -ForegroundColor Green }
    else { Write-Host '  ! 没能删除容器里的 SSH 密钥，请重启这套环境再试一次' -ForegroundColor Yellow }
}

# 自动启用 Windows OpenSSH Server、配置防火墙与 administrators_authorized_keys 权限，并在容器内跑通 box-hostrun-setup
function Ensure-Hostrun([bool]$Force) {
    $hr = Get-EnvValue 'HOSTRUN_ENABLED'
    if ($hr -eq '0') {
        try { Revoke-Hostrun }
        catch { Write-Host '  ! 未能收回宿主机互通授权，请检查 SSH 密钥后重试' -ForegroundColor Yellow }
        return
    }

    # 快速检查：已打通时只检查旧防火墙规则
    if (-not $Force -and (Test-PortLocal 22)) {
        Invoke-Compose exec -T -u abc desktop test -f /config/.config/claude-vm-hostrun/env *> $null
        if ($LASTEXITCODE -eq 0) {
            Invoke-Compose exec -T -u abc desktop ssh -n -o BatchMode=yes -o ConnectTimeout=3 host "echo ok" *> $null
            if ($LASTEXITCODE -eq 0) {
                [void](Invoke-HostrunElevation $Force)
                Write-Host "  ✓ 宿主机 SSH 互通（hostrun）已就绪" -ForegroundColor Green
                return
            }
        }
    }

    Write-Host "正在自动打通 Windows 宿主机 SSH 互通（hostrun）..." -ForegroundColor Cyan
    for ($i = 0; $i -lt 30; $i++) {
        Invoke-Compose exec -T desktop id abc *> $null
        if ($LASTEXITCODE -eq 0) { break }
        Start-Sleep -Seconds 1
    }

    $pubLines = @(Invoke-Compose exec -T -u abc desktop /usr/local/bin/box-hostrun-setup --print-pubkey 2>$null)
    $pub = ($pubLines | Select-Object -Last 1)
    if ($pub) { $pub = $pub.Trim() }
    if (-not $pub -or $pub -notmatch '^ssh-') {
        Write-Host "  ! 未能读取容器 SSH 公钥，稍后可双击 windows\hostrun.bat 重试" -ForegroundColor Yellow
        return
    }

    # 1) 写入普通用户的 ~/.ssh/authorized_keys
    $userAk = Join-Path $env:USERPROFILE '.ssh\authorized_keys'
    try { [void](Add-KeyLine $userAk $pub) } catch { }

    # 2) 检测是否需要提权开启 sshd / 防火墙 / administrators_authorized_keys（Windows 管理员组用户必须走 ProgramData）
    $needElev = -not (Test-PortLocal 22)
    if (-not $needElev) {
        $probeTarget = "$($env:USERNAME)@host.docker.internal"
        Invoke-Compose exec -T -u abc desktop ssh -n -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=4 -i /config/.ssh/id_host $probeTarget "echo ok" *> $null
        if ($LASTEXITCODE -ne 0) { $needElev = $true }
    }

    if ($needElev) {
        if (-not (Invoke-HostrunElevation $Force $pub)) { return }
    } else {
        [void](Invoke-HostrunElevation $Force)
    }

    $mapArgs = @()
    $d = Get-EnvValue 'SKILLS_DIR';    if ($d) { $mapArgs += @('--map', "/skills=$d") }
    $d = Get-EnvValue 'DESKTOP_DIR';   if ($d) { $mapArgs += @('--map', "/workspace/Desktop=$d") }
    $d = Get-EnvValue 'DOWNLOADS_DIR'; if ($d) { $mapArgs += @('--map', "/workspace/Downloads=$d") }
    $d = Get-EnvValue 'CODE_DIR';      if ($d) { $mapArgs += @('--map', "/workspace/code=$d") }

    Invoke-Compose exec -T -u abc desktop /usr/local/bin/box-hostrun-setup --host-user $env:USERNAME @mapArgs
    if ($LASTEXITCODE -ne 0) {
        Write-Host "  ! hostrun 容器侧自检未通过，可根据上方提示排查后双击 windows\hostrun.bat 重试" -ForegroundColor Yellow
    }
}

# 只比较 IPv4 地址范围。Windows 可能把同一段地址显示成前缀、点分掩码或起止地址。
function Get-GoldCageSshAddresses {
    '127.0.0.1', '172.16.0.0/12', '192.168.65.0/24'
}

function Get-SshAddressScope {
    param([string[]]$RemoteAddress)
    function Get-IPv4Number([string]$Ip) {
        if ($Ip -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { throw 'IPv4' }
        $n = 0L
        foreach ($part in $Ip.Split('.')) { $n = $n * 256 + [byte]$part }
        return $n
    }
    function Get-Range([string]$Address) {
        $parts = $Address.Trim() -split '[-/]', 2
        $first = Get-IPv4Number $parts[0]
        $last = $first
        if ($Address.Contains('/')) {
            if ($parts[1] -match '^\d{1,2}$' -and [int]$parts[1] -le 32) {
                $mask = (1L -shl (32 - [int]$parts[1])) - 1
            } else {
                $mask = 4294967295L - (Get-IPv4Number $parts[1])
                if (($mask -band ($mask + 1)) -ne 0) { throw 'mask' }
            }
            $first = $first -band (-bnot $mask)
            $last = $first + $mask
        } elseif ($parts.Count -eq 2) {
            $last = Get-IPv4Number $parts[1]
            if ($last -lt $first) { throw 'range' }
        }
        return [pscustomobject]@{ First = $first; Last = $last }
    }

    if (-not $RemoteAddress) { return 'Wide' }
    $allowed = @(foreach ($item in (Get-GoldCageSshAddresses)) { Get-Range $item })
    $seen = @{}
    foreach ($item in $RemoteAddress) {
        try { $range = Get-Range $item } catch { return 'Wide' }
        $inside = $false
        foreach ($net in $allowed) {
            if ($range.First -ge $net.First -and $range.Last -le $net.Last) {
                $inside = $true
                if ($range.First -eq $net.First -and $range.Last -eq $net.Last) { $seen[$net.First] = $true }
                break
            }
        }
        if (-not $inside) { return 'Wide' }
    }
    if ($seen.Count -eq $allowed.Count -and $RemoteAddress.Count -eq $allowed.Count) { return 'Exact' }
    return 'Narrow'
}

function Get-SshRuleInfo {
    param([string]$Name)
    try { $rule = Get-NetFirewallRule -Name $Name -ErrorAction Stop }
    catch {
        if ($_.CategoryInfo.Category -eq 'ObjectNotFound') { return }
        throw
    }
    if ($null -eq $rule) { return }
    $port = $rule | Get-NetFirewallPortFilter -ErrorAction Stop
    $addr = $rule | Get-NetFirewallAddressFilter -ErrorAction Stop
    if ($null -eq $port -or $null -eq $addr) { throw "无法读取防火墙规则 $Name 的端口或地址" }
    [pscustomobject]@{
        Name = $Name
        Enabled = [string]$rule.Enabled -eq 'True'
        InboundAllow = [string]$rule.Direction -eq 'Inbound' -and [string]$rule.Action -eq 'Allow'
        Protocol = [string]$port.Protocol
        LocalPort = @($port.LocalPort)
        RemoteAddress = @($addr.RemoteAddress)
    }
}

function Test-SshRuleWide($Rule) {
    return ($null -ne $Rule -and $Rule.Enabled -and $Rule.InboundAllow -and
        (Get-SshAddressScope $Rule.RemoteAddress) -eq 'Wide')
}

# 系统规则可能是用户自己开的。只有确实向所有地址开放 TCP 22 时才询问。
function Test-OpenSshRulePublic {
    param($Rule)
    if ($null -eq $Rule -or -not $Rule.Enabled -or -not $Rule.InboundAllow -or
        $Rule.Protocol -notin @('TCP','6','Any','256')) { return $false }
    if (-not ($Rule.RemoteAddress -match '^(Any|\*|0\.0\.0\.0/(0|0\.0\.0\.0)|0\.0\.0\.0-255\.255\.255\.255|::/0)$')) { return $false }
    foreach ($p in $Rule.LocalPort) {
        if ($p -in @('Any','*','22') -or ($p -match '^(\d{1,5})-(\d{1,5})$' -and [int]$Matches[1] -le 22 -and [int]$Matches[2] -ge 22)) { return $true }
    }
    return $false
}

# 启动时只读注册表。远程地址和端口可重复，省略表示不限。
function ConvertFrom-SshRuleValue([string]$Name, [string]$Value) {
    if (-not $Value) { return }
    $fields = $Value -split '\|'
    $ports = @()
    $remote = @()
    $protocol = 'Any'
    switch -Regex ($fields) {
        '^Protocol=(.*)$' { $protocol = $Matches[1] }
        '^LPort=(.*)$' { $ports += $Matches[1] }
        '^RA(?:4|6|42|62)=(.*)$' { $remote += $Matches[1] }
    }
    if ($ports.Count -eq 0) { $ports = @('Any') }
    if ($remote.Count -eq 0) { $remote = @('Any') }
    [pscustomobject]@{
        Name = $Name
        Enabled = $fields -contains 'Active=TRUE'
        InboundAllow = $fields -contains 'Dir=In' -and $fields -contains 'Action=Allow'
        Protocol = $protocol
        LocalPort = $ports
        RemoteAddress = $remote
    }
}

function Get-HostrunFirewallState([bool]$CheckSystem, [string]$Name = 'GoldCage-OpenSSH-In-TCP') {
    $path = 'HKLM:\SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy\FirewallRules'
    $names = @($Name)
    if ($CheckSystem) { $names += 'OpenSSH-Server-In-TCP' }
    foreach ($id in $names) {
        try {
            $value = Get-ItemPropertyValue -LiteralPath $path -Name $id -ErrorAction Stop
            ConvertFrom-SshRuleValue $id $value
        } catch { }
    }
}

function Set-GoldCageSshRule {
    param([string]$Name = 'GoldCage-OpenSSH-In-TCP', [int]$LocalPort = 22)
    $params = @{
        Name = $Name; Enabled = 'True'; Direction = 'Inbound'; Action = 'Allow'; Profile = 'Any'
        Protocol = 'TCP'; LocalPort = "$LocalPort"; RemoteAddress = @(Get-GoldCageSshAddresses)
        ErrorAction = 'Stop'
    }
    if (Get-SshRuleInfo $Name) {
        Set-NetFirewallRule @params | Out-Null
    } else {
        $display = if ($Name -eq 'GoldCage-OpenSSH-In-TCP') { 'GoldCage OpenSSH Server (sshd)' } else { $Name }
        New-NetFirewallRule @params -DisplayName $display | Out-Null
    }
    $rule = Get-SshRuleInfo $Name
    if ($null -eq $rule -or -not $rule.Enabled -or -not $rule.InboundAllow) { throw "防火墙规则 $Name 未启用入站放行" }
    if ($rule.Protocol -notin @('TCP','6') -or ($rule.LocalPort -join ',') -ne "$LocalPort") { throw "防火墙规则 $Name 的端口不是 TCP $LocalPort" }
    if ((Get-SshAddressScope $rule.RemoteAddress) -ne 'Exact') { throw "防火墙规则 $Name 的远程地址不符" }
}

function Set-HostrunFirewall {
    param([bool]$Installed, [bool]$Tighten, [bool]$DisableSystem, [string]$SystemName = 'OpenSSH-Server-In-TCP')
    if ($Installed -or $DisableSystem) {
        $rule = Get-SshRuleInfo $SystemName
        if ($null -ne $rule -and ($Installed -or (Test-OpenSshRulePublic $rule))) {
            Disable-NetFirewallRule -Name $SystemName -ErrorAction Stop | Out-Null
            if ((Get-SshRuleInfo $SystemName).Enabled) { throw "未能关闭 Windows 防火墙规则 $SystemName" }
        }
    }
    if ($Tighten) { Set-GoldCageSshRule }
}

function New-HostrunElevatedScript {
    param([string]$StatusFile, [string]$PublicKey, [bool]$Tighten, [bool]$DisableSystem)
    $defs = foreach ($fn in 'Get-GoldCageSshAddresses','Get-SshAddressScope','Get-SshRuleInfo','Test-OpenSshRulePublic','Set-GoldCageSshRule','Set-HostrunFirewall') {
        "function $fn {`n$((Get-Command $fn).Definition)`n}"
    }
    $qStatus = $StatusFile.Replace("'", "''")
    $qPub = $PublicKey.Replace("'", "''")
    $setupCode = ''
    if ($PublicKey) {
        $setupCode = @"
    try { `$svc = Get-Service -Name sshd -ErrorAction Stop }
    catch {
        if (`$_.FullyQualifiedErrorId -notlike 'NoServiceFoundForGivenName,*') { throw }
        `$svc = `$null
    }
    `$installed = `$null -eq `$svc
    if (-not `$svc) {
        Write-Host '正在安装 Windows 自带 OpenSSH Server 组件（首次需要 20-60 秒，请稍候）...' -ForegroundColor Cyan
        Add-WindowsCapability -Online -Name 'OpenSSH.Server~~~~0.0.1.0' -ErrorAction SilentlyContinue | Out-Null
        `$svc = Get-Service -Name sshd -ErrorAction SilentlyContinue
    }
    if (-not `$svc) {
        & "`$env:SystemRoot\System32\dism.exe" /Online /Add-Capability /CapabilityName:OpenSSH.Server~~~~0.0.1.0 /NoRestart *> `$null
        `$svc = Get-Service -Name sshd -ErrorAction SilentlyContinue
    }
    if (-not `$svc -and (Get-Command winget.exe -ErrorAction SilentlyContinue)) {
        Write-Host '正在通过 winget 安装 Microsoft OpenSSH...' -ForegroundColor Cyan
        & winget.exe install --id Microsoft.OpenSSH.Preview -e --accept-package-agreements --accept-source-agreements *> `$null
        `$svc = Get-Service -Name sshd -ErrorAction SilentlyContinue
    }
    if (-not `$svc) {
        Write-St 'NO_SSHD:系统未找到 OpenSSH Server 组件，请在「设置 → 系统 → 可选功能」中添加 OpenSSH 服务器后重试'
        exit 1
    }

    Set-Service -Name sshd -StartupType Automatic -ErrorAction Stop
    if (`$svc.Status -ne 'Running') { Start-Service -Name sshd -ErrorAction Stop }

    # Windows 默认 sshd_config 对管理员组用户强制读取 C:\ProgramData\ssh\administrators_authorized_keys，
    # 且 ACL 必须严格仅允许 SYSTEM (*S-1-5-18) 与 Administrators (*S-1-5-32-544) 访问（用 SID 兼容所有语言系统）
    `$sshDir = Join-Path `$env:ProgramData 'ssh'
    New-Item -ItemType Directory -Force -Path `$sshDir | Out-Null
    `$admAk = Join-Path `$sshDir 'administrators_authorized_keys'
    `$lines = New-Object System.Collections.Generic.List[string]
    `$found = `$false
    if (Test-Path -LiteralPath `$admAk) {
        foreach (`$l in [IO.File]::ReadAllLines(`$admAk, `$utf8NoBom)) {
            if (`$l.Trim() -eq `$pubKey.Trim()) { `$found = `$true }
            if (`$l.Trim() -ne '') { `$lines.Add(`$l) }
        }
    }
    if (-not `$found) { `$lines.Add(`$pubKey.Trim()) }
    [IO.File]::WriteAllText(`$admAk, ((`$lines -join "`n") + "`n"), `$utf8NoBom)
    & "`$env:SystemRoot\System32\icacls.exe" `$admAk /inheritance:r /grant '*S-1-5-18:F' /grant '*S-1-5-32-544:F' *> `$null
"@
    }
    return @"
`$ErrorActionPreference = 'Continue'
`$utf8NoBom = New-Object Text.UTF8Encoding(`$false)
`$pubKey = '$qPub'
`$stFile = '$qStatus'
function Write-St([string]`$s) { [IO.File]::WriteAllText(`$stFile, `$s, `$utf8NoBom) }
$($defs -join "`n")
try {
    `$installed = `$false
$setupCode
    try {
        `$ErrorActionPreference = 'Stop'
        Set-HostrunFirewall -Installed `$installed -Tighten $([int]$Tighten) -DisableSystem $([int]$DisableSystem)
    } catch {
        if (-not `$pubKey) { throw }
        Write-St ("OK|FW:" + (`$_.Exception.Message -replace '[\r\n]+', ' '))
        exit 0
    }
    Write-St 'OK'
    exit 0
} catch {
    Write-St ("ERR:" + `$_.Exception.Message)
    exit 1
}
"@
}

function Test-HostrunAdmin {
    return ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# 有公钥时一并配置 sshd，否则只升级旧防火墙规则。两种情况共用一次管理员授权。
function Invoke-HostrunElevation([bool]$Force, [string]$PublicKey = '') {
    $setup = [bool]$PublicKey
    if (-not $setup -and $Action -in @('claude','shell')) { return }
    $unattended = $Action -eq 'rebuild' -and $env:GC_PANEL -eq '1'
    $interactive = $Action -eq 'hostrun' -and -not $Auto
    $tighten = $setup
    $disableSystem = $false
    if (-not $setup -or $interactive) {
        $rules = @(Get-HostrunFirewallState $interactive)
        $gc = $rules | Where-Object { $_.Name -eq 'GoldCage-OpenSSH-In-TCP' }
        if (-not $setup) { $tighten = Test-SshRuleWide $gc }
        $system = $rules | Where-Object { $_.Name -eq 'OpenSSH-Server-In-TCP' }
        if ($interactive -and $gc -and (Test-OpenSshRulePublic $system)) {
            Write-Host '  Windows 自带的规则允许同一网络里的任何设备连接本机 22 端口。如果你会从其他设备用 SSH 登录这台电脑，请保留它。' -ForegroundColor Yellow
            $disableSystem = (Read-Host '  关闭这条 Windows 规则吗？(y/N，回车保留)') -match '^(y|yes|是)$'
        }
    }
    if (-not $tighten -and -not $disableSystem) { return }
    if ($unattended) {
        Write-Host '  宿主机互通需要管理员授权，请稍后双击 windows\hostrun.bat 修复。' -ForegroundColor Yellow
        return $false
    }

    # 全部启动时，防火墙更新失败也只提示一次，各环境仍可单独授权公钥。
    if ($Action -eq 'start' -and $pickedInst -eq 'all') {
        if (-not $setup -and $script:SshFirewallAttempted) { return }
        $script:SshFirewallAttempted = $true
    }
    $marker = Join-Path $env:LOCALAPPDATA 'GoldCage\ssh-firewall-declined'
    $warning = '  ! SSH 防火墙规则仍对外开放，请双击 windows\hostrun.bat 修复。'
    if (-not $setup -and -not $Force -and [IO.File]::Exists($marker)) {
        Write-Host $warning -ForegroundColor Yellow
        return
    }
    $statusFile = Join-Path $env:TEMP ("goldcage-sshd-" + [guid]::NewGuid() + ".txt")
    $elevScript = [IO.Path]::ChangeExtension($statusFile, '.ps1')
    try {
        $code = New-HostrunElevatedScript $statusFile $PublicKey $tighten $disableSystem
        [IO.File]::WriteAllText($elevScript, $code, (New-Object Text.UTF8Encoding($true)))
        $psExe = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
        if (Test-HostrunAdmin) {
            & $psExe -NoProfile -ExecutionPolicy Bypass -File $elevScript | Out-Host
        } else {
            if ($setup) {
                Write-Host '  请在弹出的 Windows 管理员授权框中点击「是」，以自动开启本机 OpenSSH 服务与容器免密登录...' -ForegroundColor Yellow
            } else {
                Write-Host '  正在收紧 SSH 防火墙规则，请在管理员授权框中点击「是」。'
            }
            try {
                Start-Process -FilePath $psExe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $elevScript + '"')) -Verb RunAs -Wait -ErrorAction Stop
            } catch {
                $reason = $_.Exception.GetBaseException()
                if ($reason.NativeErrorCode -ne 1223 -and -not $reason.Message.Contains(([ComponentModel.Win32Exception]::new(1223)).Message)) { throw }
                if ($tighten) {
                    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($marker))
                    [IO.File]::WriteAllText($marker, '')
                }
                if ($setup) { Write-Host '  ! 未授予管理员权限，请稍后双击 windows\hostrun.bat 开启宿主机互通。' -ForegroundColor Yellow }
                else { Write-Host $warning -ForegroundColor Yellow }
                return $false
            }
        }

        if (-not [IO.File]::Exists($statusFile)) { throw '未收到管理员脚本的执行结果' }
        $st = [IO.File]::ReadAllText($statusFile).Trim()
        if ($setup -and $st -match '^OK\|FW:(.*)$') {
            Write-Host "  ! SSH 防火墙规则更新失败：$($Matches[1])" -ForegroundColor Yellow
            return $true
        }
        if ($st -ne 'OK') { throw $st }
        if ($tighten -and [IO.File]::Exists($marker)) { [IO.File]::Delete($marker) }
        if ($setup) { Write-Host '  ✓ Windows OpenSSH 服务与容器公钥授权已完成' -ForegroundColor Green }
        else { Write-Host '  ✓ SSH 防火墙规则已更新' -ForegroundColor Green }
        return $true
    } catch {
        Write-Host "  ! Windows OpenSSH 自动配置未完成：$($_.Exception.Message)" -ForegroundColor Yellow
        # 防火墙服务停用等情况下每次都会失败，记下来，避免每次启动都弹授权框。
        if ($tighten -and -not $setup) {
            try { [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($marker)); [IO.File]::WriteAllText($marker, '') } catch { }
        }
        return $false
    } finally {
        Remove-Item -LiteralPath $elevScript, $statusFile -Force -ErrorAction SilentlyContinue
    }
}

# 浏览器会沿用上次保存的窗口大小，--start-maximized 只在第一次生效，所以打开后自己把窗口最大化。
# 要在页面连上桌面之前就最大化：连上之后再改大小，桌面背景有时不会重画新出来的区域（留黑边）。
# 只认 Chrome / Edge 进程里新出现的可见窗口，不会动到别的程序
function Add-GcWin {
    if ('GcWin' -as [type]) { return }
    Add-Type -ErrorAction Stop -TypeDefinition @"
using System; using System.Text; using System.Collections.Generic; using System.Runtime.InteropServices;
public static class GcWin {
    delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr l);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint cmd);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetWindowLong(IntPtr h, int index);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetWindowTextLength(IntPtr h);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern IntPtr SendMessageTimeout(IntPtr h, uint msg, IntPtr w, IntPtr l, uint flags, uint ms, out IntPtr result);
    [DllImport("user32.dll")] static extern bool IsWindow(IntPtr h);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr h, int n);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr h);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] static extern bool IsHungAppWindow(IntPtr h);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint from, uint to, bool attach);
    [StructLayout(LayoutKind.Sequential)]
    struct FLASHWINFO { public uint cbSize; public IntPtr hwnd; public uint dwFlags, uCount, dwTimeout; }
    [DllImport("user32.dll")] static extern bool FlashWindowEx(ref FLASHWINFO info);
    static bool IsBrowserWindow(IntPtr h) {
        var cls = new StringBuilder(64);
        return IsWindow(h) && GetClassName(h, cls, cls.Capacity) > 0 && cls.ToString() == "Chrome_WidgetWin_1";
    }
    // 窗口句柄、实际浏览器进程号、进程启动时间（UTC 文件时间），全部按整数保存。
    public static string Identity(IntPtr h, string browser) {
        uint pid;
        if (!IsBrowserWindow(h) || GetWindowThreadProcessId(h, out pid) == 0) return null;
        using (var p = System.Diagnostics.Process.GetProcessById((int)pid)) {
            string name = p.ProcessName.ToLowerInvariant();
            if (name != "chrome" && name != "msedge") return null;
            if (!String.IsNullOrEmpty(browser) && !String.Equals(name, System.IO.Path.GetFileNameWithoutExtension(browser), StringComparison.OrdinalIgnoreCase)) return null;
            return h.ToInt64() + " " + pid + " " + p.StartTime.ToFileTimeUtc();
        }
    }
    // SetForegroundWindow 返回成功也可能只闪任务栏。前台切换是异步的，三次合计等约 240ms。
    static bool WaitForForeground(IntPtr h) {
        var timer = System.Diagnostics.Stopwatch.StartNew();
        while (GetForegroundWindow() != h) {
            if (timer.ElapsedMilliseconds >= 80) return false;
            System.Threading.Thread.Sleep(10);
        }
        return true;
    }
    public static void Activate(IntPtr h) {
        if (IsIconic(h)) ShowWindowAsync(h, 9); // SW_RESTORE
        if (GetForegroundWindow() == h) return;
        SetForegroundWindow(h);
        if (WaitForForeground(h)) return;

        // 后台线程被拒绝时，临时连接前台线程的输入队列，先断开再等焦点。
        IntPtr fg = GetForegroundWindow();
        if (fg == h) return;
        uint pid, self = GetCurrentThreadId(), other = GetWindowThreadProcessId(fg, out pid);
        if (other != 0 && other != self && !IsHungAppWindow(fg) && AttachThreadInput(self, other, true)) {
            try {
                BringWindowToTop(h);
                SetForegroundWindow(h);
            } finally { AttachThreadInput(self, other, false); }
            if (WaitForForeground(h)) return;
        }
        // 拿不到焦点也尽量让窗口可见，保留用户原有的置顶设置。
        const int GWL_EXSTYLE = -20, WS_EX_TOPMOST = 0x8;
        const uint flags = 0x1 | 0x2 | 0x40; // SWP_NOSIZE | SWP_NOMOVE | SWP_SHOWWINDOW
        bool topmost = (GetWindowLong(h, GWL_EXSTYLE) & WS_EX_TOPMOST) != 0;
        try { SetWindowPos(h, new IntPtr(-1), 0, 0, 0, 0, flags); } // HWND_TOPMOST
        finally {
            if (!topmost) SetWindowPos(h, new IntPtr(-2), 0, 0, 0, 0, flags); // HWND_NOTOPMOST
        }
        if (!WaitForForeground(h)) {
            var info = new FLASHWINFO { cbSize = (uint)Marshal.SizeOf(typeof(FLASHWINFO)), hwnd = h, dwFlags = 2, uCount = 3, dwTimeout = 0 };
            FlashWindowEx(ref info);
        }
    }
    // 「在当前窗口打开」会把面板变为桌面，不再把它当面板激活或关闭。
    public static bool IsPanel(IntPtr h) {
        var title = new StringBuilder(512);
        return GetWindowText(h, title, title.Capacity) > 0 && title.ToString().Contains("GoldCage 启动器");
    }
    public static bool RefreshPanel(IntPtr h) {
        const uint WM_APPCOMMAND = 0x0319, SMTO_ABORTIFHUNG = 2;
        const int APPCOMMAND_BROWSER_REFRESH = 3;
        IntPtr handled;
        return SendMessageTimeout(h, WM_APPCOMMAND, h, new IntPtr(APPCOMMAND_BROWSER_REFRESH << 16),
            SMTO_ABORTIFHUNG, 1000, out handled) != IntPtr.Zero && handled != IntPtr.Zero;
    }
    public static void ClosePanel(IntPtr h) {
        const uint WM_CLOSE = 0x0010;
        if (!PostMessage(h, WM_CLOSE, IntPtr.Zero, IntPtr.Zero)) return;
        for (int i = 0; i < 40 && IsWindow(h); i++) System.Threading.Thread.Sleep(25);
    }
    public static IntPtr[] List(uint[] pids) {
        const uint GW_OWNER = 4;
        const int GWL_EXSTYLE = -20, WS_EX_TOOLWINDOW = 0x00000080, WS_EX_NOACTIVATE = 0x08000000;
        var r = new List<IntPtr>();
        if (!EnumWindows((h, l) => {
            if (!IsWindowVisible(h) || !IsBrowserWindow(h)) return true;
            if (GetWindow(h, GW_OWNER) != IntPtr.Zero || GetWindowTextLength(h) == 0) return true;
            if ((GetWindowLong(h, GWL_EXSTYLE) & (WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE)) != 0) return true;
            uint pid; GetWindowThreadProcessId(h, out pid);
            if (Array.IndexOf(pids, pid) >= 0) r.Add(h);
            return true;
        }, IntPtr.Zero)) throw new InvalidOperationException();
        return r.ToArray();
    }
}
"@
}

function Get-BrowserWindows {
    $pids = [uint32[]]@(Get-Process chrome, msedge -ErrorAction SilentlyContinue | ForEach-Object { $_.Id })
    return @([GcWin]::List($pids))
}

function Enter-WindowMutex([string]$Name) {
    $m = [Threading.Mutex]::new($false, "Local\GoldCage.$Name")
    try { [void]$m.WaitOne() }
    catch [Threading.AbandonedMutexException] { }   # 原线程意外退出，当前线程已取得锁
    catch { $m.Dispose(); throw }
    return $m
}

# 旧版面板没有窗口记录。只认本目录的独立浏览器配置和面板标题，不碰普通浏览器。
function Find-PanelWindow([string]$ProfileDir, [string[]]$Record) {
    $pattern = '(?:^|\s)"?--user-data-dir="?' + [regex]::Escape($ProfileDir) + '"?(?=\s|$)'
    $filter = "(Name = 'chrome.exe' OR Name = 'msedge.exe') AND CommandLine LIKE '%--user-data-dir=%'"
    foreach ($proc in (Get-CimInstance Win32_Process -Filter $filter -ErrorAction Stop)) {
        if ($proc.CommandLine -match '\s--type=' -or $proc.CommandLine -notmatch $pattern) { continue }
        foreach ($handle in [GcWin]::List([uint32[]]@($proc.ProcessId))) {
            if (-not [GcWin]::IsPanel($handle)) { continue }
            $identity = [GcWin]::Identity($handle, $null)
            if (-not $identity) { continue }
            # 浏览器可能复用旧进程，只有找不到相符的记录时才参考启动参数。
            if ($Record.Count -eq 3 -and $Record[0] -ceq $identity) { $appPort = $Record[1] }
            elseif ($proc.CommandLine -match '\s"?--app=http://127\.0\.0\.1:(\d+)/?"?(?=\s|$)') {
                $appPort = $Matches[1]
            } else { continue }
            return @{ Handle = $handle; Identity = $identity; Port = $appPort }
        }
    }
}

function Save-WindowRecord([string]$Path, [string]$Identity) {
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
    if ($LauncherWindow) { $Identity += "`n$WindowPort`n$($LauncherWindow.Service)" }
    [IO.File]::WriteAllText($Path, $Identity)
}

function Open-TrackedWindow([string]$Browser, [string]$Url) {
    if ($LauncherWindow) { $browserArgs = $LauncherWindow.Arguments }
    else {
        $size = if ($WindowPort) { '--window-size=1440,900' } else { '--start-maximized' }
        $browserArgs = @("--app=$Url", $size)
    }
    $lock = $capture = $null
    $opened = $false
    try {
        $port = ([uri]$Url).Port
        $dir = Join-Path $env:LOCALAPPDATA 'GoldCage' -ErrorAction Stop
        if ($LauncherWindow) {
            # server.ps1 已持有本目录的面板锁。端口可能变化，所以放在记录内容里。
            $file = Join-Path $dir "panel-$($LauncherWindow.Key).txt" -ErrorAction Stop
        } else {
            $lock = Enter-WindowMutex "Desktop.$port"
            $file = Join-Path $dir "desktop-$port.txt" -ErrorAction Stop
        }
        # 同一进程的多个后台线程不能同时编译 GcWin。
        if (-not ('GcWin' -as [type])) {
            $capture = Enter-WindowMutex 'WindowCapture'
            Add-GcWin
        }
        $record = @()
        if ([IO.File]::Exists($file)) { $record = @([IO.File]::ReadAllLines($file)) }
        $sameTarget = if ($LauncherWindow) {
            $record.Count -eq 3 -and $record[1] -eq "$port" -and $record[2] -ceq $LauncherWindow.Service
        } else { $record.Count -eq 1 }
        if ($sameTarget -and $record[0] -match '^(-?\d+) \d+ \d+$') {
            $valid = $false
            try {
                $h = [IntPtr]::new([long]$Matches[1])
                $valid = [GcWin]::Identity($h, $null) -ceq $record[0]
            } catch { }
            if ($valid -and ([bool]$LauncherWindow -eq [GcWin]::IsPanel($h))) { [GcWin]::Activate($h); return }
        }
        if ($LauncherWindow) {
            # 换服务或接管旧版窗口时，刷新、关闭前额外核对浏览器配置目录。
            $panel = Find-PanelWindow $LauncherWindow.ProfileDir $record
            if ($panel) {
                if ($panel.Port -eq "$port") {
                    [GcWin]::Activate($panel.Handle)
                    if ([GcWin]::RefreshPanel($panel.Handle)) {
                        $opened = $true
                        Save-WindowRecord $file $panel.Identity
                        return
                    }
                }
                # 地址已失效或浏览器不支持刷新命令，换成新地址的面板。
                [GcWin]::ClosePanel($panel.Handle)
            }
        }
        if ([IO.File]::Exists($file)) { [IO.File]::Delete($file) }
        # 不同端口同时启动时也要错开窗口快照，否则可能记下对方的窗口。
        if (-not $capture) { $capture = Enter-WindowMutex 'WindowCapture' }
        $before = @(Get-BrowserWindows)
        Start-Process -FilePath $Browser -ArgumentList $browserArgs -ErrorAction Stop
        $opened = $true
        $hit = $null
        for ($i = 0; $i -lt 100; $i++) {
            Start-Sleep -Milliseconds 100
            $new = @(Get-BrowserWindows | Where-Object { $before -notcontains $_ -and ([bool]$LauncherWindow -eq [GcWin]::IsPanel($_)) })
            if ($new.Count -gt 1) { return }
            if (-not $new.Count) { if ($hit) { return }; continue }
            # 连续两次只看到同一个新窗口才记录。
            if (-not $hit) { $hit = $new[0]; continue }
            if ($hit -ne $new[0]) { return }
            $identity = [GcWin]::Identity($hit, $Browser)
            if (-not $identity) { return }
            if (-not $WindowPort) { [void][GcWin]::ShowWindowAsync($hit, 3) }
            Save-WindowRecord $file $identity
            return
        }
    } catch {
        if (-not $opened) {
            try { Start-Process -FilePath $Browser -ArgumentList $browserArgs -ErrorAction Stop }
            catch { Start-Process $Url }
        }
    } finally {
        foreach ($m in @($capture, $lock)) {
            if ($m) { try { $m.ReleaseMutex() } catch { } finally { $m.Dispose() } }
        }
    }
}

# Chrome 优先，其次 Edge（Windows 10/11 自带）；都没有时返回空
function Get-Browser {
    return @(
        (Join-Path $env:ProgramFiles 'Google\Chrome\Application\chrome.exe'),
        (Join-Path ${env:ProgramFiles(x86)} 'Google\Chrome\Application\chrome.exe'),
        (Join-Path $env:LOCALAPPDATA 'Google\Chrome\Application\chrome.exe'),
        (Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Edge\Application\msedge.exe'),
        (Join-Path $env:ProgramFiles 'Microsoft\Edge\Application\msedge.exe')
    ) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
}

# 作者自用（.env 里 LICENSE_KEY 的 SHA-256 对得上）：不显示署名声明，也不在桌面放图标
function Test-AuthorMode {
    $k = Get-EnvValue 'LICENSE_KEY'
    if (-not $k) { return $false }
    $kh = -join ([Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($k)) | ForEach-Object { $_.ToString('x2') })
    return ($kh -eq '2f1792f6f93acdbae1c68d219296b179a6f3851d2bb3b49c6e14f055606a66d7')
}

# 优先复用独立的桌面窗口；命令行新开时最大化，控制面板新开时沿用原来的窗口大小。
function Open-Desktop([string]$url) {
    $browser = Get-Browser
    if ($browser) {
        Open-TrackedWindow $browser $url
    } else { Start-Process $url }
}

# 启动器只开窗口，不修改环境配置或启动容器。
if ($WindowPort) {
    $windowUrl = "http://127.0.0.1:$WindowPort"
    if ($LauncherWindow) { Open-TrackedWindow $LauncherWindow.Browser $windowUrl; return $true }
    Open-Desktop $windowUrl
    return
}

# 桌面图标「GoldCage 金丝笼」：第一次启动成功后放一个，双击打开控制面板，按需启动环境。
# 项目搬家或图标变了会自动更新，用户自己删掉后不再放回（.env 里记 DESKTOP_SHORTCUT=1）；作者自用时不放
function Update-DesktopShortcut([string]$url) {
    try {
        if (Test-AuthorMode) { return }
        $startBat = Join-Path $Root 'windows\launcher.bat'
        if (-not (Test-Path -LiteralPath $startBat)) { return }
        $desk = [Environment]::GetFolderPath('Desktop')
        if (-not $desk) { return }
        $lnk = Join-Path $desk 'GoldCage 金丝笼.lnk'
        $icon = Join-Path $Root 'docs\assets\favicon.ico'
        $browser = Get-Browser
        if (Test-Path -LiteralPath $icon) { $iconLoc = "$icon,0" } elseif ($browser) { $iconLoc = "$browser,0" } else { $iconLoc = "$env:SystemRoot\System32\shell32.dll,14" }
        $ws = New-Object -ComObject WScript.Shell
        $isNew = -not (Test-Path -LiteralPath $lnk)
        if (-not $isNew) {
            $cur = $ws.CreateShortcut($lnk)
            if ($cur.TargetPath -eq $startBat -and $cur.IconLocation -eq $iconLoc) { return }
        } elseif (Get-EnvValue 'DESKTOP_SHORTCUT') {
            return
        }
        $s = $ws.CreateShortcut($lnk)
        $s.TargetPath = $startBat
        $s.Arguments = ''
        $s.WorkingDirectory = $Root
        $s.IconLocation = $iconLoc
        $s.Description = '打开 GoldCage 控制面板'
        $s.Save()
        Set-EnvValue 'DESKTOP_SHORTCUT' '1'
        if ($isNew) { Write-Host "已在桌面放了「GoldCage 金丝笼」图标，双击即可打开控制面板。" -ForegroundColor Green }
    } catch { }
}

# 部署完成后把启动器装成本机应用（桌面 + 开始菜单 + 已安装的应用）。自动部署（-Auto）不开浏览器，也要装
function Install-LauncherApp {
    $launcherSrv = Join-Path $Root 'launcher\server.ps1'
    if (-not (Test-Path -LiteralPath $launcherSrv)) { return }
    & powershell -NoProfile -ExecutionPolicy Bypass -File $launcherSrv -InstallOnly *> $null
    if ($LASTEXITCODE -eq 0) {
        Write-Host "  ✓ 已在桌面与开始菜单安装「GoldCage」应用，打开它就能管理环境并进入 Claude" -ForegroundColor Green
    } else {
        Write-Host "  ! 「GoldCage」应用没有装上，可双击 windows\launcher.bat 重试（不影响已启动的桌面）" -ForegroundColor Yellow
    }
}

function Check-DockerResources {
    try {
        $raw = (& docker info --format '{{.NCPU}}|{{.MemTotal}}' 2>$null)
        if ($raw -match '^([0-9]+)\|([0-9]+)$') {
            $ncpu = [int]$Matches[1]
            $memB = [int64]$Matches[2]
            $memGb = [math]::Round($memB / 1GB, 1)
            if ($ncpu -lt 4 -or $memB -lt 5800000000L) {
                Write-Host "  ⚠ 检测到 Docker (WSL 2) 当前仅可用 $ncpu 核 CPU / $memGb GB 内存，桌面画面与浏览器容易卡顿；" -ForegroundColor Yellow
                Write-Host "    建议参考 windows\wslconfig-example.txt 为 WSL 2 分配 6 核以上 CPU、8 GB 以上内存。" -ForegroundColor Yellow
            }
        }
    } catch { }
}

# Docker 启动过程中 docker info 可能一直不返回，必须限时，否则界面会卡死。
# 返回「核数|内存字节」；没启动返回空串；超时返回 starting
function Get-DockerInfo([int]$TimeoutMs = 5000) {
    $cmd = Get-Command docker.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $cmd) { return '' }
    $psi = New-Object Diagnostics.ProcessStartInfo $cmd.Source, 'info --format "{{.NCPU}}|{{.MemTotal}}"'
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    try {
        $p = [Diagnostics.Process]::Start($psi)
        if (-not $p.WaitForExit($TimeoutMs)) { try { $p.Kill() } catch { }; return 'starting' }
        $out = $p.StandardOutput.ReadToEnd().Trim()
        # Docker 没启动时也可能正常返回，内容是 0|0
        if ($p.ExitCode -eq 0 -and $out -match '^[1-9]\d*\|\d+$') { return $out }
    } catch { }
    return ''
}

# Docker 也可以改用 Hyper-V 运行（专业版系统可选），这种情况不需要 WSL 2
function Test-DockerHyperV {
    foreach ($f in 'settings-store.json', 'settings.json') {
        $p = Join-Path $env:APPDATA "Docker\$f"
        if ((Test-Path -LiteralPath $p) -and (Get-Content -LiteralPath $p -Raw) -match '"wslEngineEnabled"\s*:\s*false') { return $true }
    }
    return $false
}

function Ensure-Docker {
    if ((Get-DockerInfo) -match '\|') { Check-DockerResources; return }
    # 默认装给所有用户，也可以只装给当前用户
    $exe = @("$env:ProgramFiles\Docker\Docker\Docker Desktop.exe", "$env:LOCALAPPDATA\Programs\DockerDesktop\Docker Desktop.exe") |
        Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    if (-not $exe -and -not (Get-Command docker -ErrorAction SilentlyContinue)) {
        Fail "未检测到 Docker Desktop，请先安装 Docker Desktop（https://www.docker.com/products/docker-desktop/）后重试"
    }
    if ($exe -and -not (Test-DockerHyperV) -and -not (Test-Path -LiteralPath "$env:ProgramFiles\WSL\wsl.exe") -and
        -not (Get-AppxPackage MicrosoftCorporationII.WindowsSubsystemForLinux -ErrorAction SilentlyContinue)) {
        Fail "Docker 要靠 WSL 2 才能运行，这台电脑还没有装。请打开启动器点「安装 WSL 2」，或在管理员 PowerShell 里运行 wsl --install --no-distribution，然后重启电脑再试"
    }
    # 刚装完 Docker 时，当前窗口的 PATH 里还没有 docker 命令
    if ($exe -and -not (Get-Command docker -ErrorAction SilentlyContinue)) {
        $env:PATH = "$env:PATH;$(Join-Path (Split-Path -Parent $exe) 'resources\bin')"
    }
    Write-Host "正在启动 Docker Desktop...（第一次打开时，请在 Docker 窗口里同意使用条款）"
    if ($exe) { Start-Process $exe }
    for ($i = 0; $i -lt 60; $i++) {
        Start-Sleep -Seconds 2
        if ((Get-DockerInfo) -match '\|') { Check-DockerResources; return }
    }
    Fail "Docker 没有启动成功。请看一下 Docker 窗口里的提示（常见原因：还没同意条款、需要重启电脑、BIOS 里没开虚拟化），处理后重试"
}

# 读取 Windows 真实屏幕物理分辨率与缩放比（通过 gdi32 GetDeviceCaps DESKTOPHORZRES / HORZRES 读取，
# 彻底规避 Win10 22H2 / Win11 下 PowerShell 控制台进程已被系统初始化为 DPI-Unaware 导致 SetProcessDPIAware / GetDpiForSystem 仍返回 96、
# 以及单屏缩放不写注册表 AppliedDPI 导致误判为 BOX_SCALE=1 发糊的问题）：
# 系统开了 125% 及以上缩放（scale >= 1.15），或是 4K 及以上的屏（短边 >= 2160），默认 2x HiDPI 渲染（配合浏览器平滑超采样）；
# 其余 100% 缩放的屏幕（1080p、2K、带鱼屏）用 1x：1:1 物理像素对齐，文字最清晰，也省 CPU。
function Get-BoxScaleFor([int]$LogW, [int]$PhysW, [int]$PhysH, [int]$Dpi) {
    if ([Math]::Min($PhysW, $PhysH) -ge 2160) { return '2' }
    if ($LogW -gt 0 -and $PhysW -gt 0 -and (($PhysW / [double]$LogW) -ge 1.15)) { return '2' }
    if ($Dpi -ge 115) { return '2' }
    return '1'
}

function Get-RecommendedBoxScale {
    try {
        if (-not ('GcDpi' -as [type])) {
            Add-Type -TypeDefinition @"
using System; using System.Runtime.InteropServices;
public static class GcDpi {
    [DllImport("user32.dll")] public static extern IntPtr GetDC(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern int ReleaseDC(IntPtr hWnd, IntPtr hDC);
    [DllImport("gdi32.dll")]  public static extern int GetDeviceCaps(IntPtr hdc, int nIndex);
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern uint GetDpiForSystem();
}
"@
        }
        $hdc = [GcDpi]::GetDC([IntPtr]::Zero)
        if ($hdc -ne [IntPtr]::Zero) {
            try {
                $logW  = [GcDpi]::GetDeviceCaps($hdc, 8)    # HORZRES（逻辑宽度，如 1080p@125% 为 1536）
                $physW = [GcDpi]::GetDeviceCaps($hdc, 118)  # DESKTOPHORZRES（真实物理像素宽度，不受进程 DPI 虚拟化影响）
                $logDpi = [GcDpi]::GetDeviceCaps($hdc, 88)  # LOGPIXELSX
                $physH = [GcDpi]::GetDeviceCaps($hdc, 117)  # DESKTOPVERTRES（真实物理像素高度）
                if ((Get-BoxScaleFor $logW $physW $physH $logDpi) -eq '2') { return '2' }
            } finally {
                [void][GcDpi]::ReleaseDC([IntPtr]::Zero, $hdc)
            }
        }
        [void][GcDpi]::SetProcessDPIAware()
        $dpi = [int][GcDpi]::GetDpiForSystem()
        if ($dpi -ge 115) { return '2' }
        return '1'
    } catch {
        $regDpi = (Get-ItemProperty 'HKCU:\Control Panel\Desktop\WindowMetrics' -Name AppliedDPI -ErrorAction SilentlyContinue).AppliedDPI
        if ($regDpi -and $regDpi -ge 115) { return '2' }
        return '1'
    }
}

# 每台安装独立的主机名和数据卷名：缺失或还是旧版本固定默认值时生成，之后保持不变
function Ensure-Identity {
    $h = Get-EnvValue 'BOX_HOSTNAME'
    if (-not $h -or $h -eq 'debian-desktop') {
        $names = 'alex amy andrew anna ben beth brian carlos chris claire daniel david diana emily emma eric ethan grace hannah henry isaac jack james jason jenny jessica john jordan josh julia kate kevin kyle laura leo linda lucas luke maria mark matt maya megan michael mike nate nick nina noah olivia omar paul peter rachel ryan sam sara sean sophia steve tom tony tyler victor will zoe' -split ' '
        $suf = 'desktop desktop desktop pc pc workstation linux debian dev home office tower' -split ' '
        $h = (Get-Random -InputObject $names) + '-' + (Get-Random -InputObject $suf)
        Set-EnvValue 'BOX_HOSTNAME' $h
        Write-Host "已生成主机名：$h"
    }
    $vol = Get-EnvValue 'DATA_VOLUME'
    if (-not $vol) {
        if ($script:CurrentInstance -eq 'default') {
            docker volume inspect claudebox-home *> $null
            if ($LASTEXITCODE -eq 0) { $vol = 'claudebox-home' } else { $vol = 'desktop_config' }
        } else {
            $vol = "desktop-$($script:CurrentInstance)_config"
        }
        Set-EnvValue 'DATA_VOLUME' $vol
    }
    docker volume create $vol *> $null
}

function Test-SubscriptionHttpUrl([string]$Url) {
    if ($Url -notmatch '^(?i)https?://(.+)$') { return $false }
    $rest = $Matches[1]
    if ($rest.Contains('/') -or $rest.Contains('?')) { return $true }
    if ($rest.Contains('@')) { return $false }
    return $true
}

function Save-SubscriptionToFile([string]$Url, [string]$DestFile) {
    $curl = Join-Path $env:SystemRoot 'System32\curl.exe'
    $ua = 'sing-box/1.14 ClashMetaForAndroid/2.10'
    if (Test-Path -LiteralPath $curl) {
        & $curl -fsSL -m 12 -A $ua $Url -o $DestFile 2>$null
        if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $DestFile) -and ((Get-Item -LiteralPath $DestFile).Length -gt 0)) { return $true }
        foreach ($p in @(7890, 7897, 7891, 10808, 10809, 20170, 1080, 3066)) {
            if (-not (Test-PortLocal $p)) { continue }
            & $curl -fsSL -m 12 -A $ua --socks5-hostname "127.0.0.1:$p" $Url -o $DestFile 2>$null
            if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $DestFile) -and ((Get-Item -LiteralPath $DestFile).Length -gt 0)) { return $true }
        }
    }
    try {
        Invoke-WebRequest -UseBasicParsing -TimeoutSec 12 -UserAgent $ua -Uri $Url -OutFile $DestFile
        return ((Test-Path -LiteralPath $DestFile) -and ((Get-Item -LiteralPath $DestFile).Length -gt 0))
    } catch { return $false }
}

function ConvertTo-NormalizedWgUri([string]$Raw) {
    if (-not $Raw -or -not $Raw.Trim()) { return '' }
    $unq = $Raw.Trim().Trim("'", '"')
    if (-not $unq.Contains("`n") -and (Test-Path -LiteralPath $unq)) {
        $out = (& powershell -NoProfile -ExecutionPolicy Bypass -File $RenderScript -NormalizeWg -WgFile $unq 2>$null) -join ''
        if ($LASTEXITCODE -eq 0 -and $out.Trim()) { return $out.Trim() }
        return ''
    }
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("gc-wgnorm-" + [guid]::NewGuid().ToString('N') + ".conf")
    try {
        [IO.File]::WriteAllText($tmp, $Raw, (New-Object Text.UTF8Encoding($false)))
        $out = (& powershell -NoProfile -ExecutionPolicy Bypass -File $RenderScript -NormalizeWg -WgFile $tmp 2>$null) -join ''
        if ($LASTEXITCODE -eq 0 -and $out.Trim()) { return $out.Trim() }
        return ''
    } finally {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }
}

function Convert-PortToSingBox([string]$PortSpec, [string]$OutSb, [string]$WgUrl = '') {
    $script:RenderedNodeSummary = ''
    $wgTmp = ''
    try {
        $rArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $RenderScript, '-Mode', 'port', '-Port', $PortSpec, '-Out', $OutSb)
        if ($WgUrl) {
            $wgTmp = Join-Path ([IO.Path]::GetTempPath()) ("gc-wg-" + [guid]::NewGuid().ToString('N') + ".conf")
            [IO.File]::WriteAllText($wgTmp, $WgUrl, (New-Object Text.UTF8Encoding($false)))
            $rArgs += @('-WgFile', $wgTmp)
        }
        $summary = (& powershell @rArgs 2>$null) -join ''
        if ($LASTEXITCODE -ne 0 -or -not $summary) { return $false }
        $sp = $summary -split "`t", 3
        $script:RenderedNodeSummary = "$($sp[2]) ($($sp[0]) · $($sp[1]))"
        return $true
    } catch { return $false }
    finally { if ($wgTmp) { Remove-Item -LiteralPath $wgTmp -Force -ErrorAction SilentlyContinue } }
}

function Convert-NodeUrlToSingBox([string]$Url, [string]$SelectNode, [string]$OutSb, [bool]$Interactive, [string]$WgUrl = '') {
    $script:SelectedSubNode = ''
    $script:RenderedNodeSummary = ''
    $script:NormalizedNodeUrl = $Url
    $wgTmp = ''
    if ($WgUrl) {
        $wgTmp = Join-Path ([IO.Path]::GetTempPath()) ("gc-wg-" + [guid]::NewGuid().ToString('N') + ".conf")
        [IO.File]::WriteAllText($wgTmp, $WgUrl, (New-Object Text.UTF8Encoding($false)))
    }
    try {
        if (Test-SubscriptionHttpUrl $Url) {
            $subTmp = Join-Path ([IO.Path]::GetTempPath()) ("gc-sub-" + [guid]::NewGuid().ToString('N') + ".txt")
            Write-Host "  正在拉取订阅链接..."
            if (-not (Save-SubscriptionToFile $Url $subTmp)) {
                Remove-Item -LiteralPath $subTmp -Force -ErrorAction SilentlyContinue
                return $false
            }
            try {
                $listLines = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $RenderScript -Mode node -SubFile $subTmp -List 2>$null | Where-Object { $_ })
                if ($LASTEXITCODE -ne 0 -or $listLines.Count -eq 0) {
                    Remove-Item -LiteralPath $subTmp -Force -ErrorAction SilentlyContinue
                    return $false
                }
                $sel = $SelectNode
                if ($listLines.Count -gt 1 -and $Interactive -and -not $sel) {
                    Write-Host "  已从订阅解析出 $($listLines.Count) 个节点：" -ForegroundColor Cyan
                    foreach ($ln in $listLines) {
                        $parts = $ln -split "`t", 4
                        Write-Host ("    [{0}] {1,-10} {2,-26} {3}" -f $parts[0], $parts[1], $parts[2], $parts[3])
                    }
                    $pick = (Read-Host "  请输入本套环境要绑定的节点序号或关键字（直接回车默认选 1）").Trim()
                    $sel = if ($pick) { $pick } else { '1' }
                }
                if (-not $sel) { $sel = '1' }
                $rArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $RenderScript, '-Mode', 'node', '-SubFile', $subTmp, '-Select', $sel, '-Out', $OutSb)
                if ($wgTmp) { $rArgs += @('-WgFile', $wgTmp) }
                $summary = (& powershell @rArgs 2>$null) -join ''
                Remove-Item -LiteralPath $subTmp -Force -ErrorAction SilentlyContinue
                if ($LASTEXITCODE -ne 0 -or -not $summary) { return $false }
                $script:SelectedSubNode = $sel
                $sp = $summary -split "`t", 3
                $script:RenderedNodeSummary = "$($sp[2]) ($($sp[0]) · $($sp[1]))"
                return $true
            } catch {
                Remove-Item -LiteralPath $subTmp -Force -ErrorAction SilentlyContinue
                return $false
            }
        } else {
            $effUrl = $Url
            $unq = $Url.Trim().Trim("'", '"')
            if ((-not $unq.Contains("`n") -and (Test-Path -LiteralPath $unq)) -or ($Url -match '(?i)\[Interface\]' -and $Url -match '(?i)\[Peer\]')) {
                $norm = ConvertTo-NormalizedWgUri $Url
                if (-not $norm) { return $false }
                $effUrl = $norm
                $script:NormalizedNodeUrl = $norm
            }
            $rArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $RenderScript, '-Mode', 'node', '-Uri', $effUrl, '-Out', $OutSb)
            if ($wgTmp) { $rArgs += @('-WgFile', $wgTmp) }
            $summary = (& powershell @rArgs 2>$null) -join ''
            if ($LASTEXITCODE -ne 0 -or -not $summary) { return $false }
            $sp = $summary -split "`t", 3
            $script:RenderedNodeSummary = "$($sp[2]) ($($sp[0]) · $($sp[1]))"
            return $true
        }
    } catch { return $false }
    finally { if ($wgTmp) { Remove-Item -LiteralPath $wgTmp -Force -ErrorAction SilentlyContinue } }
}

function Test-SingBoxJsonSyntax([string]$SbPath) {
    $mountSrc = ($SbPath -replace '\\', '/')
    docker run --rm -v "${mountSrc}:/etc/sing-box/config.json:ro" ghcr.io/sagernet/sing-box:latest check -c /etc/sing-box/config.json *> $null
    return ($LASTEXITCODE -eq 0)
}

# proxy/resolv.conf 直接挂进容器：带 CRLF 或 BOM 时 Linux 认不出 nameserver，容器里所有域名都解析失败
# （问题与修法来自 yuzhang-ai 的 PR 8）
function Repair-ResolvConf {
    $f = Join-Path $Root 'proxy\resolv.conf'
    if (-not (Test-Path -LiteralPath $f)) { return }
    $bytes = [IO.File]::ReadAllBytes($f)
    $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    if (-not $hasBom -and -not ($bytes -contains 13)) { return }
    $txt = [IO.File]::ReadAllText($f, [Text.Encoding]::UTF8) -replace "`r`n?", "`n"
    [IO.File]::WriteAllText($f, $txt, (New-Object Text.UTF8Encoding($false)))
    Write-Host "已修复 proxy\resolv.conf 的换行格式" -ForegroundColor DarkGray
}

function Test-NetKillSwitch {
    for ($i = 0; $i -lt 5; $i++) {
        Invoke-Compose exec -T net nft list table inet goldcage_killswitch *> $null
        if ($LASTEXITCODE -eq 0) {
            Write-Host "  ✓ 内核级断网防漏防火墙（nftables Kill-Switch）自检通过：即使网关崩溃也 0 直连泄露" -ForegroundColor Green
            return
        }
        Start-Sleep -Milliseconds 400
    }
    Write-Host "  ⚠ 未能确认网关 nftables 状态，请运行 windows\check.bat 进一步自检" -ForegroundColor Yellow
}

function Invoke-ComposeBuildWithOutlet([string[]]$ExtraArgs = @()) {
    # 构建输出必须交给 Out-Host：留在管道里会混进返回值，构建成功也会被当成失败
    $mode  = Get-EnvValue 'PROXY_MODE'
    $pUrl  = Get-EnvValue 'PROXY_URL'
    $wgUrl = Get-EnvValue 'PROXY_WG_URL'
    $sb    = Get-InstanceSingBoxPath
    if ($mode -notin @('node', 'custom') -and -not $wgUrl -and $pUrl) {
        $bArgs = @('build') + $ExtraArgs
        Invoke-Compose @bArgs | Out-Host
        return $LASTEXITCODE
    }
    Write-Host "  正在通过已配置的独立节点启动临时构建加速桥（不依赖、不改动本机网络）..." -ForegroundColor Cyan
    if (Start-SingBoxBridge $sb) {
        $bUrl = "http://host.docker.internal:$($script:BridgePort)"
        $bArgs = @(
            'build',
            '--build-arg', "HTTP_PROXY=$bUrl",
            '--build-arg', "HTTPS_PROXY=$bUrl",
            '--build-arg', "http_proxy=$bUrl",
            '--build-arg', "https_proxy=$bUrl"
        ) + $ExtraArgs
        Invoke-Compose @bArgs | Out-Host
        $rc = $LASTEXITCODE
        Stop-SingBoxBridge
        return $rc
    } else {
        Write-Host "  ⚠ 临时构建桥启动失败，尝试直接构建..." -ForegroundColor Yellow
        $bArgs = @('build') + $ExtraArgs
        Invoke-Compose @bArgs | Out-Host
        return $LASTEXITCODE
    }
}

function Set-OutletPortInteractive([string]$SbPath, [string]$DefaultPort = '7890') {
    Write-Host "  · 代理软件装在这台电脑上：只填端口，例如 7890（请确保代理软件已开启「全局 Global 模式」）"
    Write-Host "  · 代理在局域网另一台电脑上：填 IP:端口，例如 192.168.1.10:7890（需开启「允许局域网连接」）"
    $proxyHost = ''; $port = 0
    while ($true) {
        $raw = Read-Host "  请输入代理端口（直接回车默认 $DefaultPort）"
        if ($null -eq $raw) { Fail "没有读到输入，请双击 windows\start.bat 运行" }
        $ans = $raw.Trim() -replace '^[A-Za-z0-9]+://', '' -replace '/+$', ''
        if ($ans -eq '') { $ans = $DefaultPort }
        if ($ans -match '^([0-9]{1,5})$') { $proxyHost = 'host.docker.internal'; $port = [int]$Matches[1] }
        elseif ($ans -match '^([A-Za-z0-9.\-]+):([0-9]{1,5})$') { $proxyHost = $Matches[1]; $port = [int]$Matches[2] }
        else { Write-Host "  ✗ 格式不对：只填端口（7890），或者填 IP:端口（192.168.1.10:7890）" -ForegroundColor Yellow; continue }
        if ($port -lt 1 -or $port -gt 65535) { Write-Host "  ✗ 端口要在 1 到 65535 之间" -ForegroundColor Yellow; continue }
        if ($proxyHost -in @('localhost', '127.0.0.1')) { $proxyHost = 'host.docker.internal' }
        Write-Host "  正在测试端口连通性..." -NoNewline
        if (Test-Proxy $proxyHost $port) { Write-Host " 可以连通 ✓" -ForegroundColor Green; break }
        Write-Host " 连不通" -ForegroundColor Yellow
        $yn = Read-Host "  请确认代理软件开着、端口没填错。直接回车重新填写，输入 y 仍然使用这个地址"
        if ($null -eq $yn) { Fail "没有读到输入" }
        if ($yn -match '^[yY]') { break }
    }
    $dir = Split-Path -Parent $SbPath
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    & powershell -NoProfile -ExecutionPolicy Bypass -File $RenderScript -Mode port -Port "${proxyHost}:$port" -Out $SbPath *> $null
    if ($LASTEXITCODE -ne 0) { Fail "生成 sing-box 配置失败" }
    Set-EnvValue 'PROXY_MODE' 'port'
    if ($proxyHost -eq 'host.docker.internal') {
        Set-EnvValue 'PROXY_PORT' "$port"
        $script:ProxyShown = "本机端口 $port"
    } else {
        Set-EnvValue 'PROXY_PORT' "${proxyHost}:$port"
        $script:ProxyShown = "${proxyHost}:$port"
    }
    Set-EnvValue 'PROXY_NODE_URL' ''
    Set-EnvValue 'PROXY_SUB_NODE' ''
    Set-EnvValue 'PROXY_WG_URL' ''
    Set-EnvValue 'PROXY_URL' "http://${proxyHost}:$port"
}

function Set-OutletNodeInteractive([string]$SbPath, [string]$PresetLink = '') {
    Write-Host "  支持直接粘贴自建 VPN 节点分享链接、WireGuard 配置文件路径或订阅链接："
    Write-Host "  · 单节点链接：vless://  hy2://  hysteria2://  trojan://  vmess://  ss://  tuic://  wireguard://  socks5://"
    Write-Host "  · 订阅链接：  https://...（支持 Base64 / Clash YAML / sing-box JSON 订阅；也可粘贴本地 .conf 文件路径）"
    Write-Host "  （导入后由本容器内置 sing-box 100% 全局直连该节点，对本机 VPN 零依赖、零改动）" -ForegroundColor DarkGray
    $link = ''
    while ($true) {
        if ($PresetLink) { $link = $PresetLink; $PresetLink = '' }
        else {
            $raw = Read-Host "  请粘贴节点链接、订阅链接或 .conf 文件路径"
            if ($null -eq $raw) { Fail "没有读到输入，请双击 windows\start.bat 运行" }
            $link = $raw.Trim()
        }
        if (-not $link) { Write-Host "  ✗ 链接不能为空" -ForegroundColor Yellow; continue }
        $tmpSb = Join-Path ([IO.Path]::GetTempPath()) ("gc-sb-cand-" + [guid]::NewGuid().ToString('N') + ".json")
        if (-not (Convert-NodeUrlToSingBox $link '' $tmpSb $true)) {
            Remove-Item -LiteralPath $tmpSb -Force -ErrorAction SilentlyContinue
            Write-Host "  ✗ 无法解析该节点或订阅链接，请检查链接是否完整" -ForegroundColor Yellow
            continue
        }
        $link = $script:NormalizedNodeUrl
        if (-not (Test-SingBoxJsonSyntax $tmpSb)) {
            Remove-Item -LiteralPath $tmpSb -Force -ErrorAction SilentlyContinue
            Write-Host "  ✗ 生成的节点参数未通过 sing-box 校验，请检查链接参数是否正确" -ForegroundColor Yellow
            continue
        }
        Write-Host "  正在通过容器独立测试节点 $($script:RenderedNodeSummary) 连通性..." -NoNewline
        $ok = $false
        if (Start-SingBoxBridge $tmpSb) {
            $ok = Test-Proxy '127.0.0.1' $script:BridgePort
            Stop-SingBoxBridge
        }
        $dir = Split-Path -Parent $SbPath
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
        if ($ok) {
            Write-Host " 可以连通 ✓（100% 容器内全局隧道）" -ForegroundColor Green
            Move-Item -LiteralPath $tmpSb -Destination $SbPath -Force
            break
        }
        Write-Host " 暂未连通" -ForegroundColor Yellow
        $yn = Read-Host "  节点连接超时或被阻断。直接回车重新粘贴其他链接，输入 y 仍然保存此节点"
        if ($yn -match '^[yY]') {
            Move-Item -LiteralPath $tmpSb -Destination $SbPath -Force
            break
        }
        Remove-Item -LiteralPath $tmpSb -Force -ErrorAction SilentlyContinue
    }
    Set-EnvValue 'PROXY_MODE' 'node'
    Set-EnvValue 'PROXY_NODE_URL' $link
    Set-EnvValue 'PROXY_SUB_NODE' $script:SelectedSubNode
    Set-EnvValue 'PROXY_WG_URL' ''
    Set-EnvValue 'PROXY_URL' ''
    $script:ProxyShown = "独立节点直连 · $($script:RenderedNodeSummary)"
}

function Set-OutletWgChainInteractive([string]$SbPath, [string]$DefaultPort = '7890') {
    $frontSb = Join-Path ([IO.Path]::GetTempPath()) ("gc-sb-front-" + [guid]::NewGuid().ToString('N') + ".json")
    Write-Host ""
    Write-Host "  【第 1 步：设置前置代理（负责将 WireGuard 的 UDP 握手与加密流量送到海外）】" -ForegroundColor Cyan
    Write-Host "    [1] 使用本机 / 局域网代理端口（默认 $DefaultPort，需客户端支持 SOCKS5 UDP 转发）"
    Write-Host "    [2] 使用独立跳板节点或订阅（推荐支持 UDP 的 VLESS / Hysteria2 / Trojan / SS / TUIC）"
    $fa = (Read-Host "  请选择前置代理方式 1 或 2（直接回车选 1）").Trim()
    if ($fa -eq '2') { Set-OutletNodeInteractive $frontSb '' } else { Set-OutletPortInteractive $frontSb $DefaultPort }
    Remove-Item -LiteralPath $frontSb -Force -ErrorAction SilentlyContinue

    Write-Host ""
    Write-Host "  【第 2 步：导入海外 WireGuard 服务端配置（三层 IP 隧道落地）】" -ForegroundColor Cyan
    $wgUri = ''
    while ($true) {
        $raw = Read-Host "  请粘贴 wireguard:// 链接或海外 WireGuard .conf 文件路径"
        if ($null -eq $raw) { Fail "没有读到输入" }
        $wgUri = ConvertTo-NormalizedWgUri $raw.Trim()
        if (-not $wgUri) {
            Write-Host "  ✗ WireGuard 配置解析失败：请输入有效的 wireguard:// 链接或本地 .conf 文件路径（更多行粘贴推荐在启动器图形面板操作）" -ForegroundColor Yellow
            continue
        }
        $tmpSb = Join-Path ([IO.Path]::GetTempPath()) ("gc-sb-wg-" + [guid]::NewGuid().ToString('N') + ".json")
        $rendered = if ((Get-EnvValue 'PROXY_MODE') -eq 'node') {
            Convert-NodeUrlToSingBox (Get-EnvValue 'PROXY_NODE_URL') (Get-EnvValue 'PROXY_SUB_NODE') $tmpSb $false $wgUri
        } else {
            Convert-PortToSingBox (Get-EnvValue 'PROXY_PORT') $tmpSb $wgUri
        }
        if (-not $rendered -or -not (Test-SingBoxJsonSyntax $tmpSb)) {
            Remove-Item -LiteralPath $tmpSb -Force -ErrorAction SilentlyContinue
            Write-Host "  ✗ 链式 WireGuard 配置未通过校验（请确认海外 Endpoint 不是 127.0.0.1 且前置代理非纯 HTTP）" -ForegroundColor Yellow
            continue
        }
        Write-Host "  正在测试「前置代理 → 海外 WireGuard 三层隧道」$($script:RenderedNodeSummary) 连通性..." -NoNewline
        $ok = $false
        if (Start-SingBoxBridge $tmpSb) {
            $ok = Test-Proxy '127.0.0.1' $script:BridgePort
            Stop-SingBoxBridge
        }
        $dir = Split-Path -Parent $SbPath
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
        if ($ok) {
            Write-Host " 握手成功 ✓（三层隧道已连通）" -ForegroundColor Green
            Move-Item -LiteralPath $tmpSb -Destination $SbPath -Force
            break
        }
        Write-Host " 握手超时" -ForegroundColor Yellow
        $yn = Read-Host "  未能建立 WireGuard 握手（请确认前置代理支持 UDP 转发，且海外 WG Endpoint/密钥正确）。回车重填，输入 y 仍保存"
        if ($yn -match '^[yY]') { Move-Item -LiteralPath $tmpSb -Destination $SbPath -Force; break }
        Remove-Item -LiteralPath $tmpSb -Force -ErrorAction SilentlyContinue
    }
    Set-EnvValue 'PROXY_WG_URL' $wgUri
    Set-EnvValue 'PROXY_URL' ''
    $script:ProxyShown = "三层 WireGuard 链式落地 · $($script:RenderedNodeSummary)"
}

function Set-OutletInteractive([string]$SbPath, [string]$DefaultPort = '') {
    $curP = Get-EnvValue 'PROXY_PORT'
    if (-not $DefaultPort) { $DefaultPort = if ($curP) { $curP } else { '7890' } }
    Write-Host "  请选择这套环境的网络出口方式（后期随时可双击 windows\config.bat 或在面板切换）：" -ForegroundColor Cyan
    Write-Host "    [1] 使用本机 / 局域网代理软件的全局端口（默认，直接回车）"
    Write-Host "    [2] 导入独立 VPN 节点链接 / 订阅链接（容器直连，不依赖本机 VPN；多开每套可导不同节点实现 IP 完全隔离）"
    Write-Host "    [3] 前置代理 + WireGuard 三层隧道落地（经前置代理转发 UDP 到海外 WG，消除 TCP 与浏览器延迟差特征）"
    while ($true) {
        $ans = Read-Host "  请选择 1、2 或 3（也可直接粘贴节点/订阅链接）"
        if ($null -eq $ans) { Fail "没有读到输入，请双击 windows\start.bat 运行" }
        $ans = $ans.Trim()
        if ($ans -eq '' -or $ans -eq '1') { Set-OutletPortInteractive $SbPath $DefaultPort; break }
        elseif ($ans -eq '2') { Set-OutletNodeInteractive $SbPath ''; break }
        elseif ($ans -eq '3') { Set-OutletWgChainInteractive $SbPath $DefaultPort; break }
        elseif ($ans -match '^(?i)(vless|vmess|trojan|ss|hysteria2|hy2|tuic|wireguard|wg|socks5|socks|https?)://') { Set-OutletNodeInteractive $SbPath $ans; break }
        elseif ($ans -match '^([A-Za-z0-9.\-]+:)?[0-9]{2,5}$') { Set-OutletPortInteractive $SbPath $ans; break }
        else { Write-Host "  ✗ 请输入 1、2、3，或直接粘贴节点链接 / 端口号" -ForegroundColor Yellow }
    }
    Save-ProxyAppliedSpec
    Write-Host "  ✓ 已配置网络出口：$($script:ProxyShown)" -ForegroundColor Green
}

function Set-OutletAuto([string]$SbPath) {
    $wgUri = ''
    if ($Wg) {
        $wgUri = ConvertTo-NormalizedWgUri $Wg
        if (-not $wgUri) { Fail "无法解析 -Wg 指定的 WireGuard 配置（请检查 wireguard:// 链接或 .conf 文件）" }
    }
    $nodeIn = $Node
    if (-not $nodeIn -and $Proxy -match '^(?i)(vless|vmess|trojan|ss|hysteria2|hy2|tuic|wireguard|wg|https?)://') { $nodeIn = $Proxy }
    if ($nodeIn) {
        Ensure-Docker
        $tmpSb = Join-Path ([IO.Path]::GetTempPath()) ("gc-sb-auto-" + [guid]::NewGuid().ToString('N') + ".json")
        if (-not (Convert-NodeUrlToSingBox $nodeIn $SubNode $tmpSb $false $wgUri)) {
            Remove-Item -LiteralPath $tmpSb -Force -ErrorAction SilentlyContinue
            Fail $(if ($wgUri) { "无法解析指定的节点或叠加的 WireGuard 配置" } else { "无法解析指定的节点或订阅链接" })
        }
        if (-not (Test-SingBoxJsonSyntax $tmpSb)) {
            Remove-Item -LiteralPath $tmpSb -Force -ErrorAction SilentlyContinue
            Fail "节点配置未通过 sing-box 校验"
        }
        # 先落盘保存用户填写的出口配置（避免后续连通性校验未通过时新建实例残留模板里的默认端口），
        # 面板模式（GC_PANEL=1）下交由后续 Start-Box -> Test-AndLockRegionIp 统一探测并弹出图形化更换出口对话框（与 macOS 一致）
        if ($env:GC_PANEL -ne '1') {
            $ok = $false
            if (Start-SingBoxBridge $tmpSb) {
                $ok = Test-Proxy '127.0.0.1' $script:BridgePort
                Stop-SingBoxBridge
            }
            if (-not $ok) {
                Remove-Item -LiteralPath $tmpSb -Force -ErrorAction SilentlyContinue
                $kind = if ($wgUri) { '独立节点 + WireGuard 三层隧道' } elseif ($script:NormalizedNodeUrl -match '^(?i)wireguard://') { 'WireGuard 三层隧道' } else { '独立节点' }
                $p80Tip = if ($script:RenderedNodeSummary -match ':80\)') { '；提示：80 端口无加密节点易被本机 TUN 代理的 HTTP 嗅探或运营商拦截，建议换用 443 TLS/Reality/HY2 节点或关闭本机 TUN 嗅探' } else { '' }
                Fail "指定的${kind}无法连通外网（$($script:RenderedNodeSummary)）$p80Tip"
            }
        }
        $dir = Split-Path -Parent $SbPath
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
        Move-Item -LiteralPath $tmpSb -Destination $SbPath -Force
        Set-EnvValue 'PROXY_MODE' 'node'
        Set-EnvValue 'PROXY_NODE_URL' $script:NormalizedNodeUrl
        Set-EnvValue 'PROXY_SUB_NODE' $script:SelectedSubNode
        Set-EnvValue 'PROXY_WG_URL' $wgUri
        Set-EnvValue 'PROXY_URL' ''
        Save-ProxyAppliedSpec
        if ($env:GC_PANEL -eq '1') {
            Write-Host "  ✓ 已写入出口配置：$($script:RenderedNodeSummary)" -ForegroundColor Green
        } else {
            Write-Host "  ✓ 已自动导入并验证出口隧道：$($script:RenderedNodeSummary)" -ForegroundColor Green
        }
        return
    }

    $proxyHost = ''; $port = 0
    if ($Proxy) {
        $ans = $Proxy.Trim() -replace '^[A-Za-z0-9]+://', '' -replace '/+$', ''
        if ($ans -match '^([0-9]{1,5})$') { $proxyHost = 'host.docker.internal'; $port = [int]$Matches[1] }
        elseif ($ans -match '^([A-Za-z0-9.\-]+):([0-9]{1,5})$') { $proxyHost = $Matches[1]; $port = [int]$Matches[2] }
        else { Fail "-Proxy 参数格式无效（应为端口如 7890，或 IP:端口如 192.168.1.10:7890；节点链接请用 -Node）：$Proxy" }
        if ($proxyHost -in @('localhost', '127.0.0.1')) { $proxyHost = 'host.docker.internal' }
        if ($env:GC_PANEL -ne '1' -and -not (Test-Proxy $proxyHost $port)) { Fail "指定的代理 ${proxyHost}:$port 无法连通" }
    } else {
        $cands = [System.Collections.Generic.List[int]]::new()
        try {
            $ie = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction SilentlyContinue
            if ($ie -and $ie.ProxyServer) {
                foreach ($m in [regex]::Matches([string]$ie.ProxyServer, ':([0-9]{2,5})')) {
                    $p = [int]$m.Groups[1].Value
                    if ($p -ge 1 -and $p -le 65535 -and -not $cands.Contains($p)) { $cands.Add($p) }
                }
            }
        } catch { }
        foreach ($p in @(7890, 7897, 7891, 10808, 10809, 20170, 1080, 3066)) {
            if (-not $cands.Contains($p)) { $cands.Add($p) }
        }
        foreach ($p in $cands) {
            if ((Test-PortLocal $p) -and (Test-Proxy 'host.docker.internal' $p)) {
                $proxyHost = 'host.docker.internal'; $port = $p; break
            }
        }
        if ($port -le 0) {
            Fail "自动探测未找到可用的本机代理端口。请开启代理软件，或传入独立节点链接重跑：powershell -NoProfile -ExecutionPolicy Bypass -File .\windows\goldcage.ps1 -Action start -Auto -Node `"<节点或订阅链接>`""
        }
    }
    $dir = Split-Path -Parent $SbPath
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    if ($wgUri) {
        Ensure-Docker
        $tmpSb = Join-Path ([IO.Path]::GetTempPath()) ("gc-sb-autowg-" + [guid]::NewGuid().ToString('N') + ".json")
        if (-not (Convert-PortToSingBox "${proxyHost}:$port" $tmpSb $wgUri) -or -not (Test-SingBoxJsonSyntax $tmpSb)) {
            Remove-Item -LiteralPath $tmpSb -Force -ErrorAction SilentlyContinue
            Fail "无法生成或校验端口 + WireGuard 三层链式配置"
        }
        if ($env:GC_PANEL -ne '1') {
            $ok = $false
            if (Start-SingBoxBridge $tmpSb) {
                $ok = Test-Proxy '127.0.0.1' $script:BridgePort
                Stop-SingBoxBridge
            }
            if (-not $ok) {
                Remove-Item -LiteralPath $tmpSb -Force -ErrorAction SilentlyContinue
                Fail "经代理端口 $port 转发 WireGuard UDP 握手超时（请确认代理软件支持 SOCKS5 UDP 且海外 WG 服务端正常）"
            }
        }
        Move-Item -LiteralPath $tmpSb -Destination $SbPath -Force
    } else {
        & powershell -NoProfile -ExecutionPolicy Bypass -File $RenderScript -Mode port -Port "${proxyHost}:$port" -Out $SbPath *> $null
    }
    Set-EnvValue 'PROXY_MODE' 'port'
    $wgSuffix = if ($wgUri) { ' + WireGuard 三层落地' } else { '' }
    if ($proxyHost -eq 'host.docker.internal') { Set-EnvValue 'PROXY_PORT' "$port"; $shown = "本机端口 $port$wgSuffix" }
    else { Set-EnvValue 'PROXY_PORT' "${proxyHost}:$port"; $shown = "${proxyHost}:$port$wgSuffix" }
    Set-EnvValue 'PROXY_NODE_URL' ''
    Set-EnvValue 'PROXY_SUB_NODE' ''
    Set-EnvValue 'PROXY_WG_URL' $wgUri
    Set-EnvValue 'PROXY_URL' $(if ($wgUri) { '' } else { "http://${proxyHost}:$port" })
    Save-ProxyAppliedSpec
    Write-Host "  ✓ 已自动探测并配置上游代理：$shown" -ForegroundColor Green
}

function Sync-OutletFromEnv {
    $sb = Get-InstanceSingBoxPath
    $mode = Get-EnvValue 'PROXY_MODE'
    if (-not $mode) { return }
    if ($mode -eq 'custom') {
        if (-not (Test-Path -LiteralPath $sb)) { Fail "PROXY_MODE=custom 但找不到自定义配置文件：$sb" }
        Set-EnvValue 'PROXY_URL' ''
        return
    }
    $wgVal = Get-EnvValue 'PROXY_WG_URL'
    $wgUri = ''
    if ($wgVal) {
        $wgUri = ConvertTo-NormalizedWgUri $wgVal
        if (-not $wgUri) { Fail ".env 中 PROXY_WG_URL 格式无效，请填入有效的 wireguard:// 链接或 .conf 文件路径" }
        if ($wgUri -ne $wgVal) { Set-EnvValue 'PROXY_WG_URL' $wgUri }
    }
    $af = Get-ProxyAppliedFile
    $curSpec = Get-CurrentProxyEnvSpec
    $oldSpec = if (Test-Path -LiteralPath $af) { (Get-Content -LiteralPath $af -Raw -Encoding UTF8).Trim() } else { '' }
    if ((Test-Path -LiteralPath $sb) -and (Test-Path -LiteralPath $af) -and ($curSpec -eq $oldSpec)) { return }

    if ((Test-Path -LiteralPath $sb) -and -not (Test-Path -LiteralPath $af) -and $mode -eq 'port' -and -not (Get-EnvValue 'PROXY_NODE_URL') -and -not $wgUri) {
        try {
            $cfg = Get-Content -LiteralPath $sb -Raw -Encoding UTF8 | ConvertFrom-Json
            $existPort = [string]($cfg.outbounds[0].server_port)
            $portVal = Get-EnvValue 'PROXY_PORT'
            if (-not $portVal -or $portVal -eq $existPort -or $portVal -eq '7890') {
                if ($existPort) { Set-EnvValue 'PROXY_PORT' $existPort }
                Save-ProxyAppliedSpec
                return
            }
        } catch { }
    }

    $dir = Split-Path -Parent $sb
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    if ($mode -eq 'node') {
        Ensure-Docker
        $nodeVal = Get-EnvValue 'PROXY_NODE_URL'
        $subVal  = Get-EnvValue 'PROXY_SUB_NODE'
        if (-not $nodeVal) { Fail ".env 中设置了 PROXY_MODE=node，但 PROXY_NODE_URL 为空；请填入节点/订阅链接或运行 windows\config.bat" }
        $tmpSb = Join-Path ([IO.Path]::GetTempPath()) ("gc-sb-sync-" + [guid]::NewGuid().ToString('N') + ".json")
        if (-not (Convert-NodeUrlToSingBox $nodeVal $subVal $tmpSb $false $wgUri) -or -not (Test-SingBoxJsonSyntax $tmpSb)) {
            Remove-Item -LiteralPath $tmpSb -Force -ErrorAction SilentlyContinue
            Fail "无法解析或校验 .env 中的 PROXY_NODE_URL / PROXY_WG_URL，请检查链接格式"
        }
        if ($script:NormalizedNodeUrl -and $script:NormalizedNodeUrl -ne $nodeVal) { Set-EnvValue 'PROXY_NODE_URL' $script:NormalizedNodeUrl }
        [IO.File]::Copy($tmpSb, $sb, $true)
        Remove-Item -LiteralPath $tmpSb -Force -ErrorAction SilentlyContinue
        Set-EnvValue 'PROXY_URL' ''
        Save-ProxyAppliedSpec
        Write-Host "  ↻ 已根据 .env 自动更新 sing-box 节点配置：$($script:RenderedNodeSummary)" -ForegroundColor Cyan
    } elseif ($mode -eq 'port') {
        $portVal = Get-EnvValue 'PROXY_PORT'; if (-not $portVal) { $portVal = '7890' }
        if ($wgUri) {
            Ensure-Docker
            $tmpSb = Join-Path ([IO.Path]::GetTempPath()) ("gc-sb-syncp-" + [guid]::NewGuid().ToString('N') + ".json")
            if (-not (Convert-PortToSingBox $portVal $tmpSb $wgUri) -or -not (Test-SingBoxJsonSyntax $tmpSb)) {
                Remove-Item -LiteralPath $tmpSb -Force -ErrorAction SilentlyContinue
                Fail ".env 中 PROXY_PORT / PROXY_WG_URL 链式配置无效"
            }
            [IO.File]::Copy($tmpSb, $sb, $true)
            Remove-Item -LiteralPath $tmpSb -Force -ErrorAction SilentlyContinue
            Set-EnvValue 'PROXY_URL' ''
            Save-ProxyAppliedSpec
            Write-Host "  ↻ 已根据 .env 自动更新端口 + WireGuard 三层配置：$($script:RenderedNodeSummary)" -ForegroundColor Cyan
        } else {
            & powershell -NoProfile -ExecutionPolicy Bypass -File $RenderScript -Mode port -Port $portVal -Out $sb *> $null
            if ($LASTEXITCODE -ne 0) { Fail ".env 中 PROXY_PORT 格式无效：$portVal" }
            $h = 'host.docker.internal'; $p = $portVal
            if ($portVal -match '^([^:]+):(\d+)$') {
                $h = $Matches[1]; $p = $Matches[2]
                if ($h -in @('127.0.0.1', 'localhost')) { $h = 'host.docker.internal' }
            }
            Set-EnvValue 'PROXY_URL' "http://${h}:$p"
            Save-ProxyAppliedSpec
            Write-Host "  ↻ 已根据 .env 中的 PROXY_PORT 自动更新代理端口配置：$portVal" -ForegroundColor Cyan
        }
    }

    $netCid = (Invoke-Compose ps -q net 2>$null)
    if ($netCid) {
        docker kill -s HUP $netCid *> $null
        if ($LASTEXITCODE -ne 0) {
            Invoke-Compose up -d --force-recreate net *> $null
        }
        Test-NetKillSwitch
    }
}

function Get-FreeDesktopPort {
    $used = New-Object System.Collections.Generic.List[int]
    $dirs = @($Root)
    if (Test-Path -LiteralPath $InstancesDir) {
        $dirs += @(Get-ChildItem -LiteralPath $InstancesDir -Directory | ForEach-Object { $_.FullName })
    }
    foreach ($dir in $dirs) {
        foreach ($file in @('.env', '.settings-pending')) {
            $path = Join-Path $dir $file
            if (-not (Test-Path -LiteralPath $path)) { continue }
            foreach ($line in [IO.File]::ReadAllLines($path)) {
                if ($line -match '^DESKTOP_PORT=([0-9]{1,5})$') { $used.Add([int]$Matches[1]) }
                if ($line -match '^BOX_EXTRA_PORTS=(.*)$') {
                    $extra = $Matches[1] -replace ' *: *', ':'
                    foreach ($pair in ($extra -split '[,， ]+')) {
                        if ($pair -match '^([0-9]{1,5})(?::[0-9]{1,5})?$') { $used.Add([int]$Matches[1]) }
                    }
                }
            }
        }
    }
    # 所有容器登记的端口，包括其他安装目录里已停止的：它们没在监听，但一启动就会撞上
    $ids = @(docker ps -aq 2>$null)
    if ($ids.Count -gt 0) {
        $bound = (docker inspect -f '{{range .HostConfig.PortBindings}}{{range .}}{{.HostPort}} {{end}}{{end}}' $ids 2>$null) -join ' '
        foreach ($m in [regex]::Matches($bound, '\d+')) { $used.Add([int]$m.Value) }
    }
    # 已新建但还没启动过的环境没有容器，端口记在数据卷标签上
    $vols = @(docker volume ls -q --filter 'label=goldcage.port' 2>$null)
    if ($vols.Count -gt 0) {
        $bound = (docker volume inspect -f (ConvertTo-NativeArg '{{index .Labels "goldcage.port"}}') $vols 2>$null) -join ' '
        foreach ($m in [regex]::Matches($bound, '\d+')) { $used.Add([int]$m.Value) }
    }
    $p = 3001
    while ($used.Contains($p) -or (Test-PortLocal $p)) { $p++ }
    return $p
}

function New-GoldCageInstance([string]$Name) {
    if (-not $Name) {
        Write-Host "【新建隔离实例】" -ForegroundColor Cyan
        Write-Host ("  已有实例：" + ((Get-InstanceList) -join ' '))
        $Name = (Read-Host "  给新实例起个名字（小写字母、数字、连字符，例如 work）").Trim()
    }
    if (-not $Name) { Fail "未输入实例名字" }
    if ($Name -in @('default', 'all')) { Fail "$Name 是保留字，请换一个名字" }
    if ($Name -notmatch '^[a-z0-9][a-z0-9\-]*$') { Fail "实例名只能用小写字母、数字和连字符（且不能以连字符开头）：$Name" }
    $dir = Join-Path $InstancesDir $Name
    if (Test-Path -LiteralPath $dir) { Fail "实例 $Name 已经存在：$dir" }

    # 先启动 Docker，才能查出和其他安装目录的环境有没有冲突（数据卷同名会共用一份登录数据）
    Ensure-Docker
    docker volume inspect "desktop-${Name}_config" *> $null
    if ($LASTEXITCODE -eq 0) { Fail "名字 $Name 已被其他安装目录的环境或遗留数据卷 desktop-${Name}_config 占用，请换一个（想沿用旧数据请在启动器里认领）" }

    $baseEnv = if (Test-Path -LiteralPath (Join-Path $Root '.env')) { Join-Path $Root '.env' } else { Join-Path $Root '.env.example' }
    $baseSb  = if (Test-Path -LiteralPath (Join-Path $Root 'proxy\sing-box.json')) { Join-Path $Root 'proxy\sing-box.json' } else { Join-Path $Root 'proxy\sing-box.json.example' }
    $port = Get-FreeDesktopPort
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $baseLines = [IO.File]::ReadAllLines($baseEnv) -notmatch '^(BOX_EXTRA_PORTS|BOX_DIRS_SET)='
    Write-SettingsFile (Join-Path $dir '.env') $baseLines
    Copy-Item -LiteralPath $baseSb  -Destination (Join-Path $dir 'sing-box.json')

    Use-Instance $Name
    if (docker ps -aq --filter "label=com.docker.compose.project=$($script:ProjectName)" 2>$null) {
        Remove-Item -LiteralPath $dir -Recurse -Force
        Fail "名字 $Name 已被其他安装目录的环境占用，请换一个"
    }
    docker volume create --label "goldcage.port=$port" "desktop-${Name}_config" *> $null   # 立即占位，防止别的目录取到同名
    Set-EnvValue 'DESKTOP_PORT' "$port"
    Set-EnvValue 'BOX_DISPLAY_NAME' ([string]$env:GC_NEW_DISPLAY_NAME)   # 启动器传入；命令行新建时留空，不沿用默认实例的
    Set-EnvValue 'BOX_NOTE' ([string]$env:GC_NEW_NOTE)
    if ($env:GC_NEW_HOSTRUN) { Set-EnvValue 'HOSTRUN_ENABLED' $env:GC_NEW_HOSTRUN }
    if ($env:GC_NEW_DIRS_SET -eq '1') {
        Set-EnvValue 'CODE_DIR' ([string]$env:GC_NEW_CODE_DIR)
        Set-EnvValue 'DESKTOP_DIR' ([string]$env:GC_NEW_DESKTOP_DIR)
        Set-EnvValue 'DOWNLOADS_DIR' ([string]$env:GC_NEW_DOWNLOADS_DIR)
        Set-EnvValue 'SKILLS_DIR' ([string]$env:GC_NEW_SKILLS_DIR)
        Set-EnvValue 'BOX_DIRS_SET' '1'
    }
    Set-EnvValue 'BOX_HOSTNAME' ''
    Set-EnvValue 'DATA_VOLUME' "desktop-${Name}_config"
    Set-EnvValue 'SINGBOX_CONFIG' "./instances/$Name/sing-box.json"
    Set-EnvValue 'DATA_DIR' ''
    Set-EnvValue 'BOX_COUNTRY' 'auto'
    Set-EnvValue 'BOX_CITY' ''
    Set-EnvValue 'BOX_TZ' 'auto'
    Set-EnvValue 'BOX_LANG' 'auto'
    Set-EnvValue 'BOX_LOCKED_IP' ''
    # 启动器会先从模板复制出 .env（里面固定是 2），所以新建环境时要按当前屏幕重新定
    Set-EnvValue 'BOX_SCALE' (Get-RecommendedBoxScale)

    Ensure-Identity
    if ($env:GC_PANEL -ne '1') {
        Write-Host ""
        Write-Host "【实例 $Name 的网络出口】" -ForegroundColor Cyan
        Write-Host "  提示：多开时建议选 [2] 为每套实例分别导入不同的独立 VPN 节点链接，实现两套环境的出口 IP 100% 物理隔离。" -ForegroundColor Yellow
    }
    if ($Auto) {
        Set-OutletAuto (Join-Path $dir 'sing-box.json')
    } else {
        Set-OutletInteractive (Join-Path $dir 'sing-box.json') '7890'
    }
    Write-Host "  ✓ 已创建实例 $Name：端口 $port，数据卷 $(Get-EnvValue 'DATA_VOLUME')" -ForegroundColor Green
    return $Name
}

# ---------- 启动 ----------
# 端口被别的程序占着时：还没建过容器就换一个空闲端口；已经在用的环境不擅自换端口，直接说明被谁占用
function Resolve-PortConflict {
    $port = Get-EnvValue 'DESKTOP_PORT'; if (-not $port) { $port = '3000' }
    if ((Test-ServiceRunning 'net') -or -not (Test-PortLocal ([int]$port))) { return }
    $owner = ''
    try {
        $opid = (Get-NetTCPConnection -State Listen -LocalPort ([int]$port) -ErrorAction Stop | Select-Object -First 1).OwningProcess
        $owner = (Get-Process -Id $opid -ErrorAction Stop).ProcessName
    } catch { }
    $by = if ($owner) { "（$owner）" } else { '' }
    if (-not (Get-ProjectContainers $script:ProjectName ($script:CurrentInstance -eq 'default'))) {
        $new = Get-FreeDesktopPort
        Set-EnvValue 'DESKTOP_PORT' "$new"
        Write-Host "  端口 $port 正被其他程序占用$by，已改用端口 $new" -ForegroundColor Yellow
        return
    }
    Fail "端口 $port 正被其他程序占用$by，环境没有启动。请先关闭占用它的程序；或者把 $($script:EnvFile) 里的 DESKTOP_PORT 改成别的端口，再重新启动"
}

function Wait-DesktopReady([string]$Url) {
    Write-Host "等待桌面就绪..."
    $t0 = Get-Date; $told = $false
    while (((Get-Date) - $t0).TotalMinutes -lt 5) {
        try { Invoke-WebRequest -UseBasicParsing -TimeoutSec 2 $Url | Out-Null; return $true } catch { Start-Sleep -Seconds 2 }
        if (-not $told -and ((Get-Date) - $t0).TotalSeconds -gt 30) {
            Write-Host "（新数据卷第一次启动时，要在桌面里装好 Claude Code，网络慢时需要几分钟）" -ForegroundColor DarkGray
            $told = $true
        }
    }
    return $false
}

function Start-Box([bool]$OpenBrowser = $true) {
    Sync-OutletFromEnv
    Ensure-Docker
    $dir = Split-Path -Parent $EnvFile
    $pending = Join-Path $dir '.settings-pending'
    $old = Join-Path $dir '.settings-old'
    $pendingTime = $null; $applying = $false; $refreshDirs = $false
    if (([IO.File]::Exists($pending) -or [IO.File]::Exists($old)) -and -not (Test-ServiceRunning 'desktop' $true)) {
        try {
            $pendingTime = [IO.File]::GetLastWriteTimeUtc($pending)
            if ([IO.File]::Exists($pending)) { Set-SettingsFromFile $pending $old }
            $applying = [IO.File]::Exists($old)
        } catch { Fail "无法应用环境设置：$($_.Exception.Message)" }
    }
    Setup-Dirs $false
    $d = Get-EnvValue 'DATA_DIR'
    Write-Host ""
    Write-Host "======== 实例 $($script:CurrentInstance) ========" -ForegroundColor Cyan
    if ($d) { Write-Host "数据目录：$d" } else { Write-Host "数据目录：（Docker 内部存储）" }

    # 新设置指定的端口不能自动换号，也不能在出口校验前直接退出。
    if (-not $applying) { Resolve-PortConflict }
    Ensure-Identity
    if ((Get-EnvValue 'BOX_SCALE') -eq '1' -and (Get-RecommendedBoxScale) -eq '2') {
        Write-Host "  💡 检测到当前 Windows 屏幕开启了高分屏/分数缩放（125%+），若觉得桌面字体发糊，可将 .env 中 BOX_SCALE=1 改为 BOX_SCALE=2 后重启容器。" -ForegroundColor Cyan
    }
    Test-AndLockRegionIp
    # 平时直接用本机已有的镜像启动，不检查更新（更新镜像请双击 windows\rebuild.bat）；只有第一次没有镜像时才构建
    $img = Get-EnvValue 'DESKTOP_IMAGE'; if (-not $img) { $img = 'goldcage-desktop:latest' }
    docker image inspect $img *> $null
    if ($LASTEXITCODE -ne 0) {
        Write-Host "第一次运行要下载并构建桌面镜像（约 6 GB），通常需要 10–30 分钟，请不要关闭这个窗口。" -ForegroundColor Yellow
        $brc = Invoke-ComposeBuildWithOutlet
        if ($brc -ne 0) { Fail "镜像构建失败，请根据上面的报错排查，或附上这段输出到项目 Issue 反馈" }
    }

    # Docker 虚拟机里有 DMI 硬件信息时，启用伪造覆盖层
    Remove-Item -LiteralPath (Join-Path $Root 'compose.override.yaml') -ErrorAction SilentlyContinue
    Invoke-Compose run --rm --no-deps -T --entrypoint test desktop -d /sys/devices/virtual/dmi/id *> $null
    if ($LASTEXITCODE -eq 0) { Copy-Item -LiteralPath (Join-Path $Root 'compose.dmi.yaml') -Destination (Join-Path $Root 'compose.override.yaml') -Force }

    # 项目改名前（ClaudeBox）的旧容器属于 compose 项目 claudebox：先移除，否则会抢同一个端口（数据卷保留）
    if ($script:CurrentInstance -eq 'default') {
        $legacy = docker ps -aq --filter label=com.docker.compose.project=claudebox
        if ($legacy) { docker compose -p claudebox down *> $null }
    }

    while ($true) {
        $port = Get-EnvValue 'DESKTOP_PORT'; if (-not $port) { $port = '3000' }
        $url = "http://127.0.0.1:$port"
        $failure = ''
        if ($applying -and -not (Test-ServiceRunning 'net') -and (Test-PortLocal ([int]$port))) {
            $failure = "端口 $port 正被其他程序占用"
        } else {
            try {
                Invoke-Compose up -d
                if ($LASTEXITCODE -ne 0) { $failure = '启动失败，请根据上面的报错排查，或附上这段输出到项目 Issue 反馈' }
            } catch { $failure = "启动失败：$($_.Exception.Message)" }
            if (-not $failure) {
                Test-NetKillSwitch
                if (-not (Wait-DesktopReady $url)) {
                    $failure = "等了 5 分钟，$url 仍打不开。请根据上面的网关日志排查，或附上这段输出到项目 Issue 反馈"
                    if ($applying) { $failure = '应用新设置后桌面一直没有响应' } else { Invoke-Compose logs --tail 10 net }
                }
            }
        }
        if ($pendingTime) {
            try {
                if ($failure -and $applying) { Set-SettingsFromFile $old }
                elseif ($applying -and (Get-EnvValue 'HOSTRUN_ENABLED') -ne '0') {
                    # SSH 已连通也要把新的共享目录同步给 hostrun。
                    $refreshDirs = [bool]([IO.File]::ReadAllLines($old) -match '^!?BOX_DIRS_SET(=|$)')
                }
                # 启动期间再次保存的修改留给下次启动。
                if ([IO.File]::GetLastWriteTimeUtc($pending) -eq $pendingTime) { [IO.File]::Delete($pending) }
                if ($applying) { [IO.File]::Delete($old) }
            } catch { Fail "无法恢复或清理环境设置：$($_.Exception.Message)" }
            $pendingTime = $null
            if ($failure -and $applying) {
                $applying = $false
                Write-Host 'GC_SETTINGS_REVERTED'
                Write-Host "  $failure。已恢复原来的设置，正在重新启动桌面。" -ForegroundColor Yellow
                continue
            }
        }
        if ($failure) { Fail $failure }
        break
    }
    # hostrun.bat 随后会强制刷新一次，避免重复询问和提权。
    if ($Action -ne 'hostrun') { Ensure-Hostrun $refreshDirs }
    if ($OpenBrowser) {
        Open-Desktop $url
        Write-Host "GoldCage 已启动：$url（建议用 Chrome 或 Edge 打开，剪贴板才能双向使用）" -ForegroundColor Green
        if ($script:CurrentInstance -eq 'default') { Update-DesktopShortcut $url }
    }
    Install-LauncherApp
    # 署名声明：GoldCage 由 jidouqie 免费提供（抖音「吉豆茄」）；作者自用（LICENSE_KEY 哈希匹配）时不显示
    if (-not (Test-AuthorMode)) {
        Write-Host ""
        Write-Host " GoldCage 金丝笼（Windows 测试版）· 免费、源码公开的 Claude 隔离桌面方案" -ForegroundColor Yellow
        Write-Host " 作者 jidouqie · X / Bilibili / 抖音 / YouTube / 公众号 全网同名「吉豆茄」" -ForegroundColor Yellow
        Write-Host " 源码：https://github.com/jidouqie/goldcage" -ForegroundColor Yellow
    }
    if ($OpenBrowser) { Start-Sleep -Seconds 5 }
}

# 从 Windows 这一侧试一次代理：本机代理用 127.0.0.1，局域网代理用填写的地址
function Test-Proxy([string]$ProxyHost, [int]$Port) {
    $h = $ProxyHost
    if ($h -eq 'host.docker.internal') { $h = '127.0.0.1' }
    $curl = Join-Path $env:SystemRoot 'System32\curl.exe'
    if (Test-Path -LiteralPath $curl) {
        $code = & $curl -s -o NUL -m 8 -w '%{http_code}' --socks5-hostname "${h}:$Port" 'https://www.gstatic.com/generate_204' 2>$null
        return ($code -eq '204')
    }
    $c = New-Object Net.Sockets.TcpClient
    try { return ($c.ConnectAsync($h, $Port).Wait(3000) -and $c.Connected) } catch { return $false } finally { $c.Close() }
}

# AI 或脚本没指定环境，而本机已有启动器建好的环境：直接用它，不再另建一套默认环境
if ($Auto -and -not $Instance -and $Action -eq 'start') {
    Ensure-Docker
    $exist = @(Get-InstanceList)
    if ($exist -notcontains 'default') {
        $Instance = $exist[0]
        foreach ($nm in $exist) { Use-Instance $nm; if (Test-ServiceRunning 'desktop') { $Instance = $nm; break } }
        Write-Host "  本机已有环境 $Instance，直接使用它，不再新建（确实要另建一套默认环境时，加 -Instance default）" -ForegroundColor Cyan
        if ($Proxy -or $Node -or $Wg -or $PureIsolation) {
            Write-Host "  ⚠ 已有环境保持原来的出口和互通设置，本次传入的出口、隔离参数没有生效；要更换出口请在启动器里操作" -ForegroundColor Yellow
        }
        $Proxy = ''; $Node = ''; $SubNode = ''; $Wg = ''; $PureIsolation = $false
    }
}

# 首次使用（例如刚克隆开源仓库）：从 .example 模板生成默认实例配置，并让用户选择本机代理端口或导入独立 VPN 节点链接
$Example = Join-Path $Root '.env.example'
$DefaultEnv = Join-Path $Root '.env'
if (-not (Test-Path -LiteralPath $DefaultEnv) -and (Test-Path -LiteralPath $Example)) {
    Copy-Item -LiteralPath $Example -Destination $DefaultEnv
    Use-Instance 'default'
    Set-EnvValue 'BOX_SCALE' (Get-RecommendedBoxScale)
}
Repair-ResolvConf
$SingBox = Join-Path $Root 'proxy\sing-box.json'
$SingBoxExample = Join-Path $Root 'proxy\sing-box.json.example'
# 新建或指定另一套环境（启动器就是这样调用的），或本机只有其他环境时，不要去配置用不到的默认环境：
# 没有本机代理、只用节点链接的人会因为扫不到代理端口而启动失败
$OtherInstance = if ($Action -eq 'new-instance') { $true }
    elseif ($Instance) { $Instance -ne 'default' -and (Test-Path -LiteralPath (Join-Path $Root "instances\$Instance\.env")) }
    else { @(Get-InstanceList) -notcontains 'default' }
if ($OtherInstance) {
    # 该环境有自己的配置，直接继续
} elseif (-not (Test-Path -LiteralPath $SingBox) -and (Test-Path -LiteralPath $SingBoxExample)) {
    Use-Instance 'default'
    if (((Get-EnvValue 'PROXY_MODE') -eq 'node' -and (Get-EnvValue 'PROXY_NODE_URL')) -or (Get-EnvValue 'PROXY_WG_URL')) {
        Ensure-Docker
        Sync-OutletFromEnv
    } elseif ($Auto) {
        Set-OutletAuto $SingBox
    } else {
        Ensure-Docker
        Write-Host ""
        Write-Host "【首次配置：网络出口方式】" -ForegroundColor Cyan
        Write-Host "  容器的全部流量会经内置 sing-box 透明网关 + 内核断流开关 100% 全局转发（断线即断网，绝不漏真实 IP）。"
        Set-OutletInteractive $SingBox '7890'
    }
} elseif ($Auto -and ($Proxy -or $Node -or $Wg) -and (-not $Instance -or $Instance -eq 'default') -and $Action -ne 'new-instance') {
    Use-Instance 'default'
    Set-OutletAuto $SingBox
}
if (-not (Test-Path -LiteralPath $DefaultEnv)) { Fail "找不到 .env 配置文件，也没有 .env.example 模板，请确认项目文件完整" }

if ($Action -eq 'new-instance') {
    $created = New-GoldCageInstance $Instance
    Start-Box (-not $Auto)
    if (-not $Auto) {
        Write-Host "以后双击 start.bat 时会出现实例列表，可以选择启动哪一套。" -ForegroundColor Cyan
        Read-Host "按回车关闭" | Out-Null
    }
    exit 0
}

if ($Action -eq 'stop') {
    $pick = Select-Instance $Instance $true
    $targets = if ($pick -eq 'all') { Get-InstanceList } else { @($pick) }
    foreach ($t in $targets) {
        Use-Instance $t
        Invoke-Compose stop
        Write-Host "实例 $t 已停止（登录状态和设置会保留）。" -ForegroundColor Green
    }
    exit 0
}

if ($Action -eq 'update') {
    Ensure-Docker
    $pick = Select-Instance $Instance $false
    Use-Instance $pick
    if (-not (Test-ServiceRunning 'desktop')) { Fail "环境 $pick 没有运行，请先启动它，再更新" }
    Invoke-Compose exec -u root desktop /usr/local/bin/box-update
    exit $LASTEXITCODE
}

if ($Action -eq 'check') {
    $pick = Select-Instance $Instance $false
    Use-Instance $pick
    Write-Host "############ 实例 $pick 容器内看到的信息 ############" -ForegroundColor Cyan
    Invoke-Compose exec -u root desktop /usr/local/bin/box-check
    exit $LASTEXITCODE
}

$pickedInst = Select-Instance $Instance ($Action -eq 'start')
if ($pickedInst -eq 'all' -and $Action -eq 'start') {
    foreach ($nm in (Get-InstanceList)) {
        Use-Instance $nm
        Start-Box (-not $Auto)
    }
    exit 0
}
Use-Instance $pickedInst

if ($Action -in @('claude', 'shell')) {
    Ensure-Docker
    $cid = (Invoke-Compose ps -q desktop 2>$null)
    $running = $false
    if ($cid) {
        $st = (docker inspect -f '{{.State.Running}}' $cid 2>$null)
        if ($st -eq 'true') { $running = $true }
    }
    if (-not $running) {
        Write-Host "GoldCage 当前未运行，正在后台启动（不打开网页桌面）..." -ForegroundColor Cyan
        Start-Box $false
    } else {
        Test-AndLockRegionIp
        Ensure-Hostrun $false *> $null
    }

    function ConvertTo-ContainerCwd([string]$HostPath) {
        if (-not $HostPath) { return $null }
        $norm = ($HostPath -replace '\\', '/').TrimEnd('/')
        if ($norm -match '^/(workspace|skills|config)(/|$)') { return $norm }
        $pairs = @(
            @('/workspace/code',      (Get-EnvValue 'CODE_DIR')),
            @('/workspace/Desktop',   (Get-EnvValue 'DESKTOP_DIR')),
            @('/workspace/Downloads', (Get-EnvValue 'DOWNLOADS_DIR')),
            @('/skills',              (Get-EnvValue 'SKILLS_DIR'))
        )
        foreach ($pair in $pairs) {
            $vm = $pair[0]; $hp = $pair[1]
            if (-not $hp) { continue }
            $hpNorm = ($hp -replace '\\', '/').TrimEnd('/')
            if ($norm.Equals($hpNorm, [StringComparison]::OrdinalIgnoreCase)) { return $vm }
            if ($norm.StartsWith($hpNorm + '/', [StringComparison]::OrdinalIgnoreCase)) {
                return ($vm + '/' + $norm.Substring($hpNorm.Length + 1))
            }
        }
        return $null
    }

    $userCwd = $null
    $forwardArgs = [System.Collections.Generic.List[string]]::new()
    $shellOnly = if ($Action -eq 'shell') { '1' } else { '0' }
    for ($i = 0; $i -lt $PassArgs.Count; $i++) {
        $a = $PassArgs[$i]
        if (($a -eq '-C' -or $a -eq '--cwd') -and ($i + 1) -lt $PassArgs.Count) {
            $userCwd = $PassArgs[$i + 1]; $i++; continue
        }
        if ($a -eq '--shell') { $shellOnly = '1'; continue }
        $forwardArgs.Add($a)
    }

    $targetCwd = $null
    if ($userCwd) {
        $mapped = ConvertTo-ContainerCwd $userCwd
        $targetCwd = if ($mapped) { $mapped } else { $userCwd }
    } elseif ($CallerPwd -and
              -not $CallerPwd.Equals($Root, [StringComparison]::OrdinalIgnoreCase) -and
              -not $CallerPwd.Equals($env:USERPROFILE, [StringComparison]::OrdinalIgnoreCase) -and
              -not $CallerPwd.Equals($PSScriptRoot, [StringComparison]::OrdinalIgnoreCase)) {
        $targetCwd = ConvertTo-ContainerCwd $CallerPwd
    }
    if (-not $targetCwd) {
        $targetCwd = if (Get-EnvValue 'CODE_DIR') { '/workspace/code' } else { '/config' }
    }

    $innerCmd = @(
        'for v in $(compgen -e); do',
        '  case "$v" in',
        '    SELKIES_*|BOX_*|HOST_*|TITLE|LICENSE_KEY|LSIO_*|S6_*|VIRTUAL_ENV|PUID|PGID|START_DOCKER|DISABLE_DRI3|NVIDIA_*|FAKE_UDEV_LIB) unset "$v" ;;',
        '  esac',
        'done',
        'export HOME=/config USER=abc LOGNAME=abc',
        'LANG="en_US.UTF-8"; LC_ALL="en_US.UTF-8"; LANGUAGE="en_US:en"',
        '[ -r /etc/default/locale ] && . /etc/default/locale',
        'TZ="$(cat /etc/timezone 2>/dev/null || true)"',
        'export LANG="${LANG:-en_US.UTF-8}" LC_ALL="${LC_ALL:-$LANG}" LANGUAGE="${LANGUAGE:-en_US:en}" TZ="${TZ:-America/Los_Angeles}"',
        'clean=""',
        'IFS=: read -r -a parts <<<"${PATH:-/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin}"',
        'for p in "${parts[@]}"; do',
        '  case "$p" in /lsiopy/bin|/command|/config/.local/bin|"") continue ;; esac',
        '  clean="${clean:+$clean:}$p"',
        'done',
        'export PATH="/config/.local/bin${clean:+:$clean}"',
        'target_cwd="$1"; shell_only="$2"; shift 2',
        'if [ -d "$target_cwd" ]; then cd "$target_cwd" || cd /config; else cd /config; fi',
        'if [ "$shell_only" = "1" ]; then exec /bin/bash -il "$@"; fi',
        'if [ ! -x /config/.local/bin/claude ]; then',
        '  echo "[GoldCage] 首次运行正在安装官方 Claude Code..." >&2',
        '  curl -fsSL https://claude.ai/install.sh | bash || exit 1',
        'fi',
        'exec /config/.local/bin/claude "$@"'
    ) -join "`n"

    $termVal = if ($env:TERM) { $env:TERM } else { 'xterm-256color' }
    $execArgs = @('exec', '-u', 'abc', '-e', "TERM=$termVal", 'desktop', '/bin/bash', '-c', (ConvertTo-NativeArg $innerCmd), 'box-claude', $targetCwd, $shellOnly) + @($forwardArgs | ForEach-Object { ConvertTo-NativeArg $_ })
    Invoke-Compose @execArgs
    exit $LASTEXITCODE
}

if ($Action -eq 'hostrun') {
    Ensure-Docker
    if ((Get-EnvValue 'HOSTRUN_ENABLED') -eq '0' -or -not ((Get-EnvValue 'SKILLS_DIR') -or (Get-EnvValue 'CODE_DIR'))) {
        Setup-HostrunDirs $true
        if ((Get-EnvValue 'HOSTRUN_ENABLED') -eq '0') {
            Write-Host "当前为纯隔离模式，未开启宿主机互通。" -ForegroundColor Yellow
            Read-Host "按回车关闭" | Out-Null
            exit 0
        }
        Write-Host "正在重新挂载共享目录并启动容器..."
        if (Test-ServiceRunning 'desktop') {
            Ensure-Identity
            Invoke-Compose up -d
            if ($LASTEXITCODE -ne 0) { Fail "容器启动失败" }
        } else { Start-Box $false }
    } elseif (-not (Invoke-Compose ps -q desktop 2>$null)) {
        Start-Box $false
    }
    Ensure-Hostrun $true
    if (-not $Auto) { Read-Host "按回车关闭" | Out-Null }
    exit 0
}

# 如果桌面已经在运行，也先同步 .env 出口配置并校验出口 IP 是否变动或落入不支持地区，通过后再打开窗口
if ($Action -eq 'start') {
    Sync-OutletFromEnv
    $up = $false
    if (Test-ServiceRunning 'desktop') {
        $port = Get-EnvValue 'DESKTOP_PORT'; if (-not $port) { $port = '3000' }
        $url = "http://127.0.0.1:$port"
        try { Invoke-WebRequest -UseBasicParsing -TimeoutSec 2 $url | Out-Null; $up = $true } catch { }
    }
    if ($up) {
        Test-AndLockRegionIp
        Write-Host "实例 $($script:CurrentInstance) 已在运行：$url" -ForegroundColor Green
        Ensure-Hostrun $false
        Install-LauncherApp
        if (-not $Auto) {
            Open-Desktop $url
            if ($script:CurrentInstance -eq 'default') { Update-DesktopShortcut $url }
        }
        exit 0
    }
}
if ($Action -eq 'rebuild') {
    Ensure-Docker
    Sync-OutletFromEnv
    Ensure-Identity
    if ((Get-EnvValue 'BOX_SCALE') -eq '1' -and (Get-RecommendedBoxScale) -eq '2') {
        Write-Host "  💡 检测到当前 Windows 屏幕开启了高分屏/分数缩放（125%+），若觉得桌面字体发糊，可将 .env 中 BOX_SCALE=1 改为 BOX_SCALE=2 后重启容器。" -ForegroundColor Cyan
    }
    Test-AndLockRegionIp
    Write-Host "正在更新镜像：下载最新的基础镜像并重新构建，通常需要几分钟，请不要关闭这个窗口。" -ForegroundColor Yellow
    Invoke-Compose pull --ignore-buildable
    $brc = Invoke-ComposeBuildWithOutlet @('--pull')
    if ($brc -ne 0) { Fail "镜像构建失败，原来的容器没有动。请根据上面的报错排查，或附上这段输出到项目 Issue 反馈" }
    Write-Host "镜像已更新，正在用新镜像重启（登录状态在数据卷里，不会丢）..." -ForegroundColor Green
}
if ($Action -eq 'config') {
    Ensure-Docker
    $sb = Get-InstanceSingBoxPath
    $curMode = Get-EnvValue 'PROXY_MODE'; if (-not $curMode) { $curMode = 'port' }
    $curPort = Get-EnvValue 'PROXY_PORT'
    Write-Host ""
    Write-Host "======== 修改实例 $($script:CurrentInstance) 的配置 ========" -ForegroundColor Cyan
    Write-Host "  当前网络出口模式：$curMode $(if ($curMode -eq 'node') { '（独立节点/订阅直连）' } elseif ($curPort) { ""（端口 $curPort）"" })"
    Write-Host ""
    Write-Host "  [1] 修改网络出口（更换 VPN 节点/订阅链接，或切回本机代理端口模式）"
    Write-Host "  [2] 修改数据目录与宿主机互通（共享目录 / hostrun）"
    Write-Host "  [3] 两项都修改"
    $choice = (Read-Host "  请选择 (1/2/3，直接回车默认 1)").Trim()
    if (-not $choice) { $choice = '1' }

    if ($choice -eq '1') {
        Set-OutletInteractive $sb ''
        if (Invoke-Compose ps -q net 2>$null) {
            Write-Host ""
            Write-Host "正在热切换实例 $($script:CurrentInstance) 的透明网关并做断流防漏校验..." -ForegroundColor Cyan
            Invoke-Compose up -d --force-recreate net
            if ($LASTEXITCODE -ne 0) { Fail "网关重启失败" }
            Test-NetKillSwitch
            Test-AndLockRegionIp
            Write-Host "✓ 网络出口已切换生效（桌面容器内已打开的页面无需重启即可走新出口）。" -ForegroundColor Green
            Read-Host "按回车关闭" | Out-Null
            exit 0
        }
        $yn = Read-Host "现在启动实例 $($script:CurrentInstance) 吗？(Y/n)"
        if ($yn -match '^[nN]') { exit 0 }
    } elseif ($choice -eq '2') {
        Setup-Dirs $true
        Write-Host ""
        Write-Host "提示：如果改动了「用户数据目录（DATA_DIR）」，之前的登录状态不会自动搬过去；仅修改共享目录不影响登录状态。"
        $yn = Read-Host "现在重启实例 $($script:CurrentInstance) 让目录配置生效？(Y/n)"
        if ($yn -match '^[nN]') { exit 0 }
        Invoke-Compose down *> $null
    } elseif ($choice -eq '3') {
        Set-OutletInteractive $sb ''
        Setup-Dirs $true
        $yn = Read-Host "现在重启实例 $($script:CurrentInstance) 让全部新配置生效？(Y/n)"
        if ($yn -match '^[nN]') { exit 0 }
        Invoke-Compose down *> $null
    } else {
        Fail "无效选项：$choice"
    }
}
Start-Box (-not $Auto)
if ($Action -eq 'rebuild') {
    # 镜像构建和桌面重启都成功后才清掉提醒。
    try { [IO.File]::Delete((Join-Path $Root '.launcher-image-stale')) }
    catch { Fail '重建完成，但无法清除更新提醒，请检查目录权限' }
}
if ($Auto) {
    $port = Get-EnvValue 'DESKTOP_PORT'; if (-not $port) { $port = '3000' }
    Write-Host "GoldCage 自动部署完成：http://127.0.0.1:$port" -ForegroundColor Green
    Write-Host "自检命令：docker compose -p $($script:ProjectName) --env-file `"$($script:EnvFile)`" exec -T -u root desktop /usr/local/bin/box-check"
}
