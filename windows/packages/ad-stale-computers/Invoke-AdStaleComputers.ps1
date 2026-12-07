[CmdletBinding()]
param(
    [string]$DeploymentType,
    [string]$Action,
    [string]$PinVersion,
    [string]$Mode = 'Report',
    [string]$Days = '180',
    [string]$Filter = 'Stale',
    [string]$Offset = '0',
    [string]$Names = '',
    [string]$RecipientKey = '',
    [string]$WhatIf = 'false',
    [string]$Move = 'false'
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$script:AscMaxNames = 10
$script:AscMaxBytes = 8000
$script:AscDisabledOu = 'Disabled Computers'
$script:AscProperties = @('OperatingSystem', 'lastLogonTimestamp', 'pwdLastSet', 'Enabled', 'servicePrincipalName', 'primaryGroupID', 'userAccountControl', 'Description')
$script:AscSchemaHas = {
    param($Name)
    [bool](Get-ADObject -SearchBase (Get-ADRootDSE).schemaNamingContext -LDAPFilter "(lDAPDisplayName=$Name)")
}
$script:AscGetComputers = { param($Properties) @(Get-ADComputer -Filter * -Properties $Properties) }
$script:AscGetComputer = { param($Name, $Properties) Get-ADComputer -Identity $Name -Properties $Properties }
$script:AscGetRecoveryAll = { @(Get-ADObject -LDAPFilter '(objectClass=msFVE-RecoveryInformation)') }
$script:AscGetRecovery = {
    param($Dn)
    @(Get-ADObject -SearchBase $Dn -SearchScope OneLevel -LDAPFilter '(objectClass=msFVE-RecoveryInformation)' -Properties 'msFVE-RecoveryPassword', 'msFVE-RecoveryGuid', 'whenCreated')
}
$script:AscDomainDn = { (Get-ADDomain).DistinguishedName }
$script:AscDisable = {
    param($Dn, $Description)
    Disable-ADAccount -Identity $Dn
    Set-ADComputer -Identity $Dn -Description $Description
}
$script:AscEnsureOu = {
    param($DomainDn, $Name)
    $dn = "OU=$Name,$DomainDn"
    if (-not (Get-ADObject -LDAPFilter "(&(objectClass=organizationalUnit)(distinguishedName=$dn))")) {
        New-ADOrganizationalUnit -Name $Name -Path $DomainDn -ProtectedFromAccidentalDeletion $true
    }
    return $dn
}
$script:AscMoveTo = { param($Dn, $TargetDn) Move-ADObject -Identity $Dn -TargetPath $TargetDn }
function ConvertFrom-AscFileTime {
    param($Value)
    if ($null -eq $Value) { return $null }
    $v = [int64]$Value
    if ($v -le 0 -or $v -eq [int64]::MaxValue) { return $null }
    return [DateTime]::FromFileTimeUtc($v)
}
function Format-AscDate {
    param($Date)
    if ($null -eq $Date) { return $null }
    return $Date.ToString('yyyy-MM-dd')
}
function Get-AscParentDn {
    param([string]$Dn)
    $m = [regex]::Match($Dn, '\A(?:\\.|[^,\\])*,(.*)\z')
    if ($m.Success) { return $m.Groups[1].Value }
    return ''
}
function Get-AscExclusion {
    param($Computer)
    $uac = 0; if ($Computer.userAccountControl) { $uac = [int]$Computer.userAccountControl }
    $group = 0; if ($Computer.primaryGroupID) { $group = [int]$Computer.primaryGroupID }
    if (($uac -band 8192) -or $group -eq 516 -or $group -eq 521) { return 'domainController' }
    if ((Get-AscParentDn ([string]$Computer.DistinguishedName)) -match '(?i)\AOU=Domain Controllers,') { return 'domainController' }
    if ([string]$Computer.Name -eq 'AZUREADSSOACC') { return 'entraSeamlessSso' }
    if ([string]$Computer.OperatingSystem -like '*Server*') { return 'server' }
    foreach ($spn in @($Computer.servicePrincipalName)) {
        if ([string]$spn -like 'MSClusterVirtualServer/*') { return 'cluster' }
    }
    if ((Get-AscParentDn ([string]$Computer.DistinguishedName)) -match '(?i)(\A|,)OU=(?:\\.|[^,\\])*Server') { return 'serversOu' }
    return $null
}
function Get-AscClipped {
    param([AllowEmptyString()][string]$Text, [int]$Max)
    if ($Text.Length -le $Max) { return $Text }
    return $Text.Substring(0, $Max) + '[clipped]'
}
function Test-AscStale {
    param($Computer, [datetime]$Cutoff)
    $last = ConvertFrom-AscFileTime $Computer.lastLogonTimestamp
    $pwdSet = ConvertFrom-AscFileTime $Computer.pwdLastSet
    return ($null -eq $last -or $last -lt $Cutoff) -and ($null -eq $pwdSet -or $pwdSet -lt $Cutoff)
}
function ConvertTo-AscNameList {
    param([AllowEmptyString()][string]$Names)
    $list = @($Names -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ } | Select-Object -Unique)
    if ($list.Count -eq 0) { throw 'Names is empty.' }
    if ($list.Count -gt $script:AscMaxNames) { throw "At most $($script:AscMaxNames) names per run." }
    foreach ($n in $list) {
        if ($n -notmatch '\A[A-Za-z0-9][A-Za-z0-9_-]{0,14}\z') { throw 'A name is not a valid computer name.' }
    }
    return , $list
}
function Get-AscDays {
    param([string]$Days)
    $d = 0
    if (-not [int]::TryParse($Days, [ref]$d) -or $d -lt 30 -or $d -gt 3650) { throw 'Days must be 30 to 3650.' }
    return $d
}
function ConvertTo-AscBool {
    param([string]$Value, [string]$Name)
    if ($Value -eq 'true') { return $true }
    if ($Value -eq 'false' -or $Value -eq '') { return $false }
    throw "$Name must be true or false."
}
function Get-AscLapsAttributes {
    $attrs = @()
    foreach ($a in @('ms-Mcs-AdmPwd', 'ms-Mcs-AdmPwdExpirationTime', 'msLAPS-Password', 'msLAPS-EncryptedPassword', 'msLAPS-PasswordExpirationTime')) {
        if (& $script:AscSchemaHas $a) { $attrs += $a }
    }
    return , $attrs
}
function Get-AscValue {
    param($Computer, [string]$Name)
    $prop = $Computer.PSObject.Properties[$Name]
    if (-not $prop) { return $null }
    if ($prop.Value -is [byte[]]) { return , $prop.Value }
    $values = @($prop.Value | Where-Object { $null -ne $_ -and "$_" -ne '' })
    if ($values.Count -eq 0) { return $null }
    return , $values[0]
}
function Get-AscLapsKind {
    param($Computer)
    $kinds = @()
    foreach ($p in @(@('ms-Mcs-AdmPwdExpirationTime', 'legacy'), @('msLAPS-PasswordExpirationTime', 'windows'))) {
        if ($null -ne (Get-AscValue $Computer $p[0])) { $kinds += $p[1] }
    }
    return ($kinds -join '+')
}
function Protect-AscBackup {
    param($Value, [string]$RecipientKey)
    $json = [Text.Encoding]::UTF8.GetBytes(($Value | ConvertTo-Json -Depth 6 -Compress))
    $ms = [IO.MemoryStream]::new()
    $gz = [IO.Compression.GZipStream]::new($ms, [IO.Compression.CompressionMode]::Compress)
    $gz.Write($json, 0, $json.Length); $gz.Dispose()
    return Protect-RelianSecret -Plain $ms.ToArray() -RecipientKey $RecipientKey
}
function Protect-RelianSecret {
    param([byte[]]$Plain, [string]$RecipientKey)
    $modulus = [Convert]::FromBase64String($RecipientKey)
    if ($modulus.Length -lt 256) { throw 'RecipientKey must be an RSA modulus of 2048 bits or more.' }
    $aes = [Security.Cryptography.AesCryptoServiceProvider]::new()
    $rsa = [Security.Cryptography.RSACryptoServiceProvider]::new()
    try {
        $aes.KeySize = 256; $aes.Mode = 'CBC'; $aes.Padding = 'PKCS7'
        $aes.GenerateKey(); $aes.GenerateIV()
        $cipher = $aes.CreateEncryptor().TransformFinalBlock($Plain, 0, $Plain.Length)
        $p = [Security.Cryptography.RSAParameters]::new()
        $p.Modulus = $modulus; $p.Exponent = [byte[]](1, 0, 1)
        $rsa.ImportParameters($p)
        $macKey = [byte[]]::new(32)
        $rng = [Security.Cryptography.RNGCryptoServiceProvider]::new(); $rng.GetBytes($macKey); $rng.Dispose()
        $iv = [Convert]::ToBase64String($aes.IV); $data = [Convert]::ToBase64String($cipher)
        $hmac = [Security.Cryptography.HMACSHA256]::new($macKey)
        $mac = [Convert]::ToBase64String($hmac.ComputeHash([Text.Encoding]::ASCII.GetBytes("2|$iv|$data"))); $hmac.Dispose()
        return [ordered]@{ v = '2'; key = [Convert]::ToBase64String($rsa.Encrypt([byte[]]($aes.Key + $macKey), $true)); iv = $iv; data = $data; mac = $mac }
    } finally {
        $aes.Dispose(); $rsa.Dispose()
    }
}
function Invoke-AscReport {
    param([int]$Days, [string]$Filter = 'Stale', [int]$Offset = 0, [datetime]$Now = [datetime]::UtcNow)
    if (@('Stale', 'All') -notcontains $Filter) { throw 'Filter must be Stale or All.' }
    $cutoff = $Now.AddDays(-$Days)
    $laps = Get-AscLapsAttributes
    $props = @($script:AscProperties) + @($laps | Where-Object { $_ -like '*ExpirationTime' })
    $recovery = @{}
    foreach ($r in & $script:AscGetRecoveryAll) {
        $parent = Get-AscParentDn ([string]$r.DistinguishedName)
        if ($recovery.ContainsKey($parent)) { $recovery[$parent]++ } else { $recovery[$parent] = 1 }
    }
    $excluded = [ordered]@{ domainController = 0; entraSeamlessSso = 0; server = 0; cluster = 0; serversOu = 0 }
    $rows = [Collections.Generic.List[object]]::new()
    $all = @(& $script:AscGetComputers $props)
    $stale = 0
    foreach ($c in @($all | Sort-Object -Property Name)) {
        $why = Get-AscExclusion $c
        if ($why) { $excluded[$why]++; continue }
        $isStale = Test-AscStale $c $cutoff
        if ($isStale) { $stale++ }
        if ($Filter -eq 'Stale' -and -not $isStale) { continue }
        $bl = 0; if ($recovery.ContainsKey([string]$c.DistinguishedName)) { $bl = $recovery[[string]$c.DistinguishedName] }
        $rows.Add([ordered]@{
                name = [string]$c.Name; dn = [string]$c.DistinguishedName; os = [string]$c.OperatingSystem
                lastLogon = Format-AscDate (ConvertFrom-AscFileTime $c.lastLogonTimestamp); pwdLastSet = Format-AscDate (ConvertFrom-AscFileTime $c.pwdLastSet)
                enabled = [bool]$c.Enabled; description = (Get-AscClipped ([string]$c.Description) 200); stale = $isStale; bitlocker = $bl; laps = Get-AscLapsKind $c
            })
    }
    $page = @($rows | Select-Object -Skip $Offset)
    $report = [ordered]@{
        version = '1'; status = 'collected'; mode = 'Report'; cutoff = Format-AscDate $cutoff; filter = $Filter
        total = $all.Count; excluded = $excluded; stale = $stale; matched = $rows.Count; offset = $Offset; truncated = $false; computers = $page
    }
    for ($keep = $page.Count; ; $keep--) {
        $report.computers = @($page | Select-Object -First $keep)
        $report.truncated = $keep -lt $page.Count
        if ($Offset + $keep -lt $rows.Count) { $report.nextOffset = $Offset + $keep } else { $report.Remove('nextOffset') }
        $json = $report | ConvertTo-Json -Depth 6 -Compress
        if ([Text.Encoding]::UTF8.GetByteCount($json) -le $script:AscMaxBytes) { return $json }
        if ($keep -le 1) { throw 'A single computer row exceeds the output budget.' }
    }
}
function Invoke-AscApply {
    param([string[]]$Names, [int]$Days, [string]$RecipientKey, [bool]$WhatIf, [bool]$Move, [datetime]$Now = [datetime]::UtcNow)
    if ([string]::IsNullOrWhiteSpace($RecipientKey)) { throw 'Apply needs RecipientKey.' }
    $cutoff = $Now.AddDays(-$Days)
    $description = "Disabled by Relian $($Now.ToString('yyyy-MM-dd')) stale >$($Days)d"
    $laps = Get-AscLapsAttributes
    $props = @($script:AscProperties) + @($laps)
    $results = [Collections.Generic.List[object]]::new()
    $backup = [Collections.Generic.List[object]]::new()
    $accepted = [Collections.Generic.List[object]]::new()
    foreach ($name in $Names) {
        $c = $null
        try { $c = & $script:AscGetComputer $name $props } catch { $c = $null }
        if ($null -eq $c) { $results.Add([ordered]@{ name = $name; result = 'notFound' }); continue }
        $entry = [ordered]@{ name = [string]$c.Name; dn = [string]$c.DistinguishedName; bitlocker = @(); laps = [ordered]@{} }
        foreach ($r in @(& $script:AscGetRecovery ([string]$c.DistinguishedName))) {
            $guid = $r.'msFVE-RecoveryGuid'
            if ($guid -is [byte[]]) { $guid = ([guid]::new($guid)).ToString() }
            $entry.bitlocker += [ordered]@{ recoveryGuid = [string]$guid; recoveryKey = [string]$r.'msFVE-RecoveryPassword'; created = Format-AscDate $r.whenCreated }
        }
        foreach ($a in $laps) {
            $v = Get-AscValue $c $a
            if ($null -eq $v) { continue }
            if ($v -is [byte[]]) { $v = [Convert]::ToBase64String($v) }
            $entry.laps[$a] = [string]$v
        }
        $backup.Add($entry)
        $row = [ordered]@{
            name = [string]$c.Name; dn = [string]$c.DistinguishedName; os = [string]$c.OperatingSystem
            lastLogon = Format-AscDate (ConvertFrom-AscFileTime $c.lastLogonTimestamp); enabled = [bool]$c.Enabled
            bitlocker = @($entry.bitlocker).Count; laps = @($entry.laps.Keys) -join '+'
        }
        $why = Get-AscExclusion $c
        if ($why) { $row.result = "refused:$why" }
        elseif (-not (Test-AscStale $c $cutoff)) { $row.result = 'refused:notStale' }
        else { $row.result = 'planned'; $accepted.Add($row) }
        $results.Add($row)
    }
    $protected = Protect-AscBackup -Value $backup.ToArray() -RecipientKey $RecipientKey
    $failed = @($results | Where-Object { $_.result -ne 'planned' }).Count -gt 0
    $report = [ordered]@{
        version = '1'; status = 'ok'; mode = 'Apply'; whatIf = $WhatIf; move = $Move
        cutoff = Format-AscDate $cutoff; description = $description; computers = $results.ToArray(); backup = $protected
    }
    $reserve = 64; if ($Move) { $reserve = 600 }
    $planned = [Text.Encoding]::UTF8.GetByteCount(($report | ConvertTo-Json -Depth 6 -Compress)) + $reserve * $accepted.Count
    if ($planned -gt $script:AscMaxBytes) { throw 'The output would exceed 8000 bytes. Pass fewer names.' }
    if (-not $WhatIf) {
        $target = $null
        foreach ($row in $accepted) {
            try {
                & $script:AscDisable $row.dn $description
                $row.result = 'disabled'
                if ($Move) {
                    if (-not $target) { $target = & $script:AscEnsureOu (& $script:AscDomainDn) $script:AscDisabledOu }
                    & $script:AscMoveTo $row.dn $target
                    $row.result = 'disabledMoved'
                    $row.movedTo = $target
                }
            } catch {
                $row.result = "$($row.result);failed:$($_.Exception.GetType().Name)"
                $failed = $true
            }
        }
    }
    if ($failed) { $report.status = 'partial' }
    return @{ Json = ($report | ConvertTo-Json -Depth 6 -Compress); Failed = $failed }
}
if ($env:RELIAN_DEPLOY_TEST -eq '1' -and $MyInvocation.InvocationName -eq '.') { return }
if ([string]::IsNullOrWhiteSpace($PinVersion)) { exit 0 }
if ($Action -eq 'Uninstall') { Write-Output '{"status":"nothingToUninstall"}'; exit 0 }
if (@('Install', 'Update', 'Repair', 'Reinstall') -notcontains $Action) { [Console]::Error.WriteLine('Unsupported action.'); exit 1 }
try {
    $d = Get-AscDays $Days
    Import-Module ActiveDirectory
    if ($Mode -eq 'Report') {
        $o = 0; if (-not [int]::TryParse($Offset, [ref]$o) -or $o -lt 0) { throw 'Offset must be a whole number.' }
        Write-Output (Invoke-AscReport -Days $d -Filter $Filter -Offset $o)
        exit 0
    }
    if ($Mode -eq 'Apply') {
        $r = Invoke-AscApply -Names (ConvertTo-AscNameList $Names) -Days $d -RecipientKey $RecipientKey -WhatIf (ConvertTo-AscBool $WhatIf 'WhatIf') -Move (ConvertTo-AscBool $Move 'Move')
        Write-Output $r.Json
        if ($r.Failed) { exit 1 } else { exit 0 }
    }
    throw 'Mode must be Report or Apply.'
} catch {
    Write-Output ('{"status":"failed","error":' + (ConvertTo-Json ([string]$_.Exception.Message) -Compress) + '}')
    exit 1
}
