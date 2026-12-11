[CmdletBinding()]
param(
    [string]$DeploymentType,
    [string]$Action,
    [string]$PinVersion,
    [string]$InstallerUrl = 'https://download.wireguard.com/windows-client/wireguard-amd64-1.1.1.msi',
    [string]$InstallerSha256 = '7bfed60ad61b785c914b38b61555a975488e1d3ec472dbfb2fcdf498fca75242',
    [string]$ArmInstallerUrl = 'https://download.wireguard.com/windows-client/wireguard-arm64-1.1.1.msi',
    [string]$ArmInstallerSha256 = '8336335c738d4aff040fa9d11b752da65a80b6f41d3262d6ba5e82f97ebd1bd4',
    [string]$CancelPath = '',
    [string]$Mode = '',
    [string]$TunnelName = '',
    [string]$Address = '',
    [string]$ServerPublicKey = '',
    [string]$Endpoint = '',
    [string]$AllowedIPs = '',
    [string]$PersistentKeepalive = '25',
    [string]$NrptNamespaces = '',
    [string]$NrptServers = '',
    [string]$DisableGsaPrivateAccess = 'false',
    [string]$MapUrl = '',
    [string]$MapKey = '',
    [string]$LegacyPattern = '',
    [string]$TrustedGateways = '',
    [string]$TrustedGatewayMacs = '',
    [string]$DnsServers = ''
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$script:WgcErrors = [System.Collections.Generic.List[string]]::new()
$script:NrptTagPrefix = 'Relian WireGuard client: '
$script:WgcRoot = $PSScriptRoot
$script:TenantFields = [ordered]@{
    TunnelName = 'tunnel'; Endpoint = 'endpoint'; ServerPublicKey = 'serverPublicKey'; AllowedIPs = 'allowedIPs'
    NrptNamespaces = 'nrptNamespaces'; NrptServers = 'nrptServers'; PersistentKeepalive = 'persistentKeepalive'
    MapUrl = 'mapUrl'; MapKey = 'mapKey'; LegacyPattern = 'legacyPattern'; DisableGsaPrivateAccess = 'disableGsaPrivateAccess'
    TrustedGateways = 'trustedGateways'; TrustedGatewayMacs = 'trustedGatewayMacs'; DnsServers = 'dnsServers'
}
$script:StagedFiles = @('Invoke-WireGuardClient.ps1', 'Detect-WireGuardTunnel.ps1', 'Remediate-WireGuardTunnel.ps1', 'Invoke-WireGuardNetworkGuard.ps1')
function Write-WgcError {
    param([string]$Message)
    $script:WgcErrors.Add($Message)
    if ($env:RELIAN_DEPLOY_TEST -ne '1') {
        [Console]::Error.WriteLine($Message)
    }
}
function Test-WgcKey {
    param([AllowEmptyString()][string]$Key)
    if ($Key -cnotmatch '^[A-Za-z0-9+/]{43}=$') {
        return $false
    }
    try {
        return ([Convert]::FromBase64String($Key)).Length -eq 32
    } catch {
        return $false
    }
}
function Test-WgcTunnelName {
    param([AllowEmptyString()][string]$Name)
    return $Name -cmatch '^[a-z][a-z0-9-]{0,31}$'
}
function Test-WgcIpv4Cidr {
    param([AllowEmptyString()][string]$Cidr)
    if ($Cidr -cnotmatch '^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})/(\d{1,2})$') {
        return $false
    }
    foreach ($i in 1..4) {
        if ([int]$Matches[$i] -gt 255) {
            return $false
        }
    }
    return [int]$Matches[5] -le 32
}
function ConvertTo-WgcList {
    param([AllowEmptyString()][string]$Text)
    return @($Text -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
}
function Test-WgcEndpoint {
    param([AllowEmptyString()][string]$Endpoint)
    if ($Endpoint -cnotmatch '^([A-Za-z0-9.-]{1,253}):(\d{1,5})$') {
        return $false
    }
    $port = [int]$Matches[2]
    return $port -ge 1 -and $port -le 65535
}
function Test-WgcNamespace {
    param([AllowEmptyString()][string]$Namespace)
    return $Namespace -cmatch '^\.?[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$'
}
function Test-WgcIpv4 {
    param([AllowEmptyString()][string]$Ip)
    return (Test-WgcIpv4Cidr -Cidr "$Ip/32")
}
function Test-WgcLegacyPattern {
    param([AllowEmptyString()][string]$Pattern)
    return $Pattern -cmatch '^[a-z0-9_-]+\*?$'
}
function Test-WgcMapUrl {
    param([AllowEmptyString()][string]$Url)
    $u = $null
    return [Uri]::TryCreate($Url, [UriKind]::Absolute, [ref]$u) -and $u.Scheme -ceq 'https' -and [string]::IsNullOrEmpty($u.UserInfo)
}
function Test-WgcMapKey {
    param([AllowEmptyString()][string]$Xml)
    return $Xml -cmatch '^<RSAKeyValue><Modulus>[A-Za-z0-9+/]+={0,2}</Modulus><Exponent>[A-Za-z0-9+/]+={0,2}</Exponent></RSAKeyValue>$'
}
function Test-WgcUnreplaced {
    param([AllowEmptyString()][string]$Value)
    return $Value.Trim() -match '^%[a-z0-9]+%$'
}
function Get-WgcSettingsErrors {
    param($Settings, [switch]$NoAddress)
    $errors = [System.Collections.Generic.List[string]]::new()
    if (-not (Test-WgcTunnelName -Name $Settings.TunnelName)) { $errors.Add('TunnelName must be lower case letters, digits, or dashes') }
    if (-not $NoAddress -and -not (Test-WgcIpv4Cidr -Cidr $Settings.Address)) { $errors.Add('Address must be an IPv4 CIDR such as 192.0.2.10/32') }
    if (-not (Test-WgcKey -Key $Settings.ServerPublicKey)) { $errors.Add('ServerPublicKey is not a WireGuard key') }
    if (-not (Test-WgcEndpoint -Endpoint $Settings.Endpoint)) { $errors.Add('Endpoint must be host:port') }
    $allowed = @(ConvertTo-WgcList -Text $Settings.AllowedIPs)
    if ($allowed.Count -eq 0) {
        $errors.Add('AllowedIPs is empty')
    }
    foreach ($a in $allowed) {
        if (-not (Test-WgcIpv4Cidr -Cidr $a)) {
            $errors.Add("AllowedIPs entry $a is not an IPv4 CIDR")
        } elseif ($a -ceq '0.0.0.0/0') {
            $errors.Add('AllowedIPs must not contain 0.0.0.0/0')
        }
    }
    if ($Settings.PersistentKeepalive -cnotmatch '^\d{1,5}$' -or [int]$Settings.PersistentKeepalive -gt 65535) {
        $errors.Add('PersistentKeepalive must be 0-65535')
    }
    $namespaces = @(ConvertTo-WgcList -Text $Settings.NrptNamespaces)
    $servers = @(ConvertTo-WgcList -Text $Settings.NrptServers)
    foreach ($n in $namespaces) {
        if (-not (Test-WgcNamespace -Namespace $n)) { $errors.Add("NRPT namespace $n is not a DNS name") }
    }
    foreach ($s in $servers) {
        if (-not (Test-WgcIpv4 -Ip $s)) { $errors.Add("NRPT server $s is not an IPv4 address") }
    }
    if (($namespaces.Count -gt 0) -ne ($servers.Count -gt 0)) {
        $errors.Add('NrptNamespaces and NrptServers go together')
    }
    if (@('true', 'false') -cnotcontains $Settings.DisableGsaPrivateAccess) {
        $errors.Add('DisableGsaPrivateAccess must be true or false')
    }
    if ($Settings.LegacyPattern -ne '' -and -not (Test-WgcLegacyPattern -Pattern $Settings.LegacyPattern)) {
        $errors.Add('LegacyPattern must be lower case letters, digits, _ or -, with an optional trailing *')
    }
    return ,$errors
}
function Get-WgcPrepareErrors {
    param($Settings)
    $errors = [System.Collections.Generic.List[string]]::new()
    $optional = @('NrptNamespaces', 'NrptServers', 'LegacyPattern', 'DnsServers')
    foreach ($name in @($script:TenantFields.Keys)) {
        $value = [string]$Settings.$name
        if (Test-WgcUnreplaced -Value $value) {
            $errors.Add("$name is not substituted")
        } elseif ($value.Trim() -eq '' -and $optional -notcontains $name) {
            $errors.Add("$name is empty")
        }
    }
    if ($errors.Count -gt 0) {
        return ,$errors
    }
    foreach ($e in (Get-WgcSettingsErrors -Settings $Settings -NoAddress)) { $errors.Add($e) }
    if (-not (Test-WgcMapUrl -Url $Settings.MapUrl)) { $errors.Add('MapUrl must be an https URL without user info') }
    if (-not (Test-WgcMapKey -Xml $Settings.MapKey)) { $errors.Add('MapKey must be an RSA public key in .NET XML form') }
    foreach ($g in @(ConvertTo-WgcList -Text $Settings.TrustedGateways)) {
        if (-not (Test-WgcIpv4 -Ip $g)) { $errors.Add("TrustedGateways entry $g is not an IPv4 address") }
    }
    foreach ($d in @(ConvertTo-WgcList -Text $Settings.DnsServers)) {
        if (-not (Test-WgcIpv4 -Ip $d)) { $errors.Add("DnsServers entry $d is not an IPv4 address") }
    }
    foreach ($m in @(ConvertTo-WgcList -Text $Settings.TrustedGatewayMacs)) {
        if ($m -cnotmatch '^[0-9A-Fa-f]{2}([:-][0-9A-Fa-f]{2}){5}$') { $errors.Add("TrustedGatewayMacs entry $m is not a MAC address") }
    }
    return ,$errors
}
function ConvertFrom-WgcTenantJson {
    param([AllowEmptyString()][string]$Text, [string]$Address = '')
    if ([string]::IsNullOrWhiteSpace($Text)) {
        return $null
    }
    try {
        $doc = $Text | ConvertFrom-Json
    } catch {
        return $null
    }
    $settings = [ordered]@{ Address = $Address }
    foreach ($name in @($script:TenantFields.Keys)) {
        $p = $doc.PSObject.Properties[$script:TenantFields[$name]]
        $settings[$name] = if ($null -ne $p -and $null -ne $p.Value) { [string]$p.Value } else { '' }
    }
    return [pscustomobject]$settings
}
function ConvertTo-WgcTenantJson {
    param($Settings)
    $doc = [ordered]@{}
    foreach ($name in @($script:TenantFields.Keys)) { $doc[$script:TenantFields[$name]] = [string]$Settings.$name }
    return ($doc | ConvertTo-Json -Depth 2)
}
function Get-WgcSha256Hex {
    param([string]$Text)
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        return (($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Text)) | ForEach-Object { $_.ToString('x2') }) -join '')
    } finally {
        $sha.Dispose()
    }
}
function Test-WgcJsonInt {
    param($Value)
    return $Value -is [int] -or $Value -is [long]
}
function New-WgcMapResult {
    param([string]$State, $Serial = $null)
    return [pscustomobject]@{ State = $State; Address = $null; Serial = $Serial; HasSettings = $false; Settings = $null; FetchedAt = [int64]0 }
}
function Get-WgcMapEntry {
    param([string]$MapText, [string]$MapKey, [string]$Tunnel, [int64]$LastSerial, [AllowEmptyString()][string]$PublicKey)
    $invalid = New-WgcMapResult -State 'invalid'
    try {
        $outer = $MapText | ConvertFrom-Json
        $payload = [Convert]::FromBase64String([string]$outer.payload)
        $sig = [Convert]::FromBase64String([string]$outer.sig)
        $rsa = [Security.Cryptography.RSA]::Create()
        try {
            $rsa.FromXmlString($MapKey)
            if ($rsa.KeySize -lt 3072) {
                return $invalid
            }
            $ok = $rsa.VerifyData($payload, $sig, [Security.Cryptography.HashAlgorithmName]::SHA256, [Security.Cryptography.RSASignaturePadding]::Pkcs1)
        } finally {
            $rsa.Dispose()
        }
        if (-not $ok) {
            return $invalid
        }
        $doc = [Text.Encoding]::UTF8.GetString($payload) | ConvertFrom-Json
        if (-not (Test-WgcJsonInt $doc.v) -or $doc.v -ne 1 -or [string]$doc.tunnel -cne $Tunnel -or -not (Test-WgcJsonInt $doc.serial) -or $doc.serial -lt $LastSerial) {
            return $invalid
        }
        $result = New-WgcMapResult -State 'none' -Serial ([int64]$doc.serial)
        $sp = $doc.PSObject.Properties['settings']
        if ($null -ne $sp) {
            $result.HasSettings = $true
            $result.Settings = ConvertTo-WgcLive -Value $sp.Value
        }
        if ([string]::IsNullOrEmpty($PublicKey) -or $null -eq $doc.entries) {
            return $result
        }
        $p = $doc.entries.PSObject.Properties[(Get-WgcSha256Hex -Text $PublicKey)]
        if ($null -eq $p) {
            return $result
        }
        $state = [string]$p.Value.state
        if (@('active', 'revoked', 'rotate') -cnotcontains $state) {
            return $invalid
        }
        if ($state -ceq 'active') {
            $address = [string]$p.Value.address
            if (-not (Test-WgcIpv4Cidr -Cidr $address) -or -not $address.EndsWith('/32')) {
                return $invalid
            }
            $result.Address = $address
        }
        $result.State = $state
        return $result
    } catch {
        return $invalid
    }
}
$script:LiveNames = @('Endpoint', 'AllowedIPs', 'NrptNamespaces', 'NrptServers')
$script:PrivateRanges = @('10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16')
function ConvertTo-WgcLive {
    param($Value)
    if ($Value -isnot [Management.Automation.PSCustomObject]) {
        return $null
    }
    $names = @($Value.PSObject.Properties | ForEach-Object { $_.Name })
    if ($names.Count -ne $script:LiveNames.Count) {
        return $null
    }
    $live = [ordered]@{}
    foreach ($n in $script:LiveNames) {
        if ($names -cnotcontains $n -or $Value.$n -isnot [string]) {
            return $null
        }
        $live[$n] = $Value.$n
    }
    return $live
}
function Get-WgcLiveFingerprint {
    param($Live)
    return (Get-WgcSha256Hex -Text ((@($script:LiveNames | ForEach-Object { "$_=$($Live[$_])" })) -join "`n"))
}
function Get-WgcIpValue {
    param([string]$Ip)
    $v = [double]0
    foreach ($p in $Ip.Split('.')) { $v = $v * 256 + [int]$p }
    return $v
}
function Test-WgcCidrInside {
    param([string]$Inner, [string]$Outer)
    $i = $Inner.Split('/')
    $o = $Outer.Split('/')
    if ([int]$i[1] -lt [int]$o[1]) {
        return $false
    }
    $size = [math]::Pow(2, 32 - [int]$o[1])
    return [math]::Floor((Get-WgcIpValue $i[0]) / $size) -eq [math]::Floor((Get-WgcIpValue $o[0]) / $size)
}
function Get-WgcLiveErrors {
    param($Live, $Anchors)
    $s = $Anchors.PSObject.Copy()
    foreach ($n in $script:LiveNames) { $s.$n = [string]$Live[$n] }
    $errors = Get-WgcSettingsErrors -Settings $s -NoAddress
    $allowed = @(ConvertTo-WgcList -Text $s.AllowedIPs | Where-Object { Test-WgcIpv4Cidr -Cidr $_ })
    if (@(ConvertTo-WgcList -Text $s.AllowedIPs).Count -gt 64) { $errors.Add('AllowedIPs has over 64 entries') }
    foreach ($a in $allowed) {
        if (@($script:PrivateRanges | Where-Object { Test-WgcCidrInside -Inner $a -Outer $_ }).Count -eq 0) {
            $errors.Add("AllowedIPs entry $a is not private")
        }
    }
    $dns = @(ConvertTo-WgcList -Text ([string]$Anchors.DnsServers))
    foreach ($server in @(ConvertTo-WgcList -Text $s.NrptServers | Where-Object { Test-WgcIpv4 -Ip $_ })) {
        if ($dns -cnotcontains $server) { $errors.Add("NRPT server $server is not in DnsServers") }
        if (@($allowed | Where-Object { Test-WgcCidrInside -Inner "$server/32" -Outer $_ }).Count -eq 0) { $errors.Add("NRPT server $server is not routed") }
    }
    $namespaces = @(ConvertTo-WgcList -Text $s.NrptNamespaces)
    if ($namespaces.Count -gt 32) { $errors.Add('NrptNamespaces has over 32 entries') }
    $hosts = @()
    $u = $null
    if ([Uri]::TryCreate([string]$Anchors.MapUrl, [UriKind]::Absolute, [ref]$u)) { $hosts += $u.Host.TrimEnd('.').ToLowerInvariant() }
    $endpointHost = ($s.Endpoint -split ':')[0].TrimEnd('.').ToLowerInvariant()
    $hosts += $endpointHost
    foreach ($ns in $namespaces) {
        $suffix = $ns.Trim('.').ToLowerInvariant()
        foreach ($h in $hosts) {
            if ($h -ceq $suffix -or $h.EndsWith('.' + $suffix)) { $errors.Add("NRPT namespace $ns covers $h") }
        }
    }
    if ((Test-WgcIpv4 -Ip $endpointHost) -and @($allowed | Where-Object { Test-WgcCidrInside -Inner "$endpointHost/32" -Outer $_ }).Count -gt 0) {
        $errors.Add('Endpoint is inside AllowedIPs')
    }
    return ,$errors
}
function Get-WgcConfigText {
    param([string]$PrivateKey, $Settings)
    $allowed = (@(ConvertTo-WgcList -Text $Settings.AllowedIPs) -join ', ')
    $lines = @(
        '[Interface]',
        "PrivateKey = $PrivateKey",
        "Address = $($Settings.Address)",
        '',
        '[Peer]',
        "PublicKey = $($Settings.ServerPublicKey)",
        "Endpoint = $($Settings.Endpoint)",
        "AllowedIPs = $allowed"
    )
    if ([int]$Settings.PersistentKeepalive -gt 0) {
        $lines += "PersistentKeepalive = $([int]$Settings.PersistentKeepalive)"
    }
    return (($lines -join "`r`n") + "`r`n")
}
function Get-WgcAddressFromConfig {
    param([AllowEmptyString()][string]$Text)
    $m = [regex]::Match([string]$Text, '(?m)^\s*Address\s*=\s*(\S+)\s*$')
    if ($m.Success) { return $m.Groups[1].Value }
    return ''
}
function Get-WgcPrivateKeyFromConfig {
    param([AllowEmptyString()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) {
        return ''
    }
    $m = [regex]::Match($Text, '(?m)^\s*PrivateKey\s*=\s*([A-Za-z0-9+/]{43}=)\s*$')
    if ($m.Success -and (Test-WgcKey -Key $m.Groups[1].Value)) {
        return $m.Groups[1].Value
    }
    return ''
}
function Get-WgcNrptPlan {
    param(
        [object[]]$Existing = @(),
        [string[]]$Namespaces = @(),
        [string[]]$Servers = @(),
        [string]$Tag
    )
    $want = @{}
    foreach ($n in $Namespaces) { $want[$n.ToLowerInvariant()] = $true }
    $serverText = ($Servers -join ',')
    $remove = [System.Collections.Generic.List[object]]::new()
    $have = @{}
    foreach ($rule in $Existing) {
        if ([string]$rule.Comment -cne $Tag) {
            continue
        }
        $ns = @($rule.Namespace)[0].ToLowerInvariant()
        $same = $want.ContainsKey($ns) -and ((@($rule.NameServers) -join ',') -ceq $serverText) -and -not $have.ContainsKey($ns)
        if ($same) {
            $have[$ns] = $true
        } else {
            $remove.Add($rule)
        }
    }
    $add = @($Namespaces | Where-Object { -not $have.ContainsKey($_.ToLowerInvariant()) })
    return [pscustomobject]@{ Remove = @($remove); Add = $add }
}
function Test-WgcPinHash {
    param([string]$Sha256)
    $text = $Sha256.Trim()
    if ($text -cnotmatch '^[0-9a-f]{64}$') {
        return $false
    }
    return $text -cnotmatch '^(.)\1{63}$'
}
function Test-WgcUrlHasUserInfo {
    param([string]$Url)
    try {
        $uri = [Uri]$Url
        return $uri.IsAbsoluteUri -and -not [string]::IsNullOrEmpty($uri.UserInfo)
    } catch {
        return $false
    }
}
function Test-WgcCancelled {
    param([string]$CancelPath)
    if ($env:RELIAN_DEPLOY_CANCEL -eq '1') {
        return $true
    }
    return -not [string]::IsNullOrWhiteSpace($CancelPath) -and (Test-Path -LiteralPath $CancelPath)
}
function Get-WgcProgramFiles {
    $root = $env:ProgramW6432
    if ([string]::IsNullOrWhiteSpace($root)) {
        $root = $env:ProgramFiles
    }
    if ([string]::IsNullOrWhiteSpace($root)) {
        $root = 'C:\Program Files'
    }
    return [IO.Path]::Combine($root, 'WireGuard')
}
function Get-WgcConfigRoot {
    $root = $env:ProgramData
    if ([string]::IsNullOrWhiteSpace($root)) {
        $root = 'C:\ProgramData'
    }
    return [IO.Path]::Combine($root, 'Relian', 'WireGuard')
}
$script:ReadNativeArch = {
    try {
        return [string](Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Environment' -Name PROCESSOR_ARCHITECTURE -ErrorAction Stop).PROCESSOR_ARCHITECTURE
    } catch {
        return $null
    }
}
$script:GetArch = {
    foreach ($arch in @((& $script:ReadNativeArch), $env:PROCESSOR_ARCHITEW6432, $env:PROCESSOR_ARCHITECTURE)) {
        if (-not [string]::IsNullOrWhiteSpace($arch)) { return [string]$arch }
    }
    return ''
}
$script:GetInstalledVersion = {
    foreach ($root in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall')) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        foreach ($key in @(Get-ChildItem -LiteralPath $root -ErrorAction SilentlyContinue)) {
            $props = Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction SilentlyContinue
            if ($null -eq $props) { continue }
            $names = @($props.PSObject.Properties.Name)
            if ($names -contains 'DisplayName' -and [string]$props.DisplayName -ceq 'WireGuard' -and $names -contains 'DisplayVersion') {
                return [string]$props.DisplayVersion
            }
        }
    }
    return ''
}
$script:DownloadFile = {
    param($Url, $Destination)
    $tlsNow = [int][Net.ServicePointManager]::SecurityProtocol; if ($tlsNow -ne 0 -and ($tlsNow -band 15360) -eq 0) { [Net.ServicePointManager]::SecurityProtocol = $tlsNow -bor 3072 }
    Invoke-WebRequest -Uri $Url -OutFile $Destination -UseBasicParsing
}
$script:GetFileSha256 = {
    param($Path)
    return (Get-FileHash -Algorithm SHA256 -LiteralPath $Path).Hash.ToLowerInvariant()
}
$script:InvokeMsiExec = {
    param($InstallerPath)
    $exe = Join-Path $env:SystemRoot 'System32\msiexec.exe'
    $process = Start-Process -FilePath $exe -ArgumentList @('/i', ('"{0}"' -f $InstallerPath), '/qn', '/norestart', 'DO_NOT_LAUNCH=1') -Wait -PassThru -WindowStyle Hidden
    return [int]$process.ExitCode
}
$script:InvokeWg = {
    param([string[]]$Arguments, [string]$StdIn = '')
    $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
    $startInfo.FileName = Join-Path (Get-WgcProgramFiles) 'wg.exe'
    $startInfo.Arguments = ($Arguments -join ' ')
    $startInfo.UseShellExecute = $false
    $startInfo.RedirectStandardInput = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.CreateNoWindow = $true
    $proc = [System.Diagnostics.Process]::Start($startInfo)
    try {
        if ($StdIn -ne '') { $proc.StandardInput.Write($StdIn + "`n") }
        $proc.StandardInput.Close()
        $out = $proc.StandardOutput.ReadToEndAsync()
        $null = $proc.StandardError.ReadToEndAsync()
        $proc.WaitForExit()
        if ($proc.ExitCode -ne 0) { throw 'wg.exe failed' }
        return ([string]$out.Result).Trim()
    } finally {
        $proc.Dispose()
    }
}
$script:EnsureSecureFolder = {
    param($Path)
    if (Test-Path -LiteralPath $Path) {
        $item = Get-Item -LiteralPath $Path -Force
        if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'config folder is a reparse point' }
    } else {
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
    }
    $acl = [System.Security.AccessControl.DirectorySecurity]::new()
    $acl.SetAccessRuleProtection($true, $false)
    $inherit = [System.Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit'
    foreach ($sid in @('S-1-5-18', 'S-1-5-32-544')) {
        $id = [System.Security.Principal.SecurityIdentifier]::new($sid)
        $acl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new($id, 'FullControl', $inherit, 'None', 'Allow'))
    }
    $acl.SetOwner([System.Security.Principal.SecurityIdentifier]::new('S-1-5-32-544'))
    Set-Acl -LiteralPath $Path -AclObject $acl
    if (@(Get-ChildItem -LiteralPath $Path -File -Force).Count -gt 0) {
        $icacls = Join-Path $env:SystemRoot 'System32\icacls.exe'
        & $icacls (Join-Path $Path '*') '/reset' '/C' '/Q' | Out-Null
        if ($LASTEXITCODE -ne 0) { throw 'could not reset config file ACLs' }
    }
}
$script:ReadConfig = {
    param($Path)
    if (-not (Test-Path -LiteralPath $Path)) { return '' }
    return [IO.File]::ReadAllText($Path)
}
$script:WriteConfig = {
    param($Path, $Text)
    $tmp = "$Path.new"
    [IO.File]::WriteAllText($tmp, $Text, [Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath $tmp -Destination $Path -Force
}
$script:GetService = {
    param($Name)
    $svc = Get-Service -Name $Name -ErrorAction SilentlyContinue
    if ($null -eq $svc) { return $null }
    return [pscustomobject]@{ Name = $svc.Name; Status = [string]$svc.Status; StartType = [string]$svc.StartType }
}
$script:InstallTunnelService = {
    param($ConfigPath)
    $exe = Join-Path (Get-WgcProgramFiles) 'wireguard.exe'
    $p = Start-Process -FilePath $exe -ArgumentList @('/installtunnelservice', ('"{0}"' -f $ConfigPath)) -Wait -PassThru -WindowStyle Hidden
    return [int]$p.ExitCode
}
$script:UninstallTunnelService = {
    param($TunnelName)
    $exe = Join-Path (Get-WgcProgramFiles) 'wireguard.exe'
    $p = Start-Process -FilePath $exe -ArgumentList @('/uninstalltunnelservice', $TunnelName) -Wait -PassThru -WindowStyle Hidden
    return [int]$p.ExitCode
}
$script:RestartService = {
    param($Name)
    Restart-Service -Name $Name -Force
}
$script:GetNrptRules = {
    return @(Get-DnsClientNrptRule -ErrorAction SilentlyContinue)
}
$script:AddNrptRule = {
    param($Namespace, [string[]]$Servers, $Comment)
    Add-DnsClientNrptRule -Namespace $Namespace -NameServers $Servers -Comment $Comment | Out-Null
}
$script:RemoveNrptRule = {
    param($Rule)
    Remove-DnsClientNrptRule -Name $Rule.Name -Force
}
$script:SetGsaPrivateAccess = {
    param([bool]$Disabled)
    $count = 0
    foreach ($hive in @(Get-ChildItem -LiteralPath 'Registry::HKEY_USERS' -ErrorAction SilentlyContinue)) {
        if ($hive.PSChildName -cnotmatch '^S-1-(5-21|12-1)-[0-9-]+$') { continue }
        $key = "Registry::HKEY_USERS\$($hive.PSChildName)\Software\Microsoft\Global Secure Access Client"
        if ($Disabled) {
            if (-not (Test-Path -LiteralPath $key)) { New-Item -Path $key -Force | Out-Null }
            New-ItemProperty -LiteralPath $key -Name 'IsPrivateAccessDisabledByUser' -PropertyType DWord -Value 1 -Force | Out-Null
            $count++
        } elseif (Test-Path -LiteralPath $key) {
            $v = Get-ItemProperty -LiteralPath $key -Name 'IsPrivateAccessDisabledByUser' -ErrorAction SilentlyContinue
            if ($null -ne $v -and [int]$v.IsPrivateAccessDisabledByUser -eq 1) {
                Remove-ItemProperty -LiteralPath $key -Name 'IsPrivateAccessDisabledByUser'
                $count++
            }
        }
    }
    return $count
}
$script:GetLatestHandshake = {
    param($TunnelName)
    try {
        $text = & $script:InvokeWg -Arguments @('show', $TunnelName, 'latest-handshakes')
        $epoch = [int64](($text -split '\s+')[-1])
        if ($epoch -le 0) { return $null }
        return [int64]((& $script:GetNow) - $epoch)
    } catch {
        return $null
    }
}
$script:GetTunnelServices = {
    foreach ($svc in @(Get-CimInstance -ClassName Win32_Service -Filter 'Name LIKE ''WireGuardTunnel$%''' -ErrorAction SilentlyContinue)) {
        $m = [regex]::Match([string]$svc.PathName, '/tunnelservice\s+"([^"]+)"')
        $path = ''
        if ($m.Success) { $path = $m.Groups[1].Value }
        [pscustomobject]@{ Name = ([string]$svc.Name).Substring(16); ConfigPath = $path }
    }
}
$script:RemoveFile = {
    param($Path)
    if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Recurse -Force }
}
$script:StageFiles = {
    param([string[]]$Sources, $Destination)
    if (-not (Test-Path -LiteralPath $Destination)) { New-Item -ItemType Directory -Path $Destination -Force | Out-Null }
    foreach ($source in $Sources) { Copy-Item -LiteralPath $source -Destination $Destination -Force }
}
$script:InvokeGuard = {
    param($ScriptPath, [hashtable]$Parameters)
    $global:LASTEXITCODE = 0
    $null = & $ScriptPath @Parameters
    return [int]$LASTEXITCODE
}
$script:RunGuardTask = {
    Start-ScheduledTask -TaskPath '\Relian\' -TaskName 'Relian-WireGuardNetworkGuard'
}
$script:FetchMap = {
    param($Url)
    $tlsNow = [int][Net.ServicePointManager]::SecurityProtocol; if ($tlsNow -ne 0 -and ($tlsNow -band 15360) -eq 0) { [Net.ServicePointManager]::SecurityProtocol = $tlsNow -bor 3072 }
    $request = [Net.HttpWebRequest][Net.WebRequest]::Create($Url)
    $request.Timeout = 20000
    $request.ReadWriteTimeout = 20000
    $request.AllowAutoRedirect = $false
    $response = $request.GetResponse()
    try {
        $stream = $response.GetResponseStream()
        $limit = 1048576
        $buffer = New-Object byte[] ($limit + 1)
        $total = 0
        while ($total -lt $buffer.Length) {
            $n = $stream.Read($buffer, $total, $buffer.Length - $total)
            if ($n -le 0) { break }
            $total += $n
        }
        if ($total -gt $limit) { throw 'map is over 1 MB' }
        return [Text.Encoding]::UTF8.GetString($buffer, 0, $total)
    } finally {
        $response.Dispose()
    }
}
$script:GetNow = { [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() }
$script:TestNetworkUp = {
    foreach ($nic in @([Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces())) {
        if ($nic.OperationalStatus -ne [Net.NetworkInformation.OperationalStatus]::Up -or @('Loopback', 'Tunnel') -contains [string]$nic.NetworkInterfaceType) { continue }
        foreach ($g in @($nic.GetIPProperties().GatewayAddresses)) {
            if ($g.Address.AddressFamily -eq [Net.Sockets.AddressFamily]::InterNetwork -and -not $g.Address.Equals([Net.IPAddress]::Any)) { return $true }
        }
    }
    return $false
}
$script:RetryDelay = {
    param($Seconds)
    Start-Sleep -Seconds ([int]$Seconds)
}
function Test-WgcDownloadIsTransient {
    param($Exception)
    $current = $Exception
    for ($guard = 0; $null -ne $current -and $guard -lt 8; $guard++) {
        $names = @($current.PSObject.Properties.Name)
        $status = $null
        if ($names -contains 'StatusCode' -and $null -ne $current.StatusCode) {
            $status = $current.StatusCode
        } elseif ($names -contains 'Response' -and $null -ne $current.Response -and @($current.Response.PSObject.Properties.Name) -contains 'StatusCode') {
            $status = $current.Response.StatusCode
        }
        if ($null -ne $status) {
            try { $code = [int]$status } catch { $code = 0 }
            if ($code -ge 100 -and $code -le 599) {
                return @(408, 429, 500, 502, 503, 504) -contains $code
            }
        }
        if ($current -is [System.TimeoutException] -or $current -is [System.Net.Sockets.SocketException]) {
            return $true
        }
        if ($current -is [System.Net.WebException] -and @('Timeout', 'NameResolutionFailure', 'ConnectFailure', 'ReceiveFailure', 'SendFailure', 'ConnectionClosed', 'KeepAliveFailure') -contains [string]$current.Status) {
            return $true
        }
        $current = $current.InnerException
    }
    return $false
}
function Save-WgcInstaller {
    param([string]$Url, [string]$Sha256, [string]$Destination)
    $delays = @(5, 20)
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $thrown = $null
        try {
            [void](& $script:DownloadFile -Url $Url -Destination $Destination)
        } catch {
            $thrown = $_.Exception
        }
        if ($null -eq $thrown) {
            if ((& $script:GetFileSha256 -Path $Destination) -ceq $Sha256) {
                return $true
            }
            Remove-Item -LiteralPath $Destination -Force -ErrorAction SilentlyContinue
            Write-WgcError 'hash mismatch for installer'
            return $false
        }
        Remove-Item -LiteralPath $Destination -Force -ErrorAction SilentlyContinue
        if (-not (Test-WgcDownloadIsTransient -Exception $thrown) -or $attempt -eq 3) {
            break
        }
        [void](& $script:RetryDelay -Seconds $delays[$attempt - 1])
    }
    Write-WgcError 'download failed for installer'
    return $false
}
function Get-WgcApplicablePin {
    param($Pins, [string]$Arch)
    if ($Arch -ceq 'ARM64') {
        return [pscustomobject]@{ UrlField = 'ArmUrl'; Sha256 = [string]$Pins.ArmSha256 }
    }
    return [pscustomobject]@{ UrlField = 'Url'; Sha256 = [string]$Pins.Sha256 }
}
function Read-WgcDeviceKey {
    param([string]$KeyPath, [AllowEmptyString()][string]$ConfigText)
    $key = ([string](& $script:ReadConfig -Path $KeyPath)).Trim()
    if (Test-WgcKey -Key $key) {
        return $key
    }
    return (Get-WgcPrivateKeyFromConfig -Text $ConfigText)
}
function Get-WgcDeviceKey {
    param([string]$KeyPath, [AllowEmptyString()][string]$ConfigText)
    $stored = ([string](& $script:ReadConfig -Path $KeyPath)).Trim()
    if (Test-WgcKey -Key $stored) {
        return $stored
    }
    $key = Get-WgcPrivateKeyFromConfig -Text $ConfigText
    if ($key -eq '') {
        $key = ([string](& $script:InvokeWg -Arguments @('genkey'))).Trim()
        if (-not (Test-WgcKey -Key $key)) {
            Write-WgcError 'wg.exe genkey returned no key'
            return ''
        }
    }
    & $script:WriteConfig -Path $KeyPath -Text ($key + "`r`n")
    return $key
}
function Get-WgcLegacyTunnels {
    param($Settings)
    if ([string]::IsNullOrEmpty($Settings.LegacyPattern)) {
        return @()
    }
    return @(@(& $script:GetTunnelServices) | Where-Object { [string]$_.Name -ne $Settings.TunnelName -and [string]$_.Name -like $Settings.LegacyPattern })
}
function Remove-WgcLegacyTunnels {
    param($Settings)
    $removed = [System.Collections.Generic.List[string]]::new()
    $legacy = @(Get-WgcLegacyTunnels -Settings $Settings)
    if ($legacy.Count -eq 0) {
        return @()
    }
    $age = & $script:GetLatestHandshake -TunnelName $Settings.TunnelName
    if ($null -eq $age -or $age -ge 180) {
        return @()
    }
    foreach ($t in $legacy) {
        $code = [int](& $script:UninstallTunnelService -TunnelName $t.Name)
        if ($code -ne 0) {
            Write-WgcError "uninstalltunnelservice $($t.Name) failed with $code"
            continue
        }
        if ([string]$t.ConfigPath -match '\.conf(\.dpapi)?$') {
            & $script:RemoveFile -Path $t.ConfigPath
        }
        $removed.Add([string]$t.Name)
    }
    return $removed.ToArray()
}
function Get-WgcMapState {
    param($Settings, [AllowEmptyString()][string]$PublicKey)
    if (-not (Test-WgcMapUrl -Url $Settings.MapUrl) -or -not (Test-WgcMapKey -Xml $Settings.MapKey)) {
        return (New-WgcMapResult -State 'invalid')
    }
    $text = $null
    $delays = @(5, 20)
    for ($attempt = 1; $null -eq $text; $attempt++) {
        try {
            $text = [string](& $script:FetchMap -Url $Settings.MapUrl)
        } catch {
            if ($attempt -ge 3 -or -not (Test-WgcDownloadIsTransient -Exception $_.Exception)) {
                return (New-WgcMapResult -State 'unavailable')
            }
            [void](& $script:RetryDelay -Seconds $delays[$attempt - 1])
        }
    }
    $serialPath = [IO.Path]::Combine((Get-WgcConfigRoot), 'map-serial.txt')
    $last = [int64]0
    [void][int64]::TryParse(([string](& $script:ReadConfig -Path $serialPath)).Trim(), [ref]$last)
    $entry = Get-WgcMapEntry -MapText $text -MapKey $Settings.MapKey -Tunnel $Settings.TunnelName -LastSerial $last -PublicKey $PublicKey
    if ($entry.State -cne 'invalid' -and $entry.Serial -gt $last) {
        & $script:WriteConfig -Path $serialPath -Text ([string]$entry.Serial)
    }
    if ($entry.State -cne 'invalid') {
        $fetchedPath = [IO.Path]::Combine((Get-WgcConfigRoot), 'map-fetched.txt')
        $parts = @(([string](& $script:ReadConfig -Path $fetchedPath)).Trim() -split ' ')
        $at = [int64]0
        if ($parts.Count -ne 2 -or $parts[0] -cne [string]$entry.Serial -or -not [int64]::TryParse($parts[1], [ref]$at)) {
            $at = [int64](& $script:GetNow)
            & $script:WriteConfig -Path $fetchedPath -Text "$($entry.Serial) $at"
        }
        $entry.FetchedAt = $at
    }
    return $entry
}
function Get-WgcField {
    param($Doc, [string]$Name)
    $p = $Doc.PSObject.Properties[$Name]
    if ($null -eq $p) { return $null }
    return $p.Value
}
function ConvertTo-WgcInt64 {
    param($Value)
    if (Test-WgcJsonInt $Value) { return [int64]$Value }
    return [int64]0
}
function New-WgcLiveCandidate {
    param([string]$Source, $Live, $Serial = 0, $FetchedAt = 0, $AppliedAt = 0, $ArmedAt = 0)
    return [pscustomobject]@{
        Source = $Source; Live = $Live; Fp = (Get-WgcLiveFingerprint -Live $Live); Serial = (ConvertTo-WgcInt64 $Serial)
        FetchedAt = (ConvertTo-WgcInt64 $FetchedAt); AppliedAt = (ConvertTo-WgcInt64 $AppliedAt); ArmedAt = (ConvertTo-WgcInt64 $ArmedAt)
    }
}
function Read-WgcLiveFile {
    param([string]$Path, [string]$Source)
    $text = [string](& $script:ReadConfig -Path $Path)
    if ($text.Trim() -eq '') { return $null }
    try {
        $doc = $text | ConvertFrom-Json
        $live = ConvertTo-WgcLive -Value (Get-WgcField $doc 'settings')
        if ($null -eq $live) { return $null }
        return (New-WgcLiveCandidate -Source $Source -Live $live -Serial (Get-WgcField $doc 'serial') -FetchedAt (Get-WgcField $doc 'fetchedAt') -AppliedAt (Get-WgcField $doc 'appliedAt') -ArmedAt (Get-WgcField $doc 'armedAt'))
    } catch {
        return $null
    }
}
function Write-WgcLiveFile {
    param([string]$Path, $Candidate, [switch]$Applied)
    $doc = [ordered]@{ fp = $Candidate.Fp; serial = $Candidate.Serial; fetchedAt = $Candidate.FetchedAt }
    if ($Applied) {
        $doc.appliedAt = $Candidate.AppliedAt
        $doc.armedAt = if ($Candidate.ArmedAt -gt 0) { $Candidate.ArmedAt } else { $null }
    }
    $doc.settings = $Candidate.Live
    & $script:WriteConfig -Path $Path -Text ($doc | ConvertTo-Json -Compress -Depth 3)
}
function Read-WgcRejected {
    param([string]$Path, [int64]$Now)
    $list = [System.Collections.Generic.List[object]]::new()
    foreach ($line in (([string](& $script:ReadConfig -Path $Path)) -split '\r?\n')) {
        $p = @($line.Trim() -split ' ')
        $at = [int64]0
        $serial = [int64]0
        if ($p.Count -eq 3 -and $p[0] -cmatch '^[0-9a-f]{64}$' -and [int64]::TryParse($p[1], [ref]$at) -and [int64]::TryParse($p[2], [ref]$serial) -and $Now - $at -lt 86400) {
            $list.Add([pscustomobject]@{ Fp = $p[0]; At = $at; Serial = $serial })
        }
    }
    return ,$list
}
function Get-WgcLiveContext {
    param($Settings, $Entry)
    $folder = Get-WgcConfigRoot
    $now = [int64](& $script:GetNow)
    $tenantLive = [ordered]@{}
    foreach ($n in $script:LiveNames) { $tenantLive[$n] = [string]$Settings.$n }
    $tenant = New-WgcLiveCandidate -Source 'tenant' -Live $tenantLive
    $applied = Read-WgcLiveFile -Path ([IO.Path]::Combine($folder, 'settings-applied.json')) -Source 'applied'
    $good = Read-WgcLiveFile -Path ([IO.Path]::Combine($folder, 'settings-good.json')) -Source 'good'
    $rejected = Read-WgcRejected -Path ([IO.Path]::Combine($folder, 'settings-rejected.txt')) -Now $now
    $map = $null
    $mapErrors = @()
    if ($null -ne $Entry -and $Entry.HasSettings) {
        if ($null -eq $Entry.Settings) {
            $mapErrors = @('must be exactly Endpoint, AllowedIPs, NrptNamespaces and NrptServers, each a string')
        } else {
            $c = New-WgcLiveCandidate -Source 'map' -Live $Entry.Settings -Serial $Entry.Serial -FetchedAt $Entry.FetchedAt
            $mapErrors = Get-WgcLiveErrors -Live $c.Live -Anchors $Settings
            if ($mapErrors.Count -eq 0) { $map = $c }
        }
    }
    $recent = @($rejected | ForEach-Object { $_.Fp })
    $selected = $tenant
    foreach ($c in @($map, $applied, $good)) {
        if ($null -eq $c -or $recent -ccontains $c.Fp -or (Get-WgcLiveErrors -Live $c.Live -Anchors $Settings).Count -gt 0) {
            continue
        }
        $selected = $c
        break
    }
    $current = if ($null -ne $applied) { $applied } else { $tenant }
    return [pscustomobject]@{
        Folder = $folder; Now = $now; Tenant = $tenant; Applied = $applied; Current = $current; Good = $good
        Rejected = $rejected; Map = $map; MapErrors = $mapErrors; Selected = $selected
    }
}
function Save-WgcApplied {
    param($Context)
    $c = $Context.Selected.PSObject.Copy()
    $a = $Context.Applied
    if ($null -ne $a -and $a.Fp -ceq $c.Fp) {
        if ($c.Serial -le $a.Serial) { return }
        $c.AppliedAt = $a.AppliedAt
        $c.ArmedAt = $a.ArmedAt
    } else {
        $c.AppliedAt = $Context.Now
        $c.ArmedAt = 0
    }
    Write-WgcLiveFile -Path ([IO.Path]::Combine($Context.Folder, 'settings-applied.json')) -Candidate $c -Applied
}
function Invoke-WgcSelfHeal {
    param($Context, [string]$TunnelName, [bool]$OffLan)
    $a = $Context.Applied
    if ($null -eq $a -or -not $OffLan -or -not (& $script:TestNetworkUp)) { return $false }
    $isGood = $null -ne $Context.Good -and $Context.Good.Fp -ceq $a.Fp
    if (($isGood -and $Context.Good.Serial -ge $a.Serial) -or @($Context.Rejected | ForEach-Object { $_.Fp }) -ccontains $a.Fp) { return $false }
    $start = $Context.Now
    $appliedPath = [IO.Path]::Combine($Context.Folder, 'settings-applied.json')
    if ($a.ArmedAt -le 0) {
        $a.ArmedAt = $start
        Write-WgcLiveFile -Path $appliedPath -Candidate $a -Applied
    }
    $since = [math]::Max($a.ArmedAt, $a.FetchedAt)
    $canReject = -not $isGood -and $a.Fp -cne $Context.Tenant.Fp
    while ($true) {
        $now = [int64](& $script:GetNow)
        $age = & $script:GetLatestHandshake -TunnelName $TunnelName
        if ($null -ne $age -and $now - [int64]$age -gt $since) {
            Write-WgcLiveFile -Path ([IO.Path]::Combine($Context.Folder, 'settings-good.json')) -Candidate $a
            return $false
        }
        if (-not $canReject -or -not (& $script:TestNetworkUp)) { return $false }
        $svc = & $script:GetService -Name ('WireGuardTunnel$' + $TunnelName)
        if ($null -eq $svc -or $svc.Status -cne 'Running') { return $false }
        if ($now - $start -ge 180) {
            $lines = @($Context.Rejected | ForEach-Object { "$($_.Fp) $($_.At) $($_.Serial)" }) + "$($a.Fp) $now $($a.Serial)"
            & $script:WriteConfig -Path ([IO.Path]::Combine($Context.Folder, 'settings-rejected.txt')) -Text ($lines -join "`n")
            return $true
        }
        [void](& $script:RetryDelay -Seconds 10)
        if ([int64](& $script:GetNow) - $now -gt 40) { return $false }
    }
}
function Get-WgcPublicKey {
    param([AllowEmptyString()][string]$PrivateKey)
    if ($PrivateKey -eq '') {
        return $null
    }
    return [string](& $script:InvokeWg -Arguments @('pubkey') -StdIn $PrivateKey)
}
$script:StaleHandshakeSeconds = 600
function Test-WgcTunnelStale {
    param($Report, [string]$Keepalive, [string]$TunnelName)
    $age = $Report.handshakeAge
    if ($Report.service -cne 'Running' -or $Report.onOfficeLan -isnot [bool] -or $Report.onOfficeLan -or $null -eq $age -or
        $Keepalive -cnotmatch '^\d{1,5}$' -or [int]$Keepalive -lt 1 -or [int]$Keepalive -gt 120) {
        return [pscustomobject]@{ Age = $age; Stale = $false }
    }
    for ($i = 0; $i -lt 6 -and $null -ne $age -and $age -gt $script:StaleHandshakeSeconds; $i++) {
        [void](& $script:RetryDelay -Seconds 10)
        $age = & $script:GetLatestHandshake -TunnelName $TunnelName
        if ($null -ne $age) { $age = [int64]$age }
    }
    return [pscustomobject]@{ Age = $age; Stale = ($null -ne $age -and $age -gt $script:StaleHandshakeSeconds) }
}
function Get-WgcReportExitCode {
    param($Report, $Entry, [string]$SelectedFp = '', [bool]$NrptDrift = $false, [bool]$Stale = $false)
    if (@('revoked', 'rotate') -ccontains $Report.mapState) {
        return 1
    }
    if ($Report.mapState -cne 'active') {
        if ($Report.mapState -ceq 'unavailable' -and $Report.service -cne 'Absent' -and $SelectedFp -ne '' -and $Report.settingsFp -cne $SelectedFp) {
            return 1
        }
        return 0
    }
    if ($Report.service -ceq 'Absent' -or $Report.address -cne $Entry.Address) {
        return 1
    }
    if (@($Report.legacyTunnels).Count -gt 0 -and $null -ne $Report.handshakeAge -and $Report.handshakeAge -lt 180) {
        return 1
    }
    if (($SelectedFp -ne '' -and $Report.settingsFp -cne $SelectedFp) -or $NrptDrift -or $Stale) {
        return 1
    }
    return 0
}
function Limit-WgcText {
    param([string]$Text, [int]$Max)
    if ($Text.Length -le $Max) { return $Text }
    return $Text.Substring(0, $Max)
}
function Invoke-WgcReport {
    param($Settings)
    $report = [ordered]@{
        v = 1; tunnel = $Settings.TunnelName; publicKey = $null; address = $null; service = 'Absent'; handshakeAge = $null
        wgVersion = $null; onOfficeLan = $null; legacyTunnels = @(); mapState = 'none'
        mapSerial = $null; settingsFp = $null; settingsGood = $null; settingsWant = $null; settingsRejected = $null; errors = @()
    }
    $entry = $null
    $live = $null
    $nrptDrift = $false
    $stale = $false
    try {
        $folder = Get-WgcConfigRoot
        $report.wgVersion = Limit-WgcText -Text ([string](& $script:GetInstalledVersion)) -Max 32
        $config = [string](& $script:ReadConfig -Path ([IO.Path]::Combine($folder, "$($Settings.TunnelName).conf")))
        $key = Read-WgcDeviceKey -KeyPath ([IO.Path]::Combine($folder, "$($Settings.TunnelName).key")) -ConfigText $config
        $report.publicKey = Get-WgcPublicKey -PrivateKey $key
        $key = $null
        $address = Get-WgcAddressFromConfig -Text $config
        $config = $null
        if ($address -ne '') { $report.address = $address }
        $svc = & $script:GetService -Name ('WireGuardTunnel$' + $Settings.TunnelName)
        if ($null -ne $svc) {
            $report.service = if ($svc.Status -ceq 'Running') { 'Running' } else { 'Stopped' }
            $age = & $script:GetLatestHandshake -TunnelName $Settings.TunnelName
            if ($null -ne $age) { $report.handshakeAge = [int64]$age }
        }
        $guardState = [string](& $script:ReadConfig -Path ([IO.Path]::Combine((Split-Path -Parent $folder), 'WireGuardNetworkGuard', 'state.json')))
        if ($guardState -ne '') {
            try {
                $p = ($guardState | ConvertFrom-Json).PSObject.Properties['onTrustedNetwork']
                if ($null -ne $p -and $p.Value -is [bool]) { $report.onOfficeLan = $p.Value }
            } catch {
                Write-WgcError 'guard state does not parse'
            }
        }
        $report.legacyTunnels = @(Get-WgcLegacyTunnels -Settings $Settings | Select-Object -First 20 | ForEach-Object { Limit-WgcText -Text ([string]$_.Name) -Max 40 })
        $entry = Get-WgcMapState -Settings $Settings -PublicKey ([string]$report.publicKey)
        $report.mapState = $entry.State
        $report.mapSerial = $entry.Serial
        $live = Get-WgcLiveContext -Settings $Settings -Entry $entry
        if ($entry.State -ceq 'active' -and $report.service -cne 'Absent' -and $live.Selected.Fp -ceq $live.Current.Fp) {
            Save-WgcApplied -Context $live
        }
        if ($report.service -ceq 'Running') {
            [void](Invoke-WgcSelfHeal -Context (Get-WgcLiveContext -Settings $Settings -Entry $entry) -TunnelName $Settings.TunnelName -OffLan ($report.onOfficeLan -eq $false))
        }
        $live = Get-WgcLiveContext -Settings $Settings -Entry $entry
        foreach ($e in $live.MapErrors) { Write-WgcError "map settings: $e" }
        if ($entry.State -ceq 'active' -and $report.service -cne 'Absent') {
            $plan = Get-WgcNrptPlan -Existing @(& $script:GetNrptRules) -Namespaces @(ConvertTo-WgcList -Text $live.Selected.Live.NrptNamespaces) -Servers @(ConvertTo-WgcList -Text $live.Selected.Live.NrptServers) -Tag ($script:NrptTagPrefix + $Settings.TunnelName)
            $nrptDrift = (@($plan.Remove).Count + @($plan.Add).Count) -gt 0
        }
        if ($entry.State -ceq 'active') {
            $check = Test-WgcTunnelStale -Report $report -Keepalive ([string]$Settings.PersistentKeepalive) -TunnelName $Settings.TunnelName
            $report.handshakeAge = $check.Age
            $stale = $check.Stale
            if ($stale) { Write-WgcError "stale tunnel: no handshake for over $($script:StaleHandshakeSeconds) s off the office LAN" }
        }
        $report.settingsFp = $live.Current.Fp
        if ($null -ne $live.Good) { $report.settingsGood = [ordered]@{ fp = $live.Good.Fp; serial = $live.Good.Serial } }
        if ($null -ne $live.Map) { $report.settingsWant = $live.Map.Fp }
        $last = @($live.Rejected | Sort-Object -Property At | Select-Object -Last 1)
        if ($last.Count -gt 0) { $report.settingsRejected = [ordered]@{ fp = $last[0].Fp; serial = $last[0].Serial } }
    } catch {
        Write-WgcError 'report failed'
    }
    $report.errors = @($script:WgcErrors | Select-Object -First 4 | ForEach-Object { Limit-WgcText -Text $_ -Max 120 })
    $selectedFp = if ($null -ne $live) { $live.Selected.Fp } else { '' }
    return [pscustomobject]@{ ExitCode = (Get-WgcReportExitCode -Report $report -Entry $entry -SelectedFp $selectedFp -NrptDrift $nrptDrift -Stale $stale); Report = $report }
}
function Find-WgcPackageFile {
    param([string]$Name)
    foreach ($dir in @($script:WgcRoot, [IO.Path]::Combine($script:WgcRoot, 'remediation'), [IO.Path]::Combine((Split-Path -Parent $script:WgcRoot), 'wireguard-network-guard'))) {
        $path = [IO.Path]::Combine($dir, $Name)
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            return $path
        }
    }
    return ''
}
function Install-WgcMsi {
    param([string]$PinVersion, [string]$CancelPath, $Pins, $Applicable, [string]$Installed, $Report)
    $pin = [version]$PinVersion
    $have = $null
    if ($Installed -ne '') { try { $have = [version]$Installed } catch { $have = $null } }
    if ($null -ne $have -and $have.CompareTo($pin) -ge 0) {
        return 0
    }
    $url = [string]$Pins.($Applicable.UrlField)
    $sha = $Applicable.Sha256
    if (Test-WgcCancelled -CancelPath $CancelPath) { return 130 }
    $cache = Join-Path ([IO.Path]::GetTempPath()) ('relian-wireguard-' + [guid]::NewGuid().ToString('n'))
    New-Item -ItemType Directory -Path $cache -Force | Out-Null
    try {
        $msi = Join-Path $cache ([IO.Path]::GetFileName(([Uri]$url).AbsolutePath))
        if (-not (Save-WgcInstaller -Url $url -Sha256 $sha -Destination $msi)) { return 1 }
        $code = [int](& $script:InvokeMsiExec -InstallerPath $msi)
        if ($code -ne 0 -and $code -ne 3010) {
            Write-WgcError "installer failed with $code"
            return 1
        }
    } finally {
        Remove-Item -LiteralPath $cache -Recurse -Force -ErrorAction SilentlyContinue
    }
    $Report.installedVersion = [string](& $script:GetInstalledVersion)
    return 0
}
function Invoke-WireGuardClientAction {
    param([string]$Action, [string]$PinVersion, [string]$CancelPath, $Settings, $Pins)
    $report = [ordered]@{
        mode = $Action; tunnelName = $Settings.TunnelName; address = $Settings.Address; publicKey = $null
        installedVersion = $null; service = $null; latestHandshakeSecondsAgo = $null
        nrptNamespaces = @(); gsaHivesChanged = 0; legacyRemoved = @(); mapState = $null; errors = $script:WgcErrors
    }
    $result = { param($Code) [pscustomobject]@{ ExitCode = [int]$Code; Report = $report } }
    $live = $null
    $applicable = Get-WgcApplicablePin -Pins $Pins -Arch ([string](& $script:GetArch))
    if ([string]::IsNullOrWhiteSpace($PinVersion) -or [string]::IsNullOrWhiteSpace($applicable.Sha256)) {
        return (& $result 0)
    }
    if (@('Install', 'Update', 'Repair', 'Uninstall', 'Check', 'Prepare', 'Revoke', 'Rotate', 'Report', 'Apply') -cnotcontains $Action) {
        Write-WgcError "action $Action is not supported"
        return (& $result 1)
    }
    if (@('Install', 'Update', 'Repair', 'Prepare', 'Apply') -ccontains $Action -and ((Test-WgcUrlHasUserInfo -Url ([string]$Pins.($applicable.UrlField))) -or -not (Test-WgcPinHash -Sha256 $applicable.Sha256))) {
        Write-WgcError 'invalid installer pin'
        return (& $result 1)
    }
    if ($Action -ceq 'Prepare') {
        $prepareErrors = Get-WgcPrepareErrors -Settings $Settings
        if ($prepareErrors.Count -gt 0) {
            foreach ($e in $prepareErrors) { Write-WgcError $e }
            return (& $result 1)
        }
    }
    if (-not (Test-WgcTunnelName -Name $Settings.TunnelName)) {
        Write-WgcError 'TunnelName must be lower case letters, digits, or dashes'
        return (& $result 1)
    }
    $folder = Get-WgcConfigRoot
    $configPath = [IO.Path]::Combine($folder, "$($Settings.TunnelName).conf")
    $keyPath = [IO.Path]::Combine($folder, "$($Settings.TunnelName).key")
    $tenantPath = [IO.Path]::Combine($folder, 'tenant.json')
    $binPath = [IO.Path]::Combine($folder, 'bin')
    $serviceName = 'WireGuardTunnel$' + $Settings.TunnelName
    $tag = $script:NrptTagPrefix + $Settings.TunnelName
    if ($Action -ceq 'Report') {
        return (Invoke-WgcReport -Settings $Settings)
    }
    if ($Action -ceq 'Apply') {
        if (-not (Test-WgcMapUrl -Url $Settings.MapUrl) -or -not (Test-WgcMapKey -Xml $Settings.MapKey)) {
            Write-WgcError 'MapUrl or MapKey in tenant.json is not valid'
            return (& $result 1)
        }
        $key = Read-WgcDeviceKey -KeyPath $keyPath -ConfigText ([string](& $script:ReadConfig -Path $configPath))
        $entry = Get-WgcMapState -Settings $Settings -PublicKey ([string](Get-WgcPublicKey -PrivateKey $key))
        $key = $null
        $report.mapState = $entry.State
        switch -CaseSensitive ($entry.State) {
            'active' {
                $Action = 'Install'
                $live = Get-WgcLiveContext -Settings $Settings -Entry $entry
                $address = $entry.Address
            }
            'unavailable' {
                $live = Get-WgcLiveContext -Settings $Settings -Entry $entry
                $address = Get-WgcAddressFromConfig -Text ([string](& $script:ReadConfig -Path $configPath))
                if ($null -eq (& $script:GetService -Name $serviceName) -or -not (Test-WgcIpv4Cidr -Cidr $address) -or $live.Selected.Fp -ceq $live.Current.Fp) {
                    return (& $result 0)
                }
                $Action = 'Install'
            }
            'revoked' { $Action = 'Revoke' }
            'rotate' { $Action = 'Rotate' }
            default { return (& $result 0) }
        }
        if ($Action -ceq 'Install') {
            $Settings = $Settings.PSObject.Copy()
            $Settings.Address = $address
            foreach ($n in $script:LiveNames) { $Settings.$n = $live.Selected.Live[$n] }
            $report.address = $address
        }
    }
    if ($Action -ceq 'Uninstall') {
        if ($null -ne (& $script:GetService -Name $serviceName)) {
            $code = [int](& $script:UninstallTunnelService -TunnelName $Settings.TunnelName)
            if ($code -ne 0) {
                Write-WgcError "uninstalltunnelservice failed with $code"
                return (& $result 1)
            }
        }
        $plan = Get-WgcNrptPlan -Existing @(& $script:GetNrptRules) -Namespaces @() -Servers @() -Tag $tag
        foreach ($rule in $plan.Remove) { & $script:RemoveNrptRule -Rule $rule }
        $report.gsaHivesChanged = [int](& $script:SetGsaPrivateAccess -Disabled $false)
        & $script:RemoveFile -Path $configPath
        if (([string](& $script:ReadConfig -Path $tenantPath)) -ne '') {
            $guard = [IO.Path]::Combine($binPath, 'Invoke-WireGuardNetworkGuard.ps1')
            if (Test-Path -LiteralPath $guard) {
                $code = [int](& $script:InvokeGuard -ScriptPath $guard -Parameters @{ Action = 'Uninstall' })
                if ($code -ne 0) {
                    Write-WgcError "network guard uninstall failed with $code"
                    return (& $result 1)
                }
            }
            foreach ($name in @('bin', 'tenant.json', 'map-serial.txt', 'map-fetched.txt', 'settings-applied.json', 'settings-good.json', 'settings-rejected.txt')) { & $script:RemoveFile -Path ([IO.Path]::Combine($folder, $name)) }
        }
        return (& $result 0)
    }
    if ($Action -ceq 'Revoke' -or $Action -ceq 'Rotate') {
        if ($null -ne (& $script:GetService -Name $serviceName)) {
            $code = [int](& $script:UninstallTunnelService -TunnelName $Settings.TunnelName)
            if ($code -ne 0) {
                Write-WgcError "uninstalltunnelservice failed with $code"
                return (& $result 1)
            }
        }
        if ($Action -ceq 'Revoke') {
            $plan = Get-WgcNrptPlan -Existing @(& $script:GetNrptRules) -Namespaces @() -Servers @() -Tag $tag
            foreach ($rule in $plan.Remove) { & $script:RemoveNrptRule -Rule $rule }
        }
        & $script:RemoveFile -Path $configPath
        & $script:RemoveFile -Path $keyPath
        & $script:RemoveFile -Path ([IO.Path]::Combine($folder, 'settings-applied.json'))
        & $script:EnsureSecureFolder -Path $folder
        $key = Get-WgcDeviceKey -KeyPath $keyPath -ConfigText ''
        if ($key -eq '') { return (& $result 1) }
        $report.publicKey = Get-WgcPublicKey -PrivateKey $key
        $key = $null
        return (& $result 0)
    }
    $installed = [string](& $script:GetInstalledVersion)
    $report.installedVersion = $installed
    if ($Action -ceq 'Check') {
        $report.service = & $script:GetService -Name $serviceName
        $key = Read-WgcDeviceKey -KeyPath $keyPath -ConfigText ([string](& $script:ReadConfig -Path $configPath))
        $report.publicKey = Get-WgcPublicKey -PrivateKey $key
        $key = $null
        $report.nrptNamespaces = @(@(& $script:GetNrptRules) | Where-Object { [string]$_.Comment -ceq $tag } | ForEach-Object { @($_.Namespace)[0] })
        $report.latestHandshakeSecondsAgo = & $script:GetLatestHandshake -TunnelName $Settings.TunnelName
        return (& $result 0)
    }
    if ($Action -cne 'Prepare') {
        $settingErrors = Get-WgcSettingsErrors -Settings $Settings
        if ($settingErrors.Count -gt 0) {
            foreach ($e in $settingErrors) { Write-WgcError $e }
            return (& $result 1)
        }
    }
    $code = Install-WgcMsi -PinVersion $PinVersion -CancelPath $CancelPath -Pins $Pins -Applicable $applicable -Installed $installed -Report $report
    if ($code -ne 0) { return (& $result $code) }
    & $script:EnsureSecureFolder -Path $folder
    $current = [string](& $script:ReadConfig -Path $configPath)
    $privateKey = Get-WgcDeviceKey -KeyPath $keyPath -ConfigText $current
    if ($privateKey -eq '') { return (& $result 1) }
    $report.publicKey = Get-WgcPublicKey -PrivateKey $privateKey
    if ($Action -ceq 'Prepare') {
        $privateKey = $null
        & $script:WriteConfig -Path $tenantPath -Text (ConvertTo-WgcTenantJson -Settings $Settings)
        $sources = @($script:StagedFiles | ForEach-Object { Find-WgcPackageFile -Name $_ })
        if ($sources -contains '') {
            Write-WgcError 'a package file to stage is missing'
            return (& $result 1)
        }
        & $script:StageFiles -Sources $sources -Destination $binPath
        $guardParameters = @{ Action = 'Install'; TrustedGateways = $Settings.TrustedGateways; TrustedGatewayMacs = $Settings.TrustedGatewayMacs }
        $code = [int](& $script:InvokeGuard -ScriptPath ([IO.Path]::Combine($binPath, 'Invoke-WireGuardNetworkGuard.ps1')) -Parameters $guardParameters)
        if ($code -ne 0) {
            Write-WgcError "network guard install failed with $code"
            return (& $result 1)
        }
        return (& $result 0)
    }
    $wanted = Get-WgcConfigText -PrivateKey $privateKey -Settings $Settings
    $privateKey = $null
    $changed = $wanted -cne $current
    if ($changed) {
        & $script:WriteConfig -Path $configPath -Text $wanted
    }
    $wanted = $null
    $current = $null
    $svc = & $script:GetService -Name $serviceName
    if ($null -eq $svc) {
        $code = [int](& $script:InstallTunnelService -ConfigPath $configPath)
        if ($code -ne 0) {
            Write-WgcError "installtunnelservice failed with $code"
            return (& $result 1)
        }
        if (([string](& $script:ReadConfig -Path $tenantPath)) -ne '') {
            try { & $script:RunGuardTask } catch { Write-WgcError 'could not start the network guard task' }
        }
    } elseif ($changed -and $svc.Status -ceq 'Running') {
        & $script:RestartService -Name $serviceName
    }
    $report.service = & $script:GetService -Name $serviceName
    if ($null -ne $live) {
        Save-WgcApplied -Context $live
    }
    $namespaces = @(ConvertTo-WgcList -Text $Settings.NrptNamespaces)
    $servers = @(ConvertTo-WgcList -Text $Settings.NrptServers)
    $plan = Get-WgcNrptPlan -Existing @(& $script:GetNrptRules) -Namespaces $namespaces -Servers $servers -Tag $tag
    foreach ($rule in $plan.Remove) { & $script:RemoveNrptRule -Rule $rule }
    foreach ($n in $plan.Add) { & $script:AddNrptRule -Namespace $n -Servers $servers -Comment $tag }
    $report.nrptNamespaces = $namespaces
    if ($Settings.DisableGsaPrivateAccess -ceq 'true') {
        $report.gsaHivesChanged = [int](& $script:SetGsaPrivateAccess -Disabled $true)
    }
    $report.latestHandshakeSecondsAgo = & $script:GetLatestHandshake -TunnelName $Settings.TunnelName
    $report.legacyRemoved = @(Remove-WgcLegacyTunnels -Settings $Settings)
    return (& $result 0)
}
if ($env:RELIAN_DEPLOY_TEST -eq '1' -and $MyInvocation.InvocationName -eq '.') {
    return
}
$pins = [pscustomobject]@{ Url = $InstallerUrl; Sha256 = $InstallerSha256; ArmUrl = $ArmInstallerUrl; ArmSha256 = $ArmInstallerSha256 }
if ([string]::IsNullOrWhiteSpace((Get-WgcApplicablePin -Pins $pins -Arch ([string](& $script:GetArch))).Sha256)) {
    exit 0
}
foreach ($name in @('DeploymentType', 'Action', 'PinVersion')) {
    if (-not $PSBoundParameters.ContainsKey($name)) {
        [Console]::Error.WriteLine("missing parameter $name")
        exit 1
    }
}
$runAction = $Action
if ($Mode -ceq 'Check') {
    $runAction = 'Check'
}
$settings = [pscustomobject]@{
    TunnelName = $TunnelName; Address = $Address; ServerPublicKey = $ServerPublicKey; Endpoint = $Endpoint
    AllowedIPs = $AllowedIPs; PersistentKeepalive = $PersistentKeepalive; NrptNamespaces = $NrptNamespaces
    NrptServers = $NrptServers; DisableGsaPrivateAccess = $DisableGsaPrivateAccess; MapUrl = $MapUrl; MapKey = $MapKey
    LegacyPattern = $LegacyPattern; TrustedGateways = $TrustedGateways; TrustedGatewayMacs = $TrustedGatewayMacs; DnsServers = $DnsServers
}
if ($TunnelName -eq '' -and $runAction -cne 'Prepare') {
    $fromTenant = ConvertFrom-WgcTenantJson -Text ([string](& $script:ReadConfig -Path ([IO.Path]::Combine((Get-WgcConfigRoot), 'tenant.json')))) -Address $Address
    if ($null -ne $fromTenant) { $settings = $fromTenant }
}
try {
    $out = Invoke-WireGuardClientAction -Action $runAction -PinVersion $PinVersion -CancelPath $CancelPath -Settings $settings -Pins $pins
    $code = $out.ExitCode
    $report = $out.Report
} catch {
    [Console]::Error.WriteLine('WireGuard client package failed')
    $code = 1
    $report = [ordered]@{ mode = $runAction; errors = @('unhandled error') }
}
[Console]::Out.WriteLine(($report | ConvertTo-Json -Compress -Depth 4))
exit $code
