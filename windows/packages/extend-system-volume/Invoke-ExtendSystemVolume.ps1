[CmdletBinding()]
param(
    [string]$DeploymentType = '',
    [string]$Action = '',
    [string]$PinVersion = '',
    [string]$Section = ''
)
$ErrorActionPreference = 'Stop'
$script:EsMinGain = 16MB
$script:EsMaxBytes = 2000
$script:EsDriveLetter = { ([string]$env:SystemDrive).TrimEnd(':') }
$script:EsRescan = { Update-HostStorageCache }
$script:EsPartition = { param($letter) Get-Partition -DriveLetter $letter }
$script:EsDiskPartitions = { param($disk) @(Get-Partition -DiskNumber $disk) }
$script:EsDisk = { param($disk) Get-Disk -Number $disk }
$script:EsSupported = { param($letter) Get-PartitionSupportedSize -DriveLetter $letter }
$script:EsResize = { param($letter, $size) Resize-Partition -DriveLetter $letter -Size $size }
function Get-EsState {
    param([string]$Letter)
    $p = & $script:EsPartition $Letter
    $disk = & $script:EsDisk $p.DiskNumber
    $parts = @(& $script:EsDiskPartitions $p.DiskNumber)
    $after = @($parts | Where-Object { [uint64]$_.Offset -gt [uint64]$p.Offset })
    $s = & $script:EsSupported $Letter
    [ordered]@{
        DriveLetter      = $Letter
        DiskNumber       = [int]$p.DiskNumber
        PartitionStyle   = [string]$disk.PartitionStyle
        DiskSize         = [uint64]$disk.Size
        PartitionNumber  = [int]$p.PartitionNumber
        Offset           = [uint64]$p.Offset
        Size             = [uint64]$p.Size
        SizeMax          = [uint64]$s.SizeMax
        Gain             = [uint64][Math]::Max([double]0, [double]$s.SizeMax - [double]$p.Size)
        PartitionsAfter  = @($after | Select-Object -First 4 | ForEach-Object { [ordered]@{ Number = [int]$_.PartitionNumber; Offset = [uint64]$_.Offset; Size = [uint64]$_.Size; Type = [string]$_.Type } })
    }
}
function Invoke-EsMain {
    param([string]$Action = '', [string]$Section = '', [string]$PinVersion = 'pinned')
    $clip = { param($v) ([string]$v).Substring(0, [Math]::Min(40, ([string]$v).Length)) }
    $result = [ordered]@{ Package = 'extend-system-volume'; Action = (& $clip $Action); Section = (& $clip $Section); Status = 'error' }
    if ([string]::IsNullOrWhiteSpace($PinVersion)) { $result.Status = 'disabled'; return @{ ExitCode = 0; Result = $result } }
    $fail = { param($reason) $result.Reason = $reason; return @{ ExitCode = 1; Result = $result } }
    if ($Section -notin @('', 'Evidence')) { return & $fail 'unsupported section' }
    $evidence = $Section -eq 'Evidence'
    if (-not $evidence) {
        if ($Action -eq 'Uninstall') { return & $fail 'Uninstall is refused: this package never shrinks a volume' }
        if ($Action -notin @('Install', 'Update', 'Repair')) { return & $fail 'unsupported action' }
    }
    $letter = [string](& $script:EsDriveLetter)
    if ($letter -cnotmatch '\A[A-Z]\z') { return & $fail 'system drive letter not found' }
    if ($evidence) {
        $result.Before = Get-EsState $letter
        $result.Status = 'evidence'
        return @{ ExitCode = 0; Result = $result }
    }
    & $script:EsRescan
    $before = Get-EsState $letter
    $result.Before = $before
    if ($before.PartitionsAfter.Count -gt 0) { return & $fail 'a partition follows the system partition; not extended (move or remove it by hand first)' }
    if ($before.Gain -lt $script:EsMinGain) { $result.Status = 'compliant'; return @{ ExitCode = 0; Result = $result } }
    & $script:EsResize $letter $before.SizeMax
    $after = Get-EsState $letter
    $result.After = $after
    if ($after.Size -lt $before.SizeMax - $script:EsMinGain) { return & $fail 'read-back size is smaller than requested' }
    $result.Status = 'extended'
    return @{ ExitCode = 0; Result = $result }
}
function ConvertTo-EsLine($Result) {
    $line = ConvertTo-Json -InputObject $Result -Depth 5 -Compress
    if ([System.Text.Encoding]::UTF8.GetByteCount($line) -gt $script:EsMaxBytes) {
        foreach ($k in @('After', 'Before')) { if ($Result.Contains($k)) { $Result[$k].PartitionsAfter = @() } }
        if ($Result.Contains('Reason')) { $Result.Reason = ([string]$Result.Reason).Substring(0, [Math]::Min(200, ([string]$Result.Reason).Length)) }
        $line = ConvertTo-Json -InputObject $Result -Depth 5 -Compress
    }
    if ([System.Text.Encoding]::UTF8.GetByteCount($line) -gt $script:EsMaxBytes) {
        $line = ConvertTo-Json -InputObject ([ordered]@{ Package = 'extend-system-volume'; Status = [string]$Result.Status; Reason = 'output over limit; see device log' }) -Compress
    }
    return $line
}
if ($env:RELIAN_DEPLOY_TEST -eq '1' -and $MyInvocation.InvocationName -eq '.') {
    return
}
try {
    $run = Invoke-EsMain -Action $Action -Section $Section -PinVersion $PinVersion
} catch {
    $run = @{ ExitCode = 1; Result = [ordered]@{ Package = 'extend-system-volume'; Status = 'error'; Reason = $_.Exception.Message } }
}
Write-Output (ConvertTo-EsLine $run.Result)
exit $run.ExitCode
