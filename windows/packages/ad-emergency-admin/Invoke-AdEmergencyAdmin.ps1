[CmdletBinding()]
param(
    [string]$DeploymentType,
    [string]$Action,
    [string]$PinVersion,
    [string]$Mode = 'Report',
    [string]$Account = '',
    [string]$DisplayName = '',
    [string]$Ou = '',
    [string]$RecipientKey = '',
    [string]$EnterpriseAdmin = 'false'
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$script:AeaJob = 'ad-emergency-admin'
$script:AeaAdminDescription = 'User_NoSync'
$script:AeaAlphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789'
$script:AeaProperties = @('DisplayName', 'Enabled', 'PasswordNeverExpires', 'AccountNotDelegated', 'pwdLastSet', 'lastLogonTimestamp', 'memberOf', 'adminDescription', 'mS-DS-ConsistencyGuid')
$script:AeaFill = {
    param([byte[]]$Buffer)
    $rng = [Security.Cryptography.RNGCryptoServiceProvider]::new()
    try { $rng.GetBytes($Buffer) } finally { $rng.Dispose() }
}
$script:AeaServer = { [Net.Dns]::GetHostEntry([Environment]::MachineName).HostName }
$script:AeaDomain = {
    param($Server)
    $d = Get-ADDomain -Server $Server
    [pscustomobject]@{ DNSRoot = $d.DNSRoot; NetBIOSName = $d.NetBIOSName; DistinguishedName = $d.DistinguishedName; DomainSID = [string]$d.DomainSID
        ForestRoot = ((Get-ADForest -Server $Server).RootDomain -eq $d.DNSRoot) }
}
$script:AeaGetUser = { param($Server, $Sam) Get-ADUser -Server $Server -Filter "sAMAccountName -eq '$Sam'" -Properties $script:AeaProperties }
$script:AeaGetGroup = { param($Server, $Sid) Get-ADGroup -Server $Server -Identity $Sid }
$script:AeaOuExists = { param($Server, $Dn) try { [void](Get-ADObject -Server $Server -Identity $Dn); $true } catch { $false } }
$script:AeaNewUser = {
    param($Server, $Sam, $Name, $Path, [securestring]$Password)
    $flags = @{ Enabled = $true; PasswordNeverExpires = $true; AccountNotDelegated = $true; OtherAttributes = @{ adminDescription = $script:AeaAdminDescription } }
    New-ADUser -Server $Server -Name $Name -DisplayName $Name -SamAccountName $Sam -Path $Path -AccountPassword $Password @flags
}
$script:AeaSetPassword = { param($Server, $Dn, [securestring]$Password) Set-ADAccountPassword -Server $Server -Identity $Dn -Reset -NewPassword $Password }
$script:AeaSetUser = {
    param($Server, $Dn)
    Set-ADUser -Server $Server -Identity $Dn -Enabled $true -PasswordNeverExpires $true -AccountNotDelegated $true -Replace @{ adminDescription = $script:AeaAdminDescription }
}
$script:AeaAddMember = { param($Server, $GroupDn, $Dn) Add-ADGroupMember -Server $Server -Identity $GroupDn -Members $Dn }
$script:AeaValidate = {
    param($Server, $Sam, [securestring]$Password)
    Add-Type -AssemblyName System.DirectoryServices.AccountManagement
    $ctx = [DirectoryServices.AccountManagement.PrincipalContext]::new([DirectoryServices.AccountManagement.ContextType]::Domain, $Server)
    try {
        return $ctx.ValidateCredentials($Sam, [Net.NetworkCredential]::new('', $Password).Password, [DirectoryServices.AccountManagement.ContextOptions]::Negotiate)
    } finally { $ctx.Dispose() }
}
function Assert-AeaAccount {
    param([AllowEmptyString()][string]$Name)
    if ($Name -notmatch '\A[A-Za-z0-9_][A-Za-z0-9._-]{0,19}\z') { throw 'Account must be 1 to 20 of A-Z a-z 0-9 . _ - and not start with . or -.' }
    return $Name
}
function Assert-AeaDn {
    param([AllowEmptyString()][string]$Dn)
    if ($Dn -notmatch '\A(?:(?:OU|CN)=[A-Za-z0-9 ._-]+,)+DC=[A-Za-z0-9-]+(?:,DC=[A-Za-z0-9-]+)*\z') { throw 'Ou must be a DN such as OU=Name,DC=example,DC=com.' }
    return $Dn
}
function New-AeaPassword {
    param([string[]]$Avoid = @())
    $tokens = @($Avoid | ForEach-Object { $_; $_ -split '[\s,._#-]+' } | Where-Object { $_.Length -ge 3 })
    $n = $script:AeaAlphabet.Length
    while ($true) {
        $chars = [char[]]::new(35)
        $buffer = [byte[]]::new(128)
        & $script:AeaFill $buffer
        $i = 0; $pos = 0
        while ($pos -lt 35 -and $i -lt $buffer.Length) {
            if ($pos % 6 -eq 5) { $chars[$pos] = '-'; $pos++; continue }
            $b = $buffer[$i]; $i++
            if ($b -ge 224) { continue }
            $chars[$pos] = $script:AeaAlphabet[$b % $n]; $pos++
        }
        $ok = $pos -eq 35
        $text = [string]::new($chars)
        if ($ok) { $ok = ($text -cmatch '[A-Z]') -and ($text -cmatch '[a-z]') -and ($text -cmatch '[0-9]') }
        foreach ($t in $tokens) { if ($ok -and $text.IndexOf($t, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $ok = $false } }
        [Array]::Clear($buffer, 0, $buffer.Length)
        if ($ok) {
            $secure = [securestring]::new()
            foreach ($c in $chars) { $secure.AppendChar($c) }
            [Array]::Clear($chars, 0, $chars.Length)
            $secure.MakeReadOnly()
            return $secure
        }
        [Array]::Clear($chars, 0, $chars.Length)
    }
}
function ConvertFrom-AeaFileTime {
    param($Value)
    if ($null -eq $Value) { return $null }
    $v = [int64]$Value
    if ($v -le 0 -or $v -eq [int64]::MaxValue) { return $null }
    return [DateTime]::FromFileTimeUtc($v).ToString('yyyy-MM-ddTHH:mm:ssZ')
}
function Get-AeaValue {
    param($Object, [string]$Name)
    $p = $Object.PSObject.Properties[$Name]
    if (-not $p) { return $null }
    $values = @($p.Value | Where-Object { $null -ne $_ -and "$_" -ne '' })
    if ($values.Count -eq 0) { return $null }
    return , $values[0]
}
function Get-AeaFacts {
    param($User, $Groups)
    $facts = [ordered]@{ exists = [bool]$User }
    if (-not $User) { $facts.syncScope = 'unknown'; return $facts }
    $dn = [string]$User.DistinguishedName
    $member = @($User.memberOf | ForEach-Object { [string]$_ })
    $desc = [string](Get-AeaValue $User 'adminDescription')
    $facts.dn = $dn
    $facts.ou = ([regex]::Match($dn, '\A(?:\\.|[^,\\])*,(.*)\z')).Groups[1].Value
    $facts.displayName = [string]$User.DisplayName
    $facts.enabled = [bool]$User.Enabled
    $facts.groupCount = $member.Count
    $facts.groups = @($member | Select-Object -First 20 | ForEach-Object { ([regex]::Match($_, '\ACN=((?:\\.|[^,\\])*)')).Groups[1].Value })
    $facts.domainAdmin = $member -contains $Groups.DomainAdmins
    $facts.enterpriseAdmin = [bool]($Groups.EnterpriseAdmins -and ($member -contains $Groups.EnterpriseAdmins))
    $facts.passwordNeverExpires = [bool]$User.PasswordNeverExpires
    $facts.notDelegated = [bool]$User.AccountNotDelegated
    $facts.pwdLastSet = ConvertFrom-AeaFileTime (Get-AeaValue $User 'pwdLastSet')
    $facts.lastLogon = ConvertFrom-AeaFileTime (Get-AeaValue $User 'lastLogonTimestamp')
    $facts.adminDescription = $desc
    $facts.syncAnchor = $null -ne (Get-AeaValue $User 'mS-DS-ConsistencyGuid')
    $facts.syncScope = $(if ($desc.StartsWith('User_')) { 'excludedByAdminDescription' } else { 'unknown' })
    return $facts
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
function Protect-AeaPassword {
    param([securestring]$Password, [string]$RecipientKey)
    $bytes = [Text.Encoding]::UTF8.GetBytes([Net.NetworkCredential]::new('', $Password).Password)
    try { return Protect-RelianSecret -Plain $bytes -RecipientKey $RecipientKey } finally { [Array]::Clear($bytes, 0, $bytes.Length) }
}
function Invoke-AeaRun {
    param([string]$Mode, [string]$Account, [string]$DisplayName, [string]$Ou, [string]$RecipientKey, [string]$EnterpriseAdmin)
    $out = [ordered]@{ job = $script:AeaJob; host = [Environment]::MachineName; utc = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'); mode = $Mode; account = $Account; status = 'ok' }
    $failed = $false
    try {
        if (@('Report', 'Apply', 'Rotate') -notcontains $Mode) { throw 'Mode must be Report, Apply or Rotate.' }
        $sam = Assert-AeaAccount $Account
        $wantEa = $EnterpriseAdmin -eq 'true'
        if ($EnterpriseAdmin -ne 'true' -and $EnterpriseAdmin -ne 'false' -and $EnterpriseAdmin -ne '') { throw 'EnterpriseAdmin must be true or false.' }
        $server = & $script:AeaServer
        $domain = & $script:AeaDomain $server
        $out.domain = [string]$domain.DNSRoot; $out.netbios = [string]$domain.NetBIOSName; $out.domainSid = [string]$domain.DomainSID; $out.forestRoot = [bool]$domain.ForestRoot; $out.server = [string]$server
        $groups = @{ DomainAdmins = [string](& $script:AeaGetGroup $server "$($domain.DomainSID)-512").DistinguishedName; EnterpriseAdmins = $null }
        if ($domain.ForestRoot) { $groups.EnterpriseAdmins = [string](& $script:AeaGetGroup $server "$($domain.DomainSID)-519").DistinguishedName }
        if ($Ou) { $out.ouExists = [bool](& $script:AeaOuExists $server (Assert-AeaDn $Ou)) }
        $user = & $script:AeaGetUser $server $sam
        if ($Mode -ne 'Report') {
            if ([string]::IsNullOrWhiteSpace($RecipientKey)) { throw "$Mode needs RecipientKey." }
            if ([Convert]::FromBase64String($RecipientKey).Length -lt 256) { throw 'RecipientKey must be an RSA modulus of 2048 bits or more.' }
            if ($wantEa -and -not $domain.ForestRoot) { throw 'EnterpriseAdmin is refused: this domain is not the forest root.' }
            if ($Mode -eq 'Rotate' -and -not $user) { throw 'Rotate needs an existing account.' }
            if ($Mode -eq 'Apply' -and -not $user) {
                if ($DisplayName -notmatch '\A[A-Za-z0-9 ._-]{1,64}\z') { throw 'DisplayName must be 1 to 64 of A-Z a-z 0-9 space . _ -.' }
                if (-not ($out.Contains('ouExists') -and $out.ouExists)) { throw 'Ou must name an existing container.' }
            }
            $password = $null; $secret = $null; $written = $false
            try {
                if (-not $user) {
                    $password = New-AeaPassword -Avoid @($sam, $DisplayName)
                    $secret = Protect-AeaPassword $password $RecipientKey
                    & $script:AeaNewUser $server $sam $DisplayName $Ou $password
                    $written = $true
                    $out.action = 'created'
                    $user = & $script:AeaGetUser $server $sam
                } elseif ($Mode -eq 'Rotate') {
                    $password = New-AeaPassword -Avoid @($sam, [string]$user.DisplayName)
                    $secret = Protect-AeaPassword $password $RecipientKey
                    & $script:AeaSetPassword $server ([string]$user.DistinguishedName) $password
                    $written = $true
                    $out.action = 'rotated'
                } else {
                    $out.action = 'existing'
                }
                $f = Get-AeaFacts $user $groups
                if ($out.action -ne 'created' -and -not ($f.enabled -and $f.passwordNeverExpires -and $f.notDelegated -and $f.adminDescription -ceq $script:AeaAdminDescription)) {
                    & $script:AeaSetUser $server ([string]$user.DistinguishedName)
                }
                $want = @($groups.DomainAdmins) + @(if ($wantEa) { $groups.EnterpriseAdmins })
                foreach ($g in $want) {
                    if (@($user.memberOf) -notcontains $g) { & $script:AeaAddMember $server $g ([string]$user.DistinguishedName) }
                }
                $user = & $script:AeaGetUser $server $sam
            } finally {
                $out.passwordSet = $written
                if ($secret) { $out.secret = $secret }
                if ($written) {
                    $out.verified = [bool](& $script:AeaValidate $server $sam $password)
                    if (-not $out.verified) { $failed = $true; $out.status = 'failed'; $out.error = 'The new password did not validate on this domain controller.' }
                }
                if ($password) { $password.Dispose() }
            }
        }
        foreach ($kv in @((Get-AeaFacts $user $groups).GetEnumerator())) { $out[$kv.Key] = $kv.Value }
    } catch {
        $failed = $true
        $out.status = 'failed'
        $out.error = [string]$_.Exception.Message
    }
    return @{ Json = ($out | ConvertTo-Json -Depth 6 -Compress); Failed = $failed }
}
if ($env:RELIAN_DEPLOY_TEST -eq '1' -and $MyInvocation.InvocationName -eq '.') { return }
if ([string]::IsNullOrWhiteSpace($PinVersion)) { exit 0 }
if ($Action -eq 'Uninstall') { Write-Output '{"status":"nothingToUninstall"}'; exit 0 }
if (@('Install', 'Update', 'Repair', 'Reinstall') -notcontains $Action) { [Console]::Error.WriteLine('Unsupported action.'); exit 1 }
try {
    Import-Module ActiveDirectory
} catch {
    Write-Output ('{"job":"ad-emergency-admin","status":"failed","error":' + (ConvertTo-Json ([string]$_.Exception.Message) -Compress) + '}')
    exit 1
}
$r = Invoke-AeaRun -Mode $Mode -Account $Account -DisplayName $DisplayName -Ou $Ou -RecipientKey $RecipientKey -EnterpriseAdmin $EnterpriseAdmin
Write-Output $r.Json
if ($r.Failed) { exit 1 }
exit 0
