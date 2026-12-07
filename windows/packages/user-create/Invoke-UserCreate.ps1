[CmdletBinding()]
param(
    [string]$DeploymentType,
    [string]$Action,
    [string]$PinVersion,
    [string]$Scope = '',
    [string]$Mode = 'Plan',
    [string]$Sam = '',
    [string]$GivenName = '',
    [string]$Surname = '',
    [string]$DisplayName = '',
    [string]$UserPrincipalName = '',
    [string]$Mail = '',
    [string]$ProxyAddresses = '',
    [string]$Ou = '',
    [string]$Groups = '',
    [string]$CopyGroupsFrom = '',
    [string]$Title = '',
    [string]$Department = '',
    [string]$Office = '',
    [string]$Phone = '',
    [string]$Description = '',
    [string]$Enabled = '',
    [string]$LocalAdmin = 'false',
    [string]$PasswordNeverExpires = 'false',
    [string]$RecipientKey = ''
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$script:UcJob = 'user-create'
$script:UcAlphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789'
$script:UcSamPattern = '\A[A-Za-z0-9_][A-Za-z0-9._-]{0,19}\z'
$script:UcNamePattern = "\A(?=.*\p{L})(?! )[\p{L}\p{N} .'-]{1,64}(?<! )\z"
$script:UcMailPattern = "\A(?=[^@]{1,64}@)(?=.{6,254}\z)[A-Za-z0-9_%+'-]+(?:\.[A-Za-z0-9_%+'-]+)*@(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}\z"
$script:UcOuPattern = "\A(?:OU|CN)=[A-Za-z0-9 ._'-]{1,64}(?:,(?:OU|CN)=[A-Za-z0-9 ._'-]{1,64}){0,15}(?:,DC=[A-Za-z0-9-]{1,63}){1,10}\z"
$script:UcTextPattern = "\A(?! )[\p{L}\p{N} .,'&()/-]{1,64}(?<! )\z"
$script:UcPhonePattern = '\A[0-9 +().x-]{3,32}\z'
$script:UcGroupPattern = "\A(?! )[\p{L}\p{N} ._'&()-]{1,64}(?<! )\z"
$script:UcAdProtectedRids = @('512', '516', '518', '519', '520', '521')
$script:UcProtectedBuiltin = @('S-1-5-32-544', 'S-1-5-32-548', 'S-1-5-32-549', 'S-1-5-32-550', 'S-1-5-32-551', 'S-1-5-32-578')
$script:UcAdProperties = @('GivenName', 'Surname', 'DisplayName', 'UserPrincipalName', 'mail', 'proxyAddresses', 'title', 'department', 'physicalDeliveryOfficeName', 'telephoneNumber', 'MemberOf', 'Enabled')
$script:UcAdFields = [ordered]@{ GivenName = 'givenName'; Surname = 'sn'; DisplayName = 'displayName'; UserPrincipalName = 'userPrincipalName'; mail = 'mail'; proxyAddresses = 'proxyAddresses'
    title = 'title'; department = 'department'; physicalDeliveryOfficeName = 'physicalDeliveryOfficeName'; telephoneNumber = 'telephoneNumber' }
$script:UcFill = {
    param([byte[]]$Buffer)
    $rng = [Security.Cryptography.RNGCryptoServiceProvider]::new()
    try { $rng.GetBytes($Buffer) } finally { $rng.Dispose() }
}
$script:UcIsDc = { [int](Get-CimInstance -ClassName Win32_ComputerSystem).DomainRole -ge 4 }
$script:UcAdServer = { [Net.Dns]::GetHostEntry([Environment]::MachineName).HostName }
$script:UcAdDomainSid = { param($Server) [string](Get-ADDomain -Server $Server).DomainSID }
$script:UcAdGetUser = {
    param($Server, $Sam)
    @(Get-ADUser -Server $Server -LDAPFilter "(sAMAccountName=$(Get-UcFilterValue $Sam))" -Properties $script:UcAdProperties)[0]
}
$script:UcAdSearch = {
    param($Server, $Filter)
    foreach ($d in @((Get-ADForest -Server $Server).Domains)) {
        Get-ADObject -Server $d -LDAPFilter $Filter -Properties sAMAccountName, userPrincipalName, mail, proxyAddresses
    }
}
$script:UcAdGetGroup = {
    param($Server, $Name)
    $v = Get-UcFilterValue $Name
    $g = @(Get-ADGroup -Server $Server -LDAPFilter "(|(sAMAccountName=$v)(cn=$v))" -Properties adminCount)
    if ($g.Count -gt 1) { throw "group name $Name is ambiguous" }
    $g[0]
}
$script:UcAdGetGroupByDn = {
    param($Server, $Dn)
    try { Get-ADGroup -Server $Server -Identity $Dn -Properties adminCount } catch { $null }
}
$script:UcAdGetAncestors = {
    param($Server, $Dn)
    foreach ($d in @((Get-ADForest -Server $Server).Domains)) {
        Get-ADGroup -Server $d -LDAPFilter "(member:1.2.840.113556.1.4.1941:=$(Get-UcFilterValue $Dn))" -Properties adminCount
    }
}
$script:UcAdOuExists = {
    param($Server, $Dn)
    try { [string](Get-ADObject -Server $Server -Identity $Dn).ObjectClass -in @('organizationalUnit', 'container') }
    catch [Microsoft.ActiveDirectory.Management.ADIdentityNotFoundException] { $false }
}
$script:UcAdNewUser = {
    param($Server, $Fields, [securestring]$Password)
    $p = @{ Server = $Server; Name = $Fields.Name; SamAccountName = $Fields.SamAccountName; UserPrincipalName = $Fields.UserPrincipalName; DisplayName = $Fields.DisplayName
        Path = $Fields.Path; Enabled = $Fields.Enabled; AccountPassword = $Password }
    $other = @{}
    foreach ($k in @('GivenName', 'Surname')) { if ($Fields[$k]) { $p[$k] = $Fields[$k] } }
    foreach ($k in @('mail', 'title', 'department', 'physicalDeliveryOfficeName', 'telephoneNumber')) { if ($Fields[$k]) { $other[$k] = $Fields[$k] } }
    if ($Fields['proxyAddresses']) { $other['proxyAddresses'] = [string[]]$Fields['proxyAddresses'] }
    if ($other.Count) { $p.OtherAttributes = $other }
    New-ADUser @p
}
$script:UcAdSetUser = {
    param($Server, $Dn, $Replace, $Enabled)
    if ($Replace.Count -gt 0) { Set-ADUser -Server $Server -Identity $Dn -Replace $Replace }
    if ($null -ne $Enabled) { Set-ADUser -Server $Server -Identity $Dn -Enabled $Enabled }
}
$script:UcAdAddMember = { param($Server, $GroupDn, $Dn) Add-ADGroupMember -Server $Server -Identity $GroupDn -Members $Dn }
$script:UcLocalGetUser = {
    param($Name)
    try { Get-LocalUser -Name $Name } catch [Microsoft.PowerShell.Commands.UserNotFoundException] { $null }
}
$script:UcLocalGetGroup = {
    param($Name)
    try { $g = Get-LocalGroup -Name $Name; [pscustomobject]@{ Name = [string]$g.Name; SID = [string]$g.SID } }
    catch [Microsoft.PowerShell.Commands.GroupNotFoundException] { $null }
}
$script:UcLocalGetGroupBySid = { param($Sid) $g = Get-LocalGroup -SID $Sid; [pscustomobject]@{ Name = [string]$g.Name; SID = [string]$g.SID } }
$script:UcLocalIsMember = {
    param($Group, $Sid)
    foreach ($m in @(([ADSI]"WinNT://$env:COMPUTERNAME/$Group,group").psbase.Invoke('Members'))) {
        $bytes = [byte[]]$m.GetType().InvokeMember('objectSid', 'GetProperty', $null, $m, $null)
        if ((New-Object Security.Principal.SecurityIdentifier($bytes, 0)).Value -eq $Sid) { return $true }
    }
    return $false
}
$script:UcLocalNewUser = {
    param($Fields, [securestring]$Password)
    $p = @{ Name = $Fields.Name; Password = $Password; PasswordNeverExpires = [bool]$Fields.PasswordNeverExpires; Disabled = (-not $Fields.Enabled) }
    if ($Fields.FullName) { $p.FullName = $Fields.FullName }
    if ($Fields.Description) { $p.Description = $Fields.Description }
    New-LocalUser @p
}
$script:UcLocalSetUser = {
    param($Name, $Fields, $Enabled)
    if ($Fields.Count -gt 0) { Set-LocalUser -Name $Name @Fields }
    if ($Enabled -eq $true) { Enable-LocalUser -Name $Name }
    if ($Enabled -eq $false) { Disable-LocalUser -Name $Name }
}
$script:UcLocalAddMember = { param($Group, $Sid) Add-LocalGroupMember -Group $Group -Member (Get-LocalUser -SID $Sid) }
$script:UcValidate = {
    param($Machine, $Server, $Sam, [securestring]$Password)
    Add-Type -AssemblyName System.DirectoryServices.AccountManagement
    $type = $(if ($Machine) { [DirectoryServices.AccountManagement.ContextType]::Machine } else { [DirectoryServices.AccountManagement.ContextType]::Domain })
    $ctx = $(if ($Machine) { [DirectoryServices.AccountManagement.PrincipalContext]::new($type) } else { [DirectoryServices.AccountManagement.PrincipalContext]::new($type, $Server) })
    try {
        return $ctx.ValidateCredentials($Sam, [Net.NetworkCredential]::new('', $Password).Password)
    } finally { $ctx.Dispose() }
}
function Get-UcFilterValue([string]$Value) {
    return $Value.Replace('\', '\5c').Replace('*', '\2a').Replace('(', '\28').Replace(')', '\29').Replace([string][char]0, '\00')
}
function Get-UcBool([string]$Value, [string]$Name, [bool]$Default) {
    if ($Value -eq '') { return $Default }
    if ($Value -eq 'true') { return $true }
    if ($Value -eq 'false') { return $false }
    throw "$Name must be true or false."
}
function Get-UcList([string]$Text) {
    return @($Text.Split(';') | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}
function New-UcPassword {
    param([string[]]$Avoid = @())
    $tokens = @($Avoid | ForEach-Object { $_; $_ -split '[\s,._#-]+' } | Where-Object { $_.Length -ge 3 })
    $n = $script:UcAlphabet.Length
    while ($true) {
        $chars = [char[]]::new(23)
        $buffer = [byte[]]::new(128)
        & $script:UcFill $buffer
        $i = 0; $pos = 0
        while ($pos -lt 23 -and $i -lt $buffer.Length) {
            if ($pos % 6 -eq 5) { $chars[$pos] = '-'; $pos++; continue }
            $b = $buffer[$i]; $i++
            if ($b -ge 224) { continue }
            $chars[$pos] = $script:UcAlphabet[$b % $n]; $pos++
        }
        $ok = $pos -eq 23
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
function Protect-UcPassword {
    param([securestring]$Password, [string]$RecipientKey)
    $bytes = [Text.Encoding]::UTF8.GetBytes([Net.NetworkCredential]::new('', $Password).Password)
    try { return Protect-RelianSecret -Plain $bytes -RecipientKey $RecipientKey } finally { [Array]::Clear($bytes, 0, $bytes.Length) }
}
function Assert-UcRecipient([string]$RecipientKey) {
    if ([string]::IsNullOrWhiteSpace($RecipientKey)) { throw 'A new account needs RecipientKey.' }
    if ([Convert]::FromBase64String($RecipientKey).Length -lt 256) { throw 'RecipientKey must be an RSA modulus of 2048 bits or more.' }
}
function Get-UcKey($Value) {
    $a = [string[]]@($Value | Where-Object { $null -ne $_ -and [string]$_ -ne '' } | ForEach-Object { [string]$_ })
    [Array]::Sort($a, [StringComparer]::Ordinal)
    return ($a -join [string][char]10)
}
function Get-UcProp($Object, [string]$Name) {
    $p = $Object.PSObject.Properties[$Name]
    if ($p) { return $p.Value }
    return $null
}
function Get-UcProxyList([string]$Text, [string]$Mail) {
    $items = Get-UcList $Text
    $seen = @{}; $primary = @()
    foreach ($i in $items) {
        $prefix, $address = $i -split ':', 2
        if ($prefix -cnotin @('SMTP', 'smtp') -or [string]$address -cnotmatch $script:UcMailPattern) { throw 'Each ProxyAddresses item must be SMTP:<address> or smtp:<address>, separated by ;.' }
        $key = $address.ToLowerInvariant()
        if ($seen.ContainsKey($key)) { throw 'ProxyAddresses lists the same address twice.' }
        $seen[$key] = $true
        if ($prefix -ceq 'SMTP') { $primary += $address }
    }
    if ($primary.Count -ne 1) { throw 'ProxyAddresses needs exactly one primary SMTP: address.' }
    if ($Mail -and -not $primary[0].Equals($Mail, [StringComparison]::OrdinalIgnoreCase)) { throw 'The primary SMTP: address must equal Mail.' }
    return , $items
}
function Test-UcAdProtected($Group) {
    if ([string](Get-UcProp $Group 'adminCount') -eq '1') { return $true }
    $sid = [string]$Group.SID
    if ($script:UcProtectedBuiltin -contains $sid) { return $true }
    return ($script:UcAdProtectedRids -contains ($sid -split '-')[-1])
}
function Test-UcAdPrivileged($Server, $Group) {
    if (Test-UcAdProtected $Group) { return $true }
    $seen = @{}
    $queue = [Collections.Generic.Queue[string]]::new()
    $queue.Enqueue([string]$Group.DistinguishedName)
    while ($queue.Count -gt 0) {
        $dn = $queue.Dequeue()
        foreach ($a in @(& $script:UcAdGetAncestors $Server $dn)) {
            if (-not $a) { continue }
            if (Test-UcAdProtected $a) { return $true }
            $key = ([string]$a.DistinguishedName).ToLowerInvariant()
            if (-not $seen.ContainsKey($key)) { $seen[$key] = $true; $queue.Enqueue([string]$a.DistinguishedName) }
        }
    }
    return $false
}
function Get-UcConflicts($Server, $Self, [string]$Sam, [string[]]$Addresses) {
    $terms = @(foreach ($a in $Addresses) { $v = Get-UcFilterValue $a; "(userPrincipalName=$v)(mail=$v)(proxyAddresses=smtp:$v)" })
    $terms += "(sAMAccountName=$(Get-UcFilterValue $Sam))"
    $found = @(& $script:UcAdSearch $Server ('(|' + ($terms -join '') + ')'))
    $selfGuid = $(if ($Self) { [string]$Self.ObjectGUID } else { '' })
    $out = [Collections.Generic.List[object]]::new()
    foreach ($o in $found) {
        if ($selfGuid -and [string]$o.ObjectGUID -eq $selfGuid) { continue }
        $hits = @()
        foreach ($attr in @('userPrincipalName', 'mail')) {
            $v = [string](Get-UcProp $o $attr)
            if ($v -and $Addresses -contains $v.ToLowerInvariant()) { $hits += , @($attr, $v) }
        }
        foreach ($p in @(Get-UcProp $o 'proxyAddresses')) {
            if ([string]$p -match '\Asmtp:(.+)\z' -and $Addresses -contains $Matches[1].ToLowerInvariant()) { $hits += , @('proxyAddresses', [string]$p) }
        }
        $s = [string](Get-UcProp $o 'sAMAccountName')
        if ($s -and $s.Equals($Sam, [StringComparison]::OrdinalIgnoreCase)) { $hits += , @('sAMAccountName', $s) }
        foreach ($h in $hits) { $out.Add([ordered]@{ attribute = $h[0]; value = $h[1]; class = [string]$o.ObjectClass; dn = [string]$o.DistinguishedName }) }
    }
    return , $out.ToArray()
}
function Invoke-UcAd($A, $Out, [bool]$Apply, [bool]$Enable, [bool]$EnableGiven) {
    if (-not (& $script:UcIsDc)) { throw 'Scope AD runs on a domain controller.' }
    $upn = [string]$A.UserPrincipalName
    if ($upn -cnotmatch $script:UcMailPattern) { throw 'UserPrincipalName must be an e-mail-shaped name.' }
    $mail = [string]$A.Mail
    if ($mail -and $mail -cnotmatch $script:UcMailPattern) { throw 'Mail must be an e-mail address.' }
    $proxies = @()
    if ($A.ProxyAddresses) {
        $proxies = Get-UcProxyList $A.ProxyAddresses $mail
        if (-not $mail) { $mail = ([string]@($proxies | Where-Object { $_ -cmatch '\ASMTP:' })[0]).Substring(5) }
    } elseif ($mail) { $proxies = @("SMTP:$mail") }
    $ou = [string]$A.Ou
    if ($ou -and $ou -cnotmatch $script:UcOuPattern) { throw 'Ou must be a DN such as OU=Name,DC=example,DC=com.' }
    foreach ($k in @('Title', 'Department', 'Office')) { if ($A[$k] -and [string]$A[$k] -notmatch $script:UcTextPattern) { throw "$k must be 1 to 64 letters, digits, spaces or . , ' & ( ) / -." } }
    if ($A.Phone -and [string]$A.Phone -notmatch $script:UcPhonePattern) { throw 'Phone must be 3 to 32 of 0-9 space + ( ) . x -.' }
    if ($A.CopyGroupsFrom -and [string]$A.CopyGroupsFrom -notmatch $script:UcSamPattern) { throw 'CopyGroupsFrom must be a sAMAccountName.' }
    $server = & $script:UcAdServer
    $Out.domainSid = [string](& $script:UcAdDomainSid $server)
    if ($ou -and -not (& $script:UcAdOuExists $server $ou)) { throw "Ou $ou is not an existing OU or container." }
    $want = [Collections.Generic.List[string]]::new()
    foreach ($name in (Get-UcList $A.Groups)) {
        if ($name -notmatch $script:UcGroupPattern) { throw "Group name $name is not valid." }
        $g = & $script:UcAdGetGroup $server $name
        if (-not $g) { throw "Group $name not found." }
        if (Test-UcAdPrivileged $server $g) { throw "Group $name is privileged: refused." }
        if (-not $want.Contains([string]$g.DistinguishedName)) { $want.Add([string]$g.DistinguishedName) }
    }
    $skipped = @()
    if ($A.CopyGroupsFrom) {
        $t = & $script:UcAdGetUser $server $A.CopyGroupsFrom
        if (-not $t) { throw "Template user $($A.CopyGroupsFrom) not found." }
        foreach ($dn in @($t.MemberOf)) {
            $g = & $script:UcAdGetGroupByDn $server ([string]$dn)
            if (-not $g -or (Test-UcAdPrivileged $server $g)) { $skipped += [string]$dn; continue }
            if (-not $want.Contains([string]$dn)) { $want.Add([string]$dn) }
        }
    }
    $Out.groupsSkipped = $skipped
    $display = $(if ($A.DisplayName) { [string]$A.DisplayName } else { ("$($A.GivenName) $($A.Surname)").Trim() })
    if ($display -notmatch $script:UcNamePattern) { throw 'DisplayName (or GivenName and Surname) must be letters, digits, spaces and . '' -, at most 64.' }
    $planned = [ordered]@{ GivenName = [string]$A.GivenName; Surname = [string]$A.Surname; DisplayName = $display; UserPrincipalName = $upn; mail = $mail; proxyAddresses = $proxies
        title = [string]$A.Title; department = [string]$A.Department; physicalDeliveryOfficeName = [string]$A.Office; telephoneNumber = [string]$A.Phone }
    foreach ($k in @($planned.Keys)) { if (@($planned[$k] | Where-Object { $_ }).Count -eq 0) { $planned.Remove($k) } }
    $user = & $script:UcAdGetUser $server $A.Sam
    if ($user -and -not ([string]$user.UserPrincipalName).Equals($upn, [StringComparison]::OrdinalIgnoreCase)) {
        throw "sAMAccountName $($A.Sam) belongs to another user ($($user.UserPrincipalName)): refused."
    }
    $keepMail = $(if (-not $mail -and $user) { [string](Get-UcProp $user 'mail') } else { '' })
    $smtp = @($proxies | ForEach-Object { ([string]$_).Substring(5) })
    if ($proxies.Count -eq 0 -and $user) { $smtp = @(Get-UcProp $user 'proxyAddresses' | Where-Object { [string]$_ -match '\Asmtp:' } | ForEach-Object { ([string]$_).Substring(5) }) }
    $addresses = @(@($upn, $mail, $keepMail) + $smtp | Where-Object { $_ } | ForEach-Object { $_.ToLowerInvariant() } | Select-Object -Unique)
    $conflicts = Get-UcConflicts $server $user ([string]$A.Sam) $addresses
    $Out.conflicts = $conflicts
    if (-not $user) {
        $Out.action = 'create'
        $Out.changes = @($planned.Keys)
        $Out.groupsToAdd = $want.ToArray()
        if (-not $Apply) { return }
        if ($conflicts.Count) { throw 'Refused: another object holds a planned name or address (see conflicts).' }
        if (-not $ou) { throw 'A new user needs Ou.' }
        Assert-UcRecipient $A.RecipientKey
        $fields = @{ Name = $display; SamAccountName = [string]$A.Sam; Path = $ou; Enabled = $Enable }
        foreach ($k in $planned.Keys) { $fields[$k] = $planned[$k] }
        New-UcAccount $Out $A.RecipientKey @($A.Sam, $display) $false $server ([string]$A.Sam) $Enable { param($pw) & $script:UcAdNewUser $server $fields $pw }
        $user = & $script:UcAdGetUser $server $A.Sam
        foreach ($dn in $want) { & $script:UcAdAddMember $server $dn ([string]$user.DistinguishedName) }
        $user = & $script:UcAdGetUser $server $A.Sam
        $Out.dn = [string]$user.DistinguishedName; $Out.enabled = [bool]$user.Enabled
        return
    }
    $replace = @{}
    $changes = @()
    foreach ($k in $planned.Keys) {
        $current = Get-UcProp $user $k
        $target = $planned[$k]
        if ($k -eq 'proxyAddresses') {
            $current = @($current | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_ })
            $target = [string[]](@($current | Where-Object { $_ -notmatch '\Asmtp:' }) + @($target))
        }
        if ((Get-UcKey $current) -cne (Get-UcKey $target)) { $replace[$script:UcAdFields[$k]] = $target; $changes += $k }
    }
    $enabledChange = $(if ($EnableGiven -and [bool]$user.Enabled -ne $Enable) { $Enable } else { $null })
    if ($null -ne $enabledChange) { $changes += 'Enabled' }
    $add = @($want | Where-Object { @($user.MemberOf) -notcontains $_ })
    $Out.changes = $changes
    $Out.groupsToAdd = $add
    $Out.dn = [string]$user.DistinguishedName
    if ($ou -and -not ([string]$user.DistinguishedName).EndsWith(",$ou", [StringComparison]::OrdinalIgnoreCase)) { $Out.ouDiffers = $true }
    $todo = $changes.Count + $add.Count
    if (-not $Apply) { $Out.action = $(if ($todo) { 'update' } else { 'unchanged' }); return }
    if ($conflicts.Count) { throw 'Refused: another object holds a planned name or address (see conflicts).' }
    if ($todo -eq 0) { $Out.action = 'unchanged'; $Out.enabled = [bool]$user.Enabled; return }
    if ($replace.Count -or $null -ne $enabledChange) { & $script:UcAdSetUser $server ([string]$user.DistinguishedName) $replace $enabledChange }
    foreach ($dn in $add) { & $script:UcAdAddMember $server $dn ([string]$user.DistinguishedName) }
    $user = & $script:UcAdGetUser $server $A.Sam
    $Out.action = 'updated'; $Out.enabled = [bool]$user.Enabled
}
function New-UcAccount($Out, [string]$RecipientKey, [string[]]$Avoid, [bool]$Machine, $Server, [string]$Sam, [bool]$Enable, [scriptblock]$Write) {
    $password = New-UcPassword -Avoid $Avoid
    $written = $false
    try {
        $Out.secret = Protect-UcPassword $password $RecipientKey
        & $Write $password
        $written = $true
        $Out.action = 'created'
    } finally {
        $Out.passwordSet = $written
        if ($written -and $Enable) {
            $Out.verified = [bool](& $script:UcValidate $Machine $Server $Sam $password)
            if (-not $Out.verified) { $Out.status = 'failed'; $Out.error = 'The new password did not validate.' }
        }
        $password.Dispose()
    }
}
function Invoke-UcLocal($A, $Out, [bool]$Apply, [bool]$Enable, [bool]$EnableGiven) {
    if (& $script:UcIsDc) { throw 'Scope Local does not run on a domain controller: use Scope AD.' }
    $admin = Get-UcBool $A.LocalAdmin 'LocalAdmin' $false
    $never = Get-UcBool $A.PasswordNeverExpires 'PasswordNeverExpires' $false
    $full = $(if ($A.DisplayName) { [string]$A.DisplayName } else { ("$($A.GivenName) $($A.Surname)").Trim() })
    if ($full -and $full -notmatch $script:UcNamePattern) { throw 'DisplayName must be letters, digits, spaces and . '' -, at most 64.' }
    $desc = [string]$A.Description
    if ($desc -and ($desc.Length -gt 48 -or $desc -notmatch "\A[\p{L}\p{N} .,'&()/-]+\z")) { throw 'Description must be at most 48 letters, digits, spaces or . , '' & ( ) / -.' }
    $want = [Collections.Generic.List[string]]::new()
    foreach ($name in (Get-UcList $A.Groups)) {
        if ($name -notmatch $script:UcGroupPattern) { throw "Group name $name is not valid." }
        $g = & $script:UcLocalGetGroup $name
        if (-not $g) { throw "Group $name not found." }
        if ($script:UcProtectedBuiltin -contains [string]$g.SID) { throw "Group $name is privileged: use LocalAdmin for Administrators; the others are refused." }
        if (-not $want.Contains([string]$g.Name)) { $want.Add([string]$g.Name) }
    }
    if ($admin) { $want.Add([string](& $script:UcLocalGetGroupBySid 'S-1-5-32-544').Name) }
    $user = & $script:UcLocalGetUser $A.Sam
    if (-not $user) {
        $Out.action = 'create'
        $Out.groupsToAdd = $want.ToArray()
        if (-not $Apply) { return }
        Assert-UcRecipient $A.RecipientKey
        $fields = @{ Name = [string]$A.Sam; FullName = $full; Description = $desc; Enabled = $Enable; PasswordNeverExpires = $never }
        New-UcAccount $Out $A.RecipientKey @($A.Sam, $full) $true $null ([string]$A.Sam) $Enable { param($pw) & $script:UcLocalNewUser $fields $pw }
        $sid = [string](& $script:UcLocalGetUser $A.Sam).SID
        foreach ($g in $want) { & $script:UcLocalAddMember $g $sid }
        $Out.enabled = $Enable
        return
    }
    $set = @{}
    if ($full -and [string]$user.FullName -cne $full) { $set.FullName = $full }
    if ($desc -and [string]$user.Description -cne $desc) { $set.Description = $desc }
    if (($null -eq (Get-UcProp $user 'PasswordExpires')) -ne $never) { $set.PasswordNeverExpires = $never }
    $enabledChange = $(if ($EnableGiven -and [bool]$user.Enabled -ne $Enable) { $Enable } else { $null })
    $sid = [string]$user.SID
    $add = @($want | Where-Object { -not (& $script:UcLocalIsMember $_ $sid) })
    $Out.changes = @($set.Keys) + @(if ($null -ne $enabledChange) { 'Enabled' })
    $Out.groupsToAdd = $add
    $todo = $set.Count + $add.Count + [int]($null -ne $enabledChange)
    if (-not $Apply) { $Out.action = $(if ($todo) { 'update' } else { 'unchanged' }); return }
    if ($todo -eq 0) { $Out.action = 'unchanged'; return }
    if ($set.Count -or $null -ne $enabledChange) { & $script:UcLocalSetUser ([string]$A.Sam) $set $enabledChange }
    foreach ($g in $add) { & $script:UcLocalAddMember $g $sid }
    $Out.action = 'updated'
}
function Invoke-UcRun {
    param([hashtable]$Arguments)
    $A = @{}
    foreach ($k in @('Scope', 'Mode', 'Sam', 'GivenName', 'Surname', 'DisplayName', 'UserPrincipalName', 'Mail', 'ProxyAddresses', 'Ou', 'Groups', 'CopyGroupsFrom',
            'Title', 'Department', 'Office', 'Phone', 'Description', 'Enabled', 'LocalAdmin', 'PasswordNeverExpires', 'RecipientKey')) {
        $A[$k] = $(if ($Arguments.ContainsKey($k) -and $null -ne $Arguments[$k]) { [string]$Arguments[$k] } else { '' })
    }
    $mode = $(if ($A.Mode) { $A.Mode } else { 'Plan' })
    $out = [ordered]@{ job = $script:UcJob; host = [Environment]::MachineName; utc = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'); mode = $mode; scope = [string]$A.Scope; sam = [string]$A.Sam
        status = 'ok'; action = $null; changes = @(); groupsToAdd = @(); passwordSet = $false; verified = $null }
    $failed = $false
    try {
        if (@('Plan', 'Apply') -notcontains $mode) { throw 'Mode must be Plan or Apply.' }
        if ([string]$A.Sam -notmatch $script:UcSamPattern) { throw 'Sam must be 1 to 20 of A-Z a-z 0-9 . _ - and not start with . or -.' }
        foreach ($k in @('GivenName', 'Surname')) { if ($A[$k] -and [string]$A[$k] -notmatch $script:UcNamePattern) { throw "$k must be letters, digits, spaces and . ' -, at most 64." } }
        $enable = Get-UcBool ([string]$A.Enabled) 'Enabled' $true
        $apply = $mode -eq 'Apply'
        $given = $A.Enabled -ne ''
        if ($A.Scope -eq 'AD') { Invoke-UcAd $A $out $apply $enable $given }
        elseif ($A.Scope -eq 'Local') { Invoke-UcLocal $A $out $apply $enable $given }
        else { throw 'Scope must be AD or Local.' }
        if ($out.status -ne 'ok') { $failed = $true }
    } catch {
        $failed = $true
        $out.status = 'failed'
        $out.error = [string]$_.Exception.Message    }
    return @{ Json = ($out | ConvertTo-Json -Depth 6 -Compress); Failed = $failed }
}
if ($env:RELIAN_DEPLOY_TEST -eq '1' -and $MyInvocation.InvocationName -eq '.') { return }
if ([string]::IsNullOrWhiteSpace($PinVersion)) { exit 0 }
if ($Action -eq 'Uninstall') { Write-Output '{"status":"nothingToUninstall"}'; exit 0 }
if (@('Install', 'Update', 'Repair', 'Reinstall') -notcontains $Action) { [Console]::Error.WriteLine('Unsupported action.'); exit 1 }
if ($Scope -eq 'AD') {
    try { Import-Module ActiveDirectory } catch {
        Write-Output ('{"job":"user-create","status":"failed","error":' + (ConvertTo-Json ([string]$_.Exception.Message) -Compress) + '}')
        exit 1
    }
}
$r = Invoke-UcRun @{ Scope = $Scope; Mode = $Mode; Sam = $Sam; GivenName = $GivenName; Surname = $Surname; DisplayName = $DisplayName; UserPrincipalName = $UserPrincipalName
    Mail = $Mail; ProxyAddresses = $ProxyAddresses; Ou = $Ou; Groups = $Groups; CopyGroupsFrom = $CopyGroupsFrom; Title = $Title; Department = $Department; Office = $Office
    Phone = $Phone; Description = $Description; Enabled = $Enabled; LocalAdmin = $LocalAdmin; PasswordNeverExpires = $PasswordNeverExpires; RecipientKey = $RecipientKey }
Write-Output $r.Json
if ($r.Failed) { exit 1 }
exit 0
