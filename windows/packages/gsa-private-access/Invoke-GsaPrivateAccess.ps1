[CmdletBinding()]
param(
    [string]$DeploymentType,
    [string]$Action,
    [string]$PinVersion,
    [string]$Mode = '',
    [string]$User = '',
    [string]$DnsName = ''
)
$ProgressPreference = 'SilentlyContinue'
$script:GpaKey = 'Software\Microsoft\Global Secure Access Client'
$script:GpaValue = 'IsPrivateAccessDisabledByUser'
$script:GpaGetHives = {
    return @(Get-ChildItem -LiteralPath 'Registry::HKEY_USERS' -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '^S-1-(5-21|12-1)-[0-9-]+$' } | ForEach-Object {
            $sid = $_.PSChildName
            $upn = ''
            $c = "HKLM:\SOFTWARE\Microsoft\IdentityStore\Cache\$sid\IdentityCache\$sid"
            $p = Get-ItemProperty -LiteralPath $c -Name 'UserName' -ErrorAction SilentlyContinue
            if ($null -ne $p) { $upn = [string]$p.UserName }
            [pscustomobject]@{ Sid = $sid; Upn = $upn }
        })
}
function Get-GpaKeyItem {
    param([string]$Path)
    try { return Get-Item -LiteralPath $Path -ErrorAction Stop }
    catch [System.Management.Automation.ItemNotFoundException] { return $null }
}
$script:GpaGetValue = {
    param([string]$Sid)
    $k = "Registry::HKEY_USERS\$Sid\$script:GpaKey"
    $item = Get-GpaKeyItem -Path $k
    if ($null -eq $item -or @($item.GetValueNames()) -notcontains $script:GpaValue) { return $null }
    return [int]$item.GetValue($script:GpaValue)
}
$script:GpaSetValue = {
    param([string]$Sid)
    $k = "Registry::HKEY_USERS\$Sid\$script:GpaKey"
    if ($null -eq (Get-GpaKeyItem -Path $k)) { New-Item -Path $k -Force -ErrorAction Stop | Out-Null }
    New-ItemProperty -LiteralPath $k -Name $script:GpaValue -PropertyType DWord -Value 1 -Force -ErrorAction Stop | Out-Null
}
$script:GpaRemoveValue = {
    param([string]$Sid)
    $k = "Registry::HKEY_USERS\$Sid\$script:GpaKey"
    $item = Get-GpaKeyItem -Path $k
    if ($null -ne $item -and @($item.GetValueNames()) -contains $script:GpaValue) {
        Remove-ItemProperty -LiteralPath $k -Name $script:GpaValue -ErrorAction Stop
    }
}
$script:GpaGetServices = {
    return @(Get-Service -Name 'GlobalSecureAccess*' -ErrorAction SilentlyContinue | ForEach-Object { [pscustomobject]@{ Name = $_.Name; Status = [string]$_.Status } })
}
$script:GpaRestartService = { param([string]$Name) Restart-Service -Name $Name -Force -ErrorAction Stop }
$script:GpaResolve = {
    param([string]$Name)
    Clear-DnsClientCache -ErrorAction SilentlyContinue
    return @([System.Net.Dns]::GetHostAddresses($Name) | ForEach-Object { $_.ToString() })
}
function Get-GpaMode {
    param([string]$Action, [string]$Mode, [string]$User, [string]$PinVersion = '1.0.0')
    if ([string]::IsNullOrWhiteSpace($PinVersion)) { return 'none' }
    if (@('Install', 'Update', 'Repair', 'Reinstall', 'Uninstall') -cnotcontains $Action) {
        throw 'Action must be Install, Update, Repair, Reinstall, or Uninstall.'
    }
    if ($Action -eq 'Uninstall' -or $Mode -eq '') { return 'Report' }
    if (@('Report', 'Disable', 'Enable') -cnotcontains $Mode) { throw 'Mode must be Report, Disable or Enable.' }
    if ($Mode -ne 'Report' -and $User -notmatch '^[^@\s]+@[^@\s]+\.[^@\s]+$') { throw 'User must be a UPN.' }
    return $Mode
}
function Test-GpaSynthetic {
    param([string]$Ip)
    return ([string]$Ip -match '^6\.6\.\d{1,3}\.\d{1,3}$')
}
function Get-GpaReport {
    param([string]$DnsName)
    $r = [ordered]@{
        users    = @(& $script:GpaGetHives | ForEach-Object {
                $state = try { ((& $script:GpaGetValue -Sid $_.Sid) -eq 1) } catch { 'unreadable' }
                [ordered]@{ upn = $_.Upn; sid = $_.Sid; privateAccessDisabled = $state }
            })
        services = @(& $script:GpaGetServices)
    }
    if ($DnsName) {
        $ips = @()
        try { $ips = @(& $script:GpaResolve -Name $DnsName) } catch { $r.dnsError = 'lookup failed' }
        $r.dns = [ordered]@{ name = $DnsName; addresses = $ips; privateAccessIntercepts = [bool](@($ips | Where-Object { Test-GpaSynthetic -Ip $_ }).Count) }
    }
    return $r
}
function Format-GpaOutput {
    param($Record)
    return ($Record | ConvertTo-Json -Depth 6 -Compress)
}
function Invoke-GpaRun {
    param([string]$Mode, [string]$User, [string]$DnsName)
    $record = [ordered]@{ mode = $Mode; timestamp = [datetime]::UtcNow.ToString('o'); changed = @(); errors = @() }
    $code = 0
    if ($Mode -in @('Disable', 'Enable')) {
        $hive = @(& $script:GpaGetHives | Where-Object { $_.Upn -and $_.Upn -ieq $User })
        if ($hive.Count -ne 1) {
            $record.errors += "user $User has no loaded hive (not signed in?)"; $code = 1
        } else {
            try {
                if ($Mode -eq 'Disable') { & $script:GpaSetValue -Sid $hive[0].Sid } else { & $script:GpaRemoveValue -Sid $hive[0].Sid }
                $record.changed += "$Mode $User"
                foreach ($s in @(& $script:GpaGetServices | Where-Object { $_.Status -eq 'Running' })) {
                    try { & $script:GpaRestartService -Name $s.Name; $record.changed += "restart $($s.Name)" }
                    catch { $record.errors += "restart failed: $($s.Name)"; $code = 1 }
                }
                $after = & $script:GpaGetValue -Sid $hive[0].Sid
                $ok = if ($Mode -eq 'Disable') { $after -eq 1 } else { $null -eq $after }
                if (-not $ok) { $record.errors += 'read-back differs'; $code = 1 }
            } catch { $record.errors += 'write failed'; $code = 1 }
        }
    }
    $record.report = Get-GpaReport -DnsName $DnsName
    return [pscustomobject]@{ record = $record; exitCode = $code }
}
if ($env:RELIAN_DEPLOY_TEST -ne '1') {
    try { $gpaMode = Get-GpaMode -Action $Action -Mode $Mode -User $User -PinVersion $PinVersion }
    catch { [Console]::Error.WriteLine($_.Exception.Message); exit 1 }
    if ($gpaMode -eq 'none') { Write-Output 'Nothing to change. Nothing was installed.'; exit 0 }
    $run = Invoke-GpaRun -Mode $gpaMode -User $User -DnsName $DnsName
    Write-Output (Format-GpaOutput -Record $run.record)
    exit $run.exitCode
}
