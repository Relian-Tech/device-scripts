[CmdletBinding()]
param([switch]$ReportOnly)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$script:NaNamePattern = '(?i)\A(Advanced Monitoring Agent\b.*|Take Control Agent\b.*|N-able Take Control\b.*|BeAnywhere Support Express\b.*)\z'
$script:NaPartPattern = '(?i)\A(Request Handler Agent|File Cache Service Agent|Patch Management Service Controller)\z'
$script:NaPublisherPattern = '(?i)\A(Remote Monitoring Services|SolarWinds MSP|N-able Technologies|LogicNow( Ltd)?|BeAnywhere)\z'
$script:NaSignerPattern = '(?i)\A(SolarWinds MSP\b.*|N-able\b.*|LogicNow\b.*|Remote Monitoring Services\b.*)\z'
$script:NaBootstrapPattern = '(?i)\AC:\\ProgramData\\\{[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}\}\\Agent\.exe\z'
$script:NaVendorRoots = @('SolarWinds MSP', 'N-able Technologies')
$script:NaFolderPattern = '(?i)\A(Advanced Monitoring Agent[^\\]*|BeAnywhere Support Express|Take Control Agent|MspPlatform|GetSupportService[^\\]*|(SolarWinds MSP|N-able Technologies)\\(Ecosystem Agent|PME|Cache Service|RpcServer|Take Control Agent))\z'
$script:NaServicePattern = '(?i)\A(Advanced Monitoring Agent.*|BASupportExpress.*|GetSupportService.*)\z'
$script:NaProtectedPattern = '(?i)ninja|sentinel|global secure access|wireguard|wazuh'
$script:NaUninstallRoots = @(
    'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
    'SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'
)
function Test-NaProtected { param([AllowEmptyString()][string]$Text) return $Text -match $script:NaProtectedPattern }
function Open-NaHklm {
    [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Registry64)
}
$script:NaReadUninstall = {
    $hklm = Open-NaHklm
    foreach ($root in $script:NaUninstallRoots) {
        $parent = $hklm.OpenSubKey($root)
        if (-not $parent) { continue }
        try {
            foreach ($sub in $parent.GetSubKeyNames()) {
                $key = $parent.OpenSubKey($sub)
                if (-not $key) { continue }
                try {
                    [pscustomobject]@{
                        Key = "$root\$sub"; Id = $sub
                        Name = [string]$key.GetValue('DisplayName'); Publisher = [string]$key.GetValue('Publisher')
                        Uninstall = [string]$key.GetValue('UninstallString'); InstallLocation = [string]$key.GetValue('InstallLocation')
                        Msi = ([string]$key.GetValue('WindowsInstaller') -eq '1')
                    }
                } finally { $key.Dispose() }
            }
        } finally { $parent.Dispose() }
    }
}
$script:NaBackupDir = Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'Relian\NableUninstallKeyBackup'
$script:NaProductsRoot = 'SOFTWARE\Classes\Installer\Products'
$script:NaUserDataRoot = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Installer\UserData\S-1-5-18\Products'
$script:NaReadKeyValues = {
    param($Path)
    $key = (Open-NaHklm).OpenSubKey($Path)
    if (-not $key) { throw 'key not found' }
    try {
        if ($key.SubKeyCount) { throw 'key has subkeys' }
        foreach ($name in $key.GetValueNames()) {
            $data = $key.GetValue($name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            if ($data -is [byte[]]) { $data = [Convert]::ToBase64String($data) }
            @{ name = $name; kind = [string]$key.GetValueKind($name); data = $data }
        }
    } finally { $key.Dispose() }
}
$script:NaProtectDir = {
    param($Path)
    $acl = New-Object Security.AccessControl.DirectorySecurity
    $acl.SetSecurityDescriptorSddlForm('D:P(A;OICI;FA;;;SY)')
    Set-Acl -LiteralPath $Path -AclObject $acl
}
$script:NaReadLocalPackage = {
    param($Packed)
    $key = (Open-NaHklm).OpenSubKey("$script:NaUserDataRoot\$Packed\InstallProperties")
    if (-not $key) { return $null }
    try { return [string]$key.GetValue('LocalPackage') } finally { $key.Dispose() }
}
$script:NaHasProduct = {
    param($Packed)
    $key = (Open-NaHklm).OpenSubKey("$script:NaProductsRoot\$Packed")
    if ($key) { $key.Dispose(); return $true }
    return $false
}
$script:NaDeleteProduct = { param($Packed) (Open-NaHklm).DeleteSubKeyTree("$script:NaProductsRoot\$Packed", $false) }
$script:NaDeleteKey = { param($Path) (Open-NaHklm).DeleteSubKeyTree($Path, $false) }
$script:NaReadServices = {
    foreach ($s in @(Get-CimInstance -ClassName Win32_Service -ErrorAction Stop)) {
        [pscustomobject]@{ Name = [string]$s.Name; DisplayName = [string]$s.DisplayName; Path = [string]$s.PathName; ProcessId = [int]$s.ProcessId }
    }
}
$script:NaReadDependents = {
    param($Name)
    @((Get-Service -Name $Name -ErrorAction Stop).DependentServices | ForEach-Object { $_.Name })
}
$script:NaRemoveService = {
    param($Service)
    if (-not (Test-NaStopAllowed @(Get-NaAllDependents $Service.Name) @(& $script:NaReadServices))) {
        throw "a service outside the agent depends on $($Service.Name)"
    }
    Stop-Service -Name $Service.Name -Force -ErrorAction SilentlyContinue
    $killId = Get-NaServiceKillId $Service.Name @(& $script:NaReadServices)
    if ($killId -gt 0) { Stop-Process -Id $killId -Force -ErrorAction SilentlyContinue }
    $null = & sc.exe delete $Service.Name
}
$script:NaFolderParents = {
    @(${env:ProgramFiles(x86)}, $env:ProgramW6432, $env:ProgramFiles, $env:ProgramData) | Where-Object { $_ } | Sort-Object -Unique
}
$script:NaListFolders = {
    param($Parent)
    $base = $Parent.TrimEnd('\')
    foreach ($dir in @($base) + @($script:NaVendorRoots | ForEach-Object { "$base\$_" })) {
        $item = Get-Item -LiteralPath $dir -Force -ErrorAction SilentlyContinue
        if (-not $item -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { continue }
        Get-ChildItem -LiteralPath $dir -Directory -Force -ErrorAction Stop |
            Where-Object { $_.FullName.Substring($base.Length + 1) -match $script:NaFolderPattern -and -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) } |
            ForEach-Object { $_.FullName }
    }
}
$script:NaReadProcesses = {
    foreach ($p in @(Get-Process -ErrorAction SilentlyContinue)) {
        $path = try { [string]$p.Path } catch { '' }
        [pscustomobject]@{ Id = $p.Id; Path = $path }
    }
}
$script:NaRemoveFolder = {
    param($Path)
    foreach ($id in @(Get-NaFolderKillIds $Path @(& $script:NaReadProcesses) @(& $script:NaReadServices))) {
        Stop-Process -Id $id -Force -ErrorAction SilentlyContinue
    }
    Remove-NaTree $Path
}
$script:NaRun = {
    param($File, [string[]]$Arguments)
    $p = Start-Process -FilePath $File -ArgumentList $Arguments -PassThru -WindowStyle Hidden
    if (-not $p.WaitForExit(600000)) { try { $p.Kill() } catch { }; return -1 }
    return $p.ExitCode
}
$script:NaSettle = { Start-Sleep -Seconds 10 }
$script:NaMsiLogDir = Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'Relian\NableMsiLogs'
$script:NaPrepareLogDir = {
    param($Dir)
    if (-not (Test-Path -LiteralPath $Dir)) { $null = New-Item -ItemType Directory -Path $Dir -Force; & $script:NaProtectDir $Dir; return }
    if (-not (& $script:NaDirTrusted $Dir)) { throw 'msi log folder not trusted' }
}
$script:NaReadLogTail = { param($Path) @(Get-Content -LiteralPath $Path -Tail 20) }
$script:NaDeleteFile = { param($Path) Remove-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue }
$script:NaGetSignature = {
    param($Path)
    $s = Get-AuthenticodeSignature -LiteralPath $Path
    [pscustomobject]@{ Status = [string]$s.Status; Subject = $(if ($s.SignerCertificate) { [string]$s.SignerCertificate.Subject } else { '' }) }
}
$script:NaPathTrusted = {
    param($Path)
    try {
        $acl = Get-Acl -LiteralPath $Path
        if ($script:NaTrustedSids -notcontains [string]$acl.GetOwner([Security.Principal.SecurityIdentifier]).Value) { return $false }
        $rules = @($acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) | ForEach-Object {
            [pscustomobject]@{ Identity = [string]$_.IdentityReference.Value; Allow = ($_.AccessControlType -eq 'Allow'); Rights = [int]$_.FileSystemRights } })
        return (Test-NaAclClosed $rules)
    } catch { return $false }
}
$script:NaDirTrusted = {
    param($Dir)
    try {
        $items = @(Get-Item -LiteralPath $Dir -Force) + @(Get-ChildItem -LiteralPath $Dir -Recurse -Force -ErrorAction Stop)
        foreach ($item in $items) {
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { return $false }
            if (-not (& $script:NaPathTrusted $item.FullName)) { return $false }
        }
        return $true
    } catch { return $false }
}
$script:NaFileExists = { param($Path) Test-Path -LiteralPath $Path -PathType Leaf }
$script:NaPathExists = { param($Path) try { Test-Path -LiteralPath $Path } catch { $true } }
function Test-NaAppEntry {
    param($Entry)
    if (-not $Entry.Name -or (Test-NaProtected "$($Entry.Name) $($Entry.Publisher) $($Entry.Uninstall)")) { return $false }
    return ($Entry.Name -match $script:NaNamePattern) -or ($Entry.Name -match $script:NaPartPattern -and $Entry.Publisher -match $script:NaPublisherPattern)
}
function Test-NaInAgentFolder {
    param([AllowEmptyString()][string]$Path)
    foreach ($parent in & $script:NaFolderParents) {
        $prefix = $parent.TrimEnd('\') + '\'
        if (-not $Path.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { continue }
        $parts = $Path.Substring($prefix.Length).Split('\')
        if ($parts.Count -ge 2 -and $parts[0] -match $script:NaFolderPattern) { return $true }
        if ($parts.Count -ge 3 -and "$($parts[0])\$($parts[1])" -match $script:NaFolderPattern) { return $true }
    }
    return $false
}
function Get-NaAllDependents {
    param([string]$Name)
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $queue = [Collections.Generic.Queue[string]]::new()
    $queue.Enqueue($Name)
    while ($queue.Count) {
        foreach ($dep in @(& $script:NaReadDependents $queue.Dequeue())) {
            if ($dep -and $dep -ne $Name -and $seen.Add($dep)) { $queue.Enqueue($dep) }
        }
    }
    return @($seen)
}
function Remove-NaTree {
    param([string]$Path)
    foreach ($item in ([IO.DirectoryInfo]::new($Path)).GetFileSystemInfos()) {
        if ($item -is [IO.DirectoryInfo]) {
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { [IO.Directory]::Delete($item.FullName, $false) }
            else { Remove-NaTree $item.FullName }
        } else {
            $item.Attributes = [IO.FileAttributes]::Normal
            $item.Delete()
        }
    }
    [IO.Directory]::Delete($Path, $false)
}
function Test-NaStopAllowed {
    param($Dependents, $Services)
    foreach ($name in @($Dependents)) {
        $svc = @($Services | Where-Object { $_.Name -eq $name })
        if ($svc.Count -ne 1 -or -not (Test-NaServiceEntry $svc[0])) { return $false }
    }
    return $true
}
function Get-NaFolderKillIds {
    param([string]$Folder, $Processes, $Services)
    foreach ($p in @($Processes)) {
        if (-not $p.Path -or -not $p.Path.StartsWith($Folder + '\', [StringComparison]::OrdinalIgnoreCase)) { continue }
        if (@($Services | Where-Object { $_.ProcessId -eq $p.Id -and -not (Test-NaServiceEntry $_) }).Count) { continue }
        $p.Id
    }
}
function Test-NaFolderInUse {
    param([string]$Folder, $Services)
    foreach ($svc in @($Services)) {
        if ((Get-NaExecutable "$($svc.Path)").StartsWith($Folder + '\', [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}
function Get-NaServiceKillId {
    param([string]$Name, $Services)
    $live = @($Services | Where-Object { $_.Name -eq $Name })
    if ($live.Count -ne 1 -or $live[0].ProcessId -le 0) { return 0 }
    if (@($Services | Where-Object { $_.ProcessId -eq $live[0].ProcessId }).Count -ne 1) { return 0 }
    return $live[0].ProcessId
}
function Get-NaExecutable {
    param([AllowEmptyString()][string]$Command)
    ([regex]::Match($Command, '\A\s*(?:"(?<e>[^"]+)"|(?<e>.+?\.exe)(?=\s|\z)|(?<e>\S+))')).Groups['e'].Value
}
function Test-NaServiceEntry {
    param($Service)
    if (Test-NaProtected "$($Service.Name) $($Service.DisplayName) $($Service.Path)") { return $false }
    if ($Service.Name -match $script:NaServicePattern) { return $true }
    return Test-NaInAgentFolder (Get-NaExecutable "$($Service.Path)")
}
function Test-NaOrphanKey {
    param($Entry)
    if ($Entry.Msi -or $Entry.Uninstall -match '(?i)msiexec') { return $false }
    $exe = Get-NaExecutable "$($Entry.Uninstall)"
    return $exe -and (Test-NaInAgentFolder $exe) -and -not (& $script:NaFileExists $exe)
}
function ConvertTo-NaPackedGuid {
    param([string]$Guid)
    $m = [regex]::Match($Guid, '\A\{([0-9A-Fa-f]{8})-([0-9A-Fa-f]{4})-([0-9A-Fa-f]{4})-([0-9A-Fa-f]{4})-([0-9A-Fa-f]{12})\}\z')
    if (-not $m.Success) { throw "not a product code: $Guid" }
    $rev = { param($t) $a = $t.ToCharArray(); [Array]::Reverse($a); -join $a }
    $tail = ($m.Groups[4].Value + $m.Groups[5].Value) -replace '(.)(.)', '$2$1'
    return ((& $rev $m.Groups[1].Value) + (& $rev $m.Groups[2].Value) + (& $rev $m.Groups[3].Value) + $tail).ToUpperInvariant()
}
function Get-NaOrphanReason {
    param($Entry, $Attempted, $Services)
    if (Test-NaProtected "$($Entry.Name) $($Entry.Publisher) $($Entry.Uninstall)") { return $null }
    if (@($Services).Count) { return $null }
    if (Test-NaOrphanKey $Entry) { return 'uninstaller gone' }
    $isMsi = $Entry.Msi -and $Entry.Id -match '\A\{[0-9A-Fa-f-]{36}\}\z'
    if (-not $Entry.Uninstall -and -not $isMsi) { return 'no uninstaller' }
    if (-not (@($Attempted) -contains $Entry.Key)) { return $null }
    $prop = $Entry.PSObject.Properties['InstallLocation']
    $paths = @(if ($prop -and $prop.Value) { ([string]$prop.Value).TrimEnd('\') })
    $exe = Get-NaExecutable "$($Entry.Uninstall)"
    if ($exe -and $exe -notmatch '(?i)(\A|\\)msiexec(\.exe)?\z') { $paths += $exe }
    foreach ($path in $paths) { if (& $script:NaPathExists $path) { return $null } }
    if ($paths.Count) { return 'uninstall failed, files gone' }
    return $null
}
function Write-NaBackup {
    param([string]$KeyPath, $Values)
    $null = New-Item -ItemType Directory -Path $script:NaBackupDir -Force
    & $script:NaProtectDir $script:NaBackupDir
    $name = 'backup-{0}-{1}.json' -f [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssfffZ'), [Guid]::NewGuid().ToString('N').Substring(0, 8)
    $path = Join-Path $script:NaBackupDir $name
    $want = @($Values)
    $doc = [ordered]@{ schemaVersion = 1; createdUtc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'); key = "HKLM\$KeyPath"; values = $want }
    $bytes = (New-Object Text.UTF8Encoding($false)).GetBytes(($doc | ConvertTo-Json -Depth 5))
    $stream = [IO.File]::Open($path, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try { $stream.Write($bytes, 0, $bytes.Length); $stream.Flush() } finally { $stream.Dispose() }
    $back = (Get-Content -LiteralPath $path -Raw -Encoding UTF8) | ConvertFrom-Json
    $got = @($back.values)
    $flat = { param($v) "$($v.name)|$($v.kind)|$(@($v.data) -join [char]0)" }
    if ($back.key -ne $doc.key -or $got.Count -ne $want.Count) { throw 'backup read-back differs' }
    for ($i = 0; $i -lt $want.Count; $i++) { if ((& $flat $want[$i]) -ne (& $flat $got[$i])) { throw 'backup read-back differs' } }
    return $name
}
function Get-NaBootstrapFolders {
    param($Apps)
    foreach ($a in @($Apps)) { $d = Get-NaBootstrapperDir $a; if ($d -and (& $script:NaPathExists $d)) { $d } }
}
function Get-NaState {
    $apps = @(& $script:NaReadUninstall | Where-Object { Test-NaAppEntry $_ })
    [pscustomobject]@{
        Apps = $apps
        Services = @(& $script:NaReadServices | Where-Object { Test-NaServiceEntry $_ })
        Folders = @(@(foreach ($parent in & $script:NaFolderParents) { & $script:NaListFolders $parent }) + @(Get-NaBootstrapFolders $apps) |
                Where-Object { $_ -and -not (Test-NaProtected $_) } | Sort-Object -Unique)
    }
}
function Test-NaClean { param($State) return ($State.Apps.Count + $State.Services.Count + $State.Folders.Count) -eq 0 }
$script:NaTrustedSids = @('S-1-5-18', 'S-1-5-32-544', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464', 'S-1-3-0')
function Test-NaAclClosed {
    param($Rules)
    $risky = 0x2 -bor 0x4 -bor 0x40 -bor 0x10000 -bor 0x40000 -bor 0x80000
    foreach ($r in @($Rules)) {
        if ($r.Allow -and $script:NaTrustedSids -notcontains $r.Identity -and ($r.Rights -band $risky)) { return $false }
    }
    return $true
}
function Get-NaBootstrapperDir {
    param($Entry)
    if (Test-NaProtected "$($Entry.Name) $($Entry.Publisher) $($Entry.Uninstall)") { return $null }
    if ($Entry.Name -notmatch $script:NaNamePattern -and $Entry.Id -notmatch $script:NaNamePattern) { return $null }
    $exe = Get-NaExecutable "$($Entry.Uninstall)"
    if ($exe -notmatch $script:NaBootstrapPattern) { return $null }
    return $exe.Substring(0, $exe.LastIndexOf([char]92))
}
function Get-NaBootstrapperCommand {
    param($Entry)
    $dir = Get-NaBootstrapperDir $Entry
    if (-not $dir) { return $null }
    $exe = "$dir\Agent.exe"
    $refuse = { param($Why) [pscustomobject]@{ File = $null; Arguments = @(); Log = $null; Refused = $Why } }
    if ($Entry.Msi) { return & $refuse 'MSI entry' }
    $rest = ("$($Entry.Uninstall)".Trim() -replace '\A"[^"]+"', '' -replace '\A\S+?\.exe(?=\s|\z)', '').Trim()
    $argv = @(if ($rest) { $rest -split '\s+' })
    foreach ($a in $argv) { if ($a -notmatch '\A[A-Za-z]+=(TRUE|FALSE)\z') { return & $refuse 'unexpected arguments' } }
    if (-not (& $script:NaFileExists $exe)) { return & $refuse 'file missing' }
    if (-not (& $script:NaDirTrusted $dir)) { return & $refuse 'folder not trusted' }
    $sig = & $script:NaGetSignature $exe
    if ("$($sig.Status)" -ne 'Valid') { return & $refuse 'signature not valid' }
    $cn = [regex]::Match("$($sig.Subject)", '(?:\A|,\s*)CN=(?:"(?<c>[^"]+)"|(?<c>[^,]+))').Groups['c'].Value.Trim()
    if (-not $cn -or (Test-NaProtected $sig.Subject) -or $cn -notmatch $script:NaSignerPattern) { return & $refuse 'publisher not N-able' }
    return [pscustomobject]@{ File = $exe; Arguments = $argv; Log = $null; Refused = $null }
}
function Get-NaMsiLogPath { "$($script:NaMsiLogDir.TrimEnd('\'))\nable-msi-$([DateTime]::UtcNow.ToString('yyyyMMddTHHmmssfffZ')).log" }
function Get-NaRedactedLine {
    param([AllowEmptyString()][string]$Line)
    $t = $Line -replace '(?i)([A-Z]:\\Users\\)[^\\]+', '${1}USER' -replace '[\w.+-]+@[\w-]+(\.[\w-]+)+', 'EMAIL' -replace '(?i)\bS-1-\d+(-\d+)+', 'SID'
    return $t.Substring(0, [Math]::Min($t.Length, 300))
}
function Get-NaUninstallCommand {
    param($Entry)
    if ($Entry.Id -match '\A\{[0-9A-Fa-f-]{36}\}\z' -and ($Entry.Msi -or $Entry.Uninstall -match '(?i)msiexec')) {
        $logPath = Get-NaMsiLogPath
        return [pscustomobject]@{ File = 'msiexec.exe'; Arguments = @('/x', $Entry.Id, '/qn', '/norestart', '/l*v', $logPath); Log = $logPath }
    }
    $m = [regex]::Match("$($Entry.Uninstall)", '\A\s*(?:"(?<e>[^"]+)"|(?<e>.+?\.exe)(?=\s|\z))')
    if ($m.Success -and $m.Groups['e'].Value -match '(?i)\\unins\d{3}\.exe\z') {
        return [pscustomobject]@{ File = $m.Groups['e'].Value; Arguments = @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART'); Log = $null }
    }
    return $null
}
function Invoke-NableRemovalJob {
    param([switch]$ReportOnly)
    $log = [Collections.Generic.List[string]]::new()
    $state = [pscustomobject]@{ Apps = @(); Services = @(); Folders = @() }
    $status = 'failed'; $exitCode = 2; $problem = ''
    $kept = @(); $backups = @(); $msiTail = @()
    try {
        $state = Get-NaState
        if (Test-NaClean $state) {
            $status = 'compliant'; $exitCode = 0
        } elseif ($ReportOnly) {
            $status = 'drift'; $exitCode = 1
        } else {
            $attempted = [Collections.Generic.List[string]]::new()
            $kept = [Collections.Generic.List[string]]::new()
            $backups = [Collections.Generic.List[string]]::new()
            $msiTail = [Collections.Generic.List[string]]::new()
            foreach ($entry in $state.Apps) {
                $cmd = Get-NaUninstallCommand $entry
                if (-not $cmd) {
                    $cmd = Get-NaBootstrapperCommand $entry
                    if ($cmd -and $cmd.Refused) { $log.Add("bootstrapper uninstall refused: $($entry.Name) ($($cmd.Refused))"); continue }
                }
                if (-not $cmd) { $log.Add("no uninstaller: $($entry.Name)"); continue }
                if ($cmd.File -ne 'msiexec.exe' -and -not (& $script:NaFileExists $cmd.File)) { $log.Add("uninstaller missing: $($entry.Name)"); continue }
                if ($cmd.Log) { & $script:NaPrepareLogDir ($cmd.Log.Substring(0, $cmd.Log.LastIndexOf([char]92))) }
                $code = & $script:NaRun $cmd.File $cmd.Arguments
                $attempted.Add($entry.Key)
                $log.Add("uninstall $($entry.Name) exit $code")
                if (-not $cmd.Log) { continue }
                if (@(0, 1605, 3010) -contains $code) { & $script:NaDeleteFile $cmd.Log; continue }
                $log.Add("msi log kept: $($cmd.Log)")
                $msiTail.Add("-- $($entry.Id)")
                try { foreach ($l in @(& $script:NaReadLogTail $cmd.Log | Select-Object -Last 20)) { $msiTail.Add((Get-NaRedactedLine "$l")) } }
                catch { $msiTail.Add('msi log unreadable') }
            }
            if ($state.Apps.Count) { & $script:NaSettle }
            $left = Get-NaState
            $named = @($left.Apps | ForEach-Object { Get-NaBootstrapperDir $_ })
            $folders = @(@($left.Folders) + @(Get-NaBootstrapFolders $state.Apps) | Where-Object { $named -notcontains $_ } | Sort-Object -Unique)
            foreach ($svc in $left.Services) {
                try { & $script:NaRemoveService $svc; $log.Add("service deleted: $($svc.Name)") } catch { $log.Add("service kept: $($svc.Name)") }
            }
            $stillInstalled = @(& $script:NaReadServices)
            foreach ($dir in $folders) {
                if (Test-NaFolderInUse $dir $stillInstalled) { $log.Add("folder kept: $dir"); continue }
                try { & $script:NaRemoveFolder $dir; $log.Add("folder removed: $dir") } catch { $log.Add("folder failed: $dir") }
            }
            $svcNow = @(& $script:NaReadServices | Where-Object { Test-NaServiceEntry $_ })
            foreach ($entry in $left.Apps) {
                $why = Get-NaOrphanReason $entry $attempted $svcNow
                if (-not $why) {
                    $log.Add("uninstall key kept: $($entry.Name)")
                    if ($entry.Msi -and $entry.Id -match '\A\{[0-9A-Fa-f-]{36}\}\z') {
                        try {
                            $packed = ConvertTo-NaPackedGuid $entry.Id
                            $pkg = & $script:NaReadLocalPackage $packed
                            if ((& $script:NaHasProduct $packed) -and $pkg -and (& $script:NaFileExists $pkg)) { $kept.Add("MSI $($entry.Id) still registered: cached package on disk") }
                        } catch { }
                    }
                    continue
                }
                try {
                    $backups.Add((Write-NaBackup $entry.Key @(& $script:NaReadKeyValues $entry.Key)))
                    & $script:NaDeleteKey $entry.Key
                    $log.Add("uninstall key removed: $($entry.Name) ($why)")
                } catch { $log.Add("uninstall key kept: $($entry.Name) (backup or delete failed)"); continue }
                if ($entry.Msi -and $entry.Id -match '\A\{[0-9A-Fa-f-]{36}\}\z') {
                    try {
                        $packed = ConvertTo-NaPackedGuid $entry.Id
                        if (& $script:NaHasProduct $packed) {
                            $pkg = & $script:NaReadLocalPackage $packed
                            if ($null -eq $pkg) { $kept.Add("Installer Products $packed kept: no InstallProperties, package unknown") }
                            elseif ($pkg -and (& $script:NaFileExists $pkg)) { $kept.Add("Installer Products $packed kept: cached package on disk") }
                            else { & $script:NaDeleteProduct $packed; $log.Add("installer product removed: $packed") }
                        }
                    } catch { $kept.Add("Installer Products for $($entry.Id) kept: $($_.Exception.Message)") }
                }
            }
            $after = Get-NaState
            if (Test-NaClean $after) {
                $status = 'removed'; $exitCode = 0
            } else {
                $state = $after
                $problem = 'still present after removal'
            }
        }
    } catch {
        $problem = $_.Exception.Message
    }
    [pscustomobject]@{
        ExitCode = $exitCode; Status = $status; ReportOnly = [bool]$ReportOnly
        Apps = @($state.Apps | ForEach-Object { $_.Name }); Services = @($state.Services | ForEach-Object { $_.Name })
        Folders = @($state.Folders); Log = @($log); Left = @($kept); Backups = @($backups); MsiLogTail = @($msiTail); Error = $problem
    }
}
function Get-NaSafeText {
    param([AllowEmptyString()][string]$Text, [int]$Limit)
    $safe = $Text -replace '[^A-Za-z0-9 ._:()-]', '_'
    return $safe.Substring(0, [Math]::Min($safe.Length, $Limit))
}
function ConvertTo-NableJobLine {
    param([Parameter(Mandatory)]$Result)
    $cut = { param($Items, $Count, $Limit) @($Items | Select-Object -First $Count | ForEach-Object { Get-NaSafeText $_ $Limit }) }
    [ordered]@{
        job = 'nable-agent-removal'; status = $Result.Status; reportOnly = $Result.ReportOnly
        apps = @(& $cut $Result.Apps 10 64); services = @(& $cut $Result.Services 10 64); folders = @(& $cut $Result.Folders 10 100)
        log = @(& $cut $Result.Log 30 100); left = @(& $cut $Result.Left 10 100); backups = @(& $cut $Result.Backups 10 64); msiLogTail = @(& $cut $Result.MsiLogTail 42 300); error = Get-NaSafeText $Result.Error 200
    } | ConvertTo-Json -Compress
}
if ($env:RELIAN_DEPLOY_TEST -eq '1' -and $MyInvocation.InvocationName -eq '.') {
    return
}
$jobResult = Invoke-NableRemovalJob -ReportOnly:$ReportOnly
Write-Output (ConvertTo-NableJobLine $jobResult)
exit $jobResult.ExitCode
