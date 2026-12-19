[CmdletBinding()]
param(
    [string]$SyncUrl = 'https://sync.tinydocklab.top',
    [string]$DeviceId = 'Windows',
    [switch]$AutoUpdate,
    [switch]$KeepConfig,
    [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'
$taskName = 'Meterly Collector'
$install = Join-Path $env:LOCALAPPDATA 'Meterly'
$state = Join-Path $env:USERPROFILE '.tokei'
$tokenPath = Join-Path $state 'sync-token'
$configPath = Join-Path $state 'config.json'
$identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
$utf8 = New-Object System.Text.UTF8Encoding($false)

if ($Uninstall) {
    $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    $installed = Test-Path -LiteralPath (Join-Path $install 'usage.30s.py') -PathType Leaf
    if (!$task -and !$installed) {
        Write-Host '未找到已安装的 Meterly 采集器。'
        return
    }
    if ($task) {
        if ($task.State -eq 'Running') {
            Stop-ScheduledTask -TaskName $taskName
        }
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
    }
    foreach ($path in @($install, $tokenPath)) {
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force }
    }
    Write-Host '已卸载 Meterly 采集器，保留用量历史与 config.json。'
    return
}

$python = $null
foreach ($candidate in @('py', 'python')) {
    $command = Get-Command $candidate -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (!$command) { continue }
    $prefix = @()
    if ($candidate -eq 'py') { $prefix = @('-3') }
    # ASCII output keeps non-ASCII profile paths intact through Windows PowerShell's native pipe.
    # No quotes inside the code: Windows PowerShell 5.1 strips embedded double quotes from native arguments.
    # With $ErrorActionPreference = 'Stop', 5.1 also turns any stderr line into a terminating error,
    # so a broken candidate must be skipped here instead of aborting the install.
    try {
        $encoded = & $command.Source @prefix -c 'import base64, sys; print(base64.b64encode(sys.executable.encode()).decode()) if sys.version_info >= (3, 10) else sys.exit(1)' 2>$null
    } catch { continue }
    if ($LASTEXITCODE -ne 0 -or !$encoded) { continue }
    try { $probe = $utf8.GetString([Convert]::FromBase64String([string]$encoded)) }
    catch [FormatException] { continue }
    if (Test-Path -LiteralPath $probe -PathType Leaf) {
        $windowless = Join-Path (Split-Path -Parent $probe) 'pythonw.exe'
        if (Test-Path -LiteralPath $windowless -PathType Leaf) {
            $python = $probe
            break
        }
    }
}
if (!$python) {
    Write-Error '请安装自带 pythonw.exe 的 Python 3.10 或更新版本，再重新运行。'
    exit 1
}

$legacyRegistry = @(
    'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
)
$legacy = Get-ItemProperty -Path $legacyRegistry -ErrorAction SilentlyContinue |
    Where-Object { $_.DisplayName -match '^Tokei(\s|$)' }
if ($legacy -or (Get-Process -Name 'tokei' -ErrorAction SilentlyContinue)) {
    Write-Warning '检测到原版 Tokei Windows。请退出并卸载原版，否则它可能继续向 GitHub 推送。'
}

if ($AutoUpdate) {
    & $python -E -c 'import cryptography.x509'
    if ($LASTEXITCODE -ne 0) { throw "请先运行 & '$python' -m pip install cryptography" }
}
if ($KeepConfig -and !(Test-Path -LiteralPath $configPath -PathType Leaf)) {
    throw '未找到已有配置。'
}
if (!$KeepConfig) {
    $uri = $null
    if (![uri]::TryCreate($SyncUrl, [UriKind]::Absolute, [ref]$uri) -or
        $uri.Scheme -ne 'https' -or $uri.UserInfo -or $uri.Query -or $uri.Fragment -or
        $SyncUrl -notmatch '^https://[^/?#\s]+/*$') {
        throw '请输入 HTTPS 同步服务器地址，例如 https://sync.tinydocklab.top。'
    }
    $DeviceId = $DeviceId.Trim()
    if (!$DeviceId -or $DeviceId -in '.', '..' -or $DeviceId.Length -gt 128 -or
        [System.Text.Encoding]::UTF8.GetByteCount($DeviceId) -gt 250 -or
        $DeviceId.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 -or $DeviceId.Contains([char]127) -or
        ($DeviceId -split '\.', 2)[0].TrimEnd() -match '^(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³])$') {
        throw '设备名不能包含路径分隔符、控制字符或 Windows 保留名称。'
    }
}

$files = @('usage.30s.py', 'pricing.json', 'pricing_overrides.json')
if ($AutoUpdate) { $files += 'collector_update.py' }
foreach ($name in $files) {
    if (!(Test-Path -LiteralPath (Join-Path $PSScriptRoot $name) -PathType Leaf)) {
        throw "安装包缺少 $name，请重新解压完整 ZIP。"
    }
}

if (!$KeepConfig) {
    $config = @{}
    if (Test-Path -LiteralPath $configPath) {
        $previous = Get-Content -LiteralPath $configPath -Encoding UTF8 -Raw | ConvertFrom-Json
        if ($previous -isnot [pscustomobject]) { throw 'config.json 必须是 JSON 对象。' }
        foreach ($property in $previous.PSObject.Properties) { $config[$property.Name] = $property.Value }
    }
    $config['sync_url'] = $SyncUrl.TrimEnd('/')
    $config['device_id'] = $DeviceId
    $config['auto_sync'] = $true
    $config['sync_interval'] = 5

    $secureToken = Read-Host '请输入 Meterly 同步访问密钥' -AsSecureString
    if (!$secureToken.Length) { throw '同步访问密钥不能为空。' }
}
New-Item -ItemType Directory -Force -Path $install, $state | Out-Null
foreach ($name in $files) {
    $destination = Join-Path $install $name
    if ($KeepConfig -and $name -like '*.json' -and (Test-Path -LiteralPath $destination)) { continue }
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination $install -Force
}

function Set-PrivateAcl([string]$Path) {
    $acl = New-Object System.Security.AccessControl.FileSecurity
    $acl.SetOwner($identity.User)
    $acl.SetAccessRuleProtection($true, $false)
    $rule = [System.Security.AccessControl.FileSystemAccessRule]::new(
        $identity.User, 'FullControl', 'Allow'
    )
    $acl.AddAccessRule($rule)
    Set-Acl -LiteralPath $Path -AclObject $acl
}

function Install-File([string]$Source, [string]$Destination) {
    if ([IO.File]::Exists($Destination)) {
        # A plain $null reaches .NET as "" (an invalid backup path); NullString passes a real null.
        [IO.File]::Replace($Source, $Destination, [NullString]::Value)
    } else {
        [IO.File]::Move($Source, $Destination)
    }
}

if (!$KeepConfig) {
    $tokenTemp = Join-Path $state ('.sync-token-' + [guid]::NewGuid())
    $configTemp = Join-Path $state ('.config-' + [guid]::NewGuid())
    $pointer = [IntPtr]::Zero
    try {
        $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secureToken)
        $token = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer).Trim()
        if ($token -notmatch '^[!-~]+$') { throw '同步访问密钥包含无效字符。' }
        # Protect the temporary file before writing any plaintext.
        [IO.File]::WriteAllBytes($tokenTemp, [byte[]]@())
        Set-PrivateAcl $tokenTemp
        [IO.File]::WriteAllText($tokenTemp, $token, $utf8)
        if ([IO.File]::Exists($tokenPath)) { Set-PrivateAcl $tokenPath }
        Install-File $tokenTemp $tokenPath
        [IO.File]::WriteAllText($configTemp, ($config | ConvertTo-Json -Depth 100), $utf8)
        Install-File $configTemp $configPath
    } finally {
        $token = $null
        if ($pointer -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer) }
        $secureToken.Dispose()
        foreach ($path in @($tokenTemp, $configTemp)) {
            if ([IO.File]::Exists($path)) { [IO.File]::Delete($path) }
        }
    }
}
$collector = Join-Path $install 'usage.30s.py'
if ($AutoUpdate) { $collector = Join-Path $install 'collector_update.py' }
$action = New-ScheduledTaskAction -Execute $windowless -Argument ('"{0}" --sync' -f $collector) -WorkingDirectory $install
$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(5) -RepetitionInterval (New-TimeSpan -Minutes 5)
$principal = New-ScheduledTaskPrincipal -UserId $identity.Name -LogonType Interactive
$settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -StartWhenAvailable `
    -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 4)
Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal `
    -Settings $settings -Force | Out-Null
Write-Host '已注册计划任务。正在进行首次同步…'

$start = New-Object System.Diagnostics.ProcessStartInfo
$start.FileName = $python
$start.Arguments = ('"{0}" --sync' -f $collector)
$start.UseShellExecute = $false
$start.RedirectStandardOutput = $true
$start.RedirectStandardError = $true
$start.StandardOutputEncoding = $utf8
$start.StandardErrorEncoding = $utf8
# Python writes pipes in the ANSI code page unless told otherwise, which garbles Chinese results.
$start.EnvironmentVariables['PYTHONIOENCODING'] = 'utf-8'
$process = [System.Diagnostics.Process]::Start($start)
try {
    $stdout = $process.StandardOutput.ReadToEndAsync()
    $stderr = $process.StandardError.ReadToEndAsync()
    if (!$process.WaitForExit(240000)) {
        $process.Kill()
        throw '首次同步超时，计划任务仍会继续重试。'
    }
    $result = ($stdout.Result + $stderr.Result).Trim()
    if ($result) { Write-Host $result }
    exit $process.ExitCode
} finally {
    $process.Dispose()
}
