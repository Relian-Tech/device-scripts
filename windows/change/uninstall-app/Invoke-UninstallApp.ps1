[CmdletBinding()]
param(
    [string]$DeploymentType,
    [string]$Action,
    [string]$PinVersion,
    [string]$ProductCode = '',
    [string]$NameHex = '', [string]$NameHex2 = '', [string]$NameHex3 = '', [string]$NameHex4 = '',
    [string]$TimeoutMinutes = ''
)
$ProgressPreference = 'SilentlyContinue'
$script:UaGuid = '\A\{[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\}\z'
$script:UaPollMs = 10000
$script:UaClock = [Diagnostics.Stopwatch]::StartNew()
$script:UaElapsedMs = { $script:UaClock.ElapsedMilliseconds }
$script:UaPause = { param($Ms) [Threading.Thread]::Sleep([int]$Ms) }
$script:UaReadEntries = {
    $hklm = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Registry64)
    $out = [Collections.Generic.List[object]]::new()
    try {
        foreach ($root in @('SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall')) {
            $parent = $hklm.OpenSubKey($root)
            if (-not $parent) { continue }
            try {
                foreach ($sub in $parent.GetSubKeyNames()) {
                    $key = $parent.OpenSubKey($sub)
                    if (-not $key) { continue }
                    try {
                        $out.Add(@{
                            key = "$root\$sub"; id = [string]$sub; name = [string]$key.GetValue('DisplayName')
                            quiet = [string]$key.GetValue('QuietUninstallString'); uninstall = [string]$key.GetValue('UninstallString')
                            msi = ([string]$key.GetValue('WindowsInstaller') -eq '1')
                        })
                    } finally { $key.Dispose() }
                }
            } finally { $parent.Dispose() }
        }
    } finally { $hklm.Dispose() }
    return , $out.ToArray()
}
$script:UaRun = {
    param($File, $Arguments, $TimeoutMs)
    $p = Start-Process -FilePath $File -ArgumentList $Arguments -PassThru -WindowStyle Hidden
    $null = $p.Handle
    if (-not $p.WaitForExit([int]$TimeoutMs)) { return @{ TimedOut = $true; ExitCode = $null } }
    return @{ TimedOut = $false; ExitCode = $p.ExitCode }
}
function ConvertFrom-UaNameHex {
    param([string[]]$Parts)
    $hex = ''
    $ended = $false
    foreach ($p in $Parts) {
        if (-not $p) { $ended = $true; continue }
        if ($ended -or $p -cnotmatch '\A[0-9A-Fa-f]{2,64}\z' -or ($p.Length % 2) -ne 0) { return $null }
        $hex += $p
    }
    if (-not $hex) { return $null }
    $bytes = [byte[]]::new($hex.Length / 2)
    for ($i = 0; $i -lt $bytes.Length; $i++) { $bytes[$i] = [Convert]::ToByte($hex.Substring(2 * $i, 2), 16) }
    try { return [Text.UTF8Encoding]::new($false, $true).GetString($bytes) } catch { return $null }
}
function Get-UaCommand {
    param($Entry)
    $msiexec = "$env:SystemRoot\System32\msiexec.exe"
    $code = $null
    if ($Entry.msi -and $Entry.id -match $script:UaGuid) { $code = $Entry.id }
    elseif ($Entry.uninstall -match '(?i)\A\s*"?(?:[^"\s]*\\)?msiexec(?:\.exe)?"?\s+/[IX]\s*(\{[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\})\s*\z') { $code = $Matches[1] }
    if ($code) { return @{ Method = 'msi'; File = $msiexec; Arguments = "/x $code /qn /norestart" } }
    foreach ($pair in @(@('quiet', $Entry.quiet), @('inno', $Entry.uninstall))) {
        if (-not $pair[1]) { continue }
        $m = [regex]::Match($pair[1], '\A\s*(?:"([^"]+)"|(.+?\.exe))(?:\s+(.*?))?\s*\z', 'IgnoreCase')
        if (-not $m.Success) { continue }
        $file = if ($m.Groups[1].Success) { $m.Groups[1].Value } else { $m.Groups[2].Value }
        $rest = $m.Groups[3].Value
        if (-not $m.Groups[1].Success -and $rest -match '(?i)\.exe\b') { return @{ Error = 'ambiguous uninstall command' } }
        if ($pair[0] -eq 'quiet') { return @{ Method = 'quiet'; File = $file; Arguments = $rest } }
        if ((Split-Path -Leaf $file) -match '(?i)\Aunins\d{3}\.exe\z') {
            return @{ Method = 'inno'; File = $file; Arguments = (($rest + ' /VERYSILENT /SUPPRESSMSGBOXES /NORESTART').Trim()) }
        }
    }
    return @{ Error = 'no silent uninstaller' }
}
function Find-UaEntry {
    param([object[]]$Entries, [string]$Code, [string]$Name)
    if ($Code) { return @($Entries | Where-Object { $_.id -eq $Code }) }
    return @($Entries | Where-Object { $_.name -and $_.name.Trim() -eq $Name })
}
function Step-UaUninstall {
    param($Report, [string]$ProductCode, [string]$NameHex, [string]$NameHex2, [string]$NameHex3, [string]$NameHex4, [string]$TimeoutMinutes)
    $report = $Report
    $hexGiven = [bool]($NameHex + $NameHex2 + $NameHex3 + $NameHex4)
    $name = if ($hexGiven) { ConvertFrom-UaNameHex @($NameHex, $NameHex2, $NameHex3, $NameHex4) } else { $null }
    $minutes = if ($TimeoutMinutes) { $TimeoutMinutes } else { '30' }
    if (($ProductCode -and $hexGiven) -or -not ($ProductCode -or $hexGiven) -or ($ProductCode -and $ProductCode -cnotmatch $script:UaGuid) -or
        ($hexGiven -and -not $name) -or $minutes -cnotmatch '\A[1-9][0-9]?\z' -or [int]$minutes -gt 55) {
        $report.error = 'bad arguments'
        return
    }
    $deadline = [int]$minutes * 60000
    $found = @(Find-UaEntry (& $script:UaReadEntries) $ProductCode $name)
    if ($found.Count -eq 0) { $report.status = 'not-found'; return }
    if ($found.Count -gt 1) { $report.error = 'ambiguous'; return }
    $cmd = Get-UaCommand $found[0]
    if ($cmd.ContainsKey('Error')) { $report.error = $cmd.Error; return }
    $report.method = $cmd.Method
    $run = & $script:UaRun $cmd.File $cmd.Arguments $deadline
    if ($run.TimedOut) { $report.status = 'timed-out'; $report.error = 'still running'; return }
    if ($null -eq $run.ExitCode) { $report.error = 'no exit code'; return }
    $report.exitCode = [int]$run.ExitCode
    $ok = if ($cmd.Method -eq 'msi') { @(0, 3010, 1641, 1605) } else { @(0) }
    if ($ok -notcontains $report.exitCode) { $report.error = 'uninstaller failed'; return }
    $report.rebootRequired = @(3010, 1641) -contains $report.exitCode
    $key = $found[0].key
    while ($true) {
        $entries = & $script:UaReadEntries
        if (@($entries | Where-Object { $_.key -eq $key }).Count -eq 0) { break }
        $left = $deadline - [long](& $script:UaElapsedMs)
        if ($left -le 0) { $report.status = 'timed-out'; $report.error = 'still registered'; return }
        [void](& $script:UaPause ([Math]::Min($script:UaPollMs, $left)))
    }
    $report.status = 'removed'
}
function Invoke-UninstallApp {
    param([string]$ProductCode = '', [string]$NameHex = '', [string]$NameHex2 = '', [string]$NameHex3 = '', [string]$NameHex4 = '', [string]$TimeoutMinutes = '')
    $report = [ordered]@{ version = '1'; timestamp = [datetime]::UtcNow.ToString('o'); status = 'failed'; method = $null; exitCode = $null; rebootRequired = $false; elapsedSeconds = 0; error = $null }
    try {
        Step-UaUninstall $report $ProductCode $NameHex $NameHex2 $NameHex3 $NameHex4 $TimeoutMinutes
    } catch {
        $report.status = 'failed'
        $report.error = 'error'
    } finally {
        $report.elapsedSeconds = [Math]::Round((& $script:UaElapsedMs) / 1000, 1)
    }
    return ($report | ConvertTo-Json -Compress)
}
if ($env:RELIAN_DEPLOY_TEST -eq '1' -and $MyInvocation.InvocationName -eq '.') { return }
if (@('Install', 'Update', 'Repair', 'Reinstall') -notcontains $Action) { [Console]::Error.WriteLine('Unsupported action.'); exit 1 }
$line = Invoke-UninstallApp -ProductCode $ProductCode -NameHex $NameHex -NameHex2 $NameHex2 -NameHex3 $NameHex3 -NameHex4 $NameHex4 -TimeoutMinutes $TimeoutMinutes
Write-Output $line
if ($line.Contains('"status":"removed"') -or $line.Contains('"status":"not-found"')) { exit 0 }
exit 1
