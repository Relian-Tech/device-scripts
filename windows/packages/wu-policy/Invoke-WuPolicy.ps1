[CmdletBinding()]
param(
    [string]$DeploymentType,
    [string]$Action,
    [string]$PinVersion,
    [string]$Fix = ''
)
$ProgressPreference = "SilentlyContinue"
$WupKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
$WupAuKey = "$WupKey\AU"
$WupPolPath = "$env:SystemRoot\System32\GroupPolicy\Machine\Registry.pol"
$WupBackupRoot = 'C:\relian'
function Write-Status {
    param([string]$Message, [string]$Level = "INFO")
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    Write-Host "[$Level] $timestamp - $Message"
}
function Limit-Text {
    param([string]$Text, [int]$Max = 200)
    if ($null -eq $Text) { return $null }
    $t = ($Text -replace '\s+', ' ').Trim()
    if ($t.Length -gt $Max) { return $t.Substring(0, $Max) + "..." }
    return $t
}
function Get-RegValues {
    param([string]$Path, [string[]]$Only)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    $out = [ordered]@{}
    try {
        $key = Get-Item -LiteralPath $Path -ErrorAction Stop
        foreach ($name in $key.GetValueNames()) {
            if ($Only -and ($Only -notcontains $name)) { continue }
            $v = $key.GetValue($name)
            if ($v -is [byte[]]) { continue }
            if ($v -is [string[]]) { $v = $v -join ',' }
            if ($v -is [string]) { $v = Limit-Text $v 200 }
            $out[$(if ($name) { $name } else { '(default)' })] = $v
        }
    } catch { return @{ error = (Limit-Text "$_" 120) } }
    return $out
}
function Test-Has {
    param($Map, [string]$Name)
    return ($null -ne $Map -and $Map.Contains($Name) -and $null -ne $Map[$Name] -and "$($Map[$Name])" -ne '')
}
function Get-WupInt {
    param($Map, [string]$Name)
    if ((Test-Has $Map $Name) -and "$($Map[$Name])" -match '^\d+$') { return [int]"$($Map[$Name])" }
    return $null
}
function Get-WupPolEntries {
    param([byte[]]$Bytes)
    if ($null -eq $Bytes -or $Bytes.Length -lt 8 -or [Text.Encoding]::ASCII.GetString($Bytes, 0, 4) -ne 'PReg') { throw 'not a PReg file' }
    $u = [Text.Encoding]::Unicode
    $out = New-Object System.Collections.Generic.List[object]
    $i = 8
    while ($i -lt $Bytes.Length) {
        if ([BitConverter]::ToUInt16($Bytes, $i) -ne 0x5B) { throw "no [ at $i" }
        $i += 2
        $text = @()
        foreach ($n in 1..2) {
            $start = $i
            while ([BitConverter]::ToUInt16($Bytes, $i) -ne 0) { $i += 2 }
            $text += $u.GetString($Bytes, $start, $i - $start)
            $i += 4
        }
        $type = [BitConverter]::ToUInt32($Bytes, $i)
        $size = [int][BitConverter]::ToUInt32($Bytes, $i + 6)
        $data = $null
        if ($type -eq 4 -and $size -eq 4) { $data = [BitConverter]::ToUInt32($Bytes, $i + 12) }
        $i += 12 + $size
        if ([BitConverter]::ToUInt16($Bytes, $i) -ne 0x5D) { throw "no ] at $i" }
        $i += 2
        $out.Add([pscustomobject]@{ key = $text[0]; name = $text[1]; data = $data })
    }
    return $out.ToArray()
}
function Test-WupFixEntry {
    param($Entry, [string[]]$Deletes)
    $name = "$($Entry.name)" -replace '^\*\*del\.', ''
    if ($Deletes -notcontains $name) { return $false }
    $key = if (@('DisableWindowsUpdateAccess', 'SetDisableUXWUAccess') -contains $name) { $WupKey } else { $WupAuKey }
    if (('HKLM:\' + $Entry.key) -ne $key) { return $false }
    if ("$($Entry.name)" -like '[*][*]del.*') { return $true }
    if ("$($Entry.data)" -notmatch '^\d+$') { return $false }
    if ($name -eq 'AUOptions') { return [long]$Entry.data -lt 3 }
    return [long]$Entry.data -eq 1
}
function Get-WupPolInfo {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return [ordered]@{ exists = $false } }
    try {
        $item = Get-Item -LiteralPath $Path -ErrorAction Stop
        $info = [ordered]@{
            exists    = $true
            size      = [long]$item.Length
            lastWrite = $item.LastWriteTime.ToString('yyyy-MM-dd HH:mm')
        }
        try {
            $entries = @(Get-WupPolEntries ([IO.File]::ReadAllBytes($Path)))
            $wu = @($entries | Where-Object { @($WupKey, $WupAuKey) -contains ('HKLM:\' + $_.key) })
            $info.entries = $entries.Count
            $info.other = $entries.Count - $wu.Count
            $info.wu = $wu
        } catch { $info.parseError = Limit-Text "$_" 80 }
        return $info
    } catch { return [ordered]@{ exists = $true; error = (Limit-Text "$_" 120) } }
}
function Get-WupState {
    $task = try { "$((Get-ScheduledTask -TaskPath '\Microsoft\Windows\Application Experience\' -TaskName 'Microsoft Compatibility Appraiser' -ErrorAction Stop).State)" } catch { 'missing' }
    return [ordered]@{
        wu            = Get-RegValues $WupKey
        au            = Get-RegValues $WupAuKey
        registryPol   = Get-WupPolInfo $WupPolPath
        appraiserTask = $task
    }
}
function Get-WupReadError {
    param($State)
    foreach ($k in @('au', 'wu')) {
        $m = $State[$k]
        if ($null -ne $m -and $m.Count -eq 1 -and $m.Contains('error')) { return "$k $($m.error)" }
    }
    return $null
}
function Get-WupBlockers {
    param($State)
    $b = @()
    if ((Get-WupInt $State.au 'NoAutoUpdate') -eq 1) { $b += 'NoAutoUpdate' }
    $o = Get-WupInt $State.au 'AUOptions'
    if ($null -ne $o -and $o -lt 3) { $b += 'AUOptions' }
    if ((Get-WupInt $State.wu 'DisableWindowsUpdateAccess') -eq 1) { $b += 'DisableWindowsUpdateAccess' }
    return @($b)
}
function Get-WupWsus {
    param($State)
    if (Test-Has $State.wu 'WUServer') { return "$($State.wu.WUServer)" }
    if ((Get-WupInt $State.au 'UseWUServer') -eq 1) { return 'UseWUServer' }
    return $null
}
function Get-WupRemaining {
    param($State)
    $r = @()
    if ($State.wu -and -not $State.wu.Contains('error')) {
        $r += @($State.wu.Keys | Where-Object { $_ -match '^(TargetReleaseVersion|ProductVersion|DeferFeatureUpdates|PauseFeatureUpdates|WUServer|WUStatusServer)' })
        if ((Get-WupInt $State.wu 'DisableOSUpgrade') -eq 1) { $r += 'DisableOSUpgrade' }
    }
    if ((Get-WupInt $State.au 'UseWUServer') -eq 1) { $r += 'UseWUServer' }
    return @($r)
}
function Get-WupPlan {
    param($State)
    $blockers = @(Get-WupBlockers $State)
    if ($blockers.Count -eq 0) { return [ordered]@{ action = 'none' } }
    $wsus = Get-WupWsus $State
    if ($wsus) { return [ordered]@{ action = 'wsus'; wsus = $wsus } }
    $deletes = @()
    foreach ($name in $blockers) {
        $deletes += [ordered]@{ key = $(if ($name -eq 'DisableWindowsUpdateAccess') { $WupKey } else { $WupAuKey }); name = $name }
    }
    if ((Get-WupInt $State.wu 'SetDisableUXWUAccess') -eq 1) { $deletes += [ordered]@{ key = $WupKey; name = 'SetDisableUXWUAccess' } }
    $pol = $State.registryPol
    $rename = $false
    if ($pol -and $pol.exists -and $pol.Contains('other') -and $pol.Contains('wu')) {
        $names = @($deletes | ForEach-Object { $_.name })
        $polWu = @($pol.wu)
        $keep = @($polWu | Where-Object { -not (Test-WupFixEntry $_ $names) })
        $rename = ([int]$pol.other -eq 0) -and ($polWu.Count -gt 0) -and ($keep.Count -eq 0)
    }
    return [ordered]@{ action = 'fix'; deletes = $deletes; renamePol = $rename }
}
function Backup-WupPolicy {
    param([string]$Dir)
    $null = New-Item -ItemType Directory -Path $Dir -Force -ErrorAction Stop
    $file = Join-Path $Dir 'WindowsUpdate-policy.reg'
    $null = & reg.exe export 'HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate' $file /y 2>&1
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $file)) { throw "reg export failed ($LASTEXITCODE)" }
    if (Test-Path -LiteralPath $WupPolPath) { Copy-Item -LiteralPath $WupPolPath -Destination (Join-Path $Dir 'Registry.pol') -ErrorAction Stop }
}
function Remove-WupValue {
    param([string]$Key, [string]$Name)
    Remove-ItemProperty -LiteralPath $Key -Name $Name -ErrorAction Stop
}
function Rename-WupPol {
    param([string]$Stamp)
    $new = "Registry.pol.bak-$Stamp"
    Rename-Item -LiteralPath $WupPolPath -NewName $new -ErrorAction Stop
    return $new
}
function Invoke-WupGpUpdate {
    $null = 'N' | & gpupdate.exe /target:computer /force /wait:120 2>&1
    return $LASTEXITCODE
}
function Invoke-WupFix {
    param($Plan, [string]$Stamp)
    $out = [ordered]@{ backup = $null; removed = @(); polRenamed = $null; gpupdate = $null; errors = @() }
    $dir = "$WupBackupRoot\wu-policy-backup-$Stamp"
    try { Backup-WupPolicy $dir; $out.backup = $dir }
    catch { $out.errors += "backup: $(Limit-Text "$_" 100)"; return $out }
    foreach ($d in $Plan.deletes) {
        try { Remove-WupValue $d.key $d.name; $out.removed += $d.name }
        catch { $out.errors += "$($d.name): $(Limit-Text "$_" 100)" }
    }
    if ($Plan.renamePol) {
        try { $out.polRenamed = Rename-WupPol $Stamp }
        catch { $out.errors += "Registry.pol: $(Limit-Text "$_" 100)" }
    }
    try {
        $code = Invoke-WupGpUpdate
        $out.gpupdate = $code
        if ($code -ne 0) { $out.errors += "gpupdate exit $code" }
    } catch { $out.errors += "gpupdate: $(Limit-Text "$_" 100)" }
    return $out
}
function Get-WupMode {
    param([string]$Action, [string]$Fix)
    if (@('Install', 'Update', 'Repair', 'Reinstall', 'Uninstall') -notcontains $Action) {
        throw 'Action must be Install, Update, Repair, Reinstall, or Uninstall.'
    }
    if ($Action -eq 'Uninstall') { return 'none' }
    if ($Fix -eq '' -or $Fix -eq 'false') { return 'check' }
    if ($Fix -eq 'true') { return 'fix' }
    throw 'Fix must be true or false.'
}
function Invoke-WupRun {
    param([switch]$Fix)
    $state = Get-WupState
    $plan = Get-WupPlan $state
    $blockers = @(Get-WupBlockers $state)
    $remaining = @(Get-WupRemaining $state)
    $record = [ordered]@{
        mode          = $(if ($Fix) { 'fix' } else { 'check' })
        blockers      = $blockers
        wsus          = (Get-WupWsus $state)
        remaining     = $remaining
        au            = $state.au
        wu            = $state.wu
        registryPol   = $state.registryPol
        appraiserTask = $state.appraiserTask
    }
    $code = 0
    $left = if ($remaining.Count) { "; still set: $($remaining -join ', ')" } else { '' }
    $readError = Get-WupReadError $state
    if ($readError) {
        $code = 1
        $verdict = "policy read failed, not changed: $readError"
    } elseif ($plan.action -eq 'none') {
        $verdict = "nothing to do: automatic updates not off by policy$left"
    } elseif ($plan.action -eq 'wsus') {
        $verdict = "WSUS-managed ($($plan.wsus)), not changed: $($blockers -join ', ')$left"
    } elseif (-not $Fix) {
        $verdict = "automatic updates off by policy: $($blockers -join ', ')$left"
    } else {
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $record.fix = Invoke-WupFix $plan $stamp
        $after = Get-WupState
        $still = @(Get-WupBlockers $after)
        $record.after = [ordered]@{ blockers = $still; au = $after.au; wu = $after.wu; registryPol = $after.registryPol }
        $pol = 'no Registry.pol'
        if ($record.fix.polRenamed) { $pol = "Registry.pol renamed to $($record.fix.polRenamed)" }
        elseif ($plan.renamePol) { $pol = 'Registry.pol not renamed' }
        elseif ($state.registryPol.exists) {
            $p = $state.registryPol
            $why = if (-not $p.Contains('other')) { 'not parsed' } elseif ([int]$p.other -gt 0) { "$($p.other) other entries" } elseif (@($p.wu).Count) { 'holds Windows Update policy this fix keeps' } else { 'no entries' }
            $pol = "Registry.pol left ($why)"
        }
        $afterError = Get-WupReadError $after
        if ($afterError) {
            $code = 1
            $verdict = "fix not verified, policy read failed: $afterError; errors $($record.fix.errors.Count); $pol"
        } elseif ($still.Count -eq 0 -and $record.fix.errors.Count -eq 0) {
            $verdict = "fixed: removed $($record.fix.removed -join ', '); $pol$left"
        } else {
            $code = 1
            $verdict = "fix incomplete: still set $(if ($still.Count) { $still -join ', ' } else { 'nothing' }); errors $($record.fix.errors.Count); $pol$left"
        }
    }
    $record.verdict = $verdict
    $record.timestamp = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
    $record.version = "1.0"
    return [ordered]@{ record = $record; exitCode = $code }
}
function Invoke-Main {
    param([switch]$Fix)
    try {
        Write-Status "Windows Update policy $(if ($Fix) { 'fix' } else { 'check' }) starting"
        $run = Invoke-WupRun -Fix:$Fix
        $json = $run.record | ConvertTo-Json -Depth 6 -Compress
        Write-Status "Verdict: $($run.record.verdict) ($($json.Length) bytes)"
        Write-Output $json
        exit $run.exitCode
    } catch {
        Write-Status "Windows Update policy error: $_" "ERROR"
        Write-Status $_.ScriptStackTrace "ERROR"
        exit 1
    }
}
if ($env:RELIAN_DEPLOY_TEST -ne '1') {
    try { $wupMode = Get-WupMode -Action $Action -Fix $Fix }
    catch { [Console]::Error.WriteLine($_.Exception.Message); exit 1 }
    if ($wupMode -eq 'none') { Write-Output 'Nothing to change. Nothing was installed.'; exit 0 }
    Invoke-Main -Fix:($wupMode -eq 'fix')
}
