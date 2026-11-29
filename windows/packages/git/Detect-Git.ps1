$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
function Format-RelianGitVersion {
    param([version]$Version)
    $build = $Version.Build
    $revision = $Version.Revision
    if ($build -lt 0) { $build = 0 }
    if ($revision -lt 0) { $revision = 0 }
    return '{0}.{1}.{2}.{3}' -f $Version.Major, $Version.Minor, $build, $revision
}
function Convert-RelianGitVersionText {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) {
        return $null
    }
    $trimmed = $Text.Trim()
    if ($trimmed -match '^(\d+)\.(\d+)\.(\d+)\.windows\.(\d+)$') {
        $trimmed = '{0}.{1}.{2}.{3}' -f $Matches[1], $Matches[2], $Matches[3], $Matches[4]
    }
    try {
        return [version]$trimmed
    } catch {
        return 'invalid'
    }
}
function Get-RelianGitPropertyText {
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
function Get-RelianGitUninstallExe {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) {
        return ''
    }
    $quoted = [regex]::Match($Text, '"([^"]+)"')
    if ($quoted.Success) {
        return $quoted.Groups[1].Value
    }
    $token = ($Text.Trim() -split '\s+', 2)[0]
    if ([string]::IsNullOrWhiteSpace($token)) {
        return ''
    }
    return $token
}
function Find-RelianGitProduct {
    param(
        $Entries,
        [string]$CurrentVersion = ''
    )
    $best = $null
    $bestVersion = $null
    $sawInvalidVersion = $false
    $items = @()
    if ($null -ne $Entries) {
        $items = @($Entries)
    }
    foreach ($props in $items) {
        if ($null -eq $props) {
            continue
        }
        $candidate = $null
        $parsedVersion = $null
        try {
            $displayName = (Get-RelianGitPropertyText -Object $props -Name 'DisplayName').Trim()
            $publisher = (Get-RelianGitPropertyText -Object $props -Name 'Publisher').Trim()
            if ($displayName -ne 'Git' -or $publisher -ne 'The Git Development Community') {
                $candidate = $null
            } else {
                $versionText = (Get-RelianGitPropertyText -Object $props -Name 'DisplayVersion').Trim()
                $quiet = Get-RelianGitPropertyText -Object $props -Name 'QuietUninstallString'
                $uninstall = Get-RelianGitPropertyText -Object $props -Name 'UninstallString'
                $exe = Get-RelianGitUninstallExe -Text $quiet
                if ([string]::IsNullOrWhiteSpace($exe)) {
                    $exe = Get-RelianGitUninstallExe -Text $uninstall
                }
                $parsed = Convert-RelianGitVersionText -Text $versionText
                $formatted = ''
                if ($parsed -is [version]) {
                    $formatted = Format-RelianGitVersion -Version $parsed
                    $parsedVersion = [version]$formatted
                }
                $hasVersion = -not [string]::IsNullOrWhiteSpace($formatted)
                if (-not [string]::IsNullOrWhiteSpace($versionText) -and -not $hasVersion) {
                    $sawInvalidVersion = $true
                }
                $hasExe = -not [string]::IsNullOrWhiteSpace($exe)
                if ($hasVersion -or $hasExe) {
                    $candidate = [pscustomobject]@{ Version = $formatted; UninstallPath = $exe }
                }
            }
        } catch {
            $candidate = $null
            $parsedVersion = $null
        }
        if ($null -eq $candidate) {
            continue
        }
        if ($null -ne $parsedVersion) {
            if ($null -eq $bestVersion -or $parsedVersion.CompareTo($bestVersion) -gt 0) {
                $bestVersion = $parsedVersion
                $best = $candidate
            }
            continue
        }
        if ($null -eq $best) {
            $best = $candidate
        }
    }
    if ($null -ne $best) {
        return $best
    }
    if ($sawInvalidVersion) {
        return [pscustomobject]@{ Version = ''; UninstallPath = '' }
    }
    $parsedCurrent = Convert-RelianGitVersionText -Text $CurrentVersion
    if ($parsedCurrent -is [version]) {
        return [pscustomobject]@{
            Version       = (Format-RelianGitVersion -Version $parsedCurrent)
            UninstallPath = ''
        }
    }
    return [pscustomobject]@{ Version = ''; UninstallPath = '' }
}
function Test-RelianGitInstalled {
    param(
        $Entries,
        [string]$CurrentVersion = '',
        [string]$PinVersion = '2.56.0.2'
    )
    $pin = Convert-RelianGitVersionText -Text $PinVersion
    if ($pin -isnot [version]) {
        return $false
    }
    $product = Find-RelianGitProduct -Entries $Entries -CurrentVersion $CurrentVersion
    $installed = Convert-RelianGitVersionText -Text ([string]$product.Version)
    if ($installed -isnot [version]) {
        return $false
    }
    $candidate = [version](Format-RelianGitVersion -Version $installed)
    $required = [version](Format-RelianGitVersion -Version $pin)
    return $candidate.CompareTo($required) -ge 0
}
function Get-RelianGitUninstallEntries {
    $found = @()
    $roots = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'
    )
    foreach ($root in $roots) {
        if (-not (Test-Path -LiteralPath $root)) {
            continue
        }
        foreach ($key in @(Get-ChildItem -LiteralPath $root -ErrorAction SilentlyContinue)) {
            if ($null -eq $key) {
                continue
            }
            try {
                $props = Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction Stop
            } catch {
                continue
            }
            $found += $props
        }
    }
    return $found
}
function Get-RelianGitCurrentVersion {
    $versionKey = 'HKLM:\SOFTWARE\GitForWindows'
    if (-not (Test-Path -LiteralPath $versionKey)) {
        return ''
    }
    try {
        $versionProps = Get-ItemProperty -LiteralPath $versionKey -ErrorAction Stop
    } catch {
        return ''
    }
    return (Get-RelianGitPropertyText -Object $versionProps -Name 'CurrentVersion').Trim()
}
if ($env:RELIAN_DEPLOY_TEST -eq '1') {
    return
}
$present = $false
try {
    $present = [bool](Test-RelianGitInstalled -Entries (Get-RelianGitUninstallEntries) -CurrentVersion (Get-RelianGitCurrentVersion) -PinVersion '2.56.0.2')
} catch {
    $present = $false
}
if ($present) {
    Write-Output 'Relian Git for Windows'
    exit 0
}
exit 1
