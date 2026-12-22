[CmdletBinding()]
param(
    [string]$DeploymentType = '',
    [string]$Action = '',
    [string]$PinVersion = '',
    [string]$CancelPath = '',
    [string]$MarkerRoot = '',
    [string]$PrinterName = '',
    [string]$PrinterAddress = '',
    [string]$PrinterModel = '',
    [string]$PrinterColor = '',
    [string]$PrinterDuplex = '',
    [string]$PrinterTray = '',
    [switch]$AdoptQueue,
    [string]$DriverPath = ''
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$script:PrinterTcpKonicaReferer = 'https://onyxweb.mykonicaminolta.com/OneStopProductSupport?appMode=Public&target=Drivers'
$script:PrinterTcpModels = @(
    [pscustomobject]@{
        Id           = 'BrotherHlL2370Dw'
        DriverName   = 'Brother HL-L2370DW series'
        SourceUrl    = 'https://catalog.s.download.windowsupdate.com/d/msdownload/update/driver/drvs/2019/08/498d2e8b-35d3-4e32-b214-b33facc5756c_461156f49788809b4b143a833e7b6aeedc2822f1.cab'
        File         = '498d2e8b-35d3-4e32-b214-b33facc5756c_461156f49788809b4b143a833e7b6aeedc2822f1.cab'
        Sha256       = '725cd890e7c7ba08f85b14c86256fad6d7606eb8b582f957eab0659b98b2c0e8'
        Size         = [int64]19139543
        Version      = '1.6.0.0'
        Inf          = 'BROHL17A.INF'
        Catalog      = 'BROHL17A.CAT'
        Stage        = 'Cab'
        Referer      = ''
        OuterSubject = 'Microsoft'
    }
    [pscustomobject]@{
        Id           = 'KonicaUniversalPcl'
        DriverName   = 'KONICA MINOLTA Universal PCL'
        SourceUrl    = 'https://cscsupportftp.mykonicaminolta.com/DownloadFile/Download.ashx?fileversionid=43620&productid=1801'
        File         = 'KM_UPD_pcl6_win64_v391203eit100_WHQL_efigs_ja_sc_tc_ko_inst.exe'
        Sha256       = '30cf9b9bd9a1517ab835efe6200a7aa2b5c4850e58fdffe220297ff0501c6e71'
        Size         = [int64]32858888
        Version      = '3.9.1203.500'
        Inf          = 'KOUWNJ1_.inf'
        Catalog      = 'KOUWNJ1_.CAT'
        Stage        = 'SevenZipSfx'
        Referer      = $script:PrinterTcpKonicaReferer
        OuterSubject = 'KONICA MINOLTA'
    }
    [pscustomobject]@{
        Id           = 'ToshibaUniversalPcl2'
        DriverName   = 'TOSHIBA Universal Printer 2'
        SourceUrl    = 'https://business.toshiba.com/downloads/KB/f1Ulds/21836/ebn-Uni-7.222.5412.313.zip'
        File         = 'ebn-Uni-7.222.5412.313.zip'
        Sha256       = '118ed2bdda94084b553a4d862e59913a565d6e7a2f3f3b1304b22caee4949415'
        Size         = [int64]87653514
        Version      = '7.222.5412.313'
        Inf          = 'eSf6u.inf'
        Catalog      = 'eSf6u.cat'
        Stage        = 'Zip'
        Referer      = ''
        OuterSubject = ''
    }
    [pscustomobject]@{
        Id           = 'XeroxGlobalPcl6'
        DriverName   = 'Xerox Global Print Driver PCL6'
        SourceUrl    = 'https://download.support.xerox.com/pub/drivers/GLOBALPRINTDRIVER/drivers/win10x64/ar/UNIV_5.1116.2.0_PCL6_x64.zip'
        File         = 'UNIV_5.1116.2.0_PCL6_x64.zip'
        Sha256       = 'd25c343d51bea1e6b03ff653d4ed1904cf1ca7229bb895be1fe980490ed5b888'
        Size         = [int64]38853832
        Version      = '51116.200.0.0'
        Inf          = 'x3UNIVX.inf'
        Catalog      = 'x3UNIVX.cat'
        Stage        = 'Zip'
        Referer      = ''
        OuterSubject = ''
    }
    [pscustomobject]@{
        Id           = 'BrotherMfcL2750Dw'
        DriverName   = 'Brother MFC-L2750DW series'
        SourceUrl    = 'https://catalog.s.download.windowsupdate.com/d/msdownload/update/driver/drvs/2023/05/707bf836-3c18-4f45-8c58-5666756f6434_f6fd92debb716a021cf70e0d3aa832bb3a218cc2.cab'
        File         = '707bf836-3c18-4f45-8c58-5666756f6434_f6fd92debb716a021cf70e0d3aa832bb3a218cc2.cab'
        Sha256       = 'd46b0b375bdace0b4ed332db6929868495830f076dbcaa59eac013460cbf4775'
        Size         = [int64]19639659
        Version      = '1.9.0.0'
        Inf          = 'BRPRM17A.INF'
        Catalog      = 'BRPRM17A.CAT'
        Stage        = 'Cab'
        Referer      = ''
        OuterSubject = 'Microsoft'
    }
)
function Get-PrinterTcpModels {
    return ,$script:PrinterTcpModels
}
function Get-PrinterTcpModel {
    param([string]$Id)
    foreach ($model in $script:PrinterTcpModels) {
        if ($model.Id -ceq $Id) {
            return $model
        }
    }
    return $null
}
function Get-PrinterTcpField {
    param(
        $Object,
        [string[]]$Names
    )
    if ($null -eq $Object) {
        return ''
    }
    if ($Object -is [System.Collections.IDictionary]) {
        foreach ($name in $Names) {
            if ($Object.Contains($name)) {
                return [string]$Object[$name]
            }
        }
        return ''
    }
    $props = @($Object.PSObject.Properties.Name)
    foreach ($name in $Names) {
        if ($props -contains $name) {
            return [string]$Object.$name
        }
    }
    return ''
}
function New-PrinterTcpPlan {
    param(
        $ExitCode = $null,
        [bool]$EnsureDriver = $false,
        [bool]$CreatePort = $false,
        [bool]$CreateQueue = $false,
        [bool]$UpdateQueue = $false,
        [string]$PreviousDriver = '',
        [string]$PreviousPort = '',
        [bool]$ConfigureDefaults = $false,
        [bool]$RemoveQueue = $false,
        [bool]$RemovePort = $false,
        [string]$RemovePortName = '',
        [bool]$WriteMarker = $false,
        [bool]$ClearMarker = $false
    )
    return [pscustomobject]@{
        ExitCode          = $ExitCode
        EnsureDriver      = $EnsureDriver
        CreatePort        = $CreatePort
        CreateQueue       = $CreateQueue
        UpdateQueue       = $UpdateQueue
        PreviousDriver    = $PreviousDriver
        PreviousPort      = $PreviousPort
        ConfigureDefaults = $ConfigureDefaults
        RemoveQueue       = $RemoveQueue
        RemovePort        = $RemovePort
        RemovePortName    = $RemovePortName
        WriteMarker       = $WriteMarker
        ClearMarker       = $ClearMarker
    }
}
function Test-PrinterTcpQueueName {
    param([string]$Name)
    if ([string]::IsNullOrEmpty($Name)) {
        return $false
    }
    if ($Name.Length -lt 1 -or $Name.Length -gt 220) {
        return $false
    }
    if ($Name.Trim() -cne $Name) {
        return $false
    }
    $forbidden = @(
        [char]9, [char]13, [char]10, [char]'|', [char]'\', [char]'/',
        [char]':', [char]'*', [char]'?', [char]'"', [char]'<', [char]'>'
    )
    foreach ($ch in $Name.ToCharArray()) {
        if ($forbidden -contains $ch) {
            return $false
        }
    }
    return $true
}
function Test-PrinterTcpIpv4 {
    param([string]$Address)
    if ([string]::IsNullOrWhiteSpace($Address)) {
        return $false
    }
    $parts = $Address.Split('.')
    if (@($parts).Count -ne 4) {
        return $false
    }
    foreach ($part in $parts) {
        if (-not [regex]::IsMatch([string]$part, '^(0|[1-9][0-9]{0,2})$')) {
            return $false
        }
        $number = 0
        if (-not [int]::TryParse([string]$part, [ref]$number)) {
            return $false
        }
        if ($number -lt 0 -or $number -gt 255) {
            return $false
        }
    }
    return $true
}
function Test-PrinterTcpUrlHasUserInfo {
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
function Test-PrinterTcpUrlIsHttps {
    param([string]$Url)
    try {
        $uri = [Uri]$Url
        if (-not $uri.IsAbsoluteUri) {
            return $false
        }
        return $uri.Scheme -eq 'https'
    } catch {
        return $false
    }
}
function Test-PrinterTcpRemovablePortName {
    param([string]$PortName)
    return $PortName -match '^IP_(\d{1,3}\.){3}\d{1,3}$'
}
function Get-PrinterTcpPortSettings {
    param([string]$Address)
    return [pscustomobject]@{
        Name               = 'IP_' + $Address
        PrinterHostAddress = $Address
        PortNumber         = 9100
        SnmpEnabled        = $false
    }
}
function Test-PrinterTcpColor {
    param([string]$Color)
    if ([string]::IsNullOrEmpty($Color)) {
        return $true
    }
    return @('Color', 'Monochrome', 'Grayscale') -ccontains $Color
}
function Test-PrinterTcpDuplex {
    param([string]$Duplex)
    if ([string]::IsNullOrEmpty($Duplex)) {
        return $true
    }
    return @('OneSided', 'TwoSidedLongEdge', 'TwoSidedShortEdge') -ccontains $Duplex
}
function Test-PrinterTcpTray {
    param([string]$Tray)
    if ([string]::IsNullOrEmpty($Tray)) {
        return $true
    }
    return @('Auto', 'Tray1', 'Tray2', 'Tray3', 'Tray4', 'Manual', 'Lct') -ccontains $Tray
}
function Get-PrinterTcpModelTrayId {
    param(
        [string]$ModelId = '',
        [string]$Tray = ''
    )
    if ($ModelId -ceq 'KonicaUniversalPcl') {
        switch -Exact ($Tray) {
            'Auto'   { return 7 }
            'Tray1'  { return 257 }
            'Tray2'  { return 258 }
            'Tray3'  { return 259 }
            'Tray4'  { return 260 }
            'Manual' { return 4 }
            'Lct'    { return 261 }
        }
        return 0
    }
    if ($ModelId -ceq 'BrotherHlL2370Dw') {
        switch -Exact ($Tray) {
            'Auto'   { return 7 }
            'Tray1'  { return 1 }
            'Manual' { return 4 }
        }
        return 0
    }
    if ($ModelId -ceq 'ToshibaUniversalPcl2') {
        switch -Exact ($Tray) {
            'Auto'   { return 7 }
            'Tray1'  { return 1 }
            'Tray2'  { return 3 }
            'Tray3'  { return 2 }
            'Tray4'  { return 257 }
            'Manual' { return 4 }
        }
        return 0
    }
    return 0
}
function Resolve-PrinterTcpTraySourceId {
    param(
        [string]$Tray,
        [int[]]$BinIds = @(),
        [string[]]$BinNames = @(),
        [string]$ModelId = ''
    )
    if ([string]::IsNullOrEmpty($Tray)) {
        return 0
    }
    $candidates = @()
    switch -Exact ($Tray) {
        'Auto'   { $candidates = @('Auto', 'Auto Select', 'Automatically Select', 'Default') }
        'Tray1'  { $candidates = @('Tray 1', 'Tray1', 'Drawer 1', 'Drawer1', 'Cassette 1', 'Cassette1', 'Upper') }
        'Tray2'  { $candidates = @('Tray 2', 'Tray2', 'Drawer 2', 'Drawer2', 'Cassette 2', 'Cassette2', 'Lower') }
        'Tray3'  { $candidates = @('Tray 3', 'Tray3', 'Drawer 3', 'Drawer3', 'Cassette 3', 'Cassette3', 'Middle') }
        'Tray4'  { $candidates = @('Tray 4', 'Tray4', 'Drawer 4', 'Drawer4', 'Cassette 4', 'Cassette4') }
        'Manual' { $candidates = @('Manual', 'Manual Feed', 'Bypass', 'Bypass Tray', 'MP Tray', 'Multi-Purpose Tray') }
        'Lct'    { $candidates = @('LCT', 'Large Capacity', 'Large Capacity Tray', 'Large Capacity Feeder') }
    }
    $count = [Math]::Min(@($BinIds).Count, @($BinNames).Count)
    foreach ($candidate in $candidates) {
        for ($i = 0; $i -lt $count; $i++) {
            $rawName = [string]$BinNames[$i]
            if ([string]::Equals($rawName.Trim(), $candidate, [System.StringComparison]::OrdinalIgnoreCase)) {
                return [int]$BinIds[$i]
            }
        }
    }
    $modelSourceId = [int](Get-PrinterTcpModelTrayId -ModelId $ModelId -Tray $Tray)
    if ($count -gt 0) {
        if ($modelSourceId -gt 0 -and @($BinIds[0..($count - 1)]) -contains $modelSourceId) {
            return $modelSourceId
        }
        return 0
    }
    return $modelSourceId
}
function Get-PrinterTcpDefaultsSpec {
    param(
        [string]$Color = '',
        [string]$Duplex = '',
        [string]$Tray = '',
        [string]$ModelId = ''
    )
    $hasColor = -not [string]::IsNullOrEmpty($Color)
    $colorEnabled = $Color -ceq 'Color'
    $dmColor = 0
    if ($hasColor) {
        if ($colorEnabled) {
            $dmColor = 2
        } else {
            $dmColor = 1
        }
    }
    $hasDuplex = -not [string]::IsNullOrEmpty($Duplex)
    $dmDuplex = 0
    switch -Exact ($Duplex) {
        'OneSided'          { $dmDuplex = 1 }
        'TwoSidedLongEdge'  { $dmDuplex = 2 }
        'TwoSidedShortEdge' { $dmDuplex = 3 }
    }
    $hasTray = -not [string]::IsNullOrEmpty($Tray)
    $defaultSourceId = Get-PrinterTcpModelTrayId -ModelId $ModelId -Tray $Tray
    return [pscustomobject]@{
        HasColor        = $hasColor
        Color           = $Color
        ColorEnabled    = $colorEnabled
        DmColor         = $dmColor
        HasDuplex       = $hasDuplex
        DuplexingMode   = $Duplex
        DmDuplex        = $dmDuplex
        HasTray         = $hasTray
        Tray            = $Tray
        DefaultSourceId = $defaultSourceId
    }
}
function Set-PrinterTcpDevModeBytes {
    param(
        [byte[]]$Bytes,
        $Spec,
        [int]$SourceId = 0
    )
    if ($null -eq $Bytes -or $Bytes.Length -lt 96 -or $null -eq $Spec) {
        return
    }
    $dmFields = [System.BitConverter]::ToUInt32($Bytes, 72)
    if ([bool]$Spec.HasTray -and $SourceId -gt 0) {
        $dmFields = $dmFields -bor [uint32]0x0200
        $srcBytes = [System.BitConverter]::GetBytes([int16]$SourceId)
        [System.Array]::Copy($srcBytes, 0, $Bytes, 88, 2)
    }
    if ([bool]$Spec.HasColor -and [int]$Spec.DmColor -gt 0) {
        $dmFields = $dmFields -bor [uint32]0x0800
        $colBytes = [System.BitConverter]::GetBytes([int16]$Spec.DmColor)
        [System.Array]::Copy($colBytes, 0, $Bytes, 92, 2)
    }
    if ([bool]$Spec.HasDuplex -and [int]$Spec.DmDuplex -gt 0) {
        $dmFields = $dmFields -bor [uint32]0x1000
        $dupBytes = [System.BitConverter]::GetBytes([int16]$Spec.DmDuplex)
        [System.Array]::Copy($dupBytes, 0, $Bytes, 94, 2)
    }
    $fieldBytes = [System.BitConverter]::GetBytes([uint32]$dmFields)
    [System.Array]::Copy($fieldBytes, 0, $Bytes, 72, 4)
}
function Get-PrinterTcpValidationCode {
    param(
        [string]$Action,
        [string]$PinVersion,
        [string]$PrinterName,
        [string]$PrinterAddress,
        [string]$PrinterModel,
        [string]$SourceUrl,
        [string]$PrinterColor = '',
        [string]$PrinterDuplex = '',
        [string]$PrinterTray = ''
    )
    if ([string]::IsNullOrWhiteSpace($PrinterName) -or
        [string]::IsNullOrWhiteSpace($PrinterAddress) -or
        [string]::IsNullOrWhiteSpace($PrinterModel) -or
        [string]::IsNullOrWhiteSpace($PinVersion)) {
        return 0
    }
    $model = Get-PrinterTcpModel -Id $PrinterModel
    if ($null -eq $model) {
        return 1
    }
    if ([string]::IsNullOrWhiteSpace([string]$model.Sha256)) {
        return 0
    }
    if (-not (Test-PrinterTcpQueueName -Name $PrinterName)) {
        return 1
    }
    if (-not (Test-PrinterTcpIpv4 -Address $PrinterAddress)) {
        return 1
    }
    if (-not (Test-PrinterTcpColor -Color $PrinterColor)) {
        return 1
    }
    if (-not (Test-PrinterTcpDuplex -Duplex $PrinterDuplex)) {
        return 1
    }
    if (-not (Test-PrinterTcpTray -Tray $PrinterTray)) {
        return 1
    }
    if ($Action -ne 'Uninstall') {
        $url = $SourceUrl
        if ([string]::IsNullOrWhiteSpace($url)) {
            $url = [string]$model.SourceUrl
        }
        if (Test-PrinterTcpUrlHasUserInfo -Url $url) {
            return 1
        }
        if (-not (Test-PrinterTcpUrlIsHttps -Url $url)) {
            return 1
        }
    }
    if ($Action -eq 'Reinstall') {
        return 1
    }
    if ($Action -ne 'Install' -and $Action -ne 'Update' -and $Action -ne 'Repair' -and $Action -ne 'Uninstall') {
        return 1
    }
    return -1
}
function Get-PrinterTcpMarkerEntry {
    param($MarkerPrinters, [string]$Name)
    foreach ($entry in @($MarkerPrinters)) {
        if ($null -eq $entry) {
            continue
        }
        $entryName = [string](Get-PrinterTcpField -Object $entry -Names @('Name', 'name'))
        if ([string]::Equals($entryName, $Name, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $entry
        }
    }
    return $null
}
function Get-PrinterTcpListedPrinter {
    param($ExistingPrinters, [string]$Name)
    foreach ($printer in @($ExistingPrinters)) {
        if ($null -eq $printer) {
            continue
        }
        $printerName = [string](Get-PrinterTcpField -Object $printer -Names @('Name', 'name'))
        if ([string]::Equals($printerName, $Name, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $printer
        }
    }
    return $null
}
function Get-PrinterTcpLiveHost {
    param($Printer)
    $hostAddress = [string](Get-PrinterTcpField -Object $Printer -Names @('HostAddress', 'hostAddress', 'PrinterHostAddress'))
    if (-not [string]::IsNullOrWhiteSpace($hostAddress)) {
        return $hostAddress.Trim()
    }
    $portName = [string](Get-PrinterTcpField -Object $Printer -Names @('PortName', 'portName'))
    if ($portName.StartsWith('IP_')) {
        return $portName.Substring(3)
    }
    return ''
}
function Test-PrinterTcpPortExists {
    param($Ports, [string]$PortName)
    foreach ($port in @($Ports)) {
        if ($null -eq $port) {
            continue
        }
        $name = [string](Get-PrinterTcpField -Object $port -Names @('Name', 'name'))
        if ([string]::Equals($name, $PortName, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }
    return $false
}
function Test-PrinterTcpRawPortTo {
    param($Ports, [string]$PortName, [string]$Address)
    foreach ($port in @($Ports)) {
        if ($null -eq $port) {
            continue
        }
        $name = [string](Get-PrinterTcpField -Object $port -Names @('Name', 'name'))
        if (-not [string]::Equals($name, $PortName, [System.StringComparison]::OrdinalIgnoreCase)) {
            continue
        }
        $hostAddress = ([string](Get-PrinterTcpField -Object $port -Names @('HostAddress', 'hostAddress', 'PrinterHostAddress'))).Trim()
        return [string]::Equals($hostAddress, $Address, [System.StringComparison]::Ordinal) -and
            [string](Get-PrinterTcpField -Object $port -Names @('PortNumber')) -ceq '9100' -and
            [string](Get-PrinterTcpField -Object $port -Names @('Protocol')) -ceq '1'
    }
    return $false
}
function Test-PrinterTcpPortUsedByOther {
    param($ExistingPrinters, [string]$PrinterName, [string]$PortName)
    foreach ($printer in @($ExistingPrinters)) {
        if ($null -eq $printer) {
            continue
        }
        $name = [string](Get-PrinterTcpField -Object $printer -Names @('Name', 'name'))
        if ([string]::Equals($name, $PrinterName, [System.StringComparison]::OrdinalIgnoreCase)) {
            continue
        }
        $port = [string](Get-PrinterTcpField -Object $printer -Names @('PortName', 'portName'))
        if ([string]::Equals($port, $PortName, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }
    return $false
}
function ConvertTo-PrinterTcpDriverVersion {
    param($Value)
    if ($null -eq $Value -or $Value -is [version]) {
        return $Value
    }
    $text = ([string]$Value).Trim()
    if ([string]::IsNullOrWhiteSpace($text)) {
        return $null
    }
    if ($text.Contains('.')) {
        try {
            return [version]$text
        } catch {
            return $null
        }
    }
    $raw = [uint64]0
    if (-not [uint64]::TryParse($text, [ref]$raw) -or $raw -eq 0) {
        return $null
    }
    $major = [int](($raw -shr 48) -band 0xFFFF)
    $minor = [int](($raw -shr 32) -band 0xFFFF)
    $build = [int](($raw -shr 16) -band 0xFFFF)
    $revision = [int]($raw -band 0xFFFF)
    return [version]::new($major, $minor, $build, $revision)
}
function Format-PrinterTcpDriverVersion {
    param($Value)
    $version = ConvertTo-PrinterTcpDriverVersion -Value $Value
    if ($null -eq $version) {
        return ''
    }
    $build = $version.Build
    $revision = $version.Revision
    if ($build -lt 0) { $build = 0 }
    if ($revision -lt 0) { $revision = 0 }
    return '{0}.{1}.{2}.{3}' -f $version.Major, $version.Minor, $build, $revision
}
function Test-PrinterTcpSameDriverVersion {
    param($Installed, [string]$Pinned)
    $left = Format-PrinterTcpDriverVersion -Value $Installed
    $right = Format-PrinterTcpDriverVersion -Value $Pinned
    if ([string]::IsNullOrWhiteSpace($left) -or [string]::IsNullOrWhiteSpace($right)) {
        return $false
    }
    return [string]::Equals($left, $right, [System.StringComparison]::Ordinal)
}
function Get-PrinterTcpPlan {
    param(
        [string]$Action,
        [string]$PinVersion,
        [string]$PrinterName,
        [string]$PrinterAddress,
        [string]$PrinterModel,
        [string]$PrinterColor = '',
        [string]$PrinterDuplex = '',
        [string]$PrinterTray = '',
        [string]$SourceUrl = '',
        $MarkerPrinters = $null,
        $ExistingPrinters = $null,
        $ExistingPorts = $null,
        [bool]$DriverInstalled = $false,
        $InstalledDriverVersion = '',
        [bool]$AdoptQueue = $false
    )
    $validation = [int](Get-PrinterTcpValidationCode -Action $Action -PinVersion $PinVersion -PrinterName $PrinterName -PrinterAddress $PrinterAddress -PrinterModel $PrinterModel -SourceUrl $SourceUrl -PrinterColor $PrinterColor -PrinterDuplex $PrinterDuplex -PrinterTray $PrinterTray)
    if ($validation -ge 0) {
        return New-PrinterTcpPlan -ExitCode $validation
    }
    $model = Get-PrinterTcpModel -Id $PrinterModel
    $driverName = [string]$model.DriverName
    $portName = 'IP_' + $PrinterAddress
    $entry = Get-PrinterTcpMarkerEntry -MarkerPrinters $MarkerPrinters -Name $PrinterName
    $configureDefaults = (-not [string]::IsNullOrEmpty($PrinterColor)) -or
        (-not [string]::IsNullOrEmpty($PrinterDuplex)) -or
        (-not [string]::IsNullOrEmpty($PrinterTray))
    if ($Action -eq 'Uninstall') {
        if ($null -eq $entry) {
            return New-PrinterTcpPlan -ExitCode 0
        }
        $printer = Get-PrinterTcpListedPrinter -ExistingPrinters $ExistingPrinters -Name $PrinterName
        $removeQueue = $null -ne $printer
        $recordedAddress = [string](Get-PrinterTcpField -Object $entry -Names @('Address', 'address'))
        $removePortName = ''
        if (Test-PrinterTcpIpv4 -Address $recordedAddress) {
            $recordedPort = 'IP_' + $recordedAddress
            $canRemove = (Test-PrinterTcpRemovablePortName -PortName $recordedPort) -and
                (Test-PrinterTcpPortExists -Ports $ExistingPorts -PortName $recordedPort) -and
                -not (Test-PrinterTcpPortUsedByOther -ExistingPrinters $ExistingPrinters -PrinterName $PrinterName -PortName $recordedPort)
            if ($canRemove) {
                $removePortName = $recordedPort
            }
        }
        return New-PrinterTcpPlan -RemoveQueue $removeQueue -RemovePort (-not [string]::IsNullOrWhiteSpace($removePortName)) -RemovePortName $removePortName -ClearMarker $true
    }
    $printer = Get-PrinterTcpListedPrinter -ExistingPrinters $ExistingPrinters -Name $PrinterName
    if ($null -ne $printer -and $null -eq $entry) {
        $adoptPort = [string](Get-PrinterTcpField -Object $printer -Names @('PortName', 'portName'))
        if (-not $AdoptQueue -or -not (Test-PrinterTcpRawPortTo -Ports $ExistingPorts -PortName $adoptPort -Address $PrinterAddress)) {
            return New-PrinterTcpPlan -ExitCode 1
        }
    }
    $versionMatches = $false
    if ($DriverInstalled) {
        $versionMatches = Test-PrinterTcpSameDriverVersion -Installed $InstalledDriverVersion -Pinned ([string]$model.Version)
    }
    $ensure = -not $versionMatches
    if ($Action -eq 'Repair') {
        $ensure = $true
    }
    $createPort = -not (Test-PrinterTcpPortExists -Ports $ExistingPorts -PortName $portName)
    if (-not $createPort -and -not (Test-PrinterTcpRawPortTo -Ports $ExistingPorts -PortName $portName -Address $PrinterAddress)) {
        return New-PrinterTcpPlan -ExitCode 1
    }
    $onPortAlready = ($null -ne $printer) -and [string]::Equals([string](Get-PrinterTcpField -Object $printer -Names @('PortName', 'portName')), $portName, [System.StringComparison]::OrdinalIgnoreCase)
    if (-not $createPort -and -not $onPortAlready) {
        $snmp = ''
        foreach ($port in @($ExistingPorts)) {
            if ($null -ne $port -and [string]::Equals([string](Get-PrinterTcpField -Object $port -Names @('Name', 'name')), $portName, [System.StringComparison]::OrdinalIgnoreCase)) {
                $snmp = [string](Get-PrinterTcpField -Object $port -Names @('SNMPEnabled'))
            }
        }
        if ($snmp -cne 'False') {
            return New-PrinterTcpPlan -ExitCode 1
        }
    }
    if ($null -eq $printer) {
        return New-PrinterTcpPlan -EnsureDriver $ensure -CreatePort $createPort -CreateQueue $true -ConfigureDefaults $configureDefaults -WriteMarker $true
    }
    $liveDriver = [string](Get-PrinterTcpField -Object $printer -Names @('DriverName', 'driverName'))
    $livePort = [string](Get-PrinterTcpField -Object $printer -Names @('PortName', 'portName'))
    $liveHost = Get-PrinterTcpLiveHost -Printer $printer
    $driverDiffers = -not [string]::Equals($liveDriver, $driverName, [System.StringComparison]::OrdinalIgnoreCase)
    $addressDiffers = -not [string]::Equals($liveHost, $PrinterAddress, [System.StringComparison]::Ordinal)
    $write = $true
    if ($null -ne $entry) {
        $entryAddress = [string](Get-PrinterTcpField -Object $entry -Names @('Address', 'address'))
        $entryModel = [string](Get-PrinterTcpField -Object $entry -Names @('Model', 'model'))
        if ($entryAddress -ceq $PrinterAddress -and $entryModel -ceq $PrinterModel) {
            $write = $false
        }
    }
    if ($driverDiffers -or $addressDiffers) {
        return New-PrinterTcpPlan -EnsureDriver $ensure -CreatePort $createPort -UpdateQueue $true -PreviousDriver $liveDriver -PreviousPort $livePort -ConfigureDefaults $configureDefaults -WriteMarker $true
    }
    if (-not $ensure -and -not $createPort -and -not $write -and -not $configureDefaults) {
        return New-PrinterTcpPlan -ExitCode 0
    }
    return New-PrinterTcpPlan -EnsureDriver $ensure -CreatePort $createPort -ConfigureDefaults $configureDefaults -WriteMarker $write
}
$script:PrinterTcpErrorLog = [System.Collections.Generic.List[string]]::new()
function Add-PrinterTcpError {
    param([string]$Message)
    if ($null -eq $script:PrinterTcpErrorLog) {
        $script:PrinterTcpErrorLog = [System.Collections.Generic.List[string]]::new()
    }
    $script:PrinterTcpErrorLog.Add($Message)
    if ($env:RELIAN_DEPLOY_TEST -ne '1') {
        [Console]::Error.WriteLine($Message)
    }
}
function Add-PrinterTcpUrlProblem {
    param([string]$ModelId)
    $model = Get-PrinterTcpModel -Id $ModelId
    if ($null -eq $model) {
        return
    }
    $url = [string]$model.SourceUrl
    if (Test-PrinterTcpUrlHasUserInfo -Url $url) {
        Add-PrinterTcpError -Message "refusing a URL that contains userinfo for $($model.Id)"
        return
    }
    if (-not [string]::IsNullOrWhiteSpace($url) -and -not (Test-PrinterTcpUrlIsHttps -Url $url)) {
        Add-PrinterTcpError -Message "refusing a URL that is not https for $($model.Id)"
    }
}
function Test-PrinterTcpCancelled {
    param([string]$CancelPath)
    if ($env:RELIAN_DEPLOY_CANCEL -eq '1') {
        return $true
    }
    if ([string]::IsNullOrWhiteSpace($CancelPath)) {
        return $false
    }
    return [bool](Test-Path -LiteralPath $CancelPath)
}
function Get-PrinterTcpHttpStatus {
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
function Test-PrinterTcpTransientTransport {
    param($Exception)
    $webTransient = @(
        'Timeout', 'NameResolutionFailure', 'ProxyNameResolutionFailure', 'ConnectFailure',
        'ReceiveFailure', 'SendFailure', 'PipelineFailure', 'ConnectionClosed', 'KeepAliveFailure'
    )
    $requestTransient = @('NameResolutionError', 'ConnectionError', 'SecureConnectionError', 'ResponseEnded')
    $socketTransient = @(
        [System.Net.Sockets.SocketError]::TimedOut,
        [System.Net.Sockets.SocketError]::ConnectionReset,
        [System.Net.Sockets.SocketError]::ConnectionRefused,
        [System.Net.Sockets.SocketError]::HostNotFound
    )
    $current = $Exception
    $guard = 0
    while ($null -ne $current -and $guard -lt 8) {
        $guard++
        if ($current -is [System.TimeoutException]) {
            return $true
        }
        if ($current -is [System.Net.Sockets.SocketException] -and $socketTransient -contains $current.SocketErrorCode) {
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
function Test-PrinterTcpDownloadIsTransient {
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
    $status = Get-PrinterTcpHttpStatus -Exception $exception
    if ($null -ne $status) {
        return @(408, 429, 500, 502, 503, 504) -contains $status
    }
    return [bool](Test-PrinterTcpTransientTransport -Exception $exception)
}
function Save-PrinterTcpPayload {
    param(
        [string]$Url,
        [string]$Destination,
        [string]$Sha256,
        [string]$Label,
        [string]$CancelPath = '',
        [string]$Referer = ''
    )
    if ([string]::IsNullOrWhiteSpace($Sha256)) {
        return 0
    }
    if (Test-PrinterTcpUrlHasUserInfo -Url $Url) {
        Add-PrinterTcpError -Message "refusing a URL that contains userinfo for $Label"
        return 1
    }
    if (-not (Test-PrinterTcpUrlIsHttps -Url $Url)) {
        Add-PrinterTcpError -Message "refusing a URL that is not https for $Label"
        return 1
    }
    $expected = $Sha256.Trim()
    $delays = @(5, 20)
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        if (Test-PrinterTcpCancelled -CancelPath $CancelPath) {
            return 130
        }
        $thrown = $null
        try {
            [void](& $script:DownloadFile -Url $Url -Destination $Destination -Referer $Referer)
        } catch {
            $thrown = $_
        }
        $exists = Test-Path -LiteralPath $Destination
        if ($null -eq $thrown -and $exists) {
            $actual = (Get-FileHash -Algorithm SHA256 -LiteralPath $Destination).Hash
            if (-not $actual.Equals($expected, [System.StringComparison]::OrdinalIgnoreCase)) {
                Remove-Item -LiteralPath $Destination -Force -ErrorAction SilentlyContinue
                Add-PrinterTcpError -Message "hash mismatch for $Label"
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
            $status = Get-PrinterTcpHttpStatus -Exception $thrown.Exception
            $transient = [bool](Test-PrinterTcpDownloadIsTransient -ErrorRecord $thrown)
        }
        if (-not $transient -or $attempt -eq 3) {
            if ($null -ne $status) {
                Add-PrinterTcpError -Message "download failed with HTTP $status for $Label"
            } elseif ($null -eq $thrown) {
                Add-PrinterTcpError -Message "download wrote no file for $Label"
            } else {
                Add-PrinterTcpError -Message "download failed for $Label"
            }
            return 1
        }
        if (Test-PrinterTcpCancelled -CancelPath $CancelPath) {
            return 130
        }
        [void](& $script:RetryDelay -Seconds $delays[$attempt - 1])
        if (Test-PrinterTcpCancelled -CancelPath $CancelPath) {
            return 130
        }
    }
    Add-PrinterTcpError -Message "download failed for $Label"
    return 1
}
function Get-PrinterTcpDefaultMarkerRoot {
    $programData = $env:ProgramData
    if ([string]::IsNullOrWhiteSpace($programData)) {
        $programData = [Environment]::GetFolderPath('CommonApplicationData')
    }
    if ([string]::IsNullOrWhiteSpace($programData)) {
        $programData = [System.IO.Path]::GetTempPath()
    }
    return Join-Path $programData 'Relian\printer-tcp'
}
function Get-PrinterTcpMarkerPath {
    param([string]$Root)
    return Join-Path $Root 'marker.json'
}
function ConvertTo-PrinterTcpJsonString {
    param([string]$Text)
    return $Text.Replace('\', '\\').Replace('"', '\"')
}
function Read-PrinterTcpMarkerPrinters {
    param([string]$Root)
    $empty = [pscustomobject]@{ Ok = $true; Printers = @() }
    if ([string]::IsNullOrWhiteSpace($Root)) {
        return $empty
    }
    $path = Get-PrinterTcpMarkerPath -Root $Root
    if (-not (Test-Path -LiteralPath $path)) {
        return $empty
    }
    try {
        $text = [System.IO.File]::ReadAllText($path)
        if ([string]::IsNullOrWhiteSpace($text)) {
            return [pscustomobject]@{ Ok = $false; Printers = @() }
        }
        $parsed = $text | ConvertFrom-Json
        if ($null -eq $parsed -or @($parsed.PSObject.Properties.Name) -notcontains 'printers' -or $null -eq $parsed.printers) {
            return [pscustomobject]@{ Ok = $false; Printers = @() }
        }
        $clean = [System.Collections.Generic.List[object]]::new()
        foreach ($item in @($parsed.printers)) {
            if ($item -isnot [System.Management.Automation.PSCustomObject] -or
                [string]::IsNullOrWhiteSpace([string](Get-PrinterTcpField -Object $item -Names @('name')))) {
                return [pscustomobject]@{ Ok = $false; Printers = @() }
            }
            $clean.Add($item)
        }
        if ($clean.Count -gt 0 -and -not [string]::Equals($text, (ConvertTo-PrinterTcpMarkerJson -Printers $clean.ToArray()), [System.StringComparison]::Ordinal)) {
            return [pscustomobject]@{ Ok = $false; Printers = @() }
        }
        if ($clean.Count -eq 0) {
            return [pscustomobject]@{ Ok = $false; Printers = @() }
        }
        return [pscustomobject]@{ Ok = $true; Printers = $clean.ToArray() }
    } catch {
        return [pscustomobject]@{ Ok = $false; Printers = @() }
    }
}
function ConvertTo-PrinterTcpMarkerJson {
    param($Printers)
    $items = [System.Collections.Generic.List[string]]::new()
    foreach ($printer in @($Printers)) {
        if ($null -eq $printer) {
            continue
        }
        $name = ConvertTo-PrinterTcpJsonString -Text ([string](Get-PrinterTcpField -Object $printer -Names @('Name', 'name')))
        $address = ConvertTo-PrinterTcpJsonString -Text ([string](Get-PrinterTcpField -Object $printer -Names @('Address', 'address')))
        $modelId = ConvertTo-PrinterTcpJsonString -Text ([string](Get-PrinterTcpField -Object $printer -Names @('Model', 'model')))
        $items.Add(('{"name":"' + $name + '","address":"' + $address + '","model":"' + $modelId + '"}'))
    }
    if ($items.Count -eq 0) {
        return ''
    }
    return '{"printers":[' + ($items -join ',') + ']}'
}
function Write-PrinterTcpMarkerPrinters {
    param(
        [string]$Root,
        $Printers
    )
    if (-not (Test-Path -LiteralPath $Root)) {
        New-Item -ItemType Directory -Path $Root -Force | Out-Null
    }
    $path = Get-PrinterTcpMarkerPath -Root $Root
    $json = ConvertTo-PrinterTcpMarkerJson -Printers $Printers
    if ([string]::IsNullOrEmpty($json)) {
        if (Test-Path -LiteralPath $path) {
            Remove-Item -LiteralPath $path -Force
        }
        return
    }
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $tmp = $path + '.' + $PID + '.tmp'
    try {
        [System.IO.File]::WriteAllText($tmp, $json, $utf8)
        if (Test-Path -LiteralPath $path) {
            [System.IO.File]::Replace($tmp, $path, [NullString]::Value)
        } else {
            [System.IO.File]::Move($tmp, $path)
        }
    } finally {
        if (Test-Path -LiteralPath $tmp -PathType Leaf) {
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        }
    }
}
function Write-PrinterTcpMarkerName {
    param(
        [string]$Root,
        [string]$Name,
        [string]$Address,
        [string]$Model
    )
    $read = Read-PrinterTcpMarkerPrinters -Root $Root
    if (-not $read.Ok) {
        throw 'could not read the printer marker'
    }
    $next = [System.Collections.Generic.List[object]]::new()
    $replaced = $false
    foreach ($printer in @($read.Printers)) {
        if ($null -eq $printer) {
            continue
        }
        $existing = [string](Get-PrinterTcpField -Object $printer -Names @('Name', 'name'))
        if ([string]::Equals($existing, $Name, [System.StringComparison]::OrdinalIgnoreCase)) {
            $next.Add([pscustomobject]@{ name = $Name; address = $Address; model = $Model })
            $replaced = $true
            continue
        }
        $next.Add($printer)
    }
    if (-not $replaced) {
        $next.Add([pscustomobject]@{ name = $Name; address = $Address; model = $Model })
    }
    Write-PrinterTcpMarkerPrinters -Root $Root -Printers $next.ToArray()
}
function Remove-PrinterTcpMarkerName {
    param(
        [string]$Root,
        [string]$Name
    )
    $read = Read-PrinterTcpMarkerPrinters -Root $Root
    if (-not $read.Ok) {
        throw 'could not read the printer marker'
    }
    $next = [System.Collections.Generic.List[object]]::new()
    foreach ($printer in @($read.Printers)) {
        if ($null -eq $printer) {
            continue
        }
        $existing = [string](Get-PrinterTcpField -Object $printer -Names @('Name', 'name'))
        if ([string]::Equals($existing, $Name, [System.StringComparison]::OrdinalIgnoreCase)) {
            continue
        }
        $next.Add($printer)
    }
    Write-PrinterTcpMarkerPrinters -Root $Root -Printers $next.ToArray()
}
function Split-PrinterTcpQuotedFields {
    param([string]$Text)
    $fields = [System.Collections.Generic.List[string]]::new()
    $current = [System.Text.StringBuilder]::new()
    $inQuote = $false
    if ($null -eq $Text) {
        $Text = ''
    }
    for ($i = 0; $i -lt $Text.Length; $i++) {
        $ch = $Text[$i]
        if ($ch -eq '"') {
            if ($inQuote -and ($i + 1) -lt $Text.Length -and $Text[$i + 1] -eq '"') {
                [void]$current.Append('"')
                $i++
                continue
            }
            $inQuote = -not $inQuote
            continue
        }
        if ($ch -eq ',' -and -not $inQuote) {
            $fields.Add($current.ToString().Trim())
            [void]$current.Clear()
            continue
        }
        [void]$current.Append($ch)
    }
    $fields.Add($current.ToString().Trim())
    return ,$fields.ToArray()
}
function Remove-PrinterTcpInfComment {
    param([string]$Text)
    $builder = [System.Text.StringBuilder]::new()
    $inQuote = $false
    for ($i = 0; $i -lt $Text.Length; $i++) {
        $ch = $Text[$i]
        if ($ch -eq '"') {
            $inQuote = -not $inQuote
            [void]$builder.Append($ch)
            continue
        }
        if ($ch -eq ';' -and -not $inQuote) {
            break
        }
        [void]$builder.Append($ch)
    }
    return $builder.ToString()
}
function Get-PrinterTcpInfSections {
    param([string]$Text)
    $sections = @{}
    $current = ''
    if ($null -eq $Text) {
        $Text = ''
    }
    $normalized = $Text.Replace("`r`n", "`n").Replace("`r", "`n")
    foreach ($raw in $normalized.Split("`n")) {
        $line = (Remove-PrinterTcpInfComment -Text $raw).Trim()
        if ([string]::IsNullOrWhiteSpace($line)) {
            continue
        }
        if ($line.StartsWith('[') -and $line.EndsWith(']')) {
            $current = $line.Substring(1, $line.Length - 2).Trim().ToLowerInvariant()
            if (-not $sections.ContainsKey($current)) {
                $sections[$current] = [System.Collections.Generic.List[object]]::new()
            }
            continue
        }
        if ([string]::IsNullOrWhiteSpace($current)) {
            continue
        }
        $eq = $line.IndexOf('=')
        if ($eq -lt 1) {
            continue
        }
        $key = $line.Substring(0, $eq).Trim()
        $value = $line.Substring($eq + 1).Trim()
        if ($key.Length -ge 2 -and $key.StartsWith('"') -and $key.EndsWith('"')) {
            $key = $key.Substring(1, $key.Length - 2)
        }
        $sections[$current].Add([pscustomobject]@{
                Key   = $key
                Value = $value
            })
    }
    return $sections
}
function Get-PrinterTcpInfSectionEntries {
    param($Sections, [string]$BaseName)
    $amd = ($BaseName + '.amd64').ToLowerInvariant()
    $plain = $BaseName.ToLowerInvariant()
    if ($Sections.ContainsKey($amd)) {
        return ,$Sections[$amd].ToArray()
    }
    if ($Sections.ContainsKey($plain)) {
        return ,$Sections[$plain].ToArray()
    }
    return ,@()
}
function Test-PrinterTcpPathSegment {
    param([string]$Segment)
    if ([string]::IsNullOrWhiteSpace($Segment)) {
        return $false
    }
    if ($Segment -eq '.' -or $Segment -eq '..' -or $Segment.Contains('..')) {
        return $false
    }
    $forbidden = @('\', '/', ':', '*', '?', '"', '<', '>', '|')
    foreach ($ch in $forbidden) {
        if ($Segment.Contains($ch)) {
            return $false
        }
    }
    return $true
}
function Get-PrinterTcpInfSubdirectory {
    param([string]$Raw)
    $text = $Raw.Trim()
    if ($text.StartsWith('\\') -or $text.StartsWith('//')) {
        return $text
    }
    if ($text.StartsWith('\') -or $text.StartsWith('/')) {
        $text = $text.Substring(1)
    }
    return $text.Trim()
}
function Get-PrinterTcpCompressedLeaf {
    param([string]$FileName)
    if ([string]::IsNullOrEmpty($FileName)) {
        return ''
    }
    return $FileName.Substring(0, $FileName.Length - 1) + '_'
}
function Resolve-PrinterTcpDriverFile {
    param(
        [string]$Directory,
        [string]$FileName
    )
    if ([string]::IsNullOrWhiteSpace($Directory) -or -not (Test-Path -LiteralPath $Directory)) {
        return ''
    }
    $compressed = Get-PrinterTcpCompressedLeaf -FileName $FileName
    $direct = Join-Path $Directory $FileName
    if (Test-Path -LiteralPath $direct) {
        return $direct
    }
    if ($compressed -cne $FileName) {
        $alt = Join-Path $Directory $compressed
        if (Test-Path -LiteralPath $alt) {
            return $alt
        }
    }
    foreach ($file in @(Get-ChildItem -LiteralPath $Directory -File -ErrorAction SilentlyContinue)) {
        if ([string]::Equals($file.Name, $FileName, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $file.FullName
        }
        if ([string]::Equals($file.Name, $compressed, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $file.FullName
        }
    }
    return ''
}
function Move-PrinterTcpOneDriverFile {
    param(
        [string]$Root,
        [string]$FileName,
        [string]$Subdirectory
    )
    if ([string]::IsNullOrWhiteSpace($Subdirectory)) {
        $beside = Resolve-PrinterTcpDriverFile -Directory $Root -FileName $FileName
        return -not [string]::IsNullOrWhiteSpace($beside)
    }
    if (-not (Test-PrinterTcpPathSegment -Segment $Subdirectory)) {
        return $false
    }
    $destDir = Join-Path $Root $Subdirectory
    $existing = Resolve-PrinterTcpDriverFile -Directory $destDir -FileName $FileName
    if (-not [string]::IsNullOrWhiteSpace($existing)) {
        return $true
    }
    $source = Resolve-PrinterTcpDriverFile -Directory $Root -FileName $FileName
    if ([string]::IsNullOrWhiteSpace($source)) {
        return $false
    }
    if (-not (Test-Path -LiteralPath $destDir)) {
        New-Item -ItemType Directory -Path $destDir -Force | Out-Null
    }
    $dest = Join-Path $destDir (Split-Path -Leaf $source)
    if (Test-Path -LiteralPath $dest) {
        return $true
    }
    try {
        [System.IO.File]::Move($source, $dest)
    } catch {
        return $false
    }
    return $true
}
function Invoke-PrinterTcpInfLayout {
    param([string]$InfPath)
    if ([string]::IsNullOrWhiteSpace($InfPath) -or -not (Test-Path -LiteralPath $InfPath)) {
        return $false
    }
    $text = [System.IO.File]::ReadAllText($InfPath)
    $sections = Get-PrinterTcpInfSections -Text $text
    $names = Get-PrinterTcpInfSectionEntries -Sections $sections -BaseName 'SourceDisksNames'
    $files = Get-PrinterTcpInfSectionEntries -Sections $sections -BaseName 'SourceDisksFiles'
    $diskSubdir = @{}
    $diskCab = @{}
    foreach ($entry in @($names)) {
        if ($null -eq $entry) {
            continue
        }
        $fields = Split-PrinterTcpQuotedFields -Text ([string]$entry.Value)
        $subdir = ''
        if (@($fields).Count -ge 4) {
            $subdir = Get-PrinterTcpInfSubdirectory -Raw ([string]$fields[3])
        }
        $cab = ''
        if (@($fields).Count -ge 2) {
            $cab = ([string]$fields[1]).Trim()
        }
        $diskSubdir[[string]$entry.Key] = $subdir
        if (-not [string]::IsNullOrWhiteSpace($cab) -and $cab.EndsWith('.cab', [System.StringComparison]::OrdinalIgnoreCase)) {
            $diskCab[[string]$entry.Key] = $cab
        }
    }
    $root = Split-Path -Parent $InfPath
    foreach ($entry in @($files)) {
        if ($null -eq $entry) {
            continue
        }
        $fileName = [string]$entry.Key
        if (-not (Test-PrinterTcpPathSegment -Segment $fileName)) {
            return $false
        }
        $fields = Split-PrinterTcpQuotedFields -Text ([string]$entry.Value)
        $diskId = ''
        if (@($fields).Count -ge 1) {
            $diskId = [string]$fields[0]
        }
        $subdir = ''
        if ($diskSubdir.ContainsKey($diskId)) {
            $subdir = [string]$diskSubdir[$diskId]
        }
        if (Move-PrinterTcpOneDriverFile -Root $root -FileName $fileName -Subdirectory $subdir) {
            continue
        }
        if ([string]::IsNullOrWhiteSpace($subdir) -and $diskCab.ContainsKey($diskId)) {
            $cabName = [string]$diskCab[$diskId]
            if ((Test-PrinterTcpPathSegment -Segment $cabName) -and
                -not [string]::IsNullOrWhiteSpace((Resolve-PrinterTcpDriverFile -Directory $root -FileName $cabName))) {
                continue
            }
        }
        return $false
    }
    return $true
}
function Test-PrinterTcpCatalogSignature {
    param(
        [string]$Status,
        [string]$Subject,
        [string[]]$ChainStatus = @(),
        [bool]$HasTimestamp = $false
    )
    if ($Status -ceq 'Valid') {
        return $true
    }
    if ($HasTimestamp) {
        return $false
    }
    if ($Status -cne 'UnknownError' -and $Status -cne 'NotTrusted') {
        return $false
    }
    if ([string]::IsNullOrWhiteSpace($Subject) -or -not $Subject.Contains('Microsoft Windows Hardware Compatibility Publisher')) {
        return $false
    }
    $sawExpired = $false
    foreach ($flag in @($ChainStatus)) {
        if ([string]::IsNullOrWhiteSpace($flag)) {
            continue
        }
        if ($flag -ceq 'NotTimeNested') {
            continue
        }
        if ($flag -ceq 'NotTimeValid') {
            $sawExpired = $true
            continue
        }
        return $false
    }
    return $sawExpired
}
function Test-PrinterTcpOuterSignature {
    param(
        [string]$ModelId,
        [string]$Status,
        [string]$Subject
    )
    if ($Status -cne 'Valid') {
        return $false
    }
    $model = Get-PrinterTcpModel -Id $ModelId
    if ($null -eq $model) {
        return $false
    }
    $need = [string]$model.OuterSubject
    if ([string]::IsNullOrWhiteSpace($need)) {
        return $false
    }
    return $Subject.Contains($need)
}
function Test-PrinterTcpExcludedDriverPath {
    param([string]$Path)
    $normalized = $Path.Replace('\', '/')
    foreach ($segment in $normalized.Split('/')) {
        if ([string]::Equals($segment, 'FAX', [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
        if ([string]::Equals($segment, 'V4', [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
        if ([string]::Equals($segment, 'WebView2', [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }
    return $false
}
function Test-PrinterTcpWin64Path {
    param([string]$Path)
    return $Path.Replace('\', '/').IndexOf('Win_x64', [System.StringComparison]::OrdinalIgnoreCase) -ge 0
}
function Find-PrinterTcpDriverInf {
    param(
        [string]$Root,
        [string]$InfName
    )
    if ([string]::IsNullOrWhiteSpace($Root) -or -not (Test-Path -LiteralPath $Root)) {
        return ''
    }
    $found = [System.Collections.Generic.List[string]]::new()
    foreach ($file in @(Get-ChildItem -LiteralPath $Root -Recurse -File -ErrorAction SilentlyContinue)) {
        if (-not [string]::Equals($file.Name, $InfName, [System.StringComparison]::OrdinalIgnoreCase)) {
            continue
        }
        if (Test-PrinterTcpExcludedDriverPath -Path $file.FullName) {
            continue
        }
        $found.Add($file.FullName)
    }
    if ($found.Count -eq 0) {
        return ''
    }
    foreach ($path in $found) {
        if (Test-PrinterTcpWin64Path -Path $path) {
            return $path
        }
    }
    return [string]$found[0]
}
function Find-PrinterTcpCatalogFile {
    param(
        [string]$InfPath,
        [string]$CatalogName
    )
    $dir = Split-Path -Parent $InfPath
    if ([string]::IsNullOrWhiteSpace($dir) -or -not (Test-Path -LiteralPath $dir)) {
        return ''
    }
    $direct = Join-Path $dir $CatalogName
    if (Test-Path -LiteralPath $direct) {
        return $direct
    }
    foreach ($file in @(Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue)) {
        if ([string]::Equals($file.Name, $CatalogName, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $file.FullName
        }
    }
    return ''
}
function Get-PrinterTcpQuotedArgument {
    param([string]$Value)
    return '"{0}"' -f $Value
}
function Get-PrinterTcpPnpUtilArgumentList {
    param([string]$InfPath)
    if ([string]::IsNullOrWhiteSpace($InfPath)) {
        return $null
    }
    if (Test-PrinterTcpExcludedDriverPath -Path $InfPath) {
        return $null
    }
    return @('/add-driver', (Get-PrinterTcpQuotedArgument -Value $InfPath))
}
function Get-PrinterTcpExpandArgumentList {
    param(
        [string]$CabPath,
        [string]$Destination
    )
    if ([string]::IsNullOrWhiteSpace($CabPath) -or [string]::IsNullOrWhiteSpace($Destination)) {
        return $null
    }
    return @(
        '-F:*',
        (Get-PrinterTcpQuotedArgument -Value $CabPath),
        (Get-PrinterTcpQuotedArgument -Value $Destination)
    )
}
function Get-PrinterTcpFileSha256 {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return ''
    }
    $hash = Get-FileHash -LiteralPath $Path -Algorithm SHA256
    if ($null -eq $hash -or [string]::IsNullOrWhiteSpace([string]$hash.Hash)) {
        return ''
    }
    return ([string]$hash.Hash).ToLowerInvariant()
}
function Find-PrinterTcpStagedInf {
    param(
        [string]$Root,
        [string]$InfName,
        [string]$Sha256 = ''
    )
    if ([string]::IsNullOrWhiteSpace($Root) -or [string]::IsNullOrWhiteSpace($InfName) -or [string]::IsNullOrWhiteSpace($Sha256)) {
        return ''
    }
    if (-not (Test-Path -LiteralPath $Root)) {
        return ''
    }
    $want = $Sha256.Trim().ToLowerInvariant()
    foreach ($file in @(Get-ChildItem -LiteralPath $Root -Recurse -File -ErrorAction SilentlyContinue)) {
        if (-not [string]::Equals($file.Name, $InfName, [System.StringComparison]::OrdinalIgnoreCase)) {
            continue
        }
        $got = Get-PrinterTcpFileSha256 -Path ([string]$file.FullName)
        if ([string]::Equals($got, $want, [System.StringComparison]::Ordinal)) {
            return [string]$file.FullName
        }
    }
    return ''
}
function Get-PrinterTcpSfxArgumentList {
    param([string]$Directory)
    if ([string]::IsNullOrWhiteSpace($Directory)) {
        return $null
    }
    $target = $Directory
    if ($Directory.Contains(' ')) {
        $target = '"' + $Directory + '"'
    }
    return @('-y', ('-o' + $target))
}
function Get-PrinterTcpChainStatusNames {
    param($Certificate)
    if ($null -eq $Certificate) {
        return @()
    }
    $chain = New-Object System.Security.Cryptography.X509Certificates.X509Chain
    $chain.ChainPolicy.RevocationMode = [System.Security.Cryptography.X509Certificates.X509RevocationMode]::NoCheck
    [void]$chain.Build($Certificate)
    $names = [System.Collections.Generic.List[string]]::new()
    foreach ($entry in @($chain.ChainStatus)) {
        if ($null -eq $entry) {
            continue
        }
        $text = [string]$entry.Status
        if ([string]::IsNullOrWhiteSpace($text) -or $text -ceq 'NoError') {
            continue
        }
        foreach ($part in $text.Split(',')) {
            $name = $part.Trim()
            if (-not [string]::IsNullOrWhiteSpace($name) -and -not $names.Contains($name)) {
                $names.Add($name)
            }
        }
    }
    return ,$names.ToArray()
}
function Get-PrinterTcpSignatureParts {
    param($Signature)
    $chain = @()
    $hasTimestamp = $false
    if ($null -ne $Signature) {
        $props = @($Signature.PSObject.Properties.Name)
        if ($props -contains 'ChainStatus' -and $null -ne $Signature.ChainStatus) {
            foreach ($flag in @($Signature.ChainStatus)) {
                if (-not [string]::IsNullOrWhiteSpace([string]$flag)) {
                    $chain += [string]$flag
                }
            }
        }
        if ($props -contains 'HasTimestamp') {
            $hasTimestamp = [bool]$Signature.HasTimestamp
        }
    }
    return [pscustomobject]@{
        Status       = [string](Get-PrinterTcpField -Object $Signature -Names @('Status', 'status'))
        Subject      = [string](Get-PrinterTcpField -Object $Signature -Names @('Subject', 'subject'))
        ChainStatus  = $chain
        HasTimestamp = $hasTimestamp
    }
}
$script:DownloadFile = {
    param($Url, $Destination, $Referer)
    if ($env:RELIAN_DEPLOY_TEST -eq '1') {
        throw 'refusing to download while a test is running'
    }
    try {
        $tlsNow = [int][Net.ServicePointManager]::SecurityProtocol; if ($tlsNow -ne 0 -and ($tlsNow -band 15360) -eq 0) { [Net.ServicePointManager]::SecurityProtocol = $tlsNow -bor 3072 }
    } catch {
    }
    $parent = Split-Path -Parent $Destination
    if (-not [string]::IsNullOrWhiteSpace($parent) -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    if ([string]::IsNullOrWhiteSpace($Referer)) {
        Invoke-WebRequest -Uri $Url -OutFile $Destination -UseBasicParsing -TimeoutSec 600
        return
    }
    Invoke-WebRequest -Uri $Url -OutFile $Destination -UseBasicParsing -TimeoutSec 600 -Headers @{ Referer = $Referer }
}
$script:RetryDelay = {
    param($Seconds)
    Start-Sleep -Seconds ([int]$Seconds)
}
$script:GetPrinters = {
    if ($env:RELIAN_DEPLOY_TEST -eq '1') {
        throw 'refusing to query printers while a test is running'
    }
    if (-not (Get-Command -Name 'Get-Printer' -ErrorAction SilentlyContinue)) {
        throw 'Get-Printer is not available'
    }
    $list = [System.Collections.Generic.List[object]]::new()
    foreach ($printer in @(Get-Printer -ErrorAction Stop)) {
        if ($null -eq $printer) {
            continue
        }
        $list.Add([pscustomobject]@{
                Name       = [string]$printer.Name
                DriverName = [string]$printer.DriverName
                PortName   = [string]$printer.PortName
            })
    }
    return ,$list.ToArray()
}
$script:GetPrinterPorts = {
    if ($env:RELIAN_DEPLOY_TEST -eq '1') {
        throw 'refusing to query printer ports while a test is running'
    }
    if (-not (Get-Command -Name 'Get-PrinterPort' -ErrorAction SilentlyContinue)) {
        throw 'Get-PrinterPort is not available'
    }
    $list = [System.Collections.Generic.List[object]]::new()
    foreach ($port in @(Get-PrinterPort -ErrorAction Stop)) {
        if ($null -eq $port) {
            continue
        }
        $hostAddress = [string](Get-PrinterTcpField -Object $port -Names @('PrinterHostAddress', 'HostAddress'))
        $list.Add([pscustomobject]@{
                Name        = [string]$port.Name
                HostAddress = $hostAddress
                PortNumber  = [string](Get-PrinterTcpField -Object $port -Names @('PortNumber'))
                Protocol    = [string](Get-PrinterTcpField -Object $port -Names @('Protocol'))
                SNMPEnabled = [string](Get-PrinterTcpField -Object $port -Names @('SNMPEnabled'))
            })
    }
    return ,$list.ToArray()
}
$script:GetInstalledDriverNames = {
    if ($env:RELIAN_DEPLOY_TEST -eq '1') {
        throw 'refusing to query printer drivers while a test is running'
    }
    if (-not (Get-Command -Name 'Get-PrinterDriver' -ErrorAction SilentlyContinue)) {
        throw 'Get-PrinterDriver is not available'
    }
    $list = [System.Collections.Generic.List[object]]::new()
    foreach ($driver in @(Get-PrinterDriver -ErrorAction Stop)) {
        if ($null -eq $driver) {
            continue
        }
        $version = $null
        $props = @($driver.PSObject.Properties.Name)
        if ($props -contains 'DriverVersion') {
            $version = $driver.DriverVersion
        }
        $list.Add([pscustomobject]@{
                Name          = [string]$driver.Name
                DriverVersion = $version
            })
    }
    return ,$list.ToArray()
}
function Get-PrinterTcpPrnPortScript {
    if ([string]::IsNullOrWhiteSpace($env:SystemRoot)) {
        return ''
    }
    $root = Join-Path $env:SystemRoot 'System32\Printing_Admin_Scripts'
    if (-not (Test-Path -LiteralPath $root)) {
        return ''
    }
    foreach ($file in @(Get-ChildItem -LiteralPath $root -Recurse -Filter 'prnport.vbs' -File -ErrorAction SilentlyContinue)) {
        return [string]$file.FullName
    }
    return ''
}
function Get-PrinterTcpPrnPortArgumentList {
    param(
        [string]$ScriptPath,
        [string]$PortName
    )
    if ([string]::IsNullOrWhiteSpace($ScriptPath) -or [string]::IsNullOrWhiteSpace($PortName)) {
        return $null
    }
    return @(
        '//nologo',
        (Get-PrinterTcpQuotedArgument -Value $ScriptPath),
        '-t',
        '-r',
        (Get-PrinterTcpQuotedArgument -Value $PortName),
        '-md'
    )
}
function Disable-PrinterTcpPortSnmp {
    param([string]$Name)
    $scriptPath = Get-PrinterTcpPrnPortScript
    $argumentList = Get-PrinterTcpPrnPortArgumentList -ScriptPath $scriptPath -PortName $Name
    if ($null -eq $argumentList) {
        throw 'prnport.vbs missing'
    }
    $cscript = ''
    if (-not [string]::IsNullOrWhiteSpace($env:SystemRoot)) {
        $cscript = Join-Path $env:SystemRoot 'System32\cscript.exe'
    }
    if ([string]::IsNullOrWhiteSpace($cscript) -or -not (Test-Path -LiteralPath $cscript)) {
        throw 'cscript missing'
    }
    $process = Start-Process -FilePath $cscript -ArgumentList $argumentList -Wait -PassThru -WindowStyle Hidden
    if ($null -eq $process -or [int]$process.ExitCode -ne 0) {
        throw 'could not disable snmp on the printer port'
    }
}
$script:AddPrinterPort = {
    param($Name, $PrinterHostAddress, $PortNumber, $SnmpEnabled)
    if ($env:RELIAN_DEPLOY_TEST -eq '1') {
        throw 'refusing to add a printer port while a test is running'
    }
    Add-PrinterPort -Name $Name -PrinterHostAddress $PrinterHostAddress -PortNumber ([uint32]$PortNumber)
    if ($SnmpEnabled) {
        return
    }
    try {
        Disable-PrinterTcpPortSnmp -Name $Name
    } catch {
        Remove-PrinterPort -Name $Name -ErrorAction SilentlyContinue
        throw
    }
}
$script:AddPrinter = {
    param($Name, $DriverName, $PortName)
    if ($env:RELIAN_DEPLOY_TEST -eq '1') {
        throw 'refusing to add a printer while a test is running'
    }
    Add-Printer -Name $Name -DriverName $DriverName -PortName $PortName
}
$script:AddPrinterDriver = {
    param($Name, $InfPath)
    if ($env:RELIAN_DEPLOY_TEST -eq '1') {
        throw 'refusing to add a printer driver while a test is running'
    }
    if (-not (Get-Command -Name 'Add-PrinterDriver' -ErrorAction SilentlyContinue)) {
        throw 'Add-PrinterDriver is not available'
    }
    Add-PrinterDriver -Name $Name -InfPath $InfPath
    return 0
}
$script:FindStagedInf = {
    param($InfName, $SourceInf)
    if ($env:RELIAN_DEPLOY_TEST -eq '1') {
        throw 'refusing to search the driver store while a test is running'
    }
    $root = ''
    if (-not [string]::IsNullOrWhiteSpace($env:SystemRoot)) {
        $root = Join-Path $env:SystemRoot 'System32\DriverStore\FileRepository'
    }
    $sha = Get-PrinterTcpFileSha256 -Path ([string]$SourceInf)
    return Find-PrinterTcpStagedInf -Root $root -InfName ([string]$InfName) -Sha256 $sha
}
$script:SetPrinter = {
    param($Name, $DriverName, $PortName)
    if ($env:RELIAN_DEPLOY_TEST -eq '1') {
        throw 'refusing to change a printer while a test is running'
    }
    Set-Printer -Name $Name -DriverName $DriverName -PortName $PortName
}
function Initialize-PrinterTcpWinSpool {
    if ('Relian.PrinterTcpWinSpool' -as [type]) {
        return
    }
    $source = @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Runtime.InteropServices;

namespace Relian {
    public static class PrinterTcpWinSpool {
        private const int PRINTER_ALL_ACCESS = 0x000F000C;
        private const int DM_OUT_BUFFER = 2;
        private const int DM_IN_BUFFER = 8;
        private const short DC_BINS = 6;
        private const short DC_BINNAMES = 12;

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private struct PRINTER_DEFAULTS {
            public IntPtr pDatatype;
            public IntPtr pDevMode;
            public int DesiredAccess;
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private struct PRINTER_INFO_2 {
            public IntPtr pServerName;
            public IntPtr pPrinterName;
            public IntPtr pShareName;
            public IntPtr pPortName;
            public IntPtr pDriverName;
            public IntPtr pComment;
            public IntPtr pLocation;
            public IntPtr pDevMode;
            public IntPtr pSepFile;
            public IntPtr pPrintProcessor;
            public IntPtr pDatatype;
            public IntPtr pParameters;
            public IntPtr pSecurityDescriptor;
            public uint Attributes;
            public uint Priority;
            public uint DefaultPriority;
            public uint StartTime;
            public uint UntilTime;
            public uint Status;
            public uint cJobs;
            public uint AveragePPM;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct PRINTER_INFO_8 {
            public IntPtr pDevMode;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct PRINTER_INFO_9 {
            public IntPtr pDevMode;
        }

        [DllImport("winspool.drv", EntryPoint = "OpenPrinterW", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern bool OpenPrinter(string pPrinterName, out IntPtr phPrinter, ref PRINTER_DEFAULTS pDefault);

        [DllImport("winspool.drv", EntryPoint = "ClosePrinter", SetLastError = true)]
        private static extern bool ClosePrinter(IntPtr hPrinter);

        [DllImport("winspool.drv", EntryPoint = "GetPrinterW", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern bool GetPrinter(IntPtr hPrinter, int Level, IntPtr pPrinter, int cbBuf, out int pcbNeeded);

        [DllImport("winspool.drv", EntryPoint = "SetPrinterW", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern bool SetPrinter(IntPtr hPrinter, int Level, IntPtr pPrinter, int Command);

        [DllImport("winspool.drv", EntryPoint = "DocumentPropertiesW", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern int DocumentProperties(IntPtr hwnd, IntPtr hPrinter, string pDeviceName, IntPtr pDevModeOutput, IntPtr pDevModeInput, int fMode);

        [DllImport("winspool.drv", EntryPoint = "DeviceCapabilitiesW", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern int DeviceCapabilities(string pDevice, string pPort, short fwCapability, IntPtr pOutput, IntPtr pDevMode);

        public static void GetDriverBins(string printerName, out int[] binIds, out string[] binNames) {
            binIds = new int[0];
            binNames = new string[0];
            PRINTER_DEFAULTS defs = new PRINTER_DEFAULTS { DesiredAccess = PRINTER_ALL_ACCESS };
            IntPtr hPrinter;
            if (!OpenPrinter(printerName, out hPrinter, ref defs)) {
                return;
            }
            IntPtr pInfo2 = IntPtr.Zero;
            try {
                int needed = 0;
                GetPrinter(hPrinter, 2, IntPtr.Zero, 0, out needed);
                if (needed <= 0) {
                    return;
                }
                pInfo2 = Marshal.AllocHGlobal(needed);
                if (!GetPrinter(hPrinter, 2, pInfo2, needed, out needed)) {
                    return;
                }
                PRINTER_INFO_2 info2 = (PRINTER_INFO_2)Marshal.PtrToStructure(pInfo2, typeof(PRINTER_INFO_2));
                string portName = info2.pPortName != IntPtr.Zero ? Marshal.PtrToStringUni(info2.pPortName) : "";
                int count = DeviceCapabilities(printerName, portName, DC_BINS, IntPtr.Zero, IntPtr.Zero);
                int nameCount = DeviceCapabilities(printerName, portName, DC_BINNAMES, IntPtr.Zero, IntPtr.Zero);
                if (count <= 0 || nameCount <= 0) {
                    return;
                }
                int allocCount = Math.Max(count, nameCount);
                IntPtr pBins = Marshal.AllocHGlobal(allocCount * 2);
                IntPtr pNames = Marshal.AllocHGlobal(allocCount * 24 * 2);
                try {
                    int gotBins = DeviceCapabilities(printerName, portName, DC_BINS, pBins, IntPtr.Zero);
                    int gotNames = DeviceCapabilities(printerName, portName, DC_BINNAMES, pNames, IntPtr.Zero);
                    int pairCount = Math.Min(Math.Min(gotBins, gotNames), allocCount);
                    if (pairCount <= 0) {
                        return;
                    }
                    short[] rawBins = new short[pairCount];
                    Marshal.Copy(pBins, rawBins, 0, pairCount);
                    binIds = new int[pairCount];
                    binNames = new string[pairCount];
                    for (int i = 0; i < pairCount; i++) {
                        binIds[i] = (ushort)rawBins[i];
                        IntPtr namePtr = IntPtr.Add(pNames, i * 48);
                        string name = Marshal.PtrToStringUni(namePtr, 24);
                        int nul = name.IndexOf('\0');
                        if (nul >= 0) {
                            name = name.Substring(0, nul);
                        }
                        binNames[i] = name.Trim();
                    }
                } finally {
                    Marshal.FreeHGlobal(pBins);
                    Marshal.FreeHGlobal(pNames);
                }
            } finally {
                if (pInfo2 != IntPtr.Zero) {
                    Marshal.FreeHGlobal(pInfo2);
                }
                ClosePrinter(hPrinter);
            }
        }

        // The queue's own default DEVMODE (PRINTER_INFO_2.pDevMode), as the spooler holds it, private driver data included.
        public static byte[] ReadPrinterDevMode(string printerName) {
            PRINTER_DEFAULTS defs = new PRINTER_DEFAULTS { DesiredAccess = PRINTER_ALL_ACCESS };
            IntPtr hPrinter;
            if (!OpenPrinter(printerName, out hPrinter, ref defs)) {
                throw new Win32Exception(Marshal.GetLastWin32Error(), "OpenPrinterW failed");
            }
            IntPtr pInfo2 = IntPtr.Zero;
            try {
                int needed = 0;
                GetPrinter(hPrinter, 2, IntPtr.Zero, 0, out needed);
                if (needed <= 0) {
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "GetPrinterW level 2 size failed");
                }
                pInfo2 = Marshal.AllocHGlobal(needed);
                if (!GetPrinter(hPrinter, 2, pInfo2, needed, out needed)) {
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "GetPrinterW level 2 failed");
                }
                PRINTER_INFO_2 info2 = (PRINTER_INFO_2)Marshal.PtrToStructure(pInfo2, typeof(PRINTER_INFO_2));
                if (info2.pDevMode == IntPtr.Zero) {
                    throw new InvalidOperationException("the printer has no default DEVMODE");
                }
                // The DEVMODE lies inside the GetPrinter buffer; read nothing outside it. dmSize is at byte 68, dmDriverExtra at 70.
                long offset = info2.pDevMode.ToInt64() - pInfo2.ToInt64();
                if (offset < 0 || offset + 72 > needed) {
                    throw new InvalidOperationException("the printer's DEVMODE is outside the GetPrinter buffer");
                }
                int size = (ushort)Marshal.ReadInt16(info2.pDevMode, 68) + (ushort)Marshal.ReadInt16(info2.pDevMode, 70);
                if (size < 96 || offset + size > needed) {
                    throw new InvalidOperationException("the printer's DEVMODE size is not valid");
                }
                byte[] bytes = new byte[size];
                Marshal.Copy(info2.pDevMode, bytes, 0, size);
                return bytes;
            } finally {
                if (pInfo2 != IntPtr.Zero) {
                    Marshal.FreeHGlobal(pInfo2);
                }
                ClosePrinter(hPrinter);
            }
        }

        public static byte[] ReadDevMode(string printerName) {
            PRINTER_DEFAULTS defs = new PRINTER_DEFAULTS { DesiredAccess = PRINTER_ALL_ACCESS };
            IntPtr hPrinter;
            if (!OpenPrinter(printerName, out hPrinter, ref defs)) {
                throw new Win32Exception(Marshal.GetLastWin32Error(), "OpenPrinterW failed");
            }
            IntPtr pDevMode = IntPtr.Zero;
            try {
                int dmSize = DocumentProperties(IntPtr.Zero, hPrinter, printerName, IntPtr.Zero, IntPtr.Zero, 0);
                if (dmSize <= 0) {
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "DocumentPropertiesW size query failed");
                }
                pDevMode = Marshal.AllocHGlobal(dmSize);
                int rc = DocumentProperties(IntPtr.Zero, hPrinter, printerName, pDevMode, IntPtr.Zero, DM_OUT_BUFFER);
                if (rc < 0) {
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "DocumentPropertiesW read failed");
                }
                byte[] bytes = new byte[dmSize];
                Marshal.Copy(pDevMode, bytes, 0, dmSize);
                return bytes;
            } finally {
                if (pDevMode != IntPtr.Zero) {
                    Marshal.FreeHGlobal(pDevMode);
                }
                ClosePrinter(hPrinter);
            }
        }

        public static void WriteDevMode(string printerName, byte[] modifiedDevMode) {
            PRINTER_DEFAULTS defs = new PRINTER_DEFAULTS { DesiredAccess = PRINTER_ALL_ACCESS };
            IntPtr hPrinter;
            if (!OpenPrinter(printerName, out hPrinter, ref defs)) {
                throw new Win32Exception(Marshal.GetLastWin32Error(), "OpenPrinterW failed");
            }
            IntPtr pIn = IntPtr.Zero;
            IntPtr pOut = IntPtr.Zero;
            IntPtr pInfo2 = IntPtr.Zero;
            IntPtr pInfo8 = IntPtr.Zero;
            IntPtr pInfo9 = IntPtr.Zero;
            try {
                if (modifiedDevMode == null || modifiedDevMode.Length < 96) {
                    throw new ArgumentException("DEVMODEW buffer is too small");
                }
                int dmSize = DocumentProperties(IntPtr.Zero, hPrinter, printerName, IntPtr.Zero, IntPtr.Zero, 0);
                if (dmSize <= 0) {
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "DocumentPropertiesW size query failed");
                }
                int outSize = Math.Max(dmSize, modifiedDevMode.Length);
                pIn = Marshal.AllocHGlobal(modifiedDevMode.Length);
                Marshal.Copy(modifiedDevMode, 0, pIn, modifiedDevMode.Length);
                pOut = Marshal.AllocHGlobal(outSize);
                int rc = DocumentProperties(IntPtr.Zero, hPrinter, printerName, pOut, pIn, DM_IN_BUFFER | DM_OUT_BUFFER);
                if (rc < 0) {
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "DocumentPropertiesW update failed");
                }

                int needed = 0;
                GetPrinter(hPrinter, 2, IntPtr.Zero, 0, out needed);
                if (needed <= 0) {
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "GetPrinterW level 2 size failed");
                }
                pInfo2 = Marshal.AllocHGlobal(needed);
                if (!GetPrinter(hPrinter, 2, pInfo2, needed, out needed)) {
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "GetPrinterW level 2 failed");
                }
                PRINTER_INFO_2 info2 = (PRINTER_INFO_2)Marshal.PtrToStructure(pInfo2, typeof(PRINTER_INFO_2));
                info2.pDevMode = pOut;
                info2.pSecurityDescriptor = IntPtr.Zero;
                Marshal.StructureToPtr(info2, pInfo2, false);
                if (!SetPrinter(hPrinter, 2, pInfo2, 0)) {
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "SetPrinterW level 2 failed");
                }

                PRINTER_INFO_8 info8 = new PRINTER_INFO_8 { pDevMode = pOut };
                pInfo8 = Marshal.AllocHGlobal(Marshal.SizeOf(typeof(PRINTER_INFO_8)));
                Marshal.StructureToPtr(info8, pInfo8, false);
                if (!SetPrinter(hPrinter, 8, pInfo8, 0)) {
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "SetPrinterW level 8 failed");
                }

                PRINTER_INFO_9 info9 = new PRINTER_INFO_9 { pDevMode = pOut };
                pInfo9 = Marshal.AllocHGlobal(Marshal.SizeOf(typeof(PRINTER_INFO_9)));
                Marshal.StructureToPtr(info9, pInfo9, false);
                SetPrinter(hPrinter, 9, pInfo9, 0);
            } finally {
                if (pInfo9 != IntPtr.Zero) {
                    Marshal.FreeHGlobal(pInfo9);
                }
                if (pInfo8 != IntPtr.Zero) {
                    Marshal.FreeHGlobal(pInfo8);
                }
                if (pInfo2 != IntPtr.Zero) {
                    Marshal.FreeHGlobal(pInfo2);
                }
                if (pOut != IntPtr.Zero) {
                    Marshal.FreeHGlobal(pOut);
                }
                if (pIn != IntPtr.Zero) {
                    Marshal.FreeHGlobal(pIn);
                }
                ClosePrinter(hPrinter);
            }
        }
    }
}
'@
    Add-Type -TypeDefinition $source -ErrorAction Stop
}
$script:SetPrinterDefaults = {
    param($Name, $Color, $Duplex, $Tray, $Model = '')
    if ($env:RELIAN_DEPLOY_TEST -eq '1') {
        throw 'refusing to configure printer defaults while a test is running'
    }
    $spec = Get-PrinterTcpDefaultsSpec -Color ([string]$Color) -Duplex ([string]$Duplex) -Tray ([string]$Tray) -ModelId ([string]$Model)
    if (-not $spec.HasColor -and -not $spec.HasDuplex -and -not $spec.HasTray) {
        return
    }
    Initialize-PrinterTcpWinSpool
    $sourceId = 0
    if ($spec.HasTray) {
        $binIds = [int[]]@()
        $binNames = [string[]]@()
        [Relian.PrinterTcpWinSpool]::GetDriverBins([string]$Name, [ref]$binIds, [ref]$binNames)
        $sourceId = [int](Resolve-PrinterTcpTraySourceId -Tray ([string]$Tray) -BinIds $binIds -BinNames $binNames -ModelId ([string]$Model))
        if ($sourceId -le 0) {
            throw "printer tray $Tray is not available for $Name"
        }
    }
    if (($spec.HasColor -or $spec.HasDuplex) -and (Get-Command -Name 'Set-PrintConfiguration' -ErrorAction SilentlyContinue)) {
        $printConfigArgs = @{
            PrinterName = [string]$Name
            ErrorAction = 'Stop'
        }
        if ($spec.HasColor) {
            $printConfigArgs['Color'] = [bool]$spec.ColorEnabled
        }
        if ($spec.HasDuplex) {
            $printConfigArgs['DuplexingMode'] = [string]$spec.DuplexingMode
        }
        Set-PrintConfiguration @printConfigArgs
    }
    $devModeBytes = [Relian.PrinterTcpWinSpool]::ReadDevMode([string]$Name)
    Set-PrinterTcpDevModeBytes -Bytes $devModeBytes -Spec $spec -SourceId $sourceId
    [Relian.PrinterTcpWinSpool]::WriteDevMode([string]$Name, $devModeBytes)
}
$script:GetPrinterDevMode = {
    param($Name)
    if ($env:RELIAN_DEPLOY_TEST -eq '1') {
        throw 'refusing to read printer defaults while a test is running'
    }
    Initialize-PrinterTcpWinSpool
    return ,[Relian.PrinterTcpWinSpool]::ReadPrinterDevMode([string]$Name)
}
$script:SetPrinterDevMode = {
    param($Name, $Bytes)
    if ($env:RELIAN_DEPLOY_TEST -eq '1') {
        throw 'refusing to write printer defaults while a test is running'
    }
    Initialize-PrinterTcpWinSpool
    [Relian.PrinterTcpWinSpool]::WriteDevMode([string]$Name, [byte[]]$Bytes)
}
$script:RemovePrinter = {
    param($Name)
    if ($env:RELIAN_DEPLOY_TEST -eq '1') {
        throw 'refusing to remove a printer while a test is running'
    }
    Remove-Printer -Name $Name
}
$script:RemovePrinterPort = {
    param($Name)
    if ($env:RELIAN_DEPLOY_TEST -eq '1') {
        throw 'refusing to remove a printer port while a test is running'
    }
    Remove-PrinterPort -Name $Name
}
$script:GetAuthenticodeSignature = {
    param($Path)
    if ($env:RELIAN_DEPLOY_TEST -eq '1') {
        throw 'refusing to read a signature while a test is running'
    }
    $sig = Get-AuthenticodeSignature -LiteralPath $Path
    $subject = ''
    $chainStatus = @()
    $hasTimestamp = $false
    if ($null -ne $sig.SignerCertificate) {
        $subject = [string]$sig.SignerCertificate.Subject
        $chainStatus = @(Get-PrinterTcpChainStatusNames -Certificate $sig.SignerCertificate)
    }
    $sigProps = @($sig.PSObject.Properties.Name)
    if ($sigProps -contains 'TimeStamperCertificate' -and $null -ne $sig.TimeStamperCertificate) {
        $hasTimestamp = $true
    }
    return [pscustomobject]@{
        Status       = [string]$sig.Status
        Subject      = $subject
        ChainStatus  = $chainStatus
        HasTimestamp = $hasTimestamp
    }
}
$script:ExpandCab = {
    param($CabPath, $Destination)
    if ($env:RELIAN_DEPLOY_TEST -eq '1') {
        throw 'refusing to expand a cabinet while a test is running'
    }
    $exe = 'expand.exe'
    if (-not [string]::IsNullOrWhiteSpace($env:SystemRoot)) {
        $exe = Join-Path $env:SystemRoot 'System32\expand.exe'
    }
    $argumentList = Get-PrinterTcpExpandArgumentList -CabPath $CabPath -Destination $Destination
    if ($null -eq $argumentList) {
        throw 'missing expand arguments'
    }
    $process = Start-Process -FilePath $exe -ArgumentList $argumentList -Wait -PassThru -WindowStyle Hidden
    if ($null -eq $process -or [int]$process.ExitCode -ne 0) {
        throw 'cabinet expand failed'
    }
}
$script:ExpandSfx = {
    param($ExePath, $Destination)
    if ($env:RELIAN_DEPLOY_TEST -eq '1') {
        throw 'refusing to expand an sfx while a test is running'
    }
    $argumentList = Get-PrinterTcpSfxArgumentList -Directory $Destination
    if ($null -eq $argumentList) {
        throw 'missing sfx arguments'
    }
    $process = Start-Process -FilePath $ExePath -ArgumentList $argumentList -Wait -PassThru -WindowStyle Hidden
    if ($null -eq $process -or [int]$process.ExitCode -ne 0) {
        throw 'sfx expand failed'
    }
}
$script:ExpandZip = {
    param($ZipPath, $Destination)
    if ($env:RELIAN_DEPLOY_TEST -eq '1') {
        throw 'refusing to expand a zip while a test is running'
    }
    Expand-Archive -LiteralPath $ZipPath -DestinationPath $Destination -Force
}
$script:InvokePnpUtil = {
    param($InfPath)
    if ($env:RELIAN_DEPLOY_TEST -eq '1') {
        throw 'refusing to run pnputil while a test is running'
    }
    $argumentList = Get-PrinterTcpPnpUtilArgumentList -InfPath $InfPath
    if ($null -eq $argumentList) {
        return 1
    }
    $exe = 'pnputil.exe'
    if (-not [string]::IsNullOrWhiteSpace($env:SystemRoot)) {
        $exe = Join-Path $env:SystemRoot 'System32\pnputil.exe'
    }
    $process = Start-Process -FilePath $exe -ArgumentList $argumentList -Wait -PassThru -WindowStyle Hidden
    if ($null -eq $process) {
        return 1
    }
    return [int]$process.ExitCode
}
function Invoke-PrinterTcpEnsureDriver {
    param(
        $Model,
        [string]$Cache,
        [string]$CancelPath,
        [string]$DriverPath = ''
    )
    $destination = Join-Path $Cache ([string]$Model.File)
    if ([string]::IsNullOrEmpty($DriverPath)) {
        $saved = [int](Save-PrinterTcpPayload -Url ([string]$Model.SourceUrl) -Destination $destination -Sha256 ([string]$Model.Sha256) -Label ([string]$Model.Id) -CancelPath $CancelPath -Referer ([string]$Model.Referer))
        if ($saved -ne 0) {
            return $saved
        }
    } else {
        if (-not (Test-Path -LiteralPath $DriverPath -PathType Leaf)) {
            Add-PrinterTcpError -Message "driver file missing for $($Model.Id)"
            return 1
        }
        Copy-Item -LiteralPath $DriverPath -Destination $destination -Force
        if (-not (Get-PrinterTcpFileSha256 -Path $destination).Equals(([string]$Model.Sha256).Trim(), [System.StringComparison]::OrdinalIgnoreCase)) {
            Add-PrinterTcpError -Message "hash mismatch for $($Model.Id)"
            return 1
        }
    }
    if (Test-PrinterTcpCancelled -CancelPath $CancelPath) {
        return 130
    }
    if ([string]$Model.Stage -cne 'Zip') {
        $outer = Get-PrinterTcpSignatureParts -Signature (& $script:GetAuthenticodeSignature -Path $destination)
        if (-not (Test-PrinterTcpOuterSignature -ModelId ([string]$Model.Id) -Status $outer.Status -Subject $outer.Subject)) {
            Add-PrinterTcpError -Message "outer signature rejected for $($Model.Id)"
            return 1
        }
    }
    $extract = Join-Path $Cache 'extract'
    New-Item -ItemType Directory -Path $extract -Force | Out-Null
    if ([string]$Model.Stage -ceq 'Cab') {
        [void](& $script:ExpandCab -CabPath $destination -Destination $extract)
    } elseif ([string]$Model.Stage -ceq 'SevenZipSfx') {
        [void](& $script:ExpandSfx -ExePath $destination -Destination $extract)
    } elseif ([string]$Model.Stage -ceq 'Zip') {
        [void](& $script:ExpandZip -ZipPath $destination -Destination $extract)
    } else {
        Add-PrinterTcpError -Message "unknown stage for $($Model.Id)"
        return 1
    }
    $infPath = Find-PrinterTcpDriverInf -Root $extract -InfName ([string]$Model.Inf)
    if ([string]::IsNullOrWhiteSpace($infPath)) {
        Add-PrinterTcpError -Message "driver inf missing for $($Model.Id)"
        return 1
    }
    if (-not (Invoke-PrinterTcpInfLayout -InfPath $infPath)) {
        Add-PrinterTcpError -Message "driver file layout failed for $($Model.Id)"
        return 1
    }
    $catalog = Find-PrinterTcpCatalogFile -InfPath $infPath -CatalogName ([string]$Model.Catalog)
    if ([string]::IsNullOrWhiteSpace($catalog)) {
        Add-PrinterTcpError -Message "driver catalog missing for $($Model.Id)"
        return 1
    }
    $catalogSig = Get-PrinterTcpSignatureParts -Signature (& $script:GetAuthenticodeSignature -Path $catalog)
    if (-not (Test-PrinterTcpCatalogSignature -Status $catalogSig.Status -Subject $catalogSig.Subject -ChainStatus @($catalogSig.ChainStatus) -HasTimestamp ([bool]$catalogSig.HasTimestamp))) {
        Add-PrinterTcpError -Message "catalog signature rejected for $($Model.Id)"
        return 1
    }
    $argumentList = Get-PrinterTcpPnpUtilArgumentList -InfPath $infPath
    if ($null -eq $argumentList) {
        Add-PrinterTcpError -Message "driver inf rejected for $($Model.Id)"
        return 1
    }
    $pnp = & $script:InvokePnpUtil -InfPath $infPath
    if ($null -eq $pnp -or [int]$pnp -ne 0) {
        Add-PrinterTcpError -Message "pnputil add-driver failed for $($Model.Id)"
        return 1
    }
    $staged = [string](& $script:FindStagedInf -InfName ([string]$Model.Inf) -SourceInf $infPath)
    if ([string]::IsNullOrWhiteSpace($staged)) {
        Add-PrinterTcpError -Message "staged driver inf missing for $($Model.Id)"
        return 1
    }
    $added = & $script:AddPrinterDriver -Name ([string]$Model.DriverName) -InfPath $staged
    if ($null -eq $added -or [int]$added -ne 0) {
        Add-PrinterTcpError -Message "add-printer driver failed for $($Model.Id)"
        return 1
    }
    return 0
}
function Get-PrinterTcpPortHost {
    param($Ports, [string]$PortName)
    if ([string]::IsNullOrWhiteSpace($PortName)) {
        return ''
    }
    foreach ($port in @($Ports)) {
        if ($null -eq $port) {
            continue
        }
        $name = [string](Get-PrinterTcpField -Object $port -Names @('Name', 'name'))
        if (-not [string]::Equals($name, $PortName, [System.StringComparison]::OrdinalIgnoreCase)) {
            continue
        }
        return [string](Get-PrinterTcpField -Object $port -Names @('HostAddress', 'hostAddress', 'PrinterHostAddress'))
    }
    return ''
}
function ConvertTo-PrinterTcpPlanPrinters {
    param($Printers, $Ports)
    $list = [System.Collections.Generic.List[object]]::new()
    foreach ($printer in @($Printers)) {
        if ($null -eq $printer) {
            continue
        }
        $name = [string](Get-PrinterTcpField -Object $printer -Names @('Name', 'name'))
        $driver = [string](Get-PrinterTcpField -Object $printer -Names @('DriverName', 'driverName'))
        $port = [string](Get-PrinterTcpField -Object $printer -Names @('PortName', 'portName'))
        $hostAddress = [string](Get-PrinterTcpField -Object $printer -Names @('HostAddress', 'hostAddress', 'PrinterHostAddress'))
        if ([string]::IsNullOrWhiteSpace($hostAddress)) {
            $hostAddress = Get-PrinterTcpPortHost -Ports $Ports -PortName $port
        }
        $list.Add([pscustomobject]@{
                Name        = $name
                DriverName  = $driver
                PortName    = $port
                HostAddress = $hostAddress
            })
    }
    return ,$list.ToArray()
}
$script:PrinterTcpLockWaitSeconds = 300
function Open-PrinterTcpMarkerLock {
    param([string]$Root)
    if (-not (Test-Path -LiteralPath $Root)) {
        New-Item -ItemType Directory -Path $Root -Force | Out-Null
    }
    $path = Join-Path $Root 'marker.lock'
    $deadline = [DateTime]::UtcNow.AddSeconds([int]$script:PrinterTcpLockWaitSeconds)
    while ($true) {
        try {
            return [System.IO.File]::Open($path, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        } catch [System.IO.IOException] {
            $ex = $_.Exception
            while ($ex -isnot [System.IO.IOException] -and $null -ne $ex.InnerException) {
                $ex = $ex.InnerException
            }
            $code = $ex.HResult
            if ($code -ne -2147024864 -and $code -ne -2147024863 -and $code -ne 11) {
                throw
            }
            if ([DateTime]::UtcNow -ge $deadline) {
                return $null
            }
            Start-Sleep -Milliseconds 500
        }
    }
}
function Invoke-PrinterTcpAction {
    param(
        [string]$DeploymentType,
        [string]$Action,
        [string]$PinVersion,
        [string]$CancelPath,
        [string]$MarkerRoot,
        [string]$PrinterName,
        [string]$PrinterAddress,
        [string]$PrinterModel,
        [string]$PrinterColor = '',
        [string]$PrinterDuplex = '',
        [string]$PrinterTray = '',
        [bool]$AdoptQueue = $false,
        [string]$DriverPath = ''
    )
    $pass = @{}
    foreach ($key in $PSBoundParameters.Keys) {
        $pass[$key] = $PSBoundParameters[$key]
    }
    $validation = [int](Get-PrinterTcpValidationCode -Action $Action -PinVersion $PinVersion -PrinterName $PrinterName -PrinterAddress $PrinterAddress -PrinterModel $PrinterModel -SourceUrl '' -PrinterColor $PrinterColor -PrinterDuplex $PrinterDuplex -PrinterTray $PrinterTray)
    if ($validation -ge 0) {
        return [int](Invoke-PrinterTcpActionLocked @pass)
    }
    if ([string]::IsNullOrWhiteSpace($MarkerRoot)) {
        $MarkerRoot = Get-PrinterTcpDefaultMarkerRoot
    }
    $pass['MarkerRoot'] = $MarkerRoot
    $lock = Open-PrinterTcpMarkerLock -Root $MarkerRoot
    if ($null -eq $lock) {
        Add-PrinterTcpError -Message 'another printer-tcp run holds the marker'
        return 1
    }
    try {
        return [int](Invoke-PrinterTcpActionLocked @pass)
    } finally {
        $lock.Dispose()
    }
}
function Invoke-PrinterTcpActionLocked {
    param(
        [string]$DeploymentType,
        [string]$Action,
        [string]$PinVersion,
        [string]$CancelPath,
        [string]$MarkerRoot,
        [string]$PrinterName,
        [string]$PrinterAddress,
        [string]$PrinterModel,
        [string]$PrinterColor = '',
        [string]$PrinterDuplex = '',
        [string]$PrinterTray = '',
        [bool]$AdoptQueue = $false,
        [string]$DriverPath = ''
    )
    $validation = [int](Get-PrinterTcpValidationCode -Action $Action -PinVersion $PinVersion -PrinterName $PrinterName -PrinterAddress $PrinterAddress -PrinterModel $PrinterModel -SourceUrl '' -PrinterColor $PrinterColor -PrinterDuplex $PrinterDuplex -PrinterTray $PrinterTray)
    if ($validation -ge 0) {
        if ($validation -eq 1) {
            Add-PrinterTcpUrlProblem -ModelId $PrinterModel
        }
        return $validation
    }
    if ([string]::IsNullOrWhiteSpace($MarkerRoot)) {
        $MarkerRoot = Get-PrinterTcpDefaultMarkerRoot
    }
    $markerRead = Read-PrinterTcpMarkerPrinters -Root $MarkerRoot
    if (-not $markerRead.Ok) {
        Add-PrinterTcpError -Message 'could not read the printer marker'
        return 1
    }
    $livePrinters = & $script:GetPrinters
    $livePorts = & $script:GetPrinterPorts
    $driverNames = & $script:GetInstalledDriverNames
    $model = Get-PrinterTcpModel -Id $PrinterModel
    if ($null -eq $model) {
        return 1
    }
    $driverInstalled = $false
    $installedVersion = $null
    foreach ($driver in @($driverNames)) {
        if ($null -eq $driver) {
            continue
        }
        $name = ''
        $version = $null
        if ($driver -is [string]) {
            $name = [string]$driver
        } else {
            $name = [string](Get-PrinterTcpField -Object $driver -Names @('Name', 'name'))
            $driverProps = @($driver.PSObject.Properties.Name)
            if ($driverProps -contains 'DriverVersion') {
                $version = $driver.DriverVersion
            }
        }
        if ([string]::Equals($name, [string]$model.DriverName, [System.StringComparison]::OrdinalIgnoreCase)) {
            $driverInstalled = $true
            $installedVersion = $version
            break
        }
    }
    $planPrinters = ConvertTo-PrinterTcpPlanPrinters -Printers $livePrinters -Ports $livePorts
    $plan = Get-PrinterTcpPlan -Action $Action -PinVersion $PinVersion -PrinterName $PrinterName -PrinterAddress $PrinterAddress -PrinterModel $PrinterModel -PrinterColor $PrinterColor -PrinterDuplex $PrinterDuplex -PrinterTray $PrinterTray -SourceUrl '' -MarkerPrinters $markerRead.Printers -ExistingPrinters $planPrinters -ExistingPorts $livePorts -DriverInstalled $driverInstalled -InstalledDriverVersion $installedVersion -AdoptQueue $AdoptQueue
    if ($null -ne $plan.ExitCode) {
        return [int]$plan.ExitCode
    }
    if (Test-PrinterTcpCancelled -CancelPath $CancelPath) {
        return 130
    }
    $cache = ''
    $attemptedUpdate = $false
    $createdQueue = $false
    $createdPort = $false
    $savedDevMode = $null
    $attemptedDefaults = $false
    $portSettings = Get-PrinterTcpPortSettings -Address $PrinterAddress
    try {
        if (($plan.ConfigureDefaults -or $plan.UpdateQueue) -and -not $plan.CreateQueue) {
            $savedDevMode = & $script:GetPrinterDevMode -Name $PrinterName
        }
        if ($plan.EnsureDriver) {
            $cache = Join-Path ([System.IO.Path]::GetTempPath()) ('relian-printer-tcp-' + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path $cache -Force | Out-Null
            $ensured = [int](Invoke-PrinterTcpEnsureDriver -Model $model -Cache $cache -CancelPath $CancelPath -DriverPath $DriverPath)
            if ($ensured -ne 0) {
                return $ensured
            }
        }
        if ($plan.CreatePort) {
            [void](& $script:AddPrinterPort -Name $portSettings.Name -PrinterHostAddress $portSettings.PrinterHostAddress -PortNumber $portSettings.PortNumber -SnmpEnabled $portSettings.SnmpEnabled)
            $createdPort = $true
        }
        if ($plan.RemoveQueue) {
            [void](& $script:RemovePrinter -Name $PrinterName)
        }
        if ($plan.UpdateQueue) {
            $attemptedUpdate = $true
            [void](& $script:SetPrinter -Name $PrinterName -DriverName ([string]$model.DriverName) -PortName $portSettings.Name)
        }
        if ($plan.CreateQueue) {
            [void](& $script:AddPrinter -Name $PrinterName -DriverName ([string]$model.DriverName) -PortName $portSettings.Name)
            $createdQueue = $true
        }
        if ($plan.ConfigureDefaults) {
            $attemptedDefaults = $true
            [void](& $script:SetPrinterDefaults -Name $PrinterName -Color $PrinterColor -Duplex $PrinterDuplex -Tray $PrinterTray -Model $PrinterModel)
        }
        if ($plan.RemovePort) {
            [void](& $script:RemovePrinterPort -Name ([string]$plan.RemovePortName))
        }
        if ($plan.ClearMarker) {
            Remove-PrinterTcpMarkerName -Root $MarkerRoot -Name $PrinterName
        } elseif ($plan.WriteMarker) {
            Write-PrinterTcpMarkerName -Root $MarkerRoot -Name $PrinterName -Address $PrinterAddress -Model $PrinterModel
        }
        return 0
    } catch {
        if ($createdQueue) {
            try {
                [void](& $script:RemovePrinter -Name $PrinterName)
            } catch {
                Add-PrinterTcpError -Message "could not remove printer $PrinterName"
            }
        }
        $driverBack = $true
        if ($attemptedUpdate) {
            try {
                [void](& $script:SetPrinter -Name $PrinterName -DriverName ([string]$plan.PreviousDriver) -PortName ([string]$plan.PreviousPort))
            } catch {
                $driverBack = $false
                Add-PrinterTcpError -Message "could not restore printer $PrinterName"
            }
        }
        if ($null -ne $savedDevMode -and ($attemptedUpdate -or $attemptedDefaults) -and $driverBack) {
            try {
                [void](& $script:SetPrinterDevMode -Name $PrinterName -Bytes $savedDevMode)
            } catch {
                Add-PrinterTcpError -Message "could not restore the defaults of printer $PrinterName"
            }
        }
        if ($createdPort) {
            try {
                [void](& $script:RemovePrinterPort -Name $portSettings.Name)
            } catch {
                Add-PrinterTcpError -Message "could not remove printer port $($portSettings.Name)"
            }
        }
        $detail = [string]$_.Exception.Message
        if ($detail -match '://') {
            $detail = "printer tcp failed for $PrinterModel"
        }
        if ([string]::IsNullOrWhiteSpace($detail)) {
            $detail = "printer tcp failed for $PrinterModel"
        }
        Add-PrinterTcpError -Message $detail
        return 1
    } finally {
        if (-not [string]::IsNullOrWhiteSpace($cache)) {
            try {
                if (Test-Path -LiteralPath $cache) {
                    Remove-Item -LiteralPath $cache -Recurse -Force -ErrorAction Stop
                }
            } catch {
                Add-PrinterTcpError -Message 'could not remove the driver cache'
            }
        }
    }
}
if ($env:RELIAN_DEPLOY_TEST -eq '1' -and $MyInvocation.InvocationName -eq '.') {
    return
}
foreach ($name in @('DeploymentType', 'Action', 'PinVersion')) {
    if (-not $PSBoundParameters.ContainsKey($name)) {
        [Console]::Error.WriteLine("missing parameter $name")
        exit 1
    }
}
if ($PSBoundParameters.ContainsKey('DriverPath') -and [string]::IsNullOrWhiteSpace($DriverPath)) {
    [Console]::Error.WriteLine('DriverPath is empty')
    exit 1
}
try {
    if (-not [string]::IsNullOrWhiteSpace($DriverPath) -and -not [System.IO.Path]::IsPathRooted($DriverPath)) {
        $DriverPath = Join-Path $PSScriptRoot $DriverPath
    }
    $printerTcpExit = [int](Invoke-PrinterTcpAction -DeploymentType $DeploymentType -Action $Action -PinVersion $PinVersion -CancelPath $CancelPath -MarkerRoot $MarkerRoot -PrinterName $PrinterName -PrinterAddress $PrinterAddress -PrinterModel $PrinterModel -PrinterColor $PrinterColor -PrinterDuplex $PrinterDuplex -PrinterTray $PrinterTray -AdoptQueue ([bool]$AdoptQueue) -DriverPath $DriverPath)
    exit $printerTcpExit
} catch {
    $detail = [string]$_.Exception.Message
    if ($detail -match '://') {
        $detail = 'printer tcp package failed'
    }
    [Console]::Error.WriteLine($detail)
    exit 1
}
