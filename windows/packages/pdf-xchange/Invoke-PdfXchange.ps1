[CmdletBinding()]
param(
    [string]$DeploymentType,
    [string]$Action,
    [string]$PinVersion,
    [string]$InstallerUrl = 'https://downloads.pdf-xchange.com/11.1.2.0/ProV11.x64.msi',
    [string]$InstallerSha256 = '1d6b02f35cd50c65029dbc780f1755f2a72700805faa553097784d77c5de3fb1',
    [string]$InstallerPath = '',
    [string]$CancelPath = '',
    [string]$MarkerRoot = ''
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
function Format-PdfXchangeVersion {
    param([version]$Version)
    $build = $Version.Build
    $revision = $Version.Revision
    if ($build -lt 0) { $build = 0 }
    if ($revision -lt 0) { $revision = 0 }
    return '{0}.{1}.{2}.{3}' -f $Version.Major, $Version.Minor, $build, $revision
}
function Convert-PdfXchangeVersionText {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) {
        return $null
    }
    try {
        return [version]($Text.Trim())
    } catch {
        return 'invalid'
    }
}
function Convert-PdfXchangeComparableVersion {
    param([version]$Version)
    return [version](Format-PdfXchangeVersion -Version $Version)
}
function Test-PdfXchangeFullyQualifiedPath {
    param([string]$Path)
    return $Path -match '^([A-Za-z]:[\\/]|\\\\[^\\/]+[\\/][^\\/]+)'
}
function Resolve-PdfXchangeInstallerPath {
    param([string]$Path, [string]$Base)
    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $null
    }
    if (Test-PdfXchangeFullyQualifiedPath -Path $Path) {
        return [System.IO.Path]::GetFullPath($Path)
    }
    if ($Path -match '^([\\/]|[A-Za-z]:)') {
        return $null
    }
    return [System.IO.Path]::GetFullPath((Join-Path $Base $Path))
}
function New-PdfXchangePlan {
    param(
        $ExitCode = $null,
        [string]$RunInstaller = '',
        [string]$WriteMarker = '',
        [bool]$ClearMarker = $false
    )
    return [pscustomobject]@{
        ExitCode     = $ExitCode
        RunInstaller = $RunInstaller
        WriteMarker  = $WriteMarker
        ClearMarker  = $ClearMarker
    }
}
function Get-PdfXchangePlan {
    param(
        [string]$Action,
        [string]$PinVersion,
        [string]$InstalledVersion,
        [string]$MarkerVersion
    )
    if ([string]::IsNullOrWhiteSpace($PinVersion)) {
        return New-PdfXchangePlan -ExitCode 0
    }
    $pin = Convert-PdfXchangeVersionText -Text $PinVersion
    if ($pin -eq 'invalid' -or $null -eq $pin) {
        return New-PdfXchangePlan -ExitCode 1
    }
    if ($Action -eq 'Reinstall') {
        return New-PdfXchangePlan -ExitCode 1
    }
    $installed = Convert-PdfXchangeVersionText -Text $InstalledVersion
    $marker = Convert-PdfXchangeVersionText -Text $MarkerVersion
    if ($Action -eq 'Uninstall') {
        $present = -not [string]::IsNullOrWhiteSpace($InstalledVersion)
        $hasMarker = -not [string]::IsNullOrWhiteSpace($MarkerVersion)
        if (-not $present -and -not $hasMarker) {
            return New-PdfXchangePlan -ExitCode 0
        }
        if (-not $present) {
            return New-PdfXchangePlan -ClearMarker $true
        }
        return New-PdfXchangePlan -RunInstaller 'uninstall' -ClearMarker $true
    }
    if ($installed -eq 'invalid' -or $marker -eq 'invalid') {
        return New-PdfXchangePlan -ExitCode 1
    }
    $normalized = $Action
    if ($Action -eq 'Update') {
        $normalized = 'Install'
    }
    $installedText = ''
    if ($null -ne $installed) {
        $installedText = Format-PdfXchangeVersion -Version $installed
    }
    $markerText = ''
    if ($null -ne $marker) {
        $markerText = Format-PdfXchangeVersion -Version $marker
    }
    $pinText = Format-PdfXchangeVersion -Version $pin
    $installedCompare = $null
    if ($null -ne $installed) {
        $installedCompare = Convert-PdfXchangeComparableVersion -Version $installed
    }
    $pinCompare = Convert-PdfXchangeComparableVersion -Version $pin
    if ($normalized -eq 'Install') {
        if ($null -eq $installed) {
            return New-PdfXchangePlan -RunInstaller 'install'
        }
        $compared = $installedCompare.CompareTo($pinCompare)
        if ($compared -lt 0) {
            return New-PdfXchangePlan -RunInstaller 'install'
        }
        $write = ''
        if ($compared -gt 0) {
            if ($markerText -cne $installedText) {
                $write = $installedText
            }
        } elseif ($markerText -cne $pinText) {
            return New-PdfXchangePlan -RunInstaller 'install'
        }
        if ([string]::IsNullOrWhiteSpace($write)) {
            return New-PdfXchangePlan -ExitCode 0
        }
        return New-PdfXchangePlan -WriteMarker $write
    }
    if ($normalized -eq 'Repair') {
        if ($null -eq $installed) {
            return New-PdfXchangePlan -RunInstaller 'install'
        }
        if ($installedCompare.CompareTo($pinCompare) -gt 0) {
            $write = ''
            if ($markerText -cne $installedText) {
                $write = $installedText
            }
            if ([string]::IsNullOrWhiteSpace($write)) {
                return New-PdfXchangePlan -ExitCode 0
            }
            return New-PdfXchangePlan -WriteMarker $write
        }
        if ($installedCompare.CompareTo($pinCompare) -eq 0) {
            return New-PdfXchangePlan -RunInstaller 'repair'
        }
        return New-PdfXchangePlan -RunInstaller 'install'
    }
    return New-PdfXchangePlan -ExitCode 1
}
$script:PdfXchangeErrorLog = [System.Collections.Generic.List[string]]::new()
$script:PdfXchangeNoteLog = [System.Collections.Generic.List[string]]::new()
function Add-PdfXchangeError {
    param([string]$Message)
    if ($null -eq $script:PdfXchangeErrorLog) {
        $script:PdfXchangeErrorLog = [System.Collections.Generic.List[string]]::new()
    }
    $script:PdfXchangeErrorLog.Add($Message)
    if ($env:RELIAN_DEPLOY_TEST -ne '1') {
        [Console]::Error.WriteLine($Message)
    }
}
function Test-PdfXchangeUrlHasUserInfo {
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
function Test-PdfXchangeCancelled {
    param([string]$CancelPath)
    if ($env:RELIAN_DEPLOY_CANCEL -eq '1') {
        return $true
    }
    if ([string]::IsNullOrWhiteSpace($CancelPath)) {
        return $false
    }
    return [bool](Test-Path -LiteralPath $CancelPath)
}
function Get-PdfXchangeHttpStatus {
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
function Test-PdfXchangeSocketIsTransient {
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
function Test-PdfXchangeTransientTransport {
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
        if ($current -is [System.TimeoutException] -or (Test-PdfXchangeSocketIsTransient -Exception $current)) {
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
function Test-PdfXchangeDownloadIsTransient {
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
    $status = Get-PdfXchangeHttpStatus -Exception $exception
    if ($null -ne $status) {
        return @(408, 429, 500, 502, 503, 504) -contains $status
    }
    return [bool](Test-PdfXchangeTransientTransport -Exception $exception)
}
function Test-PdfXchangePinHash {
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
function Save-PdfXchangePayload {
    param(
        [string]$Url,
        [string]$Destination,
        [string]$Sha256,
        [string]$Label,
        [string]$CancelPath
    )
    if ([string]::IsNullOrWhiteSpace($Sha256)) {
        return 0
    }
    if (Test-PdfXchangeUrlHasUserInfo -Url $Url) {
        Add-PdfXchangeError -Message "refusing a URL that contains userinfo for $Label"
        return 1
    }
    if (-not (Test-PdfXchangePinHash -Sha256 $Sha256)) {
        Add-PdfXchangeError -Message "invalid hash for $Label"
        return 1
    }
    $expected = $Sha256.Trim()
    $delays = @(5, 20)
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        if (Test-PdfXchangeCancelled -CancelPath $CancelPath) {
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
                Add-PdfXchangeError -Message "hash mismatch for $Label"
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
            $status = Get-PdfXchangeHttpStatus -Exception $thrown.Exception
            $transient = [bool](Test-PdfXchangeDownloadIsTransient -ErrorRecord $thrown)
        }
        if (-not $transient -or $attempt -eq 3) {
            if ($null -ne $status) {
                Add-PdfXchangeError -Message "download failed with HTTP $status for $Label"
            } elseif ($null -eq $thrown) {
                Add-PdfXchangeError -Message "download wrote no file for $Label"
            } else {
                Add-PdfXchangeError -Message "download failed for $Label"
            }
            return 1
        }
        if (Test-PdfXchangeCancelled -CancelPath $CancelPath) {
            return 130
        }
        [void](& $script:RetryDelay -Seconds $delays[$attempt - 1])
        if (Test-PdfXchangeCancelled -CancelPath $CancelPath) {
            return 130
        }
    }
    Add-PdfXchangeError -Message "download failed for $Label"
    return 1
}
function Get-PdfXchangeMarkerPath {
    param([string]$Root)
    return Join-Path $Root 'marker.txt'
}
function Read-PdfXchangeMarkerVersion {
    param([string]$Root)
    if ([string]::IsNullOrWhiteSpace($Root)) {
        return ''
    }
    $path = Get-PdfXchangeMarkerPath -Root $Root
    if (-not (Test-Path -LiteralPath $path)) {
        return ''
    }
    return ([System.IO.File]::ReadAllText($path)).Trim()
}
function Write-PdfXchangeMarker {
    param(
        [string]$Root,
        [string]$Version
    )
    if (-not (Test-Path -LiteralPath $Root)) {
        New-Item -ItemType Directory -Path $Root -Force | Out-Null
    }
    $path = Get-PdfXchangeMarkerPath -Root $Root
    [System.IO.File]::WriteAllText($path, $Version)
}
function Remove-PdfXchangeMarker {
    param([string]$Root)
    if ([string]::IsNullOrWhiteSpace($Root)) {
        return
    }
    $path = Get-PdfXchangeMarkerPath -Root $Root
    if (Test-Path -LiteralPath $path) {
        Remove-Item -LiteralPath $path -Force
    }
}
function Get-PdfXchangeDefaultMarkerRoot {
    $programData = $env:ProgramData
    if ([string]::IsNullOrWhiteSpace($programData)) {
        $programData = [Environment]::GetFolderPath('CommonApplicationData')
    }
    if ([string]::IsNullOrWhiteSpace($programData)) {
        $programData = [System.IO.Path]::GetTempPath()
    }
    return Join-Path $programData 'Relian\pdf-xchange'
}
function Get-PdfXchangePropertyText {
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
function Get-PdfXchangeProductCodeText {
    param(
        [string]$KeyName,
        [string]$UninstallText
    )
    $pattern = '\{[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\}'
    $match = [regex]::Match($UninstallText, $pattern)
    if ($match.Success) {
        return $match.Value
    }
    if ($KeyName -match "^$pattern$") {
        return $KeyName
    }
    return ''
}
function Test-PdfXchangeX64EditionName {
    param([string]$Name)
    return $Name -ceq 'PDF-XChange PRO'
}
function Test-PdfXchangePublisher {
    param([string]$Publisher)
    if ([string]::IsNullOrWhiteSpace($Publisher)) {
        return $true
    }
    return $Publisher -match '^(PDF-XChange|Tracker Software)'
}
function Find-PdfXchangeRegistryProduct {
    $complete = $null
    $completeVersion = $null
    $partial = $null
    $roots = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'
    )
    foreach ($root in $roots) {
        if (-not (Test-Path -LiteralPath $root)) {
            continue
        }
        foreach ($key in @(Get-ChildItem -LiteralPath $root -ErrorAction SilentlyContinue)) {
            $props = $null
            try {
                $props = Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction Stop
            } catch {
                continue
            }
            $displayName = (Get-PdfXchangePropertyText -Object $props -Name 'DisplayName').Trim()
            if (-not (Test-PdfXchangeX64EditionName -Name $displayName)) {
                continue
            }
            $publisher = (Get-PdfXchangePropertyText -Object $props -Name 'Publisher').Trim()
            if (-not (Test-PdfXchangePublisher -Publisher $publisher)) {
                continue
            }
            $versionText = (Get-PdfXchangePropertyText -Object $props -Name 'DisplayVersion').Trim()
            $uninstallText = (Get-PdfXchangePropertyText -Object $props -Name 'UninstallString') + ' ' + (Get-PdfXchangePropertyText -Object $props -Name 'QuietUninstallString')
            $code = Get-PdfXchangeProductCodeText -KeyName $key.PSChildName -UninstallText $uninstallText
            $parsed = Convert-PdfXchangeVersionText -Text $versionText
            $formatted = ''
            if ($parsed -is [version]) {
                $formatted = Format-PdfXchangeVersion -Version $parsed
            }
            $hasVersion = -not [string]::IsNullOrWhiteSpace($formatted)
            $hasCode = -not [string]::IsNullOrWhiteSpace($code)
            $entry = [pscustomobject]@{ Version = $formatted; ProductCode = $code }
            if ($hasVersion -and $hasCode) {
                $candidate = Convert-PdfXchangeComparableVersion -Version $parsed
                if ($null -eq $complete -or $candidate.CompareTo($completeVersion) -gt 0) {
                    $complete = $entry
                    $completeVersion = $candidate
                }
                continue
            }
            if ($null -eq $partial -and ($hasVersion -or $hasCode)) {
                $partial = $entry
            }
        }
    }
    if ($null -ne $complete) {
        return $complete
    }
    if ($null -ne $partial) {
        return $partial
    }
    return [pscustomobject]@{ Version = ''; ProductCode = '' }
}
function Get-PdfXchangeRegistryProduct {
    try {
        return Find-PdfXchangeRegistryProduct
    } catch {
        return [pscustomobject]@{ Version = ''; ProductCode = '' }
    }
}
function Test-PdfXchangeFullAcrobat {
    param(
        [string[]]$DisplayNames = @(),
        [string[]]$PackageLevels = @()
    )
    $levels = @($PackageLevels | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    foreach ($level in $levels) {
        $parsed = 0
        if ([int]::TryParse($level.Trim(), [ref]$parsed) -and $parsed -gt 1) {
            return $true
        }
    }
    foreach ($raw in $DisplayNames) {
        if ([string]::IsNullOrWhiteSpace($raw)) {
            continue
        }
        $name = $raw.Trim()
        if (-not $name.StartsWith('Adobe Acrobat', [System.StringComparison]::Ordinal) -or
            $name.StartsWith('Adobe Acrobat Reader', [System.StringComparison]::Ordinal)) {
            continue
        }
        if ($name -notmatch '64-bit') {
            return $true
        }
        if ($levels.Count -eq 0) {
            return $true
        }
    }
    return $false
}
function Find-PdfXchangeFullAcrobat {
    $names = [System.Collections.Generic.List[string]]::new()
    foreach ($root in @(
            'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
            'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'
        )) {
        if (-not (Test-Path -LiteralPath $root)) {
            continue
        }
        foreach ($key in @(Get-ChildItem -LiteralPath $root -ErrorAction Stop)) {
            $props = Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction Stop
            $names.Add((Get-PdfXchangePropertyText -Object $props -Name 'DisplayName'))
        }
    }
    $levels = [System.Collections.Generic.List[string]]::new()
    foreach ($path in @(
            'HKLM:\SOFTWARE\Adobe\Adobe Acrobat\DC\Installer',
            'HKLM:\SOFTWARE\WOW6432Node\Adobe\Adobe Acrobat\DC\Installer'
        )) {
        if (Test-Path -LiteralPath $path) {
            $props = Get-ItemProperty -LiteralPath $path -ErrorAction Stop
            $levels.Add((Get-PdfXchangePropertyText -Object $props -Name 'SCAPackageLevel'))
        }
    }
    return Test-PdfXchangeFullAcrobat -DisplayNames $names.ToArray() -PackageLevels $levels.ToArray()
}
function Write-PdfXchangeNote {
    param([string]$Message)
    if ($null -eq $script:PdfXchangeNoteLog) {
        $script:PdfXchangeNoteLog = [System.Collections.Generic.List[string]]::new()
    }
    $script:PdfXchangeNoteLog.Add($Message)
    if ($env:RELIAN_DEPLOY_TEST -ne '1') {
        [Console]::Out.WriteLine($Message)
    }
}
function Get-PdfXchangeMsiArgumentList {
    param(
        [string]$Mode,
        [string]$InstallerPath,
        [string]$ProductCode,
        [string]$Organization = '',
        [string]$UserMail = '',
        [bool]$KeepPdfDefault = $false
    )
    if ($Mode -eq 'uninstall') {
        if ([string]::IsNullOrWhiteSpace($ProductCode)) {
            return $null
        }
        return @('/x', $ProductCode, '/qn', '/norestart')
    }
    if ([string]::IsNullOrWhiteSpace($InstallerPath)) {
        return $null
    }
    $list = @('/i', ('"{0}"' -f $InstallerPath), '/qn', '/norestart', 'DESKTOP_SHORTCUTS="0"', 'NOUPDATER="1"')
    if (-not [string]::IsNullOrWhiteSpace($Organization)) {
        $list += ('ORGANIZATION="{0}"' -f $Organization)
    }
    if (-not [string]::IsNullOrWhiteSpace($UserMail)) {
        $list += ('USERMAIL="{0}"' -f $UserMail)
    }
    if ($KeepPdfDefault) {
        $list += 'SET_AS_DEFAULT="0"'
    }
    if ($Mode -eq 'repair') {
        $list += @('REINSTALL=ALL', 'REINSTALLMODE=vomus')
    }
    return $list
}
function Get-PdfXchangeKeyFileBytes {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) {
        return $null
    }
    $compact = [regex]::Replace($Text, '\s', '')
    if ($compact.Length -gt 87384) {
        return $null
    }
    try {
        $bytes = [Convert]::FromBase64String($compact)
    } catch {
        return $null
    }
    if ($bytes.Length -lt 1 -or $bytes.Length -gt 65536) {
        return $null
    }
    return ,$bytes
}
function Pop-PdfXchangeEnvironmentSecret {
    param([string]$Name)
    $value = [System.Environment]::GetEnvironmentVariable($Name)
    Remove-Item -LiteralPath ('Env:' + $Name) -ErrorAction SilentlyContinue
    return [string]$value
}
function Get-PdfXchangeRegistrationText {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) {
        return ''
    }
    $value = $Text.Trim()
    if ($value.Length -gt 128 -or $value -match '["\p{C}]') {
        return $null
    }
    return $value
}
function Get-PdfXchangeVaultArgumentList {
    param([string]$KeyFilePath)
    if ([string]::IsNullOrWhiteSpace($KeyFilePath) -or $KeyFilePath.Contains('"')) {
        return $null
    }
    return @('/AddKeys', ('"{0}"' -f $KeyFilePath), '/M', '/S')
}
function Test-PdfXchangeMsiSucceeded {
    param([int]$Code)
    return $Code -eq 0 -or $Code -eq 3010
}
function Get-PdfXchangeMarkerAfterInstall {
    param([string]$PinVersion)
    $afterText = ''
    try {
        $afterText = [string](& $script:GetInstalledPdfXchangeVersion)
    } catch {
        $afterText = ''
    }
    $after = Convert-PdfXchangeVersionText -Text $afterText
    $pin = Convert-PdfXchangeVersionText -Text $PinVersion
    if ($after -is [version] -and $pin -is [version] -and (Convert-PdfXchangeComparableVersion -Version $after).CompareTo((Convert-PdfXchangeComparableVersion -Version $pin)) -ge 0) {
        return Format-PdfXchangeVersion -Version $after
    }
    if ($pin -is [version]) {
        return Format-PdfXchangeVersion -Version $pin
    }
    return ''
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
$script:GetInstalledPdfXchangeVersion = {
    return [string](Get-PdfXchangeRegistryProduct).Version
}
$script:GetPdfXchangeProductCode = {
    return [string](Get-PdfXchangeRegistryProduct).ProductCode
}
$script:TestFullAcrobat = {
    return [bool](Find-PdfXchangeFullAcrobat)
}
$script:InvokeMsiExec = {
    param($Mode, $InstallerPath, $ProductCode, $Organization, $UserMail, $KeepPdfDefault = $false)
    $argumentList = Get-PdfXchangeMsiArgumentList -Mode $Mode -InstallerPath $InstallerPath -ProductCode $ProductCode -Organization $Organization -UserMail $UserMail -KeepPdfDefault ([bool]$KeepPdfDefault)
    if ($null -eq $argumentList) {
        return 1
    }
    $exe = 'msiexec.exe'
    if (-not [string]::IsNullOrWhiteSpace($env:SystemRoot)) {
        $exe = Join-Path $env:SystemRoot 'System32\msiexec.exe'
    }
    $process = Start-Process -FilePath $exe -ArgumentList $argumentList -Wait -PassThru -WindowStyle Hidden
    if ($null -eq $process) {
        return 1
    }
    return [int]$process.ExitCode
}
$script:InvokeXcVault = {
    param($KeyFilePath)
    $argumentList = Get-PdfXchangeVaultArgumentList -KeyFilePath $KeyFilePath
    if ($null -eq $argumentList) {
        return 1
    }
    $exe = Join-Path $env:ProgramFiles 'PDF-XChange\Vault\XCVault.exe'
    if (-not (Test-Path -LiteralPath $exe)) {
        return 1
    }
    $process = Start-Process -FilePath $exe -ArgumentList $argumentList -Wait -PassThru -WindowStyle Hidden
    if ($null -eq $process) {
        return 1
    }
    return [int]$process.ExitCode
}
$script:NewPdfXchangeAdminAcl = {
    $acl = New-Object System.Security.AccessControl.DirectorySecurity
    $acl.SetOwner([System.Security.Principal.SecurityIdentifier]'S-1-5-32-544')
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($sid in @('S-1-5-18', 'S-1-5-32-544')) {
        $acl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new([System.Security.Principal.SecurityIdentifier]$sid, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow'))
    }
    return $acl
}
$script:CreatePdfXchangeDirectory = {
    param($Path, $Acl)
    $directory = [System.IO.DirectoryInfo]::new($Path)
    if ($PSVersionTable.PSEdition -eq 'Core') {
        [System.IO.FileSystemAclExtensions]::Create($directory, $Acl)
    } else {
        $directory.Create($Acl)
    }
}
$script:GetPdfXchangeParentAcl = {
    param($Path)
    $sidType = [System.Security.Principal.SecurityIdentifier]
    $acl = Get-Acl -LiteralPath $Path
    $rules = foreach ($rule in $acl.GetAccessRules($true, $true, $sidType)) {
        [pscustomobject]@{
            Sid         = $rule.IdentityReference.Value
            Rights      = [long][int]$rule.FileSystemRights
            Type        = [string]$rule.AccessControlType
            InheritOnly = [bool]($rule.PropagationFlags -band [System.Security.AccessControl.PropagationFlags]::InheritOnly)
        }
    }
    return [pscustomobject]@{ Owner = $acl.GetOwner($sidType).Value; Rules = @($rules) }
}
function Test-PdfXchangeAdminOnlyAcl {
    param($Acl)
    $admins = @('S-1-5-18', 'S-1-5-32-544')
    if ($null -eq $Acl -or $admins -notcontains [string]$Acl.Owner) {
        return $false
    }
    foreach ($rule in @($Acl.Rules)) {
        if ([string]$rule.Type -ne 'Allow' -or [bool]$rule.InheritOnly -or $admins -contains [string]$rule.Sid) {
            continue
        }
        if (([long]$rule.Rights -band 0x100D0040) -ne 0) {
            return $false
        }
    }
    return $true
}
function New-PdfXchangeRestrictedDirectory {
    param([string]$Path)
    if (Test-Path -LiteralPath $Path) {
        throw 'directory already exists'
    }
    $parent = Split-Path -Parent $Path
    if (-not (Test-PdfXchangeAdminOnlyAcl -Acl (& $script:GetPdfXchangeParentAcl -Path $parent))) {
        throw "$parent is not limited to SYSTEM and Administrators"
    }
    $acl = & $script:NewPdfXchangeAdminAcl
    & $script:CreatePdfXchangeDirectory -Path $Path -Acl $acl
}
$script:SetPdfXchangePolicy = {
    foreach ($item in @(
            @{ Path = 'HKLM:\SOFTWARE\Policies\Tracker Software\Vault'; Name = 'b.AutoActivate' },
            @{ Path = 'HKLM:\SOFTWARE\Policies\Tracker Software\Updater\General'; Name = 'b.Disabled' }
        )) {
        if (-not (Test-Path -LiteralPath $item.Path)) {
            New-Item -Path $item.Path -Force | Out-Null
        }
        New-ItemProperty -LiteralPath $item.Path -Name $item.Name -PropertyType DWord -Value 1 -Force | Out-Null
    }
}
function Invoke-PdfXchangeAction {
    param(
        [string]$DeploymentType,
        [string]$Action,
        [string]$PinVersion,
        [string]$InstallerUrl,
        [string]$InstallerSha256,
        [string]$CancelPath,
        [string]$MarkerRoot,
        [string]$InstallerPath = '',
        [string]$KeyFileText = '',
        [string]$KeyDataText = '',
        [string]$OrganizationText = '',
        [string]$UserMailText = ''
    )
    $localInstaller = -not [string]::IsNullOrWhiteSpace($InstallerPath)
    if ([string]::IsNullOrWhiteSpace($InstallerSha256) -and -not $localInstaller) {
        return 0
    }
    if ([string]::IsNullOrWhiteSpace($PinVersion)) {
        return 0
    }
    $hashToCheck = $InstallerSha256
    if ($localInstaller -and $null -ne $hashToCheck) {
        $hashToCheck = $hashToCheck.ToLowerInvariant()
    }
    if ($null -eq $hashToCheck -or -not (Test-PdfXchangePinHash -Sha256 $hashToCheck)) {
        Add-PdfXchangeError -Message 'invalid hash for installer'
        return 1
    }
    if ($Action -ne 'Uninstall' -and (Test-PdfXchangeUrlHasUserInfo -Url $InstallerUrl)) {
        Add-PdfXchangeError -Message 'refusing a URL that contains userinfo for installer'
        return 1
    }
    if ([string]::IsNullOrWhiteSpace($MarkerRoot)) {
        $MarkerRoot = Get-PdfXchangeDefaultMarkerRoot
    }
    $installed = ''
    try {
        $installed = [string](& $script:GetInstalledPdfXchangeVersion)
    } catch {
        Add-PdfXchangeError -Message 'could not read the installed PDF-XChange version'
        return 1
    }
    $marker = Read-PdfXchangeMarkerVersion -Root $MarkerRoot
    $plan = Get-PdfXchangePlan -Action $Action -PinVersion $PinVersion -InstalledVersion $installed -MarkerVersion $marker
    if ($null -ne $plan.ExitCode) {
        return [int]$plan.ExitCode
    }
    if (Test-PdfXchangeCancelled -CancelPath $CancelPath) {
        return 130
    }
    $keyFileBytes = $null
    $organization = ''
    $userMail = ''
    if ($plan.RunInstaller -in @('install', 'repair')) {
        if ([string]::IsNullOrWhiteSpace($KeyFileText) -and -not [string]::IsNullOrWhiteSpace($KeyDataText)) {
            Add-PdfXchangeError -Message 'PdfXchangeKeyData is no longer read: XCVault would put the key on its command line. Set PdfXchangeKeyFile to the base64 of the .xcvault KeyFile instead'
            return 1
        }
        $keyFileBytes = Get-PdfXchangeKeyFileBytes -Text $KeyFileText
        if ($null -eq $keyFileBytes) {
            Add-PdfXchangeError -Message 'licence KeyFile missing in PdfXchangeKeyFile, not base64, or larger than 64 KB'
            return 1
        }
        $organization = Get-PdfXchangeRegistrationText -Text $OrganizationText
        $userMail = Get-PdfXchangeRegistrationText -Text $UserMailText
        if ($null -eq $organization -or $null -eq $userMail) {
            Add-PdfXchangeError -Message 'organization or e-mail contains a quote or control character'
            return 1
        }
    }
    $cache = ''
    $keyDir = ''
    $stageDir = ''
    try {
        if ($plan.RunInstaller -in @('install', 'repair')) {
            $cache = Join-Path ([System.IO.Path]::GetTempPath()) ('relian-pdf-xchange-' + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path $cache -Force | Out-Null
            if ([string]::IsNullOrWhiteSpace($InstallerPath)) {
                $msiPath = Join-Path $cache 'ProV11.x64.msi'
                $downloaded = [int](Save-PdfXchangePayload -Url $InstallerUrl -Destination $msiPath -Sha256 $InstallerSha256 -Label 'installer' -CancelPath $CancelPath)
                if ($downloaded -ne 0) {
                    return $downloaded
                }
            } else {
                if (-not (Test-Path -LiteralPath $InstallerPath -PathType Leaf)) {
                    Add-PdfXchangeError -Message 'installer file not found'
                    return 1
                }
                $stageDir = Join-Path ([System.IO.Path]::GetTempPath()) ('relian-pdf-xchange-msi-' + [guid]::NewGuid().ToString('n'))
                try {
                    New-PdfXchangeRestrictedDirectory -Path $stageDir
                } catch {
                    Add-PdfXchangeError -Message ('could not create the restricted installer folder: ' + $_.Exception.Message)
                    return 1
                }
                $msiPath = Join-Path $stageDir 'ProV11.x64.msi'
                Copy-Item -LiteralPath $InstallerPath -Destination $msiPath -Force
                $actual = (Get-FileHash -Algorithm SHA256 -LiteralPath $msiPath).Hash.ToLowerInvariant()
                if (-not $actual.Equals($InstallerSha256.Trim(), [System.StringComparison]::OrdinalIgnoreCase)) {
                    Add-PdfXchangeError -Message 'hash mismatch for installer'
                    return 1
                }
            }
            if (Test-PdfXchangeCancelled -CancelPath $CancelPath) {
                return 130
            }
            $keepPdfDefault = $true
            try {
                $keepPdfDefault = [bool](& $script:TestFullAcrobat)
            } catch {
                $keepPdfDefault = $true
            }
            if ($keepPdfDefault) {
                Write-PdfXchangeNote -Message 'Adobe Acrobat found: msiexec gets SET_AS_DEFAULT="0" and the .pdf default is left alone'
            } else {
                Write-PdfXchangeNote -Message 'Adobe Acrobat not found: msiexec uses the MSI association defaults'
            }
            $result = & $script:InvokeMsiExec -Mode $plan.RunInstaller -InstallerPath $msiPath -ProductCode '' -Organization $organization -UserMail $userMail -KeepPdfDefault $keepPdfDefault
            if ($null -eq $result -or -not (Test-PdfXchangeMsiSucceeded -Code ([int]$result))) {
                Add-PdfXchangeError -Message 'installer failed'
                return 1
            }
            $keyDir = Join-Path ([System.IO.Path]::GetTempPath()) ('relian-pdf-xchange-key-' + [guid]::NewGuid().ToString('n'))
            try {
                New-PdfXchangeRestrictedDirectory -Path $keyDir
            } catch {
                Add-PdfXchangeError -Message ('could not create the restricted licence folder: ' + $_.Exception.Message)
                return 1
            }
            $keyFile = Join-Path $keyDir 'Personal.xcvault'
            [System.IO.File]::WriteAllBytes($keyFile, [byte[]]$keyFileBytes)
            $vault = & $script:InvokeXcVault -KeyFilePath $keyFile
            if ($null -eq $vault -or [int]$vault -ne 0) {
                Add-PdfXchangeError -Message 'XCVault could not add the licence key'
                return 1
            }
            try {
                Remove-Item -LiteralPath $keyDir -Recurse -Force -ErrorAction Stop
            } catch {
                Add-PdfXchangeError -Message 'could not remove the licence folder'
                return 1
            }
            & $script:SetPdfXchangePolicy
            $write = Get-PdfXchangeMarkerAfterInstall -PinVersion $PinVersion
            if ([string]::IsNullOrWhiteSpace($write)) {
                Add-PdfXchangeError -Message 'installer succeeded without a version'
                return 1
            }
            Write-PdfXchangeMarker -Root $MarkerRoot -Version $write
            return 0
        }
        if ($plan.RunInstaller -eq 'uninstall') {
            if (Test-PdfXchangeCancelled -CancelPath $CancelPath) {
                return 130
            }
            $productCode = ''
            try {
                $productCode = [string](& $script:GetPdfXchangeProductCode)
            } catch {
                $productCode = ''
            }
            if ([string]::IsNullOrWhiteSpace($productCode)) {
                Add-PdfXchangeError -Message 'missing product code for uninstall'
                return 1
            }
            $result = & $script:InvokeMsiExec -Mode 'uninstall' -InstallerPath '' -ProductCode $productCode -Organization '' -UserMail ''
            if ($null -eq $result -or -not (Test-PdfXchangeMsiSucceeded -Code ([int]$result))) {
                Add-PdfXchangeError -Message 'uninstall failed'
                return 1
            }
        }
        if ([bool]$plan.ClearMarker) {
            Remove-PdfXchangeMarker -Root $MarkerRoot
        } elseif (-not [string]::IsNullOrWhiteSpace([string]$plan.WriteMarker)) {
            Write-PdfXchangeMarker -Root $MarkerRoot -Version ([string]$plan.WriteMarker)
        }
        return 0
    } finally {
        if (-not [string]::IsNullOrWhiteSpace($keyDir) -and (Test-Path -LiteralPath $keyDir)) {
            try {
                Remove-Item -LiteralPath $keyDir -Recurse -Force -ErrorAction Stop
            } catch {
                Add-PdfXchangeError -Message 'could not remove the licence folder'
            }
        }
        if (-not [string]::IsNullOrWhiteSpace($stageDir) -and (Test-Path -LiteralPath $stageDir)) {
            try {
                Remove-Item -LiteralPath $stageDir -Recurse -Force -ErrorAction Stop
            } catch {
                Add-PdfXchangeError -Message 'could not remove the staged installer folder'
            }
        }
        if (-not [string]::IsNullOrWhiteSpace($cache)) {
            try {
                if (Test-Path -LiteralPath $cache) {
                    Remove-Item -LiteralPath $cache -Recurse -Force -ErrorAction Stop
                }
            } catch {
                Add-PdfXchangeError -Message 'could not remove the installer cache'
            }
        }
    }
}
if ($env:RELIAN_DEPLOY_TEST -eq '1' -and $MyInvocation.InvocationName -eq '.') {
    return
}
if ($PSBoundParameters.ContainsKey('InstallerSha256') -and [string]::IsNullOrWhiteSpace($InstallerSha256) -and -not $PSBoundParameters.ContainsKey('InstallerPath')) {
    exit 0
}
$pdfXchangeKeyFile = Pop-PdfXchangeEnvironmentSecret -Name 'PdfXchangeKeyFile'
$pdfXchangeKeyData = Pop-PdfXchangeEnvironmentSecret -Name 'PdfXchangeKeyData'
foreach ($name in @('DeploymentType', 'Action', 'PinVersion')) {
    if (-not $PSBoundParameters.ContainsKey($name)) {
        [Console]::Error.WriteLine("missing parameter $name")
        exit 1
    }
}
try {
    $pdfXchangeInstallerPath = ''
    if ($PSBoundParameters.ContainsKey('InstallerPath')) {
        $pdfXchangeInstallerPath = Resolve-PdfXchangeInstallerPath -Path $InstallerPath -Base $PSScriptRoot
        if ($null -eq $pdfXchangeInstallerPath) {
            [Console]::Error.WriteLine('InstallerPath must be a file name relative to the script, or a full drive or UNC path')
            exit 1
        }
    }
    $pdfXchangeExit = [int](Invoke-PdfXchangeAction -DeploymentType $DeploymentType -Action $Action -PinVersion $PinVersion -InstallerUrl $InstallerUrl -InstallerSha256 $InstallerSha256 -CancelPath $CancelPath -MarkerRoot $MarkerRoot -InstallerPath $pdfXchangeInstallerPath -KeyFileText $pdfXchangeKeyFile -KeyDataText $pdfXchangeKeyData -OrganizationText $env:PdfXchangeOrganization -UserMailText $env:PdfXchangeUserMail)
    exit $pdfXchangeExit
} catch {
    $detail = [string]$_.Exception.Message
    if ($detail -match '://') {
        $detail = 'PDF-XChange package failed'
    }
    [Console]::Error.WriteLine($detail)
    exit 1
}
