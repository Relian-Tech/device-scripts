[CmdletBinding()]
param(
    [string]$DeploymentType = '',
    [string]$Action = '',
    [string]$PinVersion = '',
    [string]$Section = '',
    [string]$Source = '',
    [string]$LogName = '',
    [string]$CreateLog = ''
)
$ErrorActionPreference = 'Stop'
$script:ElNamePattern = '\A[A-Za-z0-9 ._-]{1,100}\z'
$script:ElBuiltInLogs = @('System', 'Security', 'Setup', 'ForwardedEvents')
$script:ElKeyRoot = 'HKLM\SYSTEM\CurrentControlSet\Services\EventLog'
$script:ElMaxBytes = 2000
$script:ElSourceExists = { param($name) [System.Diagnostics.EventLog]::SourceExists($name) }
$script:ElLogOfSource = { param($name) [System.Diagnostics.EventLog]::LogNameFromSourceName($name, '.') }
$script:ElLogExists = { param($name) [System.Diagnostics.EventLog]::Exists($name) }
$script:ElCreate = {
    param($name, $log)
    [System.Diagnostics.EventLog]::CreateEventSource((New-Object System.Diagnostics.EventSourceCreationData($name, $log)))
}
$script:ElDelete = { param($name) [System.Diagnostics.EventLog]::DeleteEventSource($name) }
$script:ElMarkerRoot = 'SOFTWARE\Relian\EventlogSource'
$script:ElDenySources = @('Application Error', 'Windows Error Reporting', 'MsiInstaller', 'Application Hang', '.NET Runtime', 'SecurityCenter')
$script:ElMessageFiles = {
    param($log, $name)
    $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey("SYSTEM\CurrentControlSet\Services\EventLog\$log\$name")
    if ($null -eq $key) { return @() }
    try {
        @('EventMessageFile', 'CategoryMessageFile', 'ParameterMessageFile') | ForEach-Object {
            $v = $key.GetValue($_, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            if ($v) { [string]$v }
        }
    } finally { $key.Dispose() }
}
$script:ElMarkerGet = {
    param($log, $name)
    $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey("$($script:ElMarkerRoot)\$log\$name")
    if ($null -eq $key) { return $false }
    try { return $null -ne $key.GetValue('Created', $null) } finally { $key.Dispose() }
}
$script:ElMarkerSet = {
    param($log, $name)
    $key = [Microsoft.Win32.Registry]::LocalMachine.CreateSubKey("$($script:ElMarkerRoot)\$log\$name")
    try { $key.SetValue('Created', [DateTime]::UtcNow.ToString('o'), [Microsoft.Win32.RegistryValueKind]::String) } finally { $key.Dispose() }
}
$script:ElMarkerClear = {
    param($log, $name)
    [Microsoft.Win32.Registry]::LocalMachine.DeleteSubKey("$($script:ElMarkerRoot)\$log\$name", $false)
}
function Test-ElProtected([string]$Log, [string]$Name) {
    if ($script:ElDenySources -contains $Name) { return $true }
    foreach ($f in @(& $script:ElMessageFiles $Log $Name)) {
        $t = ([string]$f).Trim('"')
        $win = $t -match '^(%SystemRoot%|%windir%|[A-Za-z]:\\Windows)\\'
        $dotnet = $t -match '^(%SystemRoot%|%windir%|[A-Za-z]:\\Windows)\\Microsoft\.NET\\'
        if ($win -and -not $dotnet) { return $true }
    }
    return $false
}
function Get-ElRegisteredLog([string]$Name) {
    if (-not [bool](& $script:ElSourceExists $Name)) { return $null }
    return [string](& $script:ElLogOfSource $Name)
}
function Test-ElSameLog([string]$A, [string]$B) { $A -ieq $B }
function Invoke-ElMain {
    param([string]$Action = '', [string]$Section = '', [string]$Source = '', [string]$LogName = '', [string]$CreateLog = '', [string]$PinVersion = 'pinned')
    $result = [ordered]@{ Package = 'eventlog-source'; Action = $Action; Section = $Section; Status = 'error' }
    if ([string]::IsNullOrWhiteSpace($PinVersion)) { $result.Status = 'disabled'; return @{ ExitCode = 0; Result = $result } }
    $fail = { param($reason) $result.Reason = $reason; return @{ ExitCode = 1; Result = $result } }
    if ($Section -notin @('', 'Evidence')) { return & $fail 'unsupported section' }
    $evidence = $Section -eq 'Evidence'
    $removing = $Action -eq 'Uninstall'
    if (-not $evidence -and -not $removing -and $Action -notin @('Install', 'Update', 'Repair')) { return & $fail 'unsupported action' }
    if ($CreateLog -notin @('', 'true', 'false')) { return & $fail 'CreateLog must be true or false' }
    if ($LogName -eq '') { $LogName = 'Application' }
    if ($Source -cnotmatch $script:ElNamePattern) { return & $fail 'Source is required: 1 to 100 characters from A-Z a-z 0-9 space . _ -' }
    if ($LogName -cnotmatch $script:ElNamePattern) { return & $fail 'LogName must be 1 to 100 characters from A-Z a-z 0-9 space . _ -' }
    if ($script:ElBuiltInLogs -contains $LogName) { return & $fail "LogName $LogName is a built-in log and is not used" }
    $result.Source = $Source
    $result.LogName = $LogName
    $registered = Get-ElRegisteredLog $Source
    $result.SourceExists = $null -ne $registered
    $result.RegisteredLog = $registered
    $keyLog = if ($null -ne $registered) { $registered } else { $LogName }
    $result.RegistryKey = "$($script:ElKeyRoot)\$keyLog\$Source"
    if ($evidence) { $result.Status = 'evidence'; return @{ ExitCode = 0; Result = $result } }
    if ($removing) {
        if ($null -eq $registered) { $result.Status = 'absent'; return @{ ExitCode = 0; Result = $result } }
        if (-not (Test-ElSameLog $registered $LogName)) { return & $fail "Source is registered under log $registered, not $LogName; not removed" }
        if (Test-ElProtected $registered $Source) { return & $fail 'Source is a Windows source and is never removed' }
        if (-not [bool](& $script:ElMarkerGet $registered $Source)) { return & $fail 'Source was not created by this package (no ownership marker); not removed' }
        & $script:ElDelete $Source
        & $script:ElMarkerClear $registered $Source
        if ($null -ne (Get-ElRegisteredLog $Source)) { return & $fail 'Source still registered after removal' }
        $result.Status = 'removed'
        return @{ ExitCode = 0; Result = $result }
    }
    if ($null -ne $registered) {
        if (-not (Test-ElSameLog $registered $LogName)) { return & $fail "Source is already registered under log $registered, not $LogName" }
        $result.Status = 'compliant'
        return @{ ExitCode = 0; Result = $result }
    }
    if ($LogName -ine 'Application' -and -not [bool](& $script:ElLogExists $LogName) -and $CreateLog -ne 'true') {
        return & $fail "log $LogName does not exist; pass CreateLog=true to create it"
    }
    & $script:ElCreate $Source $LogName
    $back = Get-ElRegisteredLog $Source
    if ($null -eq $back -or -not (Test-ElSameLog $back $LogName)) { return & $fail 'read-back after create did not find the source under the requested log' }
    & $script:ElMarkerSet $back $Source
    $result.SourceExists = $true
    $result.RegisteredLog = $back
    $result.RegistryKey = "$($script:ElKeyRoot)\$back\$Source"
    $result.Status = 'applied'
    return @{ ExitCode = 0; Result = $result }
}
function ConvertTo-ElLine($Result) {
    $line = ConvertTo-Json -InputObject $Result -Depth 3 -Compress
    if ([System.Text.Encoding]::UTF8.GetByteCount($line) -gt $script:ElMaxBytes -and $Result.Contains('Reason')) {
        $Result.Reason = ([string]$Result.Reason).Substring(0, [Math]::Min(200, ([string]$Result.Reason).Length))
        $line = ConvertTo-Json -InputObject $Result -Depth 3 -Compress
    }
    return $line
}
if ($env:RELIAN_DEPLOY_TEST -eq '1' -and $MyInvocation.InvocationName -eq '.') {
    return
}
try {
    $run = Invoke-ElMain -Action $Action -Section $Section -Source $Source -LogName $LogName -CreateLog $CreateLog -PinVersion $PinVersion
} catch {
    $run = @{ ExitCode = 1; Result = [ordered]@{ Package = 'eventlog-source'; Status = 'error'; Reason = $_.Exception.Message } }
}
Write-Output (ConvertTo-ElLine $run.Result)
exit $run.ExitCode
