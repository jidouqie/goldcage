# GoldCage Windows 宿主机通道一键配置（由 hostrun-setup.bat 调用）
#   安装并启动 Windows OpenSSH Server，收紧防火墙 22 端口到本机与 Docker/WSL 网段，
#   自动把容器公钥写入宿主机 authorized_keys，再调用容器内 box-hostrun-setup 完成自检。
param(
    [string]$Alias = 'host',
    [string]$Project = '',
    [string]$EnvFile = '',
    [string[]]$Map = @(),
    [switch]$NoClaudeMd
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$Root = Split-Path -Parent $PSScriptRoot

function Fail($msg) {
    Write-Host ""
    Write-Host "✗ $msg" -ForegroundColor Red
    Read-Host "按回车关闭" | Out-Null
    exit 1
}

# ---------- 管理员权限检查 ----------
$isAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host "需要管理员权限来配置 Windows OpenSSH Server 和防火墙，正在弹出授权提示..." -ForegroundColor Yellow
    $argParts = @('-NoExit', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
    if ($Alias -ne 'host') { $argParts += @('-Alias', "`"$Alias`"") }
    if ($Project) { $argParts += @('-Project', "`"$Project`"") }
    if ($EnvFile) { $argParts += @('-EnvFile', "`"$EnvFile`"") }
    if ($NoClaudeMd) { $argParts += '-NoClaudeMd' }
    foreach ($m in $Map) { $argParts += @('-Map', "`"$m`"") }
    Start-Process powershell.exe -Verb RunAs -ArgumentList ($argParts -join ' ')
    exit 0
}

Set-Location -LiteralPath $Root

# ---------- 检查桌面容器 ----------
$composeArgs = @('compose')
if ($Project) { $composeArgs += @('-p', $Project) }
if ($EnvFile) { $composeArgs += @('--env-file', $EnvFile) }

docker info *> $null
if ($LASTEXITCODE -ne 0) { Fail "Docker Desktop 没有运行，请先双击 windows\start.bat 启动 GoldCage" }

$cid = (& docker @composeArgs ps -q desktop 2>$null | Select-Object -First 1)
if (-not $cid) { Fail "GoldCage 桌面容器没有运行，请先双击 windows\start.bat 启动后再配置 hostrun" }

# ---------- 1. 安装并启动 Windows OpenSSH Server ----------
Write-Host ""
Write-Host "== 安装并启动 Windows OpenSSH Server" -ForegroundColor Cyan
$svc = Get-Service -Name sshd -ErrorAction SilentlyContinue
if (-not $svc) {
    Write-Host "   正在安装 Windows 可选功能 OpenSSH.Server..."
    Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0 | Out-Null
}
Set-Service -Name sshd -StartupType Automatic
Start-Service -Name sshd
Write-Host "   ✓ sshd 服务已启动并设为开机自启" -ForegroundColor Green

# ---------- 2. 收紧防火墙 22 端口（仅允许本机与 Docker/WSL 私有网段） ----------
Write-Host ""
Write-Host "== 收紧防火墙 22 端口" -ForegroundColor Cyan
Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue | Disable-NetFirewallRule -ErrorAction SilentlyContinue
$ruleName = 'GoldCage-SSH-LocalDockerOnly'
if (Get-NetFirewallRule -Name $ruleName -ErrorAction SilentlyContinue) {
    Remove-NetFirewallRule -Name $ruleName
}
New-NetFirewallRule -Name $ruleName -DisplayName 'GoldCage SSH (Local/Docker/WSL Only)' `
    -Enabled True -Direction Inbound -Protocol TCP -LocalPort 22 -Action Allow `
    -RemoteAddress @('127.0.0.1', '172.16.0.0/12', '192.168.65.0/24', '10.0.0.0/8') | Out-Null
Write-Host "   ✓ 防火墙已收紧：仅允许本机与 Docker/WSL 内部连入 22 端口，已屏蔽公网与外部局域网" -ForegroundColor Green

# ---------- 3. 生成容器密钥并写入宿主机 authorized_keys ----------
Write-Host ""
Write-Host "== 生成容器 SSH 密钥并授权" -ForegroundColor Cyan
$userB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($env:USERNAME))
$initArgs = $composeArgs + @('exec', '-T', 'desktop', '/usr/local/bin/box-hostrun-setup', '--host-os', 'windows', '--host-user-b64', $userB64, '--alias', $Alias, '--init-key')
$initOut = & docker @initArgs
if ($LASTEXITCODE -ne 0) {
    $initOut | ForEach-Object { Write-Host "   $_" }
    Fail "在容器内生成 SSH 密钥失败"
}
$pubLine = ($initOut | Where-Object { $_ -match '^PUBKEY=ssh-' } | Select-Object -Last 1)
if (-not $pubLine) { Fail "未能从容器读取 SSH 公钥" }
$pubKey = $pubLine.Substring(7).Trim()

# Windows 管理员账号的 OpenSSH 默认读取 C:\ProgramData\ssh\administrators_authorized_keys
$adminAuth = 'C:\ProgramData\ssh\administrators_authorized_keys'
$userSshDir = Join-Path $env:USERPROFILE '.ssh'
$userAuth = Join-Path $userSshDir 'authorized_keys'
New-Item -ItemType Directory -Force -Path $userSshDir | Out-Null
foreach ($target in @($adminAuth, $userAuth)) {
    if (-not (Test-Path -LiteralPath $target)) { New-Item -ItemType File -Force -Path $target | Out-Null }
    $existing = Get-Content -LiteralPath $target -ErrorAction SilentlyContinue
    if ($existing -notcontains $pubKey) { Add-Content -LiteralPath $target -Value $pubKey -Encoding Ascii }
}
icacls $adminAuth /inheritance:r /grant "Administrators:F" /grant "SYSTEM:F" | Out-Null
Write-Host "   ✓ 公钥已写入宿主机 authorized_keys 并配置权限" -ForegroundColor Green

# ---------- 4. 完成容器内配置并端到端自检 ----------
Write-Host ""
Write-Host "== 完成容器内配置并自检" -ForegroundColor Cyan
$setupArgs = $composeArgs + @('exec', '-T', 'desktop', '/usr/local/bin/box-hostrun-setup', '--host-os', 'windows', '--host-user-b64', $userB64, '--alias', $Alias)
if ($NoClaudeMd) { $setupArgs += '--no-claude-md' }
foreach ($m in $Map) { $setupArgs += @('--map', $m) }

& docker @setupArgs
if ($LASTEXITCODE -ne 0) { Fail "box-hostrun-setup 自检失败，请查看上方报错" }
Write-Host ""
Write-Host "✓ Windows 宿主机通道已打通，容器内现在可以直接使用 hostrun。" -ForegroundColor Green
