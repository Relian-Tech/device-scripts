[CmdletBinding()]
param(
    [string]$DeploymentType,
    [string]$Action,
    [string]$PinVersion,
    [string]$ListUrl = '',
    [string]$UpdatesAtTime = '01:00:00',
    [string]$AvdUpdatesAtTime = '02:00:00',
    [string]$InstallerUrl = 'https://github.com/Romanitho/Winget-AutoUpdate/releases/download/v2.12.0/WAU.msi',
    [string]$InstallerSha256 = 'f5ab2303fdf82fbfcb2248cca4f96479fe17d74584a528b0f86b3dbe9f9e9718',
    [string]$CancelPath = ''
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$script:WauUpgradeCode = '{BDDEA607-F4AF-4229-8610-16E3B6455FDC}'
$script:WauRetryExitCode = 1618
function Format-WauVersion {
    param([version]$Version)
    $build = $Version.Build
    $revision = $Version.Revision
    if ($build -lt 0) { $build = 0 }
    if ($revision -lt 0) { $revision = 0 }
    return '{0}.{1}.{2}.{3}' -f $Version.Major, $Version.Minor, $build, $revision
}
function Convert-WauVersionText {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) {
        return $null
    }
    try {
        return [version](Format-WauVersion -Version ([version]($Text.Trim())))
    } catch {
        return 'invalid'
    }
}
function Test-WauListUrl {
    param([string]$Url)
    if ([string]::IsNullOrEmpty($Url)) {
        return $false
    }
    return $Url -cmatch '\Ahttps://relianpub\.blob\.core\.windows\.net/pub/wau/[a-z0-9][a-z0-9-]{0,31}/?\z'
}
function Test-WauTimeText {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) {
        return $false
    }
    return $Text -cmatch '\A([01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9]\z'
}
function Test-WauMultiSession {
    param([string]$EditionId)
    return $EditionId -ceq 'ServerRdsh'
}
function Get-WauMsiProperties {
    param(
        [bool]$MultiSession,
        [string]$ListUrl,
        [string]$UpdatesAtTime,
        [string]$AvdUpdatesAtTime
    )
    $atLogon = '0'
    $time = $UpdatesAtTime
    $delay = '02:00'
    if ($MultiSession) {
        $time = $AvdUpdatesAtTime
        $delay = '00:30'
    }
    $props = [ordered]@{}
    $props['DISABLEWAUAUTOUPDATE'] = '1'
    $props['USEWHITELIST'] = '1'
    $props['LISTPATH'] = $ListUrl
    $props['UPDATESINTERVAL'] = 'Daily'
    $props['UPDATESATTIME'] = $time
    $props['UPDATESATTIMEDELAY'] = $delay
    $props['UPDATESATLOGON'] = $atLogon
    $props['USERCONTEXT'] = '0'
    $props['NOTIFICATIONLEVEL'] = 'None'
    $props['DONOTRUNONMETERED'] = '1'
    $props['MAXLOGFILES'] = '7'
    $props['MAXLOGSIZE'] = '1048576'
    $props['RUN_WAU'] = 'NO'
    return $props
}
function Get-WauExpectedConfig {
    param($Properties)
    return [ordered]@{
        WAU_DisableAutoUpdate = $Properties['DISABLEWAUAUTOUPDATE']
        WAU_UseWhiteList      = $Properties['USEWHITELIST']
        WAU_ListPath          = $Properties['LISTPATH']
        WAU_UpdatesInterval   = $Properties['UPDATESINTERVAL']
        WAU_UpdatesAtTime     = $Properties['UPDATESATTIME']
        WAU_UpdatesTimeDelay  = $Properties['UPDATESATTIMEDELAY']
        WAU_UpdatesAtLogon    = $Properties['UPDATESATLOGON']
        WAU_UserContext       = $Properties['USERCONTEXT']
        WAU_NotificationLevel = $Properties['NOTIFICATIONLEVEL']
    }
}
function Test-WauConfigMatches {
    param(
        $Config,
        $Expected
    )
    if ($null -eq $Config) {
        return $false
    }
    foreach ($name in @($Expected.Keys)) {
        if (-not $Config.Contains($name) -or $null -eq $Config[$name]) {
            return $false
        }
        if (([string]$Config[$name]).Trim() -cne [string]$Expected[$name]) {
            return $false
        }
    }
    return $true
}
function New-WauPlan {
    param(
        $ExitCode = $null,
        [string]$RunInstaller = ''
    )
    return [pscustomobject]@{
        ExitCode     = $ExitCode
        RunInstaller = $RunInstaller
    }
}
function Get-WauPlan {
    param(
        [string]$Action,
        [string]$PinVersion,
        [string]$InstalledVersion,
        [bool]$ConfigMatches,
        [bool]$WingetPresent
    )
    $pin = Convert-WauVersionText -Text $PinVersion
    if ($pin -isnot [version]) {
        return New-WauPlan -ExitCode 1
    }
    if ($Action -eq 'Reinstall') {
        return New-WauPlan -ExitCode 1
    }
    if ($Action -eq 'Uninstall') {
        if ([string]::IsNullOrWhiteSpace($InstalledVersion)) {
            return New-WauPlan -ExitCode 0
        }
        return New-WauPlan -RunInstaller 'uninstall'
    }
    if (@('Install', 'Update', 'Repair') -notcontains $Action) {
        return New-WauPlan -ExitCode 1
    }
    $installed = Convert-WauVersionText -Text $InstalledVersion
    if ($null -ne $installed -and $installed -isnot [version]) {
        return New-WauPlan -ExitCode 1
    }
    if ($null -ne $installed) {
        $compared = $installed.CompareTo($pin)
        if ($compared -gt 0) {
            if ($ConfigMatches) {
                return New-WauPlan -ExitCode 0
            }
            return New-WauPlan -ExitCode 1
        }
        if ($compared -eq 0 -and $ConfigMatches -and $Action -ne 'Repair') {
            return New-WauPlan -ExitCode 0
        }
    }
    if (-not $WingetPresent) {
        return New-WauPlan -ExitCode $script:WauRetryExitCode
    }
    if ($null -ne $installed -and $installed.CompareTo($pin) -eq 0) {
        return New-WauPlan -RunInstaller 'reconfigure'
    }
    return New-WauPlan -RunInstaller 'install'
}
function Get-WauMsiArgumentList {
    param(
        [string]$Mode,
        [string]$InstallerPath,
        [string]$ProductCode,
        $Properties
    )
    if ($Mode -eq 'uninstall') {
        if ([string]::IsNullOrWhiteSpace($ProductCode)) {
            return $null
        }
        return @('/x', $ProductCode, '/qn', '/norestart')
    }
    if ([string]::IsNullOrWhiteSpace($InstallerPath) -or $null -eq $Properties) {
        return $null
    }
    $list = [System.Collections.Generic.List[string]]::new()
    $list.AddRange([string[]]@('/i', ('"{0}"' -f $InstallerPath), '/qn', '/norestart'))
    foreach ($name in @($Properties.Keys)) {
        $value = [string]$Properties[$name]
        if ($value -match '[\s"]') {
            return $null
        }
        $list.Add(('{0}={1}' -f $name, $value))
    }
    if ($Mode -eq 'reconfigure') {
        $list.Add('REINSTALL=ALL')
        $list.Add('REINSTALLMODE=vamus')
    } elseif ($Mode -ne 'install') {
        return $null
    }
    return $list.ToArray()
}
function Test-WauMsiSucceeded {
    param([int]$Code)
    return $Code -eq 0 -or $Code -eq 3010
}
$script:WauErrorLog = [System.Collections.Generic.List[string]]::new()
function Add-WauError {
    param([string]$Message)
    if ($null -eq $script:WauErrorLog) {
        $script:WauErrorLog = [System.Collections.Generic.List[string]]::new()
    }
    $script:WauErrorLog.Add($Message)
    if ($env:RELIAN_DEPLOY_TEST -ne '1') {
        [Console]::Error.WriteLine($Message)
    }
}
function Test-WauUrlHasUserInfo {
    param([string]$Url)
    try {
        $uri = [Uri]$Url
        if (-not $uri.IsAbsoluteUri) {
            return $false
        }
        return -not [string]::IsNullOrEmpty($uri.UserInfo)
    } catch {
        return $false
    }
}
function Test-WauCancelled {
    param([string]$CancelPath)
    if ($env:RELIAN_DEPLOY_CANCEL -eq '1') {
        return $true
    }
    if ([string]::IsNullOrWhiteSpace($CancelPath)) {
        return $false
    }
    return [bool](Test-Path -LiteralPath $CancelPath)
}
function Get-WauHttpStatus {
    param($Exception)
    $current = $Exception
    $guard = 0
    while ($null -ne $current -and $guard -lt 8) {
        $guard++
        $code = $null
        $names = @($current.PSObject.Properties.Name)
        if ($names -contains 'StatusCode' -and $null -ne $current.StatusCode) {
            try {
                $parsed = [int]$current.StatusCode
                if ($parsed -ge 100 -and $parsed -le 599) {
                    $code = $parsed
                }
            } catch {
                $code = $null
            }
        }
        if ($null -eq $code -and $names -contains 'Response' -and $null -ne $current.Response) {
            $response = $current.Response
            $responseNames = @($response.PSObject.Properties.Name)
            if ($responseNames -contains 'StatusCode' -and $null -ne $response.StatusCode) {
                try {
                    $parsed = [int]$response.StatusCode
                    if ($parsed -ge 100 -and $parsed -le 599) {
                        $code = $parsed
                    }
                } catch {
                    $code = $null
                }
            }
        }
        if ($null -ne $code) {
            return $code
        }
        $current = $current.InnerException
    }
    return $null
}
function Test-WauSocketIsTransient {
    param($Exception)
    if ($Exception -isnot [System.Net.Sockets.SocketException]) {
        return $false
    }
    $code = $Exception.SocketErrorCode
    $retry = @(
        [System.Net.Sockets.SocketError]::TimedOut,
        [System.Net.Sockets.SocketError]::ConnectionReset,
        [System.Net.Sockets.SocketError]::ConnectionAborted,
        [System.Net.Sockets.SocketError]::ConnectionRefused,
        [System.Net.Sockets.SocketError]::HostNotFound
    )
    return $retry -contains $code
}
function Test-WauTransientTransport {
    param($Exception)
    $webTransient = @(
        'Timeout', 'NameResolutionFailure', 'ProxyNameResolutionFailure', 'ConnectFailure',
        'ReceiveFailure', 'SendFailure', 'PipelineFailure', 'ConnectionClosed', 'KeepAliveFailure'
    )
    $requestTransient = @('NameResolutionError', 'ConnectionError', 'SecureConnectionError', 'ResponseEnded')
    $current = $Exception
    $guard = 0
    while ($null -ne $current -and $guard -lt 8) {
        $guard++
        if ($current -is [System.TimeoutException] -or (Test-WauSocketIsTransient -Exception $current)) {
            return $true
        }
        if ($current -is [System.Net.WebException] -and $webTransient -contains [string]$current.Status) {
            return $true
        }
        $names = @($current.PSObject.Properties.Name)
        if ($names -contains 'HttpRequestError' -and $null -ne $current.HttpRequestError -and $requestTransient -contains [string]$current.HttpRequestError) {
            return $true
        }
        $current = $current.InnerException
    }
    return $false
}
function Test-WauDownloadIsTransient {
    param($ErrorRecord)
    $exception = $null
    if ($ErrorRecord -is [System.Management.Automation.ErrorRecord]) {
        $exception = $ErrorRecord.Exception
    } elseif ($ErrorRecord -is [System.Exception]) {
        $exception = $ErrorRecord
    }
    if ($null -eq $exception) {
        return $false
    }
    $status = Get-WauHttpStatus -Exception $exception
    if ($null -ne $status) {
        return @(408, 429, 500, 502, 503, 504) -contains $status
    }
    return [bool](Test-WauTransientTransport -Exception $exception)
}
function Test-WauPinHash {
    param([string]$Sha256)
    $text = $Sha256.Trim()
    if ($text -cnotmatch '^[0-9a-f]{64}$') {
        return $false
    }
    if ($text -cnotmatch '^(.)\1{63}$') {
        return $true
    }
    return $false
}
function Save-WauPayload {
    param(
        [string]$Url,
        [string]$Destination,
        [string]$Sha256,
        [string]$Label,
        [string]$CancelPath
    )
    if (Test-WauUrlHasUserInfo -Url $Url) {
        Add-WauError -Message "refusing a URL that contains userinfo for $Label"
        return 1
    }
    if (-not (Test-WauPinHash -Sha256 $Sha256)) {
        Add-WauError -Message "invalid hash for $Label"
        return 1
    }
    $expected = $Sha256.Trim()
    $delays = @(5, 20)
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        if (Test-WauCancelled -CancelPath $CancelPath) {
            return 130
        }
        $thrown = $null
        try {
            [void](& $script:DownloadFile -Url $Url -Destination $Destination)
        } catch {
            $thrown = $_
        }
        $exists = Test-Path -LiteralPath $Destination
        if ($null -eq $thrown -and $exists) {
            $actual = (Get-FileHash -Algorithm SHA256 -LiteralPath $Destination).Hash.ToLowerInvariant()
            if (-not $actual.Equals($expected, [System.StringComparison]::Ordinal)) {
                Remove-Item -LiteralPath $Destination -Force -ErrorAction SilentlyContinue
                Add-WauError -Message "hash mismatch for $Label"
                return 1
            }
            return 0
        }
        if ($exists) {
            Remove-Item -LiteralPath $Destination -Force -ErrorAction SilentlyContinue
        }
        $status = $null
        $transient = $false
        if ($null -ne $thrown) {
            $status = Get-WauHttpStatus -Exception $thrown.Exception
            $transient = [bool](Test-WauDownloadIsTransient -ErrorRecord $thrown)
        }
        if (-not $transient -or $attempt -eq 3) {
            if ($null -ne $status) {
                Add-WauError -Message "download failed with HTTP $status for $Label"
            } elseif ($null -eq $thrown) {
                Add-WauError -Message "download wrote no file for $Label"
            } else {
                Add-WauError -Message "download failed for $Label"
            }
            return 1
        }
        [void](& $script:RetryDelay -Seconds $delays[$attempt - 1])
    }
    Add-WauError -Message "download failed for $Label"
    return 1
}
function Read-WauRegistryValues {
    param([string]$SubKey)
    $values = @{}
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Registry64)
    try {
        $key = $base.OpenSubKey($SubKey)
        if ($null -eq $key) {
            return $null
        }
        try {
            foreach ($name in $key.GetValueNames()) {
                $values[$name] = $key.GetValue($name)
            }
        } finally {
            $key.Dispose()
        }
    } finally {
        $base.Dispose()
    }
    return $values
}
function Merge-WauConfig {
    param(
        $Installed,
        $Policy
    )
    if ($null -eq $Installed) {
        return $null
    }
    $merged = @{}
    foreach ($name in @($Installed.Keys)) {
        $merged[$name] = $Installed[$name]
    }
    if ($null -ne $Policy) {
        foreach ($name in @($Policy.Keys)) {
            $merged[$name] = $Policy[$name]
        }
    }
    return $merged
}
$script:DownloadFile = {
    param($Url, $Destination)
    $parent = Split-Path -Parent $Destination
    if (-not [string]::IsNullOrWhiteSpace($parent) -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $tlsNow = [int][Net.ServicePointManager]::SecurityProtocol; if ($tlsNow -ne 0 -and ($tlsNow -band 15360) -eq 0) { [Net.ServicePointManager]::SecurityProtocol = $tlsNow -bor 3072 }
    Invoke-WebRequest -Uri $Url -OutFile $Destination -UseBasicParsing
}
$script:RetryDelay = {
    param($Seconds)
    Start-Sleep -Seconds ([int]$Seconds)
}
$script:GetWauConfig = {
    $installed = Read-WauRegistryValues -SubKey 'SOFTWARE\Romanitho\Winget-AutoUpdate'
    $policy = Read-WauRegistryValues -SubKey 'SOFTWARE\Policies\Romanitho\Winget-AutoUpdate'
    return Merge-WauConfig -Installed $installed -Policy $policy
}
$script:GetEditionId = {
    $values = Read-WauRegistryValues -SubKey 'SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    if ($null -eq $values -or -not $values.ContainsKey('EditionID')) {
        return ''
    }
    return [string]$values['EditionID']
}
$script:TestWingetPresent = {
    $programFiles = $env:ProgramW6432
    if ([string]::IsNullOrWhiteSpace($programFiles)) {
        $programFiles = $env:ProgramFiles
    }
    $pattern = Join-Path $programFiles 'WindowsApps\Microsoft.DesktopAppInstaller_*_8wekyb3d8bbwe\winget.exe'
    return [bool](@(Get-Item -Path $pattern -ErrorAction SilentlyContinue).Count -gt 0)
}
$script:GetWauProductCodes = {
    $installer = New-Object -ComObject WindowsInstaller.Installer
    return @($installer.RelatedProducts($script:WauUpgradeCode))
}
$script:ProtectDirectory = {
    param($Path)
    $icacls = 'icacls.exe'
    if (-not [string]::IsNullOrWhiteSpace($env:SystemRoot)) {
        $icacls = Join-Path $env:SystemRoot 'System32\icacls.exe'
    }
    & $icacls $Path '/inheritance:r' '/grant:r' '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
    return $LASTEXITCODE
}
$script:InvokeMsiExec = {
    param($ArgumentList, $WorkingDirectory)
    $exe = 'msiexec.exe'
    if (-not [string]::IsNullOrWhiteSpace($env:SystemRoot)) {
        $exe = Join-Path $env:SystemRoot 'System32\msiexec.exe'
    }
    $process = Start-Process -FilePath $exe -ArgumentList $ArgumentList -WorkingDirectory $WorkingDirectory -Wait -PassThru -WindowStyle Hidden
    if ($null -eq $process) {
        return 1
    }
    return [int]$process.ExitCode
}
function Get-WauLinkAttributes {
    param([string]$Path)
    try {
        return [System.IO.File]::GetAttributes($Path)
    } catch [System.IO.FileNotFoundException], [System.IO.DirectoryNotFoundException] {
        return $null
    }
}
$script:SetImeLogLink = {
    param($InstallLocation)
    $programData = $env:ProgramData
    if ([string]::IsNullOrWhiteSpace($programData)) {
        return 'skipped'
    }
    $imeLogs = Join-Path $programData 'Microsoft\IntuneManagementExtension\Logs'
    if (-not (Test-Path -LiteralPath $imeLogs)) {
        return 'skipped'
    }
    $link = Join-Path $imeLogs 'WAU-updates.log'
    $target = Join-Path $InstallLocation 'logs\updates.log'
    $existing = Get-WauLinkAttributes -Path $link
    if ($null -ne $existing) {
        if (-not ($existing -band [System.IO.FileAttributes]::ReparsePoint)) {
            return 'skipped'
        }
        [System.IO.File]::Delete($link)
    }
    $cmd = 'cmd.exe'
    if (-not [string]::IsNullOrWhiteSpace($env:SystemRoot)) {
        $cmd = Join-Path $env:SystemRoot 'System32\cmd.exe'
    }
    & $cmd /d /c mklink $link $target | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "mklink exited $LASTEXITCODE"
    }
    return 'linked'
}
$script:WauModsText = @'
param([datetime]$Now = (Get-Date))

function Out-RelianAbort([string]$Message) {
    @{ Action = 'Abort'; Message = "Relian: $Message"; LogLevel = 'Yellow' } | ConvertTo-Json -Compress
}

if ($Now.Hour -ge 5) {
    Out-RelianAbort "outside 00:00-05:00 ($($Now.ToString('HH:mm'))), waits for the next night"
    exit 0
}

$procs = @(Get-Process)
$locked = @($procs | Where-Object { $_.ProcessName -eq 'LogonUI' } | ForEach-Object { $_.SessionId })
foreach ($desktop in @($procs | Where-Object { $_.ProcessName -eq 'explorer' })) {
    if ($locked -notcontains $desktop.SessionId) {
        Out-RelianAbort "session $($desktop.SessionId) is signed in and not locked, waits for the next night"
        exit 0
    }
}

$Processes = @{
    '7zip.7zip'                    = @('7zFM', '7zG', '7z')
    'Notepad++.Notepad++'          = @('notepad++')
    'VideoLAN.VLC'                 = @('vlc')
    'Zoom.Zoom'                    = @('Zoom')
    'Mozilla.Firefox'              = @('firefox')
    'Mozilla.Firefox.en-CA'        = @('firefox')
    'PuTTY.PuTTY'                  = @('putty', 'pageant', 'puttygen', 'psftp', 'pscp', 'plink')
    'WinSCP.WinSCP'                = @('WinSCP')
}

$list = Join-Path (Split-Path -Parent $PSScriptRoot) 'included_apps.txt'
if (-not (Test-Path -LiteralPath $list)) {
    Out-RelianAbort 'no included_apps.txt'
    exit 0
}
$ids = @(Get-Content -LiteralPath $list | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') })
foreach ($id in $ids) {
    if ($id -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9.+_-]{0,99}\z') {
        Out-RelianAbort 'a list line is not a winget id'
        exit 0
    }
}
$SignInScreen = "'csrss', 'winlogon', 'LogonUI', 'dwm', 'fontdrvhost', 'LockApp'"
foreach ($id in $ids) {
    if ($Processes.ContainsKey($id)) {
        $quoted = (@($Processes[$id]) | ForEach-Object { "'$_'" }) -join ', '
        $test = "@(Get-Process | Where-Object { @($quoted) -contains `$_.ProcessName }).Count -gt 0"
    } else {
        $test = "@(Get-Process | Where-Object { `$_.SessionId -ne 0 -and @($SignInScreen) -notcontains `$_.ProcessName }).Count -gt 0"
    }
    $body = "if ($test) { `$false } else { `$true }"
    try {
        Set-Content -LiteralPath (Join-Path $PSScriptRoot "$id-preinstall.ps1") -Value $body -Encoding ascii -ErrorAction Stop
    } catch {
        Out-RelianAbort "could not write the check for $id, waits for the next night"
        exit 0
    }
}
'@
$script:SetWauMods = {
    param($InstallLocation)
    $dir = Join-Path $InstallLocation 'mods'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $dir '_WAU-mods.ps1'), $script:WauModsText.Replace("`r`n", "`n"), (New-Object System.Text.UTF8Encoding($false)))
}
$script:RemoveImeLogLink = {
    $programData = $env:ProgramData
    if ([string]::IsNullOrWhiteSpace($programData)) {
        return
    }
    $link = Join-Path $programData 'Microsoft\IntuneManagementExtension\Logs\WAU-updates.log'
    $existing = Get-WauLinkAttributes -Path $link
    if ($null -ne $existing -and ($existing -band [System.IO.FileAttributes]::ReparsePoint)) {
        [System.IO.File]::Delete($link)
    }
}
function Get-WauInstalledVersion {
    param($Config)
    if ($null -eq $Config -or -not $Config.ContainsKey('ProductVersion') -or $null -eq $Config['ProductVersion']) {
        return ''
    }
    return ([string]$Config['ProductVersion']).Trim()
}
function Invoke-WauAction {
    param(
        [string]$DeploymentType,
        [string]$Action,
        [string]$PinVersion,
        [string]$ListUrl,
        [string]$UpdatesAtTime,
        [string]$AvdUpdatesAtTime,
        [string]$InstallerUrl,
        [string]$InstallerSha256,
        [string]$CancelPath
    )
    if ([string]::IsNullOrWhiteSpace($InstallerSha256)) {
        return 0
    }
    if (-not (Test-WauPinHash -Sha256 $InstallerSha256)) {
        Add-WauError -Message 'invalid hash for installer'
        return 1
    }
    if ($Action -ne 'Uninstall') {
        if (Test-WauUrlHasUserInfo -Url $InstallerUrl) {
            Add-WauError -Message 'refusing a URL that contains userinfo for installer'
            return 1
        }
        if (Test-WauUrlHasUserInfo -Url $ListUrl) {
            Add-WauError -Message 'refusing a URL that contains userinfo for the list'
            return 1
        }
        if (-not (Test-WauListUrl -Url $ListUrl)) {
            Add-WauError -Message 'ListUrl must be a ring folder under https://relianpub.blob.core.windows.net/pub/wau/'
            return 1
        }
        if (-not (Test-WauTimeText -Text $UpdatesAtTime) -or -not (Test-WauTimeText -Text $AvdUpdatesAtTime)) {
            Add-WauError -Message 'update times must be HH:mm:ss'
            return 1
        }
    }
    $config = $null
    try {
        $config = & $script:GetWauConfig
    } catch {
        Add-WauError -Message 'could not read the WAU config'
        return 1
    }
    $installed = Get-WauInstalledVersion -Config $config
    $properties = $null
    $expected = $null
    $configMatches = $false
    $wingetPresent = $false
    if ($Action -ne 'Uninstall') {
        $edition = ''
        try {
            $edition = [string](& $script:GetEditionId)
        } catch {
            Add-WauError -Message 'could not read the Windows edition'
            return 1
        }
        $properties = Get-WauMsiProperties -MultiSession (Test-WauMultiSession -EditionId $edition) -ListUrl $ListUrl -UpdatesAtTime $UpdatesAtTime -AvdUpdatesAtTime $AvdUpdatesAtTime
        $expected = Get-WauExpectedConfig -Properties $properties
        $configMatches = [bool](Test-WauConfigMatches -Config $config -Expected $expected)
        try {
            $wingetPresent = [bool](& $script:TestWingetPresent)
        } catch {
            $wingetPresent = $false
        }
    }
    $plan = Get-WauPlan -Action $Action -PinVersion $PinVersion -InstalledVersion $installed -ConfigMatches $configMatches -WingetPresent $wingetPresent
    if ($null -ne $plan.ExitCode) {
        if ([int]$plan.ExitCode -eq 0 -and $Action -ne 'Uninstall' -and $installed -ne '') {
            try {
                & $script:SetWauMods -InstallLocation ([string]$config['InstallLocation'])
            } catch {
                Add-WauError -Message 'could not write the WAU mods'
                return 1
            }
        }
        if ([int]$plan.ExitCode -eq $script:WauRetryExitCode) {
            Add-WauError -Message 'winget is not installed yet; retry after the winget package'
        } elseif ([int]$plan.ExitCode -ne 0) {
            Add-WauError -Message 'no plan for this action and installed version'
        }
        return [int]$plan.ExitCode
    }
    if (Test-WauCancelled -CancelPath $CancelPath) {
        return 130
    }
    if ($plan.RunInstaller -eq 'uninstall') {
        $codes = @()
        try {
            $codes = @(& $script:GetWauProductCodes | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
        } catch {
            $codes = @()
        }
        if ($codes.Count -eq 0) {
            Add-WauError -Message 'missing product code for uninstall'
            return 1
        }
        foreach ($code in $codes) {
            $argumentList = Get-WauMsiArgumentList -Mode 'uninstall' -ProductCode ([string]$code)
            $result = & $script:InvokeMsiExec -ArgumentList $argumentList -WorkingDirectory ([System.IO.Path]::GetTempPath())
            if ($null -eq $result -or -not (Test-WauMsiSucceeded -Code ([int]$result))) {
                Add-WauError -Message 'uninstall failed'
                return 1
            }
        }
        try {
            & $script:RemoveImeLogLink
        } catch {
            Add-WauError -Message 'could not remove the IME log link'
        }
        return 0
    }
    $cache = Join-Path ([System.IO.Path]::GetTempPath()) ('relian-wau-' + [guid]::NewGuid().ToString('n'))
    try {
        New-Item -ItemType Directory -Path $cache -Force | Out-Null
        $protected = & $script:ProtectDirectory -Path $cache
        if ([int]$protected -ne 0) {
            Add-WauError -Message 'could not restrict the installer cache'
            return 1
        }
        $installerPath = Join-Path $cache 'WAU.msi'
        $downloaded = [int](Save-WauPayload -Url $InstallerUrl -Destination $installerPath -Sha256 $InstallerSha256 -Label 'installer' -CancelPath $CancelPath)
        if ($downloaded -ne 0) {
            return $downloaded
        }
        if (Test-WauCancelled -CancelPath $CancelPath) {
            return 130
        }
        $argumentList = Get-WauMsiArgumentList -Mode $plan.RunInstaller -InstallerPath $installerPath -Properties $properties
        if ($null -eq $argumentList) {
            Add-WauError -Message 'could not build the installer command line'
            return 1
        }
        $result = & $script:InvokeMsiExec -ArgumentList $argumentList -WorkingDirectory $cache
        if ($null -eq $result -or -not (Test-WauMsiSucceeded -Code ([int]$result))) {
            Add-WauError -Message "installer failed with exit code $result"
            return 1
        }
        $after = $null
        try {
            $after = & $script:GetWauConfig
        } catch {
            $after = $null
        }
        $afterVersion = Convert-WauVersionText -Text (Get-WauInstalledVersion -Config $after)
        $pin = Convert-WauVersionText -Text $PinVersion
        if ($afterVersion -isnot [version] -or $afterVersion.CompareTo($pin) -lt 0) {
            Add-WauError -Message 'installer succeeded but WAU is not at the pin'
            return 1
        }
        if (-not (Test-WauConfigMatches -Config $after -Expected $expected)) {
            Add-WauError -Message 'installer succeeded but the WAU config does not match (check WAU policies)'
            return 1
        }
        $location = ''
        if ($after.ContainsKey('InstallLocation')) {
            $location = [string]$after['InstallLocation']
        }
        try {
            if ([string]::IsNullOrWhiteSpace($location)) { throw 'no install location' }
            & $script:SetWauMods -InstallLocation $location
        } catch {
            Add-WauError -Message 'could not write the WAU mods'
            return 1
        }
        try {
            if (-not [string]::IsNullOrWhiteSpace($location)) {
                [void](& $script:SetImeLogLink -InstallLocation $location)
            }
        } catch {
            Add-WauError -Message 'could not link the WAU log into the IME log folder'
        }
        return 0
    } finally {
        try {
            if (Test-Path -LiteralPath $cache) {
                Remove-Item -LiteralPath $cache -Recurse -Force -ErrorAction Stop
            }
        } catch {
            Add-WauError -Message 'could not remove the installer cache'
        }
    }
}
if ($env:RELIAN_DEPLOY_TEST -eq '1' -and $MyInvocation.InvocationName -eq '.') {
    return
}
if ($PSBoundParameters.ContainsKey('InstallerSha256') -and [string]::IsNullOrWhiteSpace($InstallerSha256)) {
    exit 0
}
foreach ($name in @('DeploymentType', 'Action', 'PinVersion')) {
    if (-not $PSBoundParameters.ContainsKey($name)) {
        [Console]::Error.WriteLine("missing parameter $name")
        exit 1
    }
}
try {
    $wauExit = [int](Invoke-WauAction -DeploymentType $DeploymentType -Action $Action -PinVersion $PinVersion -ListUrl $ListUrl -UpdatesAtTime $UpdatesAtTime -AvdUpdatesAtTime $AvdUpdatesAtTime -InstallerUrl $InstallerUrl -InstallerSha256 $InstallerSha256 -CancelPath $CancelPath)
    exit $wauExit
} catch {
    $detail = [string]$_.Exception.Message
    if ($detail -match '://') {
        $detail = 'WAU package failed'
    }
    [Console]::Error.WriteLine($detail)
    exit 1
}
