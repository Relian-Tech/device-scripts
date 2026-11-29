[CmdletBinding()]
param(
    [string]$DeploymentType,
    [string]$Action,
    [string]$PinVersion,
    [string]$Mode = '',
    [string]$Gpo = '',
    [string]$Key = '',
    [string]$ValueName = '',
    [string]$Type = '',
    [string]$Value = ''
)
$ProgressPreference = 'SilentlyContinue'
$script:GrvBackupRoot = [IO.Path]::Combine([string]$env:ProgramData, 'Relian\gpo-backups')
$script:GrvGuidPattern = '\A[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}\z'
$script:GrvKeyPattern = '\AHK(?:LM|CU)\\Software\\(?:Policies|Microsoft\\Windows\\CurrentVersion\\Policies)(?:\\[A-Za-z0-9 ._-]+)+\z'
$script:GrvValueNamePattern = '\A[A-Za-z0-9][A-Za-z0-9 ._-]{0,127}\z'
function Protect-GrvBackupDir {
    param([string]$Path)
    $acl = New-Object System.Security.AccessControl.DirectorySecurity
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($sid in @('S-1-5-18', 'S-1-5-32-544')) {
        $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule((New-Object System.Security.Principal.SecurityIdentifier $sid), 'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow')))
    }
    Set-Acl -LiteralPath $Path -AclObject $acl -ErrorAction Stop
}
function Read-GrvValue {
    param([guid]$Id, [string]$Key, [string]$ValueName)
    try { $v = Get-GPRegistryValue -Guid $Id -Key $Key -ValueName $ValueName -ErrorAction Stop } catch [System.ArgumentException] { return $null }
    if ($null -eq $v) { return $null }
    if ($v.PSObject.Properties['PolicyState'] -and [string]$v.PolicyState -eq 'Delete') { return 'Delete' }
    return "$($v.Type)=$($v.Value)"
}
function Save-GrvBackup {
    param([guid]$Id, [string]$Mode, [string]$ValueName)
    [void](New-Item -ItemType Directory -Path $script:GrvBackupRoot -Force)
    Protect-GrvBackupDir $script:GrvBackupRoot
    $dir = Join-Path $script:GrvBackupRoot ('{' + $Id.ToString().ToUpper() + '}')
    [void](New-Item -ItemType Directory -Path $dir -Force)
    Protect-GrvBackupDir $dir
    $b = Backup-GPO -Guid $Id -Path $dir -Comment "relian-gpo-registry-value $Mode $ValueName" -ErrorAction Stop
    $backupId = ''
    if ($b -and $b.PSObject.Properties['Id']) { $backupId = [string]$b.Id }
    if (-not $backupId) { throw 'Backup-GPO returned no backup id. Nothing was changed.' }
    return @{ Id = $backupId; Path = $dir }
}
function Limit-GrvText { param($Text) if ($null -ne $Text -and ([string]$Text).Length -gt 1100) { return ([string]$Text).Substring(0, 1100) + '...' } return $Text }
function ConvertTo-GrvJson { param($Report) return (ConvertTo-Json -InputObject $Report -Depth 3 -Compress) }
function Invoke-GpoRegistryValue {
    param([string]$Action, [string]$Mode, [string]$Gpo, [string]$Key, [string]$ValueName, [string]$Type, [string]$Value)
    if (-not $Mode) { $Mode = 'Plan' }
    if (-not $Type) { $Type = 'DWord' }
    if ($Action -eq 'Uninstall') { $Mode = 'Plan' }
    $r = [ordered]@{ job = 'gpo-registry-value'; utc = [DateTime]::UtcNow.ToString('o'); mode = $Mode; gpo = (Limit-GrvText $Gpo); gpoId = $null; gpoName = $null
        key = (Limit-GrvText $Key); valueName = (Limit-GrvText $ValueName); current = $null; desired = $null; differs = $null; after = $null
        backupId = $null; backupPath = $null; status = $null; error = $null }
    $refuse = { param([string]$Message) $r.status = 'refused'; $r.error = "$Message Nothing was changed."; return @{ report = $r; exitCode = 1 } }
    $canon = @(@('Plan', 'Apply', 'Rollback') | Where-Object { $_ -eq $Mode })
    if (-not $canon.Count) { return (& $refuse 'Mode must be Plan, Apply or Rollback.') }
    $Mode = $canon[0]; $r.mode = $Mode
    $canonType = @(@('DWord', 'String') | Where-Object { $_ -eq $Type })
    if (-not $canonType.Count) { return (& $refuse 'Type must be DWord or String.') }
    $Type = $canonType[0]
    if ($Gpo -notmatch '\A[^\x00-\x1F]{1,255}\z') { return (& $refuse 'Gpo must name an existing GPO by GUID or display name.') }
    if ($Key.Length -gt 512 -or $Key -notmatch $script:GrvKeyPattern) { return (& $refuse 'Key must be an HKLM or HKCU policy key: HKLM\Software\Policies\... or ...\Software\Microsoft\Windows\CurrentVersion\Policies\...') }
    if ($ValueName -notmatch $script:GrvValueNamePattern) { return (& $refuse 'ValueName is invalid.') }
    $typed = $null
    if ($Value -ne '' -or $Mode -eq 'Apply') {
        if ($Type -eq 'DWord') {
            if ($Value -notmatch '\A\d{1,10}\z' -or [long]$Value -gt [int]::MaxValue) { return (& $refuse 'Value must be a DWord from 0 to 2147483647.') }
            $typed = [int]$Value
        } else {
            if ($Value -notmatch '\A[^\x00-\x1F\x7F]{1,1024}\z') { return (& $refuse 'Value must be 1 to 1024 characters without control characters.') }
            $typed = [string]$Value
        }
        $r.desired = Limit-GrvText "$Type=$typed"
    }
    $desired = $null; if ($null -ne $typed) { $desired = "$Type=$typed" }
    try {
        Import-Module GroupPolicy -ErrorAction Stop
        $g = $null
        try {
            if ($Gpo -match $script:GrvGuidPattern) { $g = Get-GPO -Guid ([guid]$Gpo) -ErrorAction Stop }
            else { $g = Get-GPO -Name $Gpo -ErrorAction Stop }
        } catch [System.ArgumentException] { $g = $null }
        if (-not $g) { return (& $refuse 'Gpo is not an existing GPO in this domain.') }
        $id = [guid]$g.Id
        $r.gpoId = $id.ToString(); $r.gpoName = [string]$g.DisplayName
        $before = Read-GrvValue -Id $id -Key $Key -ValueName $ValueName
        $r.current = Limit-GrvText $before
        if ($Mode -eq 'Plan') {
            if ($desired) { $r.differs = ($before -cne $desired) }
            $r.status = 'planned'
            return @{ report = $r; exitCode = 0 }
        }
        if (($Mode -eq 'Apply' -and $before -ceq $desired) -or ($Mode -eq 'Rollback' -and $null -eq $before)) {
            $r.after = $r.current; $r.status = 'noChange'
            return @{ report = $r; exitCode = 0 }
        }
        $backup = Save-GrvBackup -Id $id -Mode $Mode -ValueName $ValueName
        $r.backupId = $backup.Id; $r.backupPath = $backup.Path
        if ($Mode -eq 'Apply') {
            Set-GPRegistryValue -Guid $id -Key $Key -ValueName $ValueName -Type $Type -Value $typed -ErrorAction Stop | Out-Null
        } else {
            Remove-GPRegistryValue -Guid $id -Key $Key -ValueName $ValueName -ErrorAction Stop | Out-Null
        }
        $after = Read-GrvValue -Id $id -Key $Key -ValueName $ValueName
        $r.after = Limit-GrvText $after
        if ($Mode -eq 'Apply' -and $after -ceq $desired) { $r.status = 'applied'; return @{ report = $r; exitCode = 0 } }
        if ($Mode -eq 'Rollback' -and $null -eq $after) { $r.status = 'removed'; return @{ report = $r; exitCode = 0 } }
        $r.status = 'failed'; $r.error = 'The value read back is not the intended one. Restore-GPO from backupId if needed.'
        return @{ report = $r; exitCode = 1 }
    } catch {
        $r.status = 'failed'; $r.error = Limit-GrvText $_.Exception.Message
        return @{ report = $r; exitCode = 1 }
    }
}
if ($env:RELIAN_DEPLOY_TEST -eq '1' -and $MyInvocation.InvocationName -eq '.') { return }
if (-not $PinVersion) { exit 0 }
if (@('Install', 'Update', 'Repair', 'Reinstall', 'Uninstall') -notcontains $Action) { [Console]::Error.WriteLine('Unsupported action.'); exit 1 }
$run = Invoke-GpoRegistryValue -Action $Action -Mode $Mode -Gpo $Gpo -Key $Key -ValueName $ValueName -Type $Type -Value $Value
Write-Output (ConvertTo-GrvJson $run.report)
exit $run.exitCode
