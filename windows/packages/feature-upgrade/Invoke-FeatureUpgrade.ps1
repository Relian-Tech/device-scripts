[CmdletBinding()]
param(
    [string]$DeploymentType,
    [string]$Action,
    [string]$PinVersion,
    [string]$IsoUrl = '',
    [string]$IsoSha256 = '',
    [string]$BypassHardwareCheck = '',
    [string]$Worker = ''
)
$ProgressPreference = 'SilentlyContinue'
$FupMutexName = 'Global\RelianFeatureUpgrade'
$FupTaskName = 'Relian Feature Upgrade'
$FupMarginBytes = 20GB
$FupUnknownIsoBytes = 8GB
$FupDownloadMinutes = 180
$FupSetupHours = 6
$FupStartGraceMinutes = 15
$FupDir = [IO.Path]::Combine("$env:ProgramData", 'Relian', 'FeatureUpgrade')
function Write-Status {
    param([string]$Message, [string]$Level = 'INFO')
    Write-Host "[$Level] $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') - $Message"
}
function Get-FupArgs {
    param([string]$IsoUrl, [string]$IsoSha256, [string]$BypassHardwareCheck, [switch]$WorkerMode)
    if ($IsoSha256 -notmatch '\A[0-9A-Fa-f]{64}\z') { throw 'IsoSha256 must be 64 hex characters.' }
    $bypass = switch ($BypassHardwareCheck) {
        '' { $false } 'false' { $false } 'true' { $true }
        default { throw 'BypassHardwareCheck must be true or false.' }
    }
    if (-not $WorkerMode) {
        $uri = $null
        if (-not [Uri]::TryCreate($IsoUrl, [UriKind]::Absolute, [ref]$uri) -or $uri.Scheme -ne 'https' -or
            $uri.UserInfo -or $IsoUrl -match '[\s"]') {
            throw 'IsoUrl must be an https URL with no userinfo.'
        }
    }
    return @{ IsoUrl = $IsoUrl; IsoSha256 = $IsoSha256.ToUpperInvariant(); Bypass = $bypass }
}
function Get-FupMode {
    param([string]$Action)
    if (@('Install', 'Update', 'Repair', 'Reinstall', 'Uninstall') -notcontains $Action) {
        throw 'Action must be Install, Update, Repair, Reinstall, or Uninstall.'
    }
    if ($Action -eq 'Uninstall') { return 'none' }
    return 'run'
}
function Get-FupSetupArgs {
    param([string]$LogDir, [bool]$Bypass)
    $a = @('/auto', 'upgrade', '/quiet', '/noreboot', '/eula', 'accept', '/dynamicupdate', 'disable', '/copylogs', "`"$LogDir`"")
    if ($Bypass) { $a += @('/product', 'server') }
    return $a
}
function Get-FupSetupStatus {
    param([long]$ExitCode)
    if (@(0, 3010, 1641) -contains $ExitCode) { return 'staged' }
    return 'failed'
}
function Format-FupHex {
    param([long]$ExitCode)
    return ('0x{0:X8}' -f ([long]$ExitCode -band 0xFFFFFFFFL))
}
function ConvertTo-FupBuild {
    param([string]$Version)
    if ("$Version" -match '^\s*\d+\.\d+\.(\d+)') { return [int]$Matches[1] }
    return $null
}
function ConvertTo-FupUtc {
    param([string]$Text)
    return [datetime]::Parse($Text, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AdjustToUniversal -bor [Globalization.DateTimeStyles]::AssumeUniversal)
}
function Get-FupStateVerdict {
    param($State, [int]$CurrentBuild, [datetime]$LastBoot, [datetime]$Now)
    if (-not $State -or -not $State.status) { return 'none' }
    switch ("$($State.status)") {
        'started' {
            if (($Now - (ConvertTo-FupUtc $State.time)).TotalMinutes -le $FupStartGraceMinutes) { return 'starting' }
            return 'interrupted'
        }
        'running' { return 'interrupted' }
        'staged' {
            if ($State.isoBuild -and $CurrentBuild -ge [int]$State.isoBuild) { return 'finished' }
            if ($LastBoot -gt (ConvertTo-FupUtc $State.time)) { return 'rolledBack' }
            return 'staged'
        }
        'failed' { return 'failed' }
    }
    return 'none'
}
function Read-FupState {
    $p = Join-Path $FupDir 'state.json'
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    try { return ([IO.File]::ReadAllText($p) | ConvertFrom-Json) }
    catch {
        Write-Status "state.json unreadable ($($_.Exception.Message)); removed, starting a new attempt" 'WARN'
        [IO.File]::Delete($p)
        return $null
    }
}
function Write-FupState {
    param($State)
    $p = Join-Path $FupDir 'state.json'
    if ($null -eq $State) { [IO.File]::Delete($p); return }
    $tmp = "$p.tmp"
    [IO.File]::Delete($tmp)
    [IO.File]::WriteAllText($tmp, ($State | ConvertTo-Json -Compress))
    try { Set-FupItemAcl $tmp } catch { Write-Status "state.json ACL not set: $($_.Exception.Message)" 'WARN' }
    [IO.File]::Delete($p)
    [IO.File]::Move($tmp, $p)
}
function Get-FupOsBuild {
    return [int](Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -Name CurrentBuild).CurrentBuild
}
function Get-FupLastBoot {
    return (Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).LastBootUpTime.ToUniversalTime()
}
function Get-FupFreeBytes {
    return [long](Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$env:SystemDrive'").FreeSpace
}
function Test-FupRebootPending {
    foreach ($k in @(
            'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending',
            'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired')) {
        if (Test-Path -LiteralPath $k) { return $true }
    }
    return $false
}
function Invoke-FupIcacls {
    $out = & icacls.exe @args 2>&1
    if ($LASTEXITCODE -ne 0) { throw "icacls $($args -join ' ') exited $LASTEXITCODE`: $("$out".Trim())" }
}
function Get-FupAceCount {
    param([string]$Path)
    try { return @((Get-Acl -LiteralPath $Path -ErrorAction Stop).Access).Count } catch { return 0 }
}
function Set-FupItemAcl {
    param([string]$Path)
    $flags = if (Test-Path -LiteralPath $Path -PathType Container) { '(OI)(CI)F' } else { 'F' }
    Invoke-FupIcacls $Path /grant:r "*S-1-5-18:$flags" "*S-1-5-32-544:$flags" /C /Q
    Invoke-FupIcacls $Path /inheritance:r /C /Q
}
function Set-FupTreeAcl {
    param([string]$Path)
    Invoke-FupIcacls $Path /setowner '*S-1-5-32-544' /C /Q
    Set-FupItemAcl $Path
    if ((Get-FupAceCount $Path) -eq 0) { throw "$Path has no ACE after icacls" }
    if (Test-Path -LiteralPath $Path -PathType Container) {
        foreach ($c in @(Get-ChildItem -LiteralPath $Path -Force -ErrorAction Stop)) { Set-FupTreeAcl $c.FullName }
    }
}
function Initialize-FupDir {
    $null = New-Item -ItemType Directory -Path $FupDir -Force
    Set-FupTreeAcl $FupDir
    $null = New-Item -ItemType Directory -Path (Join-Path $FupDir 'logs') -Force
}
function Get-FupFileHash {
    param([string]$Path)
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256 -ErrorAction Stop).Hash.ToUpperInvariant()
}
function Get-FupRemoteSize {
    param([string]$Url)
    try {
        $req = [Net.HttpWebRequest]::Create($Url); $req.Method = 'HEAD'; $req.Timeout = 60000
        $resp = $req.GetResponse()
        try { return [long]$resp.ContentLength } finally { $resp.Close() }
    } catch { return -1 }
}
function Read-FupStream {
    param($Stream, [byte[]]$Buffer)
    try { return $Stream.Read($Buffer, 0, $Buffer.Length) }
    catch { throw [Net.WebException]::new("download stream failed: $($_.Exception.Message)", $_.Exception, [Net.WebExceptionStatus]::ReceiveFailure, $null) }
}
function Save-FupDownload {
    param([string]$Url, [string]$Part, [int]$Minutes)
    $deadline = (Get-Date).AddMinutes($Minutes)
    $have = 0L
    if (Test-Path -LiteralPath $Part) { $have = (Get-Item -LiteralPath $Part).Length }
    $req = [Net.HttpWebRequest]::Create($Url)
    $req.Timeout = 60000; $req.ReadWriteTimeout = 120000
    if ($have -gt 0) { $req.AddRange($have) }
    try { $resp = $req.GetResponse() }
    catch [Net.WebException] {
        if ($_.Exception.Response -and [int]$_.Exception.Response.StatusCode -eq 416) {
            Remove-Item -LiteralPath $Part -Force
            throw 'server rejected the resume range; partial file deleted, run again'
        }
        throw
    }
    try {
        if ($resp.ResponseUri.Scheme -ne 'https') { throw 'download redirected away from https' }
        $mode = [IO.FileMode]::Append
        if ([int]$resp.StatusCode -ne 206) { $mode = [IO.FileMode]::Create; $have = 0L }
        $in = $resp.GetResponseStream()
        $out = [IO.File]::Open($Part, $mode, [IO.FileAccess]::Write)
        try {
            $buf = New-Object byte[] (1MB)
            $lastLog = Get-Date
            while (($n = Read-FupStream $in $buf) -gt 0) {
                $out.Write($buf, 0, $n); $have += $n
                if ((Get-Date) -gt $deadline) { throw "download stopped after $Minutes minutes at $([math]::Round($have / 1GB, 2)) GB; run again to resume" }
                if (((Get-Date) - $lastLog).TotalMinutes -ge 5) { Write-Status "Downloaded $([math]::Round($have / 1GB, 2)) GB"; $lastLog = Get-Date }
            }
        } finally { $out.Close(); $in.Close() }
    } finally { $resp.Close() }
}
function Test-FupTransient {
    param($Exception)
    for ($e = $Exception; $e; $e = $e.InnerException) {
        if ($e -is [Net.WebException]) {
            if ($e.Response) { return (@(408, 429, 500, 502, 503, 504) -contains [int]$e.Response.StatusCode) }
            return (@('Timeout', 'ConnectFailure', 'NameResolutionFailure', 'ConnectionClosed', 'ReceiveFailure', 'KeepAliveFailure', 'SendFailure') -contains "$($e.Status)")
        }
        if ($e -is [TimeoutException]) { return $true }
    }
    return $false
}
function Invoke-FupDownload {
    param([string]$Url, [string]$Part)
    for ($i = 1; ; $i++) {
        try { Save-FupDownload -Url $Url -Part $Part -Minutes $FupDownloadMinutes; return }
        catch {
            if ($i -ge 3 -or -not (Test-FupTransient $_.Exception)) { throw }
            Write-Status "Download attempt $i failed ($($_.Exception.Message)); resuming" 'WARN'
            Start-Sleep -Seconds (5 * $i)
        }
    }
}
function Get-FupIso {
    param([string]$Url, [string]$Sha256)
    $iso = Join-Path $FupDir "$Sha256.iso"
    $part = "$iso.part"
    Get-ChildItem -LiteralPath $FupDir -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '\.iso(\.part)?$' -and $_.Name -notlike "$Sha256.iso*" } |
        Remove-Item -Force -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $iso) {
        if ((Get-FupFileHash $iso) -eq $Sha256) { Write-Status 'Reusing the downloaded ISO (hash matches)'; return $iso }
        Remove-Item -LiteralPath $iso -Force
        throw 'existing ISO hash mismatch; file deleted. Run again to download it.'
    }
    Write-Status 'Downloading the ISO'
    Invoke-FupDownload -Url $Url -Part $part
    $got = Get-FupFileHash $part
    if ($got -ne $Sha256) {
        Remove-Item -LiteralPath $part -Force
        throw "ISO hash mismatch: expected $Sha256, got $got. File deleted."
    }
    Move-Item -LiteralPath $part -Destination $iso -Force
    return $iso
}
function Mount-FupIso {
    param([string]$Path)
    $img = Mount-DiskImage -ImagePath $Path -StorageType ISO -PassThru -ErrorAction Stop
    $letter = ($img | Get-Volume).DriveLetter
    if (-not $letter) { throw 'mounted ISO has no drive letter' }
    return "${letter}:\"
}
function Dismount-FupIso {
    param([string]$Path)
    try { $null = Dismount-DiskImage -ImagePath $Path -ErrorAction Stop } catch { Write-Status "Dismount failed: $_" 'WARN' }
}
function Get-FupIsoVersion {
    param([string]$Root)
    foreach ($name in @('install.wim', 'install.esd')) {
        $f = Join-Path $Root "sources\$name"
        if (Test-Path -LiteralPath $f) {
            try {
                $img = Get-WindowsImage -ImagePath $f -Index 1 -ErrorAction Stop
                if ($img.Version) { return "$($img.Version)" }
            } catch { }
        }
    }
    $setup = Join-Path $Root 'setup.exe'
    if (Test-Path -LiteralPath $setup) { return "$((Get-Item -LiteralPath $setup).VersionInfo.ProductVersion)" }
    return $null
}
function Read-FupIsoVersion {
    param([string]$Iso)
    try {
        $root = Mount-FupIso $Iso
        return (Get-FupIsoVersion $root)
    } finally { Dismount-FupIso $Iso }
}
function Invoke-FupSetup {
    param([string]$Iso, [bool]$Bypass)
    try {
        $root = Mount-FupIso $Iso
        $setupArgs = Get-FupSetupArgs -LogDir (Join-Path $FupDir 'logs') -Bypass $Bypass
        Write-Status "setup.exe $($setupArgs -join ' ')"
        $p = Start-Process -FilePath (Join-Path $root 'setup.exe') -ArgumentList $setupArgs -PassThru -WindowStyle Hidden
        $null = $p.Handle
        if (-not $p.WaitForExit($FupSetupHours * 3600 * 1000)) {
            Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
            Get-Process SetupHost -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
            throw "setup still running after $FupSetupHours hours; stopped"
        }
        return [long]$p.ExitCode
    } finally { Dismount-FupIso $Iso }
}
function Get-FupSetupErr {
    $f = Join-Path $env:SystemDrive '$WINDOWS.~BT\Sources\Panther\setuperr.log'
    if (-not (Test-Path -LiteralPath $f)) { return $null }
    return @(Get-Content -LiteralPath $f -Tail 5 | ForEach-Object { $t = "$_".Trim(); if ($t.Length -gt 160) { $t.Substring(0, 160) } else { $t } })
}
function Start-FupWorker {
    param([string]$Sha256, [bool]$Bypass)
    $copy = Join-Path $FupDir 'worker.ps1'
    Copy-Item -LiteralPath $PSCommandPath -Destination $copy -Force
    $arg = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$copy`" -Action Install -IsoSha256 $Sha256 -BypassHardwareCheck $(if ($Bypass) { 'true' } else { 'false' }) -Worker true"
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $taskAction = New-ScheduledTaskAction -Execute $ps -Argument $arg
    $principal = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Hours ($FupSetupHours + 1)) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    $null = Register-ScheduledTask -TaskName $FupTaskName -Action $taskAction -Principal $principal -Settings $settings -Force
    Start-ScheduledTask -TaskName $FupTaskName
}
function Out-FupResult {
    param([System.Collections.Specialized.OrderedDictionary]$Result)
    $Result['timestamp'] = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    $json = $Result | ConvertTo-Json -Depth 4 -Compress
    $script:FupJson = $json
    if (@('failed', 'rolledBack', 'interrupted') -contains $Result['status']) { return 1 }
    return 0
}
function New-FupResult {
    param([string]$Status, [string]$Message)
    return [ordered]@{ status = $Status; message = $Message }
}
function Invoke-FupMain {
    param($A)
    $mutex = New-Object Threading.Mutex($false, $FupMutexName)
    $held = $false
    try {
        try { $held = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $held = $true }
        if (-not $held) { return (Out-FupResult (New-FupResult 'busy' 'another run or the upgrade worker holds the lock')) }
        Initialize-FupDir
        $build = Get-FupOsBuild
        $lastBoot = Get-FupLastBoot
        $state = Read-FupState
        try { $verdict = Get-FupStateVerdict -State $state -CurrentBuild $build -LastBoot $lastBoot -Now (Get-Date).ToUniversalTime() }
        catch {
            Write-Status "state.json unusable ($($_.Exception.Message)); removed, starting a new attempt" 'WARN'
            Write-FupState $null
            $state = $null; $verdict = 'none'
        }
        $r = $null
        switch ($verdict) {
            'starting' { $r = New-FupResult 'starting' 'upgrade worker was started and has not taken the lock yet' }
            'staged' { $r = New-FupResult 'staged' 'upgrade staged; it finishes at the next reboot' }
            'finished' { $r = New-FupResult 'finished' "now on build $build" }
            'rolledBack' { $r = New-FupResult 'rolledBack' "rebooted after staging but still on build $build" }
            'interrupted' { $r = New-FupResult 'interrupted' 'the upgrade worker stopped without a result' }
            'failed' { $r = New-FupResult 'failed' 'the last attempt failed' }
        }
        if ($r) {
            $r['currentBuild'] = $build
            foreach ($k in @('message', 'isoBuild', 'isoVersion', 'exitCode', 'exitHex', 'time', 'setupErr')) {
                if ($state -and $state.PSObject.Properties[$k]) { $r[$k] = $state.$k }
            }
            if (@('finished', 'rolledBack', 'interrupted', 'failed') -contains $verdict) {
                Write-FupState $null
                if ($verdict -eq 'finished') { Remove-Item -Path (Join-Path $FupDir '*.iso*') -Force -ErrorAction SilentlyContinue }
            }
            return (Out-FupResult $r)
        }
        if (Test-FupRebootPending) { return (Out-FupResult (New-FupResult 'rebootPending' 'Windows has a reboot pending; reboot, then run again')) }
        $iso = Join-Path $FupDir "$($A.IsoSha256).iso"
        $need = $FupMarginBytes
        if (-not (Test-Path -LiteralPath $iso)) {
            $size = Get-FupRemoteSize $A.IsoUrl
            if ($size -le 0) { $size = $FupUnknownIsoBytes }
            $part = "$iso.part"
            if (Test-Path -LiteralPath $part) { $size = [math]::Max(0L, $size - (Get-Item -LiteralPath $part).Length) }
            $need += $size
        }
        $free = Get-FupFreeBytes
        if ($free -lt $need) {
            return (Out-FupResult (New-FupResult 'failed' "not enough free space: $([math]::Round($free / 1GB, 1)) GB free, $([math]::Round($need / 1GB, 1)) GB needed"))
        }
        $iso = Get-FupIso -Url $A.IsoUrl -Sha256 $A.IsoSha256
        $isoVersion = Read-FupIsoVersion $iso
        $isoBuild = ConvertTo-FupBuild $isoVersion
        if (-not $isoBuild) { throw "could not read the ISO's build (got '$isoVersion')" }
        Write-Status "ISO build $isoBuild ($isoVersion), running build $build"
        if ($isoBuild -le $build) {
            Remove-Item -LiteralPath $iso -Force -ErrorAction SilentlyContinue
            $r = New-FupResult 'alreadyCurrent' "running build $build is at or above the ISO's build $isoBuild; nothing to do"
            $r['currentBuild'] = $build; $r['isoBuild'] = $isoBuild; $r['isoVersion'] = $isoVersion
            return (Out-FupResult $r)
        }
        $now = (Get-Date).ToUniversalTime().ToString('o')
        Write-FupState ([ordered]@{ status = 'started'; time = $now; isoBuild = $isoBuild; isoVersion = $isoVersion; bypass = $A.Bypass })
        Start-FupWorker -Sha256 $A.IsoSha256 -Bypass $A.Bypass
        $r = New-FupResult 'started' 'upgrade started in the background; run again later for the result'
        $r['currentBuild'] = $build; $r['isoBuild'] = $isoBuild; $r['isoVersion'] = $isoVersion; $r['bypass'] = $A.Bypass
        return (Out-FupResult $r)
    } catch {
        Write-Status "$($_.ScriptStackTrace)" 'ERROR'
        return (Out-FupResult (New-FupResult 'failed' "$($_.Exception.Message)"))
    } finally {
        if ($held) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}
function Invoke-FupWorker {
    param($A)
    $mutex = New-Object Threading.Mutex($false, $FupMutexName)
    $held = $false
    $state = $null
    try {
        try { $held = $mutex.WaitOne([TimeSpan]::FromMinutes(10)) } catch [Threading.AbandonedMutexException] { $held = $true }
        if (-not $held) { throw 'could not take the lock' }
        $prev = Read-FupState
        $state = [ordered]@{ status = 'running'; time = (Get-Date).ToUniversalTime().ToString('o'); bypass = $A.Bypass }
        foreach ($k in @('isoBuild', 'isoVersion')) { if ($prev -and $prev.PSObject.Properties[$k]) { $state[$k] = $prev.$k } }
        Write-FupState $state
        $iso = Join-Path $FupDir "$($A.IsoSha256).iso"
        if (-not (Test-Path -LiteralPath $iso) -or (Get-FupFileHash $iso) -ne $A.IsoSha256) {
            Remove-Item -LiteralPath $iso -Force -ErrorAction SilentlyContinue
            throw 'ISO missing or hash mismatch before setup; file deleted'
        }
        $code = Invoke-FupSetup -Iso $iso -Bypass $A.Bypass
        $state.status = Get-FupSetupStatus $code
        $state.exitCode = $code
        $state.exitHex = Format-FupHex $code
        $state.time = (Get-Date).ToUniversalTime().ToString('o')
        if ($state.status -eq 'staged') {
            $state.message = 'upgrade staged; it finishes at the next reboot'
            Remove-Item -LiteralPath $iso -Force -ErrorAction SilentlyContinue
        } else {
            $state.message = "setup exited $($state.exitHex)"
            $state.setupErr = Get-FupSetupErr
        }
    } catch {
        if (-not $state) { $state = [ordered]@{} }
        $state.status = 'failed'; $state.message = "$($_.Exception.Message)"
        $state.time = (Get-Date).ToUniversalTime().ToString('o')
    } finally {
        if ($held) {
            Write-FupState $state
            $mutex.ReleaseMutex()
        }
        $mutex.Dispose()
        Unregister-ScheduledTask -TaskName $FupTaskName -Confirm:$false -ErrorAction SilentlyContinue
    }
    $r = [ordered]@{}
    foreach ($k in $state.Keys) { if ($k -ne 'time') { $r[$k] = $state[$k] } }
    $null = Out-FupResult $r
    if ($state['status'] -eq 'staged') { return 0 }
    return 1
}
if ($env:RELIAN_DEPLOY_TEST -ne '1') {
    try {
        if ((Get-FupMode -Action $Action) -eq 'none') { Write-Output 'Nothing to change. Nothing was installed.'; exit 0 }
        $fupArgs = Get-FupArgs -IsoUrl $IsoUrl -IsoSha256 $IsoSha256 -BypassHardwareCheck $BypassHardwareCheck -WorkerMode:($Worker -eq 'true')
    } catch { [Console]::Error.WriteLine($_.Exception.Message); exit 1 }
    $tlsNow = [int][Net.ServicePointManager]::SecurityProtocol; if ($tlsNow -ne 0 -and ($tlsNow -band 15360) -eq 0) { [Net.ServicePointManager]::SecurityProtocol = $tlsNow -bor 3072 }
    $script:FupJson = $null
    if ($Worker -eq 'true') { $code = Invoke-FupWorker $fupArgs } else { $code = Invoke-FupMain $fupArgs }
    if ($script:FupJson) { Write-Output $script:FupJson }
    exit $code
}
