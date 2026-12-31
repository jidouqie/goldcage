# GoldCage 金丝笼 · 作者 jidouqie（全网同名「吉豆茄」）· github.com/jidouqie/goldcage · 禁止去除署名，见 LICENSE-KEEP-ATTRIBUTION
# Windows 11 管理员 PowerShell 5.1：powershell -NoProfile -ExecutionPolicy Bypass -File tools\test-ssh-firewall.ps1 [-Listen 60]
param([ValidateRange(0,86400)][int]$Listen = 0)
$ErrorActionPreference = 'Stop'
$failed = $false
$testName = 'GoldCage-Test-' + [guid]::NewGuid().ToString('N')
$testPort = 22022
$realNames = 'GoldCage-OpenSSH-In-TCP','OpenSSH-Server-In-TCP'
$expected = '127.0.0.1','172.16.0.0/12','192.168.65.0/24'
$scratch = Join-Path $env:TEMP $testName
$marker = Join-Path $scratch 'GoldCage\ssh-firewall-declined'
$oldLocal = $env:LOCALAPPDATA
$oldPanel = $env:GC_PANEL
$oldTemp = $env:TEMP
$before = $null
$owned = $false
$listener = $null

function Assert-Test($Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Test-Case([string]$Label, [scriptblock]$Body) {
    try {
        & $Body | Out-Null
        Write-Host "PASS $Label"
    } catch {
        $script:failed = $true
        Write-Host ("FAIL $Label - " + ($_.Exception.Message -replace '[\r\n]+',' '))
    }
}

function Get-RuleSnapshot([string[]]$Names) {
    $rows = foreach ($id in $Names) {
        try { $r = Get-NetFirewallRule -Name $id -ErrorAction Stop }
        catch {
            if ($_.CategoryInfo.Category -ne 'ObjectNotFound') { throw }
            "$id missing"
            continue
        }
        $p = $r | Get-NetFirewallPortFilter
        $a = $r | Get-NetFirewallAddressFilter
        [ordered]@{
            Name = $r.Name; DisplayName = $r.DisplayName; Enabled = [string]$r.Enabled
            Profile = [string]$r.Profile; Direction = [string]$r.Direction; Action = [string]$r.Action
            Protocol = [string]$p.Protocol; LocalPort = @($p.LocalPort); RemotePort = @($p.RemotePort)
            LocalAddress = @($a.LocalAddress | Sort-Object); RemoteAddress = @($a.RemoteAddress | Sort-Object)
        }
    }
    ConvertTo-Json -InputObject @($rows) -Depth 4 -Compress
}

function New-WideTestRule {
    New-NetFirewallRule -Name $testName -DisplayName "$testName-wide" -Direction Inbound -Action Allow -Enabled True -Profile Any -Protocol TCP -LocalPort $testPort -RemoteAddress Any | Out-Null
}

function Assert-RuleScope([bool]$Wide) {
    $info = Get-SshRuleInfo $testName
    $reg = Get-HostrunFirewallState -CheckSystem $false -Name $testName
    Assert-Test ($null -ne $info -and $null -ne $reg -and $reg.Name -eq $testName) '未读到临时规则'
    Assert-Test ($info.Enabled -eq $reg.Enabled -and $info.InboundAllow -eq $reg.InboundAllow -and
        ($reg.LocalPort -join ',') -eq "$testPort") '注册表中的规则状态或端口不符'
    $actual = Test-SshRuleWide $info
    Assert-Test ($actual -eq $Wide) '临时规则开放范围不符'
    Assert-Test ((Test-SshRuleWide $reg) -eq $actual) '注册表与 NetSecurity 的开放范围判断不一致'
}

function Assert-TestRule {
    $rules = @(Get-NetFirewallRule -Name $testName)
    Assert-Test ($rules.Count -eq 1) '测试规则数量不对'
    $r = $rules[0]
    Assert-Test ("$($r.Enabled)" -eq 'True' -and "$($r.Direction)" -eq 'Inbound' -and "$($r.Action)" -eq 'Allow') '未启用入站放行'
    $p = $r | Get-NetFirewallPortFilter
    Assert-Test ("$($p.Protocol)" -in @('TCP','6') -and ($p.LocalPort -join ',') -eq '22022') '协议或端口错误'
    $ips = @(($r | Get-NetFirewallAddressFilter).RemoteAddress)
    Assert-Test ($ips.Count -eq 3 -and ($ips -match '^127\.0\.0\.1(/32|/255\.255\.255\.255|-127\.0\.0\.1)?$') -and
        ($ips -match '^172\.16\.0\.0(/12|/255\.240\.0\.0|-172\.31\.255\.255)$') -and
        ($ips -match '^192\.168\.65\.0(/24|/255\.255\.255\.0|-192\.168\.65\.255)$')) "远程地址错误：$ips"
    Assert-RuleScope $false
}

function Assert-Parsed([string]$Code) {
    $tokens = $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseInput($Code, [ref]$tokens, [ref]$errors)
    Assert-Test ($errors.Count -eq 0) ($errors -join ' ')
    Assert-Test ($ast.EndBlock.Statements.Count -gt 0 -and $Code.Contains((Get-Command Set-GoldCageSshRule).Definition)) '未嵌入真实防火墙函数'
}

# 只测试安装前后对系统规则的决定，不执行生成的脚本或真实的系统规则写操作。
function Test-SystemDecision([bool]$Installed, [bool]$Consent) {
    $mock = @{ Enabled = $true; InboundAllow = $true; RemoteAddress = @('Any'); Protocol = 'TCP'; LocalPort = '22'; Calls = 0 }
    function Get-SshRuleInfo { $mock }
    function Disable-NetFirewallRule { $mock.Calls++; $mock.Enabled = $false }
    function Set-GoldCageSshRule { throw '不应调用规则写入' }
    Set-HostrunFirewall -Installed $Installed -Tighten $false -DisableSystem $Consent -SystemName $testName
    Assert-Test ($mock.Calls -eq [int]($Installed -or $Consent)) 'Windows 规则处理错误'
}

# 这些替身仅在本次调用中可见。即使以管理员运行，也只记录 Start-Process 的参数。
function Invoke-Scenario {
    param([string]$Action = 'start', [switch]$Auto, [switch]$Force, [switch]$Slow, [switch]$Setup,
          [switch]$Disabled, [switch]$Refuse, [switch]$Missing, [switch]$Narrow, [string]$Answer = '',
          [string]$SystemAddress = 'Any', [string]$Status = 'OK')
    $result = @{ Uac = 0; Questions = 0; Reads = 0; Revoked = 0; SetupCalls = 0; Code = ''; Lines = @() }
    function Get-EnvValue($Key) { if ($Key -eq 'HOSTRUN_ENABLED') { if ($Disabled) { '0' } else { '1' } } }
    function Revoke-Hostrun { $result.Revoked++ }
    function Add-KeyLine { }
    function Test-PortLocal { return (-not $Setup) }
    function Invoke-Compose {
        $script:LASTEXITCODE = 0
        if ($Slow -and $args -contains 'test') { $script:LASTEXITCODE = 1 }
        if ($args -contains '--print-pubkey') { "ssh-ed25519 AAAA test's key" }
        if ($args -contains '--host-user') { $result.SetupCalls++ }
    }
    function Read-Host { $result.Questions++; return $Answer }
    function Write-Host($Object, $ForegroundColor) { $result.Lines += $Object }
    function Get-HostrunFirewallState {
        $result.Reads++
        if (-not $Missing) {
            $ips = if ($Narrow) { $expected } else { 'Any' }
            [pscustomobject]@{ Name = $realNames[0]; Enabled = $true; InboundAllow = $true; RemoteAddress = @($ips); Protocol = 'TCP'; LocalPort = '22' }
        }
        [pscustomobject]@{ Name = $realNames[1]; Enabled = $true; InboundAllow = $true; RemoteAddress = @($SystemAddress); Protocol = 'TCP'; LocalPort = @('22') }
    }
    function Test-HostrunAdmin { return $false }
    function Start-Process {
        param($FilePath, $ArgumentList, $Verb, [switch]$Wait, $ErrorAction)
        if ($Verb -ne 'RunAs' -or -not $Wait -or $ArgumentList[-2] -ne '-File') { throw '提权参数异常' }
        $scriptPath = $ArgumentList[-1].Trim('"')
        if ([IO.Path]::GetDirectoryName($scriptPath) -ne $scratch -or
            [IO.Path]::ChangeExtension($scriptPath, '.txt') -ne $statusFile) { throw '提权文件路径异常' }
        $bytes = [IO.File]::ReadAllBytes($scriptPath)
        if (($bytes[0..2] -join ',') -ne '239,187,191') { throw '提权脚本缺少 UTF-8 BOM' }
        $result.Code = [IO.File]::ReadAllText($scriptPath)
        $result.Uac++
        if ($Refuse) { throw [ComponentModel.Win32Exception]::new(1223) }
        [IO.File]::WriteAllText($statusFile, $Status)
    }
    Ensure-Hostrun ([bool]$Force)
    Assert-Test ([IO.Directory]::GetFiles($scratch, 'goldcage-sshd-*').Length -eq 0) '提权文件未清理'
    return $result
}

try {
    $principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    Assert-Test ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) '请用管理员身份运行 Windows PowerShell'
    $path = Join-Path $PSScriptRoot '..\windows\goldcage.ps1'
    $tokens = $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
    Assert-Test ($errors.Count -eq 0) ($errors -join ' ')
    $wanted = 'Get-GoldCageSshAddresses','Get-SshAddressScope','Get-SshRuleInfo','Test-SshRuleWide','Test-OpenSshRulePublic','ConvertFrom-SshRuleValue','Get-HostrunFirewallState',
              'Set-GoldCageSshRule','Set-HostrunFirewall','New-HostrunElevatedScript','Invoke-HostrunElevation','Ensure-Hostrun'
    foreach ($fn in $wanted) {
        $def = @($ast.EndBlock.Statements | Where-Object { $_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -eq $fn })
        Assert-Test ($def.Count -eq 1) "找不到唯一的函数 $fn"
        . ([scriptblock]::Create($def[0].Extent.Text))
    }
    $before = Get-RuleSnapshot $realNames
    Assert-Test ($null -eq (Get-SshRuleInfo $testName)) '临时规则已存在'
    $owned = $true

    if ($Listen -gt 0) {
        Test-Case '外部连通性测试窗口' {
            $script:listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Any, $testPort)
            $listener.ExclusiveAddressUse = $true
            $listener.Start()
            New-WideTestRule
            Assert-RuleScope $true
            Write-Host 'READY-WIDE'
            Start-Sleep -Milliseconds ($Listen * 500)
            Set-GoldCageSshRule -Name $testName -LocalPort $testPort
            Assert-TestRule
            Write-Host 'READY-NARROW'
            Start-Sleep -Milliseconds ($Listen * 500)
        }
    } else {
        Test-Case '不存在的规则' {
            Assert-Test (-not (Test-SshRuleWide (Get-SshRuleInfo $testName))) '缺失规则被误判'
        }
        Test-Case '新建规则' {
            Set-GoldCageSshRule -Name $testName -LocalPort $testPort
            Assert-TestRule
        }
        Test-Case '旧规则原地收紧且只有一条' {
            Remove-NetFirewallRule -Name $testName
            New-WideTestRule
            Assert-RuleScope $true
            Set-GoldCageSshRule -Name $testName -LocalPort $testPort
            Assert-TestRule
            Assert-Test ((Get-NetFirewallRule -Name $testName).DisplayName -eq "$testName-wide") '旧规则被替换'
        }
        Test-Case '重复执行结果不变' {
            $previous = Get-RuleSnapshot $testName
            Set-GoldCageSshRule -Name $testName -LocalPort $testPort
            Assert-TestRule
            Assert-Test ((Get-RuleSnapshot $testName) -ceq $previous) '规则发生变化'
        }
        Test-Case '禁用的旧规则重新启用并收紧' {
            Set-NetFirewallRule -Name $testName -Enabled False -RemoteAddress Any
            Assert-RuleScope $false
            Set-GoldCageSshRule -Name $testName -LocalPort $testPort
            Assert-TestRule
        }
        Test-Case '写入未生效时报告原因' {
            function Set-NetFirewallRule { }
            function Get-SshRuleInfo { @{ Enabled = $true; InboundAllow = $true; LocalPort = '22022'; Protocol = 'TCP'; RemoteAddress = @('Any') } }
            $message = ''
            try { Set-GoldCageSshRule -Name $testName -LocalPort $testPort } catch { $message = $_.Exception.Message }
            Assert-Test ($message -like '*远程地址*') '写入未生效却没有报错'
        }

        Test-Case '读取失败时静默跳过' {
            function Get-ItemPropertyValue { throw '拒绝访问' }
            Assert-Test (@(Get-HostrunFirewallState $true).Count -eq 0) '读取失败影响启动'
        }
        $sample = 'v2.33|Action=Allow|Active=TRUE|Dir=In|Protocol=6|LPort=22|Name=OpenSSH Server (sshd)|'
        Test-Case '注册表未限制远程地址' {
            $r = ConvertFrom-SshRuleValue $testName $sample
            Assert-Test ($r.Name -eq $testName -and (Test-SshRuleWide $r) -and (Test-OpenSshRulePublic $r)) '未识别开放规则'
            foreach ($field in 'Active=FALSE','Dir=Out','Action=Block','Protocol=17','LPort=2222') {
                $key = ($field -split '=')[0]
                $r = ConvertFrom-SshRuleValue $testName ($sample -replace "$key=[^|]+", $field)
                Assert-Test (-not (Test-OpenSshRulePublic $r)) "不应提示关闭：$field"
            }
        }
        Test-Case '注册表省略端口或重复指定端口' {
            $anyPort = $sample.Replace('LPort=22|','')
            $r = ConvertFrom-SshRuleValue $testName $anyPort
            Assert-Test (($r.LocalPort -join ',') -eq 'Any' -and (Test-OpenSshRulePublic $r)) '未识别任意端口'
            $r = ConvertFrom-SshRuleValue $testName ($anyPort + 'LPort=80|LPort=22|LPort=443|')
            Assert-Test ($r.LocalPort.Count -eq 3 -and (Test-OpenSshRulePublic $r)) '遗漏重复端口'
        }
        Test-Case '注册表重复 RA4、IPv6 和地址关键字' {
            $limited = $sample + 'RA4=127.0.0.1|RA4=172.16.0.0/255.240.0.0|RA4=192.168.65.0-192.168.65.255|'
            $r = ConvertFrom-SshRuleValue $testName $limited
            Assert-Test ((Get-SshAddressScope $r.RemoteAddress) -eq 'Exact' -and -not (Test-SshRuleWide $r)) '遗漏重复地址'
            foreach ($field in 'RA4=10.0.0.0/8','RA6=::1','RA42=LocalSubnet','RA62=LocalSubnet') {
                $r = ConvertFrom-SshRuleValue $testName ($limited + $field + '|')
                Assert-Test ((Test-SshRuleWide $r) -and -not (Test-OpenSshRulePublic $r)) "地址范围判断错误：$field"
            }
        }
        Test-Case 'CIDR' { Assert-Test ((Get-SshAddressScope $expected) -eq 'Exact') '前缀长度识别错误' }
        Test-Case '点分掩码' {
            $ips = '172.16.0.0/255.240.0.0','192.168.65.0/255.255.255.0','127.0.0.1/255.255.255.255'
            Assert-Test ((Get-SshAddressScope $ips) -eq 'Exact') '掩码识别错误'
        }
        Test-Case '地址范围' {
            $ips = '127.0.0.1/32','172.16.0.0-172.31.255.255','192.168.65.0-192.168.65.255'
            Assert-Test ((Get-SshAddressScope $ips) -eq 'Exact') '起止地址识别错误'
            Assert-Test ((Get-SshAddressScope '172.17.0.0/16') -eq 'Narrow') '不应扩大已有的更小范围'
        }
        foreach ($extra in 'Any','LocalSubnet','10.0.0.0/8','172.16.0.0-172.32.0.0','unknown') {
            Test-Case "额外地址 $extra" { Assert-Test ((Get-SshAddressScope ($expected + $extra)) -eq 'Wide') '漏检额外地址' }
        }
        foreach ($installed in $false,$true) {
            Test-Case "提权脚本语法和系统规则，刚安装 sshd = $installed" {
                $code = New-HostrunElevatedScript "C:\test's dir\status" "ssh-ed25519 AAAA test's key" $true $false
                Assert-Parsed $code
                Assert-Test ($code.IndexOf('$installed = $null -eq $svc') -ge 0 -and
                    $code.IndexOf('$installed = $null -eq $svc') -lt $code.IndexOf('Add-WindowsCapability')) '未在安装前记录 sshd 状态'
                Assert-Test ($code.IndexOf('icacls.exe') -gt 0 -and $code.IndexOf('icacls.exe') -lt $code.IndexOf('Set-HostrunFirewall -Installed') -and
                    $code.Contains('OK|FW:') -and $code.Contains('if (-not $pubKey) { throw }')) '防火墙失败不应阻断服务和公钥配置'
                Test-SystemDecision $installed $false
            }
        }

        [void][IO.Directory]::CreateDirectory($scratch)
        $env:LOCALAPPDATA = $scratch
        $env:TEMP = $scratch
        $env:GC_PANEL = '0'
        Test-Case '已连通只提权一次' {
            $r = Invoke-Scenario
            Assert-Test ($r.Uac -eq 1 -and $r.Questions -eq 0 -and $r.SetupCalls -eq 0 -and $r.Code -notmatch 'Get-Service|authorized_keys' -and $r.Code -match '-Tighten 1 -DisableSystem 0') '快速路径异常'
            Assert-Parsed $r.Code
        }
        Test-Case '服务和公钥配置成功后防火墙失败，警告一次并继续' {
            $r = Invoke-Scenario -Setup -Status 'OK|FW:mpssvc 已停止'
            Assert-Test ($r.Uac -eq 1 -and $r.SetupCalls -eq 1 -and @($r.Lines -match '  ! ').Count -eq 1 -and
                ($r.Lines -match 'mpssvc 已停止')) '防火墙失败中断互通或未报告原因'
        }
        Test-Case '防火墙单独更新失败不重复提权，公钥仍可授权' {
            $pickedInst = 'all'
            $script:SshFirewallAttempted = $false
            try {
                $first = Invoke-Scenario -Status 'ERR:mpssvc 已停止'
                $next = Invoke-Scenario
                $key = Invoke-Scenario -Setup
                Assert-Test ($first.Uac -eq 1 -and ($first.Lines -match 'mpssvc 已停止') -and $next.Uac -eq 0 -and
                    $key.Uac -eq 1 -and $key.SetupCalls -eq 1) '重复弹窗或阻断了公钥授权'
            } finally { $script:SshFirewallAttempted = $false }
        }
        Test-Case '无需安装时单独提权' {
            $r = Invoke-Scenario -Slow
            Assert-Test ($r.Uac -eq 1 -and $r.SetupCalls -eq 1 -and $r.Code -notmatch 'Get-Service') '未继续配置容器'
        }
        Test-Case '已收紧时无需提权' {
            $r = Invoke-Scenario -Narrow
            Assert-Test ($r.Uac -eq 0 -and $r.Questions -eq 0) '不应询问或提权'
        }
        Test-Case '拒绝授权仍能互通，只警告一次' {
            $r = Invoke-Scenario -Slow -Refuse
            Assert-Test ($r.Uac -eq 1 -and $r.SetupCalls -eq 1 -and @($r.Lines -match '  ! ').Count -eq 1 -and [IO.File]::Exists($marker)) '拒绝后未继续或标记丢失'
        }
        Test-Case '普通启动尊重拒绝标记' {
            $r = Invoke-Scenario
            Assert-Test ($r.Uac -eq 0 -and @($r.Lines -match '  ! ').Count -eq 1) '重复提权或警告次数不对'
        }
        Test-Case '强制修复成功才删除标记' {
            $r = Invoke-Scenario -Action hostrun -Force -Status 'ERR:测试失败'
            Assert-Test ($r.Uac -eq 1 -and [IO.File]::Exists($marker) -and ($r.Lines -match '测试失败')) '失败未报告或提前删除标记'
            $r = Invoke-Scenario -Action hostrun -Force
            Assert-Test ($r.Uac -eq 1 -and -not [IO.File]::Exists($marker)) '未重试或标记仍存在'
        }
        Test-Case '面板重建只提示手动修复' {
            $env:GC_PANEL = '1'
            try {
                foreach ($mode in $false,$true) {
                    $r = Invoke-Scenario -Action rebuild -Setup:$mode
                    Assert-Test ($r.Uac -eq 0 -and $r.Questions -eq 0 -and ($r.Lines -like '*windows\hostrun.bat*')) '无人值守时提权或未提示'
                }
            } finally { $env:GC_PANEL = '0' }
        }
        Test-Case 'claude.bat 隐藏输出路径' {
            foreach ($mode in $false,$true) {
                $r = Invoke-Scenario -Action claude -Slow:$mode
                Assert-Test ($r.Uac -eq 0 -and $r.Questions -eq 0) '静默启动时提权'
            }
        }
        Test-Case 'HOSTRUN_ENABLED=0' {
            foreach ($mode in $false,$true) {
                $r = Invoke-Scenario -Disabled -Force:$mode
                Assert-Test ($r.Revoked -eq 1 -and $r.Reads -eq 0 -and $r.Uac -eq 0 -and $r.Questions -eq 0 -and
                    $r.SetupCalls -eq 0) '纯隔离模式应只撤销授权'
            }
        }
        Test-Case 'hostrun.bat 回车或拒绝时保留系统规则' {
            $r = Invoke-Scenario -Action hostrun -Force -Narrow
            Assert-Test ($r.Questions -eq 1 -and $r.Uac -eq 0) '回车未保留'
            $r = Invoke-Scenario -Action hostrun -Force -Answer n
            Assert-Test ($r.Questions -eq 1 -and $r.Uac -eq 1 -and $r.Code -match '-Tighten 1 -DisableSystem 0') '拒绝后仍修改系统规则'
        }
        Test-Case 'hostrun.bat 同意，仅关闭系统规则' {
            $r = Invoke-Scenario -Action hostrun -Force -Narrow -Answer y
            Assert-Test ($r.Questions -eq 1 -and $r.Uac -eq 1 -and $r.Code -match '-Tighten 0 -DisableSystem 1') '未按选择单独关闭'
            Assert-Parsed $r.Code
            Test-SystemDecision $false $true
        }
        Test-Case 'hostrun.bat 同意，与其他配置合并提权' {
            foreach ($mode in $false,$true) {
                $r = Invoke-Scenario -Action hostrun -Force -Setup:$mode -Answer y
                Assert-Test ($r.Questions -eq 1 -and $r.Uac -eq 1 -and $r.Code -match '-Tighten 1 -DisableSystem 1' -and
                    ($r.Code.Contains('Get-Service') -eq $mode) -and $r.SetupCalls -eq 1) '未合并提权'
                Assert-Parsed $r.Code
            }
        }
        Test-Case '非交互、没有 GoldCage 规则或系统规则已受限时不询问' {
            $r = Invoke-Scenario -Action hostrun -Force -Auto -Narrow
            Assert-Test ($r.Questions -eq 0 -and $r.Uac -eq 0) '-Auto 仍询问'
            $r = Invoke-Scenario -Action hostrun -Force -Missing
            Assert-Test ($r.Questions -eq 0 -and $r.Uac -eq 0) '没有 GoldCage 规则却询问'
            $r = Invoke-Scenario -Action hostrun -Force -Narrow -SystemAddress '10.0.0.1'
            Assert-Test ($r.Questions -eq 0 -and $r.Uac -eq 0) '系统规则已限定地址却询问'
        }
    }
} catch {
    $failed = $true
    Write-Host ("FAIL 自检 - " + ($_.Exception.Message -replace '[\r\n]+',' '))
} finally {
    $env:LOCALAPPDATA = $oldLocal
    $env:GC_PANEL = $oldPanel
    $env:TEMP = $oldTemp
    if ($null -ne $listener) { $listener.Stop() }
    if ($owned) {
        Test-Case '清理临时规则和目录' {
            try { Remove-NetFirewallRule -Name $testName -ErrorAction Stop }
            catch { if ($_.CategoryInfo.Category -ne 'ObjectNotFound') { throw } }
            finally {
                if ([IO.Directory]::Exists($scratch)) { Remove-Item -LiteralPath $scratch -Recurse -Force }
            }
            Assert-Test ($null -eq (Get-SshRuleInfo $testName)) '临时规则未删除'
        }
    }
    if ($null -ne $before) {
        Test-Case '两条真实规则保持不变' {
            $after = Get-RuleSnapshot $realNames
            Assert-Test ($before -ceq $after) "真实规则发生变化，运行前 $before 运行后 $after"
        }
    }
}
if ($failed) { exit 1 }
Write-Host 'ALL PASS'
