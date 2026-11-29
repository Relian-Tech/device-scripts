$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
function Convert-RelianAutoElevateVersionText {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) {
        return $null
    }
    try {
        $parsed = [version]($Text.Trim())
    } catch {
        return 'invalid'
    }
    $build = $parsed.Build
    $revision = $parsed.Revision
    if ($build -lt 0) { $build = 0 }
    if ($revision -lt 0) { $revision = 0 }
    return [version]::new($parsed.Major, $parsed.Minor, $build, $revision)
}
function Get-RelianAutoElevatePropertyText {
    param(
        $Object,
        [string]$Name
    )
    if ($null -eq $Object) {
        return ''
    }
    $names = @($Object.PSObject.Properties.Name)
    if ($names -notcontains $Name) {
        return ''
    }
    return [string]$Object.$Name
}
function Test-RelianAutoElevateVersionAtPin {
    param(
        [string]$VersionText,
        [string]$PinVersion
    )
    $parsed = Convert-RelianAutoElevateVersionText -Text $VersionText
    $pin = Convert-RelianAutoElevateVersionText -Text $PinVersion
    if ($parsed -isnot [version] -or $pin -isnot [version]) {
        return $false
    }
    return $parsed.CompareTo($pin) -ge 0
}
function Test-RelianAutoElevateEntry {
    param(
        $Entry,
        [string]$PinVersion
    )
    $displayName = (Get-RelianAutoElevatePropertyText -Object $Entry -Name 'DisplayName').Trim()
    if ($displayName -ne 'AutoElevate') {
        return $false
    }
    $versionText = (Get-RelianAutoElevatePropertyText -Object $Entry -Name 'DisplayVersion').Trim()
    return Test-RelianAutoElevateVersionAtPin -VersionText $versionText -PinVersion $PinVersion
}
function Test-RelianAutoElevateInstalled {
    param(
        $Entries,
        [string]$PinVersion = '2.11.1959'
    )
    foreach ($entry in @($Entries)) {
        if ($null -eq $entry) {
            continue
        }
        $matched = $false
        try {
            $matched = [bool](Test-RelianAutoElevateEntry -Entry $entry -PinVersion $PinVersion)
        } catch {
            $matched = $false
        }
        if ($matched) {
            return $true
        }
    }
    return $false
}
function Get-RelianAutoElevateUninstallEntries {
    $found = [System.Collections.Generic.List[object]]::new()
    $roots = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'
    )
    foreach ($root in $roots) {
        $keys = @()
        try {
            if (-not (Test-Path -LiteralPath $root)) {
                continue
            }
            $keys = @(Get-ChildItem -LiteralPath $root -ErrorAction SilentlyContinue)
        } catch {
            continue
        }
        foreach ($key in $keys) {
            if ($null -eq $key) {
                continue
            }
            try {
                $props = Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction Stop
            } catch {
                continue
            }
            $found.Add($props)
        }
    }
    return $found.ToArray()
}
function Test-RelianAutoElevateRegistration {
    param($Values)
    if ($null -eq $Values) {
        return $false
    }
    foreach ($name in @('LicenseKey', 'CompanyName', 'LocationName')) {
        if ([string]::IsNullOrWhiteSpace([string]$Values[$name])) {
            return $false
        }
    }
    return $true
}
function Get-RelianAutoElevateRegistrationValues {
    $values = @{}
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Registry64)
    try {
        $key = $base.OpenSubKey('SOFTWARE\AutoElevate')
        if ($null -eq $key) {
            return $values
        }
        try {
            foreach ($name in @('LicenseKey', 'CompanyName', 'LocationName')) {
                $values[$name] = [string]$key.GetValue($name, '')
            }
        } finally {
            $key.Dispose()
        }
    } finally {
        $base.Dispose()
    }
    return $values
}
function Test-RelianAutoElevateService {
    return $null -ne (Get-Service -Name 'AutoElevateAgent' -ErrorAction SilentlyContinue)
}
if ($env:RELIAN_DEPLOY_TEST -eq '1') {
    return
}
$present = $false
try {
    $present = [bool](Test-RelianAutoElevateInstalled -Entries @(Get-RelianAutoElevateUninstallEntries)) -and
        [bool](Test-RelianAutoElevateRegistration -Values (Get-RelianAutoElevateRegistrationValues)) -and
        [bool](Test-RelianAutoElevateService)
} catch {
    $present = $false
}
if ($present) {
    Write-Output 'Relian AutoElevate'
    exit 0
}
exit 1
