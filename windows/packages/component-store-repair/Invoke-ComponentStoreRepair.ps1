[CmdletBinding()]
param(
    [string]$DeploymentType = '',
    [string]$Action = '',
    [string]$PinVersion = '',
    [string]$Mode = '',
    [string]$BackupDate = '',
    [string]$MsuPath = '',
    [string]$WimPath = '',
    [switch]$Worker
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$script:CsrTaskName = 'Relian ComponentStore'
$script:CsrRoot = Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'Relian\ComponentStore'
$script:CsrWorkRoot = Join-Path $script:CsrRoot 'src'
$script:CsrBackupDays = 7
$script:CsrSkipCab = '(?i)^(SSU-|WSUSSCAN|DesktopDeployment|onepackage)'
$script:CsrNow = { Get-Date }
$script:CsrDirExists = { param($p) [IO.Directory]::Exists($p) }
$script:CsrFileExists = { param($p) [IO.File]::Exists($p) }
$script:CsrListMsu = { param($d) @(Get-ChildItem -LiteralPath $d -Filter '*.msu' -File | Sort-Object -Property Name | ForEach-Object { $_.FullName }) }
$script:CsrListFiles = { param($d) @(Get-ChildItem -LiteralPath $d -File -ErrorAction SilentlyContinue | Sort-Object -Property Name | ForEach-Object { $_.FullName }) }
$script:CsrFreeBytes = { param($p) ([IO.DriveInfo]::new([IO.Path]::GetPathRoot($p))).AvailableFreeSpace }
$script:CsrFileBytes = { param($p) ([IO.FileInfo]::new($p)).Length }
$script:CsrOs = {
    $cv = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    [ordered]@{ build = [int]$cv.CurrentBuild; ubr = [int]$cv.UBR; edition = [string]$cv.EditionID; installationType = [string]$cv.InstallationType }
}
$script:CsrWimImages = { param($p)
    foreach ($i in @(Get-WindowsImage -ImagePath $p)) {
        $d = Get-WindowsImage -ImagePath $p -Index $i.ImageIndex
        [pscustomobject]@{ Index = [int]$d.ImageIndex; Version = [string]$d.Version; EditionId = [string]$d.EditionId; InstallationType = [string]$d.InstallationType }
    }
}
$script:CsrHealth = { param($Op)
    $p = @{ Online = $true; $Op = $true }
    try { [string](Repair-WindowsImage @p).ImageHealthState } catch { 'failed ' + (Format-CsrHex $_.Exception.HResult) }
}
$script:CsrNative = { param($File, [string[]]$Arguments)
    $out = @(& (Join-Path $env:SystemRoot "System32\$File") @Arguments 2>&1 | ForEach-Object { ([string]$_ -replace '[\x00-\x1F]', '').Trim() } | Where-Object { $_ })
    [pscustomobject]@{ ExitCode = [int]$LASTEXITCODE; Tail = @($out | Select-Object -Last 3 | ForEach-Object { if ($_.Length -gt 160) { $_.Substring(0, 160) } else { $_ } }) }
}
$script:CsrBusy = {
    $p = @(Get-Process -Name 'dism', 'sfc' -ErrorAction SilentlyContinue)
    if ($p.Count) { return "$($p[0].Name).exe is running" }
    $t = Get-ScheduledTask -TaskName $script:CsrTaskName -ErrorAction SilentlyContinue
    if ($t -and [string]$t.State -eq 'Running') { return "task '$script:CsrTaskName' is running" }
    return $null
}
$script:CsrSaveState = { param($State)
    $file = Join-Path $script:CsrRoot 'state.json'
    [IO.File]::WriteAllText("$file.tmp", ($State | ConvertTo-Json -Depth 6 -Compress), [Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath "$file.tmp" -Destination $file -Force
}
$script:CsrMakeDir = { param($d) [void][IO.Directory]::CreateDirectory($d) }
$script:CsrRemoveWork = { if ([IO.Directory]::Exists($script:CsrWorkRoot)) { Remove-Item -LiteralPath $script:CsrWorkRoot -Recurse -Force -ErrorAction SilentlyContinue } }
$script:CsrStartTask = { param($ArgumentLine)
    $parent = Split-Path -Parent $script:CsrRoot
    foreach ($d in @($parent, $script:CsrRoot)) {
        if (-not [IO.Directory]::Exists($d)) { [void][IO.Directory]::CreateDirectory($d) }
        $item = Get-Item -LiteralPath $d -Force
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'state folder is a reparse point' }
        $owner = (Get-Acl -LiteralPath $d).GetOwner([Security.Principal.SecurityIdentifier]).Value
        if (@('S-1-5-18', 'S-1-5-32-544') -notcontains $owner) { throw 'state folder has an untrusted owner' }
    }
    $rules = @((Get-Acl -LiteralPath $parent).GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) |
            ForEach-Object { [pscustomobject]@{ Sid = $_.IdentityReference.Value; Rights = $_.FileSystemRights; Type = [string]$_.AccessControlType } })
    $why = Test-CsrParentRules -Rules $rules
    if ($why) { throw $why }
    $acl = [Security.AccessControl.DirectorySecurity]::new()
    $acl.SetSecurityDescriptorSddlForm('O:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)')
    Set-Acl -LiteralPath $script:CsrRoot -AclObject $acl
    $why = Clear-CsrStateFolder -Path $script:CsrRoot
    if ($why) { throw $why }
    $bytes = [IO.File]::ReadAllBytes($PSCommandPath)
    $fs = [IO.File]::Open((Join-Path $script:CsrRoot 'worker.ps1'), [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try { $fs.Write($bytes, 0, $bytes.Length) } finally { $fs.Dispose() }
    $exe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $a = New-ScheduledTaskAction -Execute $exe -Argument $ArgumentLine
    $p = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $s = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew
    $null = Register-ScheduledTask -TaskName $script:CsrTaskName -Action $a -Principal $p -Settings $s -Force
    Start-ScheduledTask -TaskName $script:CsrTaskName
}
function Get-CsrLeaf { param([string]$Path) ($Path -split '\\')[-1] }
function Get-CsrStem { param([string]$Path) (Get-CsrLeaf $Path) -replace '\.[^.]*\z', '' }
function Clear-CsrStateFolder {
    param([string]$Path)
    foreach ($item in @(Get-ChildItem -LiteralPath $Path -Force -Attributes ReparsePoint -ErrorAction Stop)) { return "state folder holds a link: $($item.Name)" }
    if (Test-Path -LiteralPath (Join-Path $Path 'src')) { return 'state folder holds a leftover src work folder; check and delete it first' }
    foreach ($name in 'worker.ps1', 'state.json.tmp') {
        $f = Join-Path $Path $name
        if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force }
    }
    return $null
}
function Test-CsrParentRules {
    param($Rules)
    $trusted = @('S-1-5-18', 'S-1-5-32-544', 'S-1-3-0', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
    $danger = [Security.AccessControl.FileSystemRights]'DeleteSubdirectoriesAndFiles, Delete, ChangePermissions, TakeOwnership'
    foreach ($r in @($Rules)) {
        if ([string]$r.Type -eq 'Allow' -and $trusted -notcontains [string]$r.Sid -and ([int]$r.Rights -band [int]$danger)) { return "parent folder lets $($r.Sid) delete or re-permission its children" }
    }
    return $null
}
function Format-CsrHex { param($Value) '0x' + ([uint32]([long]$Value -band 0xFFFFFFFFL)).ToString('x8') }
function ConvertTo-CsrPath {
    param([string]$Path)
    $p = $Path.TrimEnd('\')
    if ($p -notmatch '\A[A-Za-z]:\\[^"]*\z') { return $null }
    return $p
}
function Test-CsrRequest {
    param([string]$Mode, [string]$BackupDate, [string]$MsuPath, [string]$WimPath)
    if (@('Scan', 'Repair', 'InstallMsu') -cnotcontains $Mode) { return 'Mode must be Scan, Repair or InstallMsu' }
    if ($Mode -eq 'Repair') {
        $d = [datetime]::MinValue
        if (-not [datetime]::TryParseExact($BackupDate, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture, 'None', [ref]$d)) { return 'Repair needs BackupDate (yyyy-MM-dd) of a verified recent backup' }
        $today = (& $script:CsrNow).Date
        if ($d -gt $today -or $d -lt $today.AddDays(-$script:CsrBackupDays)) { return "Repair needs a backup from the last $script:CsrBackupDays days (BackupDate)" }
    }
    if ($MsuPath) {
        $p = ConvertTo-CsrPath $MsuPath
        if (-not $p -or -not (& $script:CsrDirExists $p)) { return 'MsuPath is not an existing absolute folder' }
        if ($Mode -eq 'InstallMsu' -and -not @(& $script:CsrListMsu $p).Count) { return 'MsuPath holds no .msu file' }
    } elseif ($Mode -eq 'InstallMsu') { return 'InstallMsu needs MsuPath' }
    if ($WimPath) {
        $p = ConvertTo-CsrPath $WimPath
        if (-not $p -or $p -notmatch '(?i)\.(wim|esd)\z' -or -not (& $script:CsrFileExists $p)) { return 'WimPath is not an existing .wim or .esd file' }
    }
    return $null
}
function Get-CsrTaskArguments {
    param([string]$Mode, [string]$BackupDate, [string]$MsuPath, [string]$WimPath)
    $line = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + (Join-Path $script:CsrRoot 'worker.ps1') + '" -Worker -Mode ' + $Mode
    if ($Mode -eq 'Repair') { $line += ' -BackupDate ' + $BackupDate }
    if ($MsuPath) { $line += ' -MsuPath "' + (ConvertTo-CsrPath $MsuPath) + '"' }
    if ($WimPath) { $line += ' -WimPath "' + (ConvertTo-CsrPath $WimPath) + '"' }
    return $line
}
function Invoke-CsrMain {
    param([string]$Action, [string]$PinVersion, [string]$Mode, [string]$BackupDate, [string]$MsuPath, [string]$WimPath)
    if (-not $PinVersion) { return @{ ExitCode = 0; Result = [ordered]@{ status = 'noPin' } } }
    if ($Action -eq 'Uninstall') { return @{ ExitCode = 0; Result = [ordered]@{ status = 'nothing to uninstall' } } }
    $why = Test-CsrRequest -Mode $Mode -BackupDate $BackupDate -MsuPath $MsuPath -WimPath $WimPath
    if ($why) { return @{ ExitCode = 1; Result = [ordered]@{ status = 'refused'; reason = $why } } }
    $busy = & $script:CsrBusy
    if ($busy) { return @{ ExitCode = 1; Result = [ordered]@{ status = 'busy'; reason = $busy } } }
    & $script:CsrStartTask (Get-CsrTaskArguments -Mode $Mode -BackupDate $BackupDate -MsuPath $MsuPath -WimPath $WimPath)
    return @{ ExitCode = 0; Result = [ordered]@{ status = 'started'; mode = $Mode; task = $script:CsrTaskName; started = (& $script:CsrNow).ToString('s') } }
}
function Get-CsrSources {
    param([string]$MsuPath, [string]$WimPath, $Os, $Notes)
    $sources = [Collections.Generic.List[string]]::new()
    if ($MsuPath) {
        foreach ($msu in @(& $script:CsrListMsu (ConvertTo-CsrPath $MsuPath))) {
            $need = 4 * [long](& $script:CsrFileBytes $msu) + 2GB
            if ([long](& $script:CsrFreeBytes $script:CsrWorkRoot) -lt $need) { $Notes.Add("not expanded, too little free space: $(Get-CsrLeaf $msu)"); continue }
            $dest = $script:CsrWorkRoot + '\' + (Get-CsrStem $msu)
            & $script:CsrMakeDir $dest
            $x = & $script:CsrNative 'expand.exe' @('-F:*', $msu, $dest)
            if ($x.ExitCode -ne 0) { $Notes.Add("expand failed $($x.ExitCode): $(Get-CsrLeaf $msu)"); continue }
            $files = @(& $script:CsrListFiles $dest)
            foreach ($f in @($files | Where-Object { $_ -match '(?i)\.wim\z' })) { $sources.Add('WIM:' + $f + ':1') }
            foreach ($cab in @($files | Where-Object { $_ -match '(?i)\.cab\z' -and (Get-CsrLeaf $_) -notmatch $script:CsrSkipCab })) {
                $sub = $dest + '\' + (Get-CsrStem $cab)
                & $script:CsrMakeDir $sub
                $x = & $script:CsrNative 'expand.exe' @('-F:*', $cab, $sub)
                if ($x.ExitCode -eq 0) { $sources.Add($sub) } else { $Notes.Add("expand failed $($x.ExitCode): $(Get-CsrLeaf $cab)") }
            }
        }
    }
    if ($WimPath) {
        $wim = ConvertTo-CsrPath $WimPath
        $match = @(@(& $script:CsrWimImages $wim) | Where-Object {
                $_.Version -like "10.0.$($Os.build).*" -and $_.EditionId -eq $Os.edition -and (-not $Os.installationType -or $_.InstallationType -eq $Os.installationType) })
        $kind = if ($wim -match '(?i)\.esd\z') { 'ESD:' } else { 'WIM:' }
        if ($match.Count) { $sources.Add($kind + $wim + ':' + $match[0].Index) }
        else { $Notes.Add("no image in WimPath matches build $($Os.build) $($Os.edition) $($Os.installationType)") }
    }
    return $sources.ToArray()
}
function Invoke-CsrWorker {
    param([string]$Mode, [string]$BackupDate, [string]$MsuPath, [string]$WimPath)
    $os = & $script:CsrOs
    $notes = [Collections.Generic.List[string]]::new()
    $state = [ordered]@{ schemaVersion = 1; mode = $Mode; status = 'running'; started = (& $script:CsrNow).ToString('s'); updated = $null
        build = "$($os.build).$($os.ubr)"; backupDate = $BackupDate; health = $null; restartNeeded = $false; steps = @(); notes = $notes }
    $save = { $state.updated = (& $script:CsrNow).ToString('s'); & $script:CsrSaveState $state }
    $step = { param($Name, $Run, [string]$Source)
        $state.steps += , ([ordered]@{ name = $Name; source = $Source; exit = [int]$Run.ExitCode; hex = (Format-CsrHex $Run.ExitCode); ended = (& $script:CsrNow).ToString('s'); tail = @($Run.Tail) })
        & $save
        [int]$Run.ExitCode }
    $why = Test-CsrRequest -Mode $Mode -BackupDate $BackupDate -MsuPath $MsuPath -WimPath $WimPath
    if ($why) { $state.status = 'refused'; $notes.Add($why); & $save; return $state }
    & $save
    try {
        if ($Mode -eq 'Scan') {
            $state.health = & $script:CsrHealth 'ScanHealth'
            $state.status = if ($state.health -like 'failed*') { 'failed' } else { 'done' }
        } elseif ($Mode -eq 'Repair') {
            $restore = @('/Online', '/Cleanup-Image', '/RestoreHealth', '/NoRestart')
            $rc = & $step 'RestoreHealth' (& $script:CsrNative 'dism.exe' $restore)
            if ($rc -ne 0 -and $rc -ne 3010) {
                foreach ($src in @(Get-CsrSources -MsuPath $MsuPath -WimPath $WimPath -Os $os -Notes $notes)) {
                    $rc = & $step 'RestoreHealth' (& $script:CsrNative 'dism.exe' ($restore + @("/Source:$src", '/LimitAccess'))) $src
                    if ($rc -eq 0 -or $rc -eq 3010) { break }
                }
            }
            if ($rc -eq 3010) { $state.restartNeeded = $true }
            if ($rc -eq 0 -or $rc -eq 3010) {
                $sfc = & $step 'sfc' (& $script:CsrNative 'sfc.exe' @('/scannow'))
                if ($sfc -ne 0) { $notes.Add('sfc exit ' + $sfc + ': see the [SR] rows in CBS.log') }
                $state.health = & $script:CsrHealth 'CheckHealth'
                $state.status = if ($state.health -eq 'Healthy') { 'done' } else { 'failed' }
            } else { $state.status = 'failed' }
        } else {
            $dir = ConvertTo-CsrPath $MsuPath
            $targets = if ($os.build -ge 26100) { @($dir) } else { @(& $script:CsrListMsu $dir) }
            $state.status = 'done'
            foreach ($t in $targets) {
                $run = if ($os.build -ge 22000) { & $script:CsrNative 'dism.exe' @('/Online', '/Add-Package', "/PackagePath:$t", '/NoRestart') }
                       else { & $script:CsrNative 'wusa.exe' @($t, '/quiet', '/norestart') }
                $rc = & $step 'Add-Package' $run $t
                if ($rc -eq 3010) { $state.restartNeeded = $true }
                if ($rc -ne 0 -and $rc -ne 3010 -and $rc -ne 2359302) { $state.status = 'failed'; break }
            }
        }
    } catch {
        $state.status = 'failed'
        $notes.Add('error: ' + $_.Exception.Message)
    } finally {
        & $script:CsrRemoveWork
    }
    & $save
    return $state
}
if ($env:RELIAN_DEPLOY_TEST -eq '1' -and $MyInvocation.InvocationName -eq '.') { return }
if ($Worker) {
    $s = Invoke-CsrWorker -Mode $Mode -BackupDate $BackupDate -MsuPath $MsuPath -WimPath $WimPath
    exit $(if ($s.status -eq 'done') { 0 } else { 1 })
}
try {
    $r = Invoke-CsrMain -Action $Action -PinVersion $PinVersion -Mode $Mode -BackupDate $BackupDate -MsuPath $MsuPath -WimPath $WimPath
} catch {
    $r = @{ ExitCode = 1; Result = [ordered]@{ status = 'failed'; reason = ([string]$_.Exception.Message) } }
}
[Console]::Out.WriteLine(($r.Result | ConvertTo-Json -Depth 4 -Compress))
exit $r.ExitCode
