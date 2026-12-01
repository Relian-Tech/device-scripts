[CmdletBinding()]
param([switch]$ReportOnly)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$script:WetManager = 'waz.relian.ca'
$script:WetCaName = 'relian-enroll-ca.pem'
$script:WetAclSddl = 'D:P(A;;FA;;;SY)(A;;FA;;;BA)'
$script:WetCaPem = @'
-----BEGIN CERTIFICATE-----
MIIEWTCCAsGgAwIBAgIUDWjPIopOZJ81w6S6mJHemF5CN6wwDQYJKoZIhvcNAQEL
BQAwQzEcMBoGA1UECgwTUmVsaWFuIFRlY2hub2xvZ2llczEjMCEGA1UEAwwaUmVs
aWFuIFdhenVoIEVucm9sbG1lbnQgQ0EwHhcNMjYxMTMwMTkxOTI2WhcNNDYxMTI1
MTkxOTI2WjBDMRwwGgYDVQQKDBNSZWxpYW4gVGVjaG5vbG9naWVzMSMwIQYDVQQD
DBpSZWxpYW4gV2F6dWggRW5yb2xsbWVudCBDQTCCAaIwDQYJKoZIhvcNAQEBBQAD
ggGPADCCAYoCggGBAJbLXBHO2afVZyvpCkWZr0capxSXj/mZfYP1GR8QSldXtrmf
g3/GR4PyC/tUYuZ1VkVSzyjdOPKuRKnbR+gBIieVMMxHGVjNFoKhGpijCOvgfLzD
ZKo4C8iVeZLSd+Gu/z+5ZJGfP9OmjiQ+zipRrmZ4tNlNoi7RIOe0aCXLYwxU4uWp
JToRWVlLlTRAjGC8W1LuaXxPPpy3sLrXIapBtsjJPwx7gWWtCD3wrd321zbiekHp
AF9pZOf8M6vpNP94O1xESv4IKyQGTtCR4gc0GfQfpQmmuENTobp32moHWdANAT91
WQbIAB95FqdlkQBWObvbNz/nPbWe6oITW+DHUw4OA0sYiOutgT5GyTsLG68q/w+P
T+LaKk4P6Lk6SwHCopUOe4Q6dB5VZpgzZyQnu8kFoewTtpHx8MNz2CGn/32r68fz
y1zt0dXTZkLX8ly19Ek7IJTdEXVjQdWT/BVlsiD/ykZT61PSWlx8P1p1lRUG5SJZ
64/TGNXqnxFsa0yk0wIDAQABo0UwQzASBgNVHRMBAf8ECDAGAQH/AgEAMA4GA1Ud
DwEB/wQEAwIBBjAdBgNVHQ4EFgQUw7w1ScwNYoeKFYyJgtYDw9VvX/kwDQYJKoZI
hvcNAQELBQADggGBAA/ZmS+C/sqfWBSC2oO4651PwoSvwjdlnVK33T+uMZEst3Le
EOEE+3oJ5XRXQ5PvkwmKwa/4v428GoVV8fNUK5Axec9wwcbIuq5onDhWugslNb1D
0XrLO2ZccMvExyj7zRX5KgCZ2B/x4l/kl52ud3fJl5RBWaLiTK0l155rOA9gMXnN
PqOIZFs5qVEvtd7b+Tkmw8cv6EGRQiol+AMiTD6hqxJFhoYtypVAK+zRIxX5lGlr
HPLzfZWzwq+UDVCtbyQYrjTH/jK6/roLNADz84Dkzs8w2DjB3AR6E7KoQzHATSWf
4VnFN04WpO066QY2U6Vu+RQk/dd62wibMGhwO8WjUBtUlzztbygjQj7kFhIZh+pP
MgPGB08ZTFPoJ/+5HQmtKfyqr5SXbP4O4GOgfeJaCEjYuilUCR7XZshit1hkHqAn
w4mWsGLl0941OPvqSE16pAOJcjBv4drjqbjI9ZUgyy4Q5PlyXn5IGeseoaUHHN0r
XcWkOwDuywKfw6eT5Q==
-----END CERTIFICATE-----
'@
$script:WetDefaultRoots = @(${env:ProgramFiles(x86)}, $env:ProgramFiles)
$script:WetReadUninstall = {
    foreach ($root in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall')) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        foreach ($key in @(Get-ChildItem -LiteralPath $root -ErrorAction SilentlyContinue)) {
            try { Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction Stop } catch { }
        }
    }
}
$script:WetReadSddl = { param([string]$Path) (Get-Acl -LiteralPath $Path).Sddl }
$script:WetLock = {
    param([string]$Path)
    $acl = New-Object Security.AccessControl.FileSecurity
    $acl.SetSecurityDescriptorSddlForm($script:WetAclSddl)
    Set-Acl -LiteralPath $Path -AclObject $acl
}
$script:WetServiceStatus = {
    $service = Get-Service -Name 'WazuhSvc' -ErrorAction SilentlyContinue
    if ($null -eq $service) { return '' }
    return [string]$service.Status
}
$script:WetRestartService = { Restart-Service -Name 'WazuhSvc' -Force -ErrorAction Stop }
$script:WetWriteConf = {
    param([string]$Path, [byte[]]$Bytes)
    $temp = $Path + '.relian-tmp'
    [IO.File]::WriteAllBytes($temp, $Bytes)
    [IO.File]::Replace($temp, $Path, [NullString]::Value)
    if (-not (Test-WetSameBytes -Path $Path -Bytes $Bytes)) { throw 'ossec.conf did not read back as written' }
}
function Test-WetAclExact {
    param([string]$Sddl)
    $m = [regex]::Match([string]$Sddl, 'D:([A-Z]*)((?:\([^)]*\))*)')
    if (-not $m.Success -or -not $m.Groups[1].Value.Contains('P')) { return $false }
    $aces = @([regex]::Matches($m.Groups[2].Value, '\([^)]*\)') | ForEach-Object { $_.Value } | Sort-Object)
    return (($aces -join '') -ceq '(A;;FA;;;BA)(A;;FA;;;SY)')
}
function Read-WetConf {
    param([string]$Text)
    try {
        $doc = New-Object Xml.XmlDocument
        $doc.XmlResolver = $null
        $doc.LoadXml('<r>' + ([regex]::Replace($Text, '\A\s*<\?xml[^>]*\?>', '')) + '</r>')
    } catch { return $null }
    return [pscustomobject]@{
        Clients   = $doc.SelectNodes('/r/ossec_config/client').Count
        Addresses = @($doc.SelectNodes('/r/ossec_config/client/server/address') | ForEach-Object { $_.InnerText.Trim() })
        CaPaths   = @($doc.SelectNodes('/r/ossec_config/client/enrollment/server_ca_path') | ForEach-Object { $_.InnerText.Trim() })
        Enrollers = @($doc.SelectNodes('/r/ossec_config/client/enrollment/manager_address') | ForEach-Object { $_.InnerText.Trim() })
    }
}
function Edit-WetConf {
    param([string]$Text, [string]$CaPath)
    $out = [pscustomobject]@{ Text = $Text; Action = 'unparsed'; Current = ''; Before = '' }
    $before = Read-WetConf $Text
    if ($null -eq $before -or $before.Clients -ne 1 -or $before.CaPaths.Count -gt 1) { return $out }
    if ($before.Addresses.Count -lt 1 -or @(@($before.Addresses) + @($before.Enrollers) | Where-Object { $_ -ne $script:WetManager }).Count) {
        $out.Action = 'other-manager'
        return $out
    }
    if ($before.CaPaths.Count -eq 1) { $out.Current = $before.CaPaths[0]; $out.Before = $out.Current }
    if ($out.Current -ceq $CaPath) {
        $out.Action = 'unchanged'
        return $out
    }
    $value = [Security.SecurityElement]::Escape($CaPath)
    $nl = "`n"
    if ($Text.Contains("`r`n")) { $nl = "`r`n" }
    $masked = [regex]::Replace($Text, '(?s)<!--.*?-->', { param($m) ' ' * $m.Length })
    $client = [regex]::Match($masked, '(?s)<client>(.*?)</client>')
    if (-not $client.Success) { return $out }
    $innerAt = $client.Groups[1].Index
    $enrollment = [regex]::Match($client.Groups[1].Value, '(?s)<enrollment>(.*?)</enrollment>')
    if ($enrollment.Success) {
        $ca = [regex]::Match($enrollment.Groups[1].Value, '<server_ca_path>([^<]*)</server_ca_path>')
        if ($ca.Success) {
            $at = $innerAt + $enrollment.Groups[1].Index + $ca.Groups[1].Index
            $new = $Text.Substring(0, $at) + $value + $Text.Substring($at + $ca.Groups[1].Length)
            $action = 'replaced'
        } else {
            $at = $innerAt + $enrollment.Groups[1].Index + $enrollment.Groups[1].Length
            $indent = Get-WetIndent -Text $Text -At $at
            $insert = "<server_ca_path>$value</server_ca_path>"
            if ($null -ne $indent) { $insert = "  $insert$nl$indent" }
            $new = $Text.Insert($at, $insert)
            $action = 'inserted'
        }
    } else {
        $at = $innerAt + $client.Groups[1].Length
        $indent = Get-WetIndent -Text $Text -At $at
        if ($null -eq $indent) {
            $insert = "<enrollment><server_ca_path>$value</server_ca_path></enrollment>"
        } else {
            $insert = "  <enrollment>$nl$indent    <server_ca_path>$value</server_ca_path>$nl$indent  </enrollment>$nl$indent"
        }
        $new = $Text.Insert($at, $insert)
        $action = 'added'
    }
    $after = Read-WetConf $new
    if ($null -eq $after -or $after.CaPaths.Count -ne 1 -or $after.CaPaths[0] -cne $CaPath) { return $out }
    $out.Text = $new
    $out.Action = $action
    $out.Current = $CaPath
    return $out
}
function Get-WetIndent {
    param([string]$Text, [int]$At)
    $start = $Text.LastIndexOf("`n", [Math]::Max($At - 1, 0)) + 1
    if ($At -eq 0) { $start = 0 }
    $indent = $Text.Substring($start, $At - $start)
    if ($indent -match '\A[ \t]*\z') { return $indent }
    return $null
}
function Get-WetText {
    param($Object, [string]$Name)
    if ($null -eq $Object -or -not $Object.PSObject.Properties[$Name]) { return '' }
    return ([string]$Object.$Name).Trim()
}
function Find-WetAgentDir {
    foreach ($entry in @(& $script:WetReadUninstall)) {
        if ((Get-WetText $entry 'DisplayName') -ne 'Wazuh Agent') { continue }
        $loc = (Get-WetText $entry 'InstallLocation').TrimEnd('\', '/')
        if ($loc -and (Test-Path -LiteralPath $loc -PathType Container)) { return $loc }
    }
    foreach ($root in @($script:WetDefaultRoots)) {
        if ([string]::IsNullOrWhiteSpace($root)) { continue }
        $dir = Join-Path $root 'ossec-agent'
        if (Test-Path -LiteralPath $dir -PathType Container) { return $dir }
    }
    return $null
}
function Test-WetSameBytes {
    param([string]$Path, [byte[]]$Bytes)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    return [Convert]::ToBase64String([IO.File]::ReadAllBytes($Path)) -ceq [Convert]::ToBase64String($Bytes)
}
function Set-WetSecureFile {
    param([string]$Path, [byte[]]$Bytes)
    $temp = $Path + '.relian-tmp'
    if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force }
    [IO.File]::WriteAllBytes($temp, [byte[]]@())
    & $script:WetLock -Path $temp
    [IO.File]::WriteAllBytes($temp, $Bytes)
    if (Test-Path -LiteralPath $Path) {
        & $script:WetLock -Path $Path
        [IO.File]::Replace($temp, $Path, [NullString]::Value)
    } else {
        [IO.File]::Move($temp, $Path)
    }
    if (-not (Test-WetSameBytes -Path $Path -Bytes $Bytes)) { throw "$(Split-Path -Leaf $Path) did not read back as written" }
}
function Invoke-WetJob {
    param([switch]$ReportOnly)
    $r = [ordered]@{
        ExitCode = 2; Status = 'failed'; Mode = $(if ($ReportOnly) { 'report' } else { 'run' }); AgentDir = ''
        Ca = ''; Conf = ''; ServerCaPath = ''; Restarted = $false; RestartPending = $false; Error = ''
    }
    try {
        $dir = Find-WetAgentDir
        if (-not $dir) { throw 'Wazuh agent folder not found' }
        $r.AgentDir = $dir
        $drift = $false
        $changed = $false
        $conf = Join-Path $dir 'ossec.conf'
        if (-not (Test-Path -LiteralPath $conf -PathType Leaf)) { throw 'ossec.conf not found' }
        $raw = [IO.File]::ReadAllBytes($conf)
        $bom = $raw.Length -ge 3 -and $raw[0] -eq 0xEF -and $raw[1] -eq 0xBB -and $raw[2] -eq 0xBF
        $skip = $(if ($bom) { 3 } else { 0 })
        try { $text = [Text.UTF8Encoding]::new($false, $true).GetString($raw, $skip, $raw.Length - $skip) } catch { throw 'ossec.conf is not UTF-8: not edited' }
        $caPath = Join-Path $dir $script:WetCaName
        $edit = Edit-WetConf -Text $text -CaPath $caPath
        $r.ServerCaPath = $edit.Current
        if ($edit.Action -eq 'unparsed') { throw 'ossec.conf does not parse or has no single client block: not edited' }
        if ($edit.Action -eq 'other-manager') { throw "ossec.conf names a manager other than $($script:WetManager): not edited" }
        $caBytes = [Text.Encoding]::ASCII.GetBytes($script:WetCaPem)
        $caOk = (Test-WetSameBytes -Path $caPath -Bytes $caBytes) -and (Test-WetAclExact (& $script:WetReadSddl -Path $caPath))
        $confOk = $edit.Action -eq 'unchanged'
        $marker = Join-Path $dir 'relian-enroll-trust.restart'
        if ($ReportOnly) {
            $r.Ca = $(if ($caOk) { 'unchanged' } else { 'would-write' })
            $r.Conf = $(if ($confOk) { 'unchanged' } else { 'would-change' })
            if (-not $confOk) { $r.ServerCaPath = $edit.Before }
            $r.RestartPending = Test-Path -LiteralPath $marker
            $drift = (-not $caOk) -or (-not $confOk) -or $r.RestartPending
        } else {
            $r.Ca = 'unchanged'
            $r.Conf = 'unchanged'
            if (-not $caOk -or -not $confOk) {
                $prevCa = $null
                if (Test-Path -LiteralPath $caPath -PathType Leaf) { $prevCa = [IO.File]::ReadAllBytes($caPath) }
                $newMarker = $false
                try {
                    Set-WetSecureFile -Path ($conf + '.relian-bak') -Bytes $raw
                    $caBak = $caPath + '.relian-bak'
                    if ($null -ne $prevCa) { Set-WetSecureFile -Path $caBak -Bytes $prevCa }
                    elseif (Test-Path -LiteralPath $caBak) { Remove-Item -LiteralPath $caBak -Force }
                    if (-not $caOk) {
                        Set-WetSecureFile -Path $caPath -Bytes $caBytes
                        $r.Ca = 'written'
                    }
                    if (-not $confOk) {
                        if ([string](& $script:WetServiceStatus) -eq 'Running' -and -not (Test-Path -LiteralPath $marker)) {
                            [IO.File]::WriteAllText($marker, [DateTime]::UtcNow.ToString('o'))
                            $newMarker = $true
                        }
                        $encoding = [Text.UTF8Encoding]::new($bom)
                        & $script:WetWriteConf -Path $conf -Bytes ([byte[]]($encoding.GetPreamble() + $encoding.GetBytes($edit.Text)))
                        $r.Conf = $edit.Action
                    }
                } catch {
                    $why = [string]$_.Exception.Message
                    if ($r.Ca -eq 'written' -or -not $caOk) {
                        if ($null -ne $prevCa) { Set-WetSecureFile -Path $caPath -Bytes $prevCa }
                        elseif (Test-Path -LiteralPath $caPath) { Remove-Item -LiteralPath $caPath -Force }
                    }
                    if (-not (Test-WetSameBytes -Path $conf -Bytes $raw)) { [IO.File]::WriteAllBytes($conf, $raw) }
                    if ($newMarker) { Remove-Item -LiteralPath $marker -Force }
                    $r.Ca = ''
                    $r.Conf = ''
                    throw "rolled back: $why"
                }
                $changed = $true
            }
            if (Test-Path -LiteralPath $marker) {
                $r.RestartPending = $true
                try { & $script:WetRestartService } catch { throw 'WazuhSvc restart failed: retried on the next run' }
                if ([string](& $script:WetServiceStatus) -ne 'Running') { throw 'WazuhSvc is not running after the restart: retried on the next run' }
                Remove-Item -LiteralPath $marker -Force
                $r.RestartPending = $false
                $r.Restarted = $true
                $changed = $true
            }
        }
        if ($ReportOnly -and $drift) {
            $r.Status = 'drift'; $r.ExitCode = 1
        } elseif ($changed) {
            $r.Status = 'changed'; $r.ExitCode = 0
        } else {
            $r.Status = 'compliant'; $r.ExitCode = 0
        }
    } catch {
        $r.Status = 'failed'
        $r.ExitCode = 2
        $r.Error = [string]$_.Exception.Message
    }
    return [pscustomobject]$r
}
function ConvertTo-WetJobLine {
    param([Parameter(Mandatory)]$Result)
    [ordered]@{
        job          = 'wazuh-enroll-trust'
        host         = [string]$env:COMPUTERNAME
        mode         = $Result.Mode
        status       = $Result.Status
        agentDir     = $Result.AgentDir
        ca           = $Result.Ca
        conf         = $Result.Conf
        serverCaPath = $Result.ServerCaPath
        restarted    = $Result.Restarted
        restartPending = $Result.RestartPending
        error        = ([string]$Result.Error -replace '[^A-Za-z0-9 ._:()\\-]', '_')
    } | ConvertTo-Json -Compress
}
if ($env:RELIAN_DEPLOY_TEST -eq '1' -and $MyInvocation.InvocationName -eq '.') {
    return
}
$jobResult = Invoke-WetJob -ReportOnly:$ReportOnly
Write-Output (ConvertTo-WetJobLine $jobResult)
exit $jobResult.ExitCode
