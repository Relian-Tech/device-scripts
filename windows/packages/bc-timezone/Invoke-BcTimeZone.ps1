[CmdletBinding()]
param(
    [string]$DeploymentType,
    [string]$Action,
    [string]$PinVersion,
    [string]$Fix = '',
    [string]$TargetZone = '',
    [string]$FromZone = '',
    [string]$FallbackZone = '',
    [string]$RestartServices = ''
)
$ProgressPreference = 'SilentlyContinue'
$BctzDefaultFrom = 'Pacific Standard Time'
$BctzNeedsUpdateExit = 3
function Write-BctzStatus {
    param([string]$Message, [string]$Level = 'INFO')
    $timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    Write-Host "[$Level] $timestamp - $Message"
}
function Limit-BctzText {
    param([string]$Text, [int]$Max = 200)
    if ($null -eq $Text) { return $null }
    $t = ($Text -replace '\s+', ' ').Trim()
    if ($t.Length -gt $Max) { return $t.Substring(0, $Max) + '...' }
    return $t
}
function Get-BctzCurrentZone {
    return (Get-TimeZone -ErrorAction Stop)
}
function Get-BctzAvailableZones {
    return @(Get-TimeZone -ListAvailable -ErrorAction Stop)
}
function Set-BctzZone {
    param([string]$Id)
    Set-TimeZone -Id $Id -ErrorAction Stop
}
function Get-BctzRunningServices {
    param([string[]]$Names)
    return @($Names | Where-Object { (Get-Service -Name $_ -ErrorAction SilentlyContinue).Status -eq 'Running' })
}
function Restart-BctzService {
    param([string]$Name)
    Restart-Service -Name $Name -ErrorAction Stop
}
function Get-BctzNow {
    return (Get-Date)
}
function Get-BctzMode {
    param([string]$Action, [string]$Fix, [string]$PinVersion = '1.0.0')
    if ([string]::IsNullOrWhiteSpace($PinVersion)) { return 'none' }
    if (@('Install', 'Update', 'Repair', 'Reinstall', 'Uninstall') -notcontains $Action) {
        throw 'Action must be Install, Update, Repair, Reinstall, or Uninstall.'
    }
    if ($Action -eq 'Uninstall') { return 'none' }
    if ($Fix -eq '' -or $Fix -eq 'false') { return 'check' }
    if ($Fix -eq 'true') { return 'fix' }
    throw 'Fix must be true or false.'
}
function Get-BctzPlan {
    param([string]$CurrentId, [string]$TargetZone, [string[]]$FromZones, [string]$FallbackZone, [string[]]$AvailableIds)
    $hasTarget = $AvailableIds -contains $TargetZone
    $useFallback = (-not $hasTarget) -and $FallbackZone -ne '' -and ($AvailableIds -contains $FallbackZone)
    $target = if ($useFallback) { $FallbackZone } else { $TargetZone }
    $needsChange = ($CurrentId -ne $target) -and (($FromZones -contains $CurrentId) -or ($hasTarget -and $FallbackZone -ne '' -and $CurrentId -eq $FallbackZone))
    return [ordered]@{
        target          = $target
        hasTarget       = $hasTarget
        needsChange     = $needsChange
        targetAvailable = ($hasTarget -or $useFallback)
    }
}
function Invoke-BctzRun {
    param(
        [switch]$Fix,
        [string]$TargetZone = '',
        [string]$FromZone = $BctzDefaultFrom,
        [string]$FallbackZone = '',
        [string]$RestartServices = ''
    )
    $mode = if ($Fix) { 'fix' } else { 'check' }
    if ($TargetZone -eq '') {
        $nowNone = Get-BctzNow
        $record = [ordered]@{ mode = $mode; before = $null; after = $null; target = ''; hasTarget = $false; changed = $false; restarted = @()
            localTime = $nowNone.ToString('yyyy-MM-ddTHH:mm:sszzz'); verdict = 'no target zone: nothing changed'; timestamp = $nowNone.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'); version = '1.1' }
        return [ordered]@{ record = $record; exitCode = 0 }
    }
    $services = @($RestartServices -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
    $fromZones = @($FromZone -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
    $current = $null
    $available = @()
    try {
        $current = Get-BctzCurrentZone
        $available = @(Get-BctzAvailableZones | ForEach-Object { [string]$_.Id })
    } catch {
        $err = Limit-BctzText "$_" 160
        $nowErr = Get-BctzNow
        $record = [ordered]@{
            mode      = $mode
            before    = $null
            after     = $null
            target    = $TargetZone
            hasTarget = $false
            changed   = $false
            restarted = @()
            localTime = $nowErr.ToString('yyyy-MM-ddTHH:mm:sszzz')
            verdict   = "time zone read failed, not changed: $err"
            timestamp = $nowErr.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
            version   = '1.1'
        }
        return [ordered]@{ record = $record; exitCode = 1 }
    }
    $beforeId = [string]$current.Id
    $plan = Get-BctzPlan -CurrentId $beforeId -TargetZone $TargetZone -FromZones $fromZones -FallbackZone $FallbackZone -AvailableIds $available
    $afterId = $beforeId
    $changed = $false
    $restarted = @()
    $code = 0
    $verdict = ''
    if (-not $plan.needsChange) {
        if ($beforeId -eq $plan.target) {
            $verdict = "compliant: $beforeId"
        } else {
            $verdict = "untouched zone: $beforeId"
        }
    } elseif (-not $plan.targetAvailable) {
        $code = $BctzNeedsUpdateExit
        $verdict = "needs update: $($plan.target) is not available on this device"
    } elseif (-not $Fix) {
        $verdict = "wrong zone: $beforeId (want $($plan.target))"
    } else {
        $setError = $null
        try {
            Set-BctzZone -Id $plan.target
        } catch {
            $setError = Limit-BctzText "$_" 160
        }
        $readAfterError = $null
        try {
            $afterId = [string](Get-BctzCurrentZone).Id
        } catch {
            $afterId = $null
            $changed = $null
            $readAfterError = Limit-BctzText "$_" 160
        }
        if ($setError) {
            $code = 1
            $verdict = "fix failed setting $($plan.target): $setError"
        } elseif ($readAfterError) {
            $code = 1
            $verdict = "fix not verified, read after set failed: $readAfterError"
        } elseif ($afterId -eq $plan.target) {
            $changed = ($afterId -ne $beforeId)
            $verdict = "fixed: set $afterId (was $beforeId)"
            if ($changed -and $services.Count) {
                foreach ($svc in @(Get-BctzRunningServices -Names $services)) {
                    try {
                        Restart-BctzService -Name $svc
                        $restarted += $svc
                    } catch {
                        $code = 1
                        $verdict += "; restart failed $($svc): $(Limit-BctzText "$_" 120)"
                    }
                }
            }
        } else {
            $code = 1
            $changed = ($afterId -ne $beforeId)
            $verdict = "fix incomplete: still on $afterId (wanted $($plan.target))"
        }
    }
    $now = Get-BctzNow
    $record = [ordered]@{
        mode      = $mode
        before    = $beforeId
        after     = $afterId
        target    = $plan.target
        hasTarget = $plan.hasTarget
        changed   = $changed
        restarted = $restarted
        localTime = $now.ToString('yyyy-MM-ddTHH:mm:sszzz')
        verdict   = $verdict
        timestamp = $now.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        version   = '1.1'
    }
    return [ordered]@{ record = $record; exitCode = $code }
}
function Invoke-Main {
    param([switch]$Fix, [string]$TargetZone, [string]$FromZone, [string]$FallbackZone, [string]$RestartServices)
    try {
        if ($FromZone -eq '') { $FromZone = $BctzDefaultFrom }
        Write-BctzStatus "Time zone $(if ($Fix) { 'fix' } else { 'check' }) starting: target $(Limit-BctzText $TargetZone 64), from $(Limit-BctzText $FromZone 160), fallback '$(Limit-BctzText $FallbackZone 64)'"
        $run = Invoke-BctzRun -Fix:$Fix -TargetZone $TargetZone -FromZone $FromZone -FallbackZone $FallbackZone -RestartServices $RestartServices
        $json = $run.record | ConvertTo-Json -Depth 4 -Compress
        Write-BctzStatus "Verdict: $($run.record.verdict) (exit $($run.exitCode))"
        Write-Output $json
        exit $run.exitCode
    } catch {
        Write-BctzStatus "Time zone error: $_" 'ERROR'
        Write-BctzStatus $_.ScriptStackTrace 'ERROR'
        exit 1
    }
}
if ($env:RELIAN_DEPLOY_TEST -ne '1') {
    try { $bctzMode = Get-BctzMode -Action $Action -Fix $Fix -PinVersion $PinVersion }
    catch { [Console]::Error.WriteLine($_.Exception.Message); exit 1 }
    if ($bctzMode -eq 'none') { Write-Output 'Nothing to change. Nothing was installed.'; exit 0 }
    Invoke-Main -Fix:($bctzMode -eq 'fix') -TargetZone $TargetZone -FromZone $FromZone -FallbackZone $FallbackZone -RestartServices $RestartServices
}
