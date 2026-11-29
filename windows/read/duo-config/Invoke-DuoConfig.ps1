[CmdletBinding()]
param(
    [string]$DeploymentType,
    [string]$Action,
    [string]$PinVersion
)
$ProgressPreference = 'SilentlyContinue'
$script:DuoKeys = [ordered]@{ default = 'SOFTWARE\Duo Security\DuoCredProv'; policy = 'SOFTWARE\Policies\Duo Security\DuoCredProv' }
$script:ShownText = @('Host', 'HttpProxyHost')
$script:UserSids = @('S-1-5-32-545', 'S-1-1-0', 'S-1-5-11', 'S-1-5-4')
function Open-DuoKey {
    param([string]$SubKey)
    $hklm = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Registry64)
    return $hklm.OpenSubKey($SubKey, $false)
}
$script:ReadKey = {
    param($SubKey)
    $key = Open-DuoKey $SubKey
    if ($null -eq $key) { return $null }
    try {
        $values = @{}
        foreach ($name in $key.GetValueNames()) { $values[$name] = $key.GetValue($name, $null, 'DoNotExpandEnvironmentNames') }
        return $values
    } finally { $key.Close() }
}
$script:ReadProducts = {
    foreach ($root in @('SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall')) {
        $key = Open-DuoKey $root
        if ($null -eq $key) { continue }
        try {
            foreach ($sub in $key.GetSubKeyNames()) {
                $entry = $key.OpenSubKey($sub, $false)
                if ($null -eq $entry) { continue }
                try {
                    $name = [string]$entry.GetValue('DisplayName', '')
                    if ($name -like 'Duo Authentication for Windows Logon*') {
                        [pscustomobject]@{ DisplayName = $name; DisplayVersion = [string]$entry.GetValue('DisplayVersion', '') }
                    }
                } finally { $entry.Close() }
            }
        } finally { $key.Close() }
    }
}
$script:UsersCanRead = {
    param($SubKey)
    $key = Open-DuoKey $SubKey
    if ($null -eq $key) { return $null }
    try {
        return (Test-DuoUsersCanRead @($key.GetAccessControl().GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])))
    } finally { $key.Close() }
}
function Test-DuoUsersCanRead {
    param($Rules)
    $allow = $false
    foreach ($rule in @($Rules)) {
        $read = ([int]$rule.RegistryRights -band [int][Security.AccessControl.RegistryRights]::QueryValues) -ne 0
        if (-not $read -or $script:UserSids -notcontains $rule.IdentityReference.Value) { continue }
        if ([string]$rule.AccessControlType -eq 'Deny') { return $false }
        $allow = $true
    }
    return $allow
}
function Get-DuoFingerprint {
    param([string]$Value)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $hash = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Value)) } finally { $sha.Dispose() }
    return ([BitConverter]::ToString($hash, 0, 4) -replace '-', '').ToLowerInvariant()
}
function ConvertTo-DuoValues {
    param($Values)
    $out = [ordered]@{}
    foreach ($name in @($Values.Keys | Sort-Object)) {
        $value = $Values[$name]
        if ($value -is [int] -or $value -is [long]) {
            $out[$name] = $value
        } elseif ($name -eq 'SKey') {
            $text = [string]$value
            $out[$name] = [ordered]@{ present = ($text.Length -gt 0); length = $text.Length; sha256prefix = (Get-DuoFingerprint $text) }
        } elseif ($name -eq 'IKey') {
            $text = [string]$value
            if ($text.Length -ge 12) { $out[$name] = $text.Substring(0, 4) + '...' + $text.Substring($text.Length - 4) } else { $out[$name] = [ordered]@{ length = $text.Length } }
        } elseif ($script:ShownText -contains $name) {
            $out[$name] = [string]$value
        } else {
            $out[$name] = [ordered]@{ length = ([string]$value).Length }
        }
    }
    return $out
}
function Invoke-DuoConfig {
    $report = [ordered]@{ version = '1'; timestamp = [datetime]::UtcNow.ToString('o'); status = 'ok'; products = @(); error = $null }
    try {
        foreach ($p in @(& $script:ReadProducts)) { $report.products += [ordered]@{ name = $p.DisplayName; version = $p.DisplayVersion } }
        foreach ($which in $script:DuoKeys.Keys) {
            $path = $script:DuoKeys[$which]
            $values = & $script:ReadKey $path
            if ($null -eq $values) {
                $report[$which] = [ordered]@{ exists = $false; values = $null; usersCanRead = $null }
            } else {
                $report[$which] = [ordered]@{ exists = $true; values = (ConvertTo-DuoValues $values); usersCanRead = (& $script:UsersCanRead $path) }
            }
        }
    } catch {
        $report.status = 'failed'
        $report.error = $_.Exception.GetType().Name
    }
    return ($report | ConvertTo-Json -Compress -Depth 5)
}
if ($env:RELIAN_DEPLOY_TEST -eq '1' -and $MyInvocation.InvocationName -eq '.') { return }
if ($Action -eq 'Uninstall') { Write-Output '{"status":"nothingToUninstall"}'; exit 0 }
if (@('Install', 'Update', 'Repair', 'Reinstall') -notcontains $Action) { [Console]::Error.WriteLine('Unsupported action.'); exit 1 }
$line = Invoke-DuoConfig
Write-Output $line
if ($line.Contains('"status":"ok"')) { exit 0 }
exit 1
