[CmdletBinding()]
param(
    [string]$DeploymentType,
    [string]$Action,
    [string]$PinVersion,
    [string]$Section = 'Discover',
    [string]$Folder = '',
    [string]$Pick = '0',
    [string]$Offset = '0',
    [string]$FolderHex, [string]$FolderHex2, [string]$FolderHex3, [string]$FolderHex4,
    [string]$FolderHex5, [string]$FolderHex6, [string]$FolderHex7, [string]$FolderHex8
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$script:FiVersion = '1.1.0'
$script:FiSections = @('Discover', 'Summary', 'Tree', 'Acl', 'Access', 'Open', 'TopLevel')
$script:FiClock = [Diagnostics.Stopwatch]::StartNew()
$script:FiBudgetSeconds = 85
$script:FiMaxBytes = 7200
$script:FiPageBytes = 6600
$script:FiMaxDepth = 4
$script:FiOutOfTime = $false
$script:FiFamilies = @(
    @{ name = 'access'; cluster = $true; ext = @('.mdb', '.accdb', '.mde', '.accde') }
    @{ name = 'sqlServer'; cluster = $true; ext = @('.mdf', '.ldf', '.ndf') }
    @{ name = 'sqlite'; cluster = $true; ext = @('.db', '.sqlite', '.sqlite3', '.db3') }
    @{ name = 'firebird'; cluster = $true; ext = @('.fdb', '.gdb') }
    @{ name = 'pervasive'; cluster = $true; ext = @('.btr', '.ddf') }
    @{ name = 'dbase'; cluster = $true; ext = @('.dbf', '.cdx', '.fpt', '.mdx', '.ntx') }
    @{ name = 'sage'; cluster = $true; ext = @('.sai', '.saj') }
    @{ name = 'quickbooks'; cluster = $true; ext = @('.qbw', '.qbb', '.qbm', '.qbx') }
    @{ name = 'caseware'; cluster = $true; ext = @('.ac', '.ac_') }
    @{ name = 'mailStore'; cluster = $true; ext = @('.pst', '.ost') }
    @{ name = 'lockOrLog'; cluster = $true; ext = @('.ldb', '.laccdb', '.tlg', '.nd', '.lck', '.lock', '.db-journal', '.db-wal', '.db-shm', '.sqlite-wal') }
    @{ name = 'officeOwner'; cluster = $false; pattern = '^~\$' }
    @{ name = 'shortcut'; cluster = $false; ext = @('.lnk', '.url') }
    @{ name = 'temp'; cluster = $false; ext = @('.tmp') }
)
$script:FiIgnoreNames = @('thumbs.db', 'ehthumbs.db', 'ehthumbs_vista.db')
$script:FiPervasiveData = '.dat'
$script:FiExcel = @('.xls', '.xlsx', '.xlsm', '.xlsb', '.xlt', '.xltx', '.xltm')
$script:FiResolveSid = { param($Id) ([Security.Principal.NTAccount]$Id).Translate([Security.Principal.SecurityIdentifier]).Value }
$script:FiAgeBuckets = @(@('lt30d', 30), @('lt90d', 90), @('lt1y', 365), @('lt3y', 1095), @('lt7y', 2555), @('ge7y', [double]::MaxValue))
$script:FiExtFamily = @{}
$script:FiNameFamily = @()
$script:FiClusterFamily = @{}
foreach ($f in $script:FiFamilies) {
    foreach ($x in @($f['ext'] | Where-Object { $_ })) { $script:FiExtFamily[$x] = $f.name }
    if ($f['pattern']) { $script:FiNameFamily += , @($f.name, $f['pattern']) }
    $script:FiClusterFamily[$f.name] = [bool]$f.cluster
}
function Protect-FiText {
    param([AllowEmptyString()][AllowNull()][string]$Text, [int]$Max = 120)
    if ($Text -match '(?i)password|cpassword|secret|token|credential') { return '[sensitive value omitted]' }
    $t = ([string]$Text -replace '[\x00-\x1F]', ' ').Trim()
    if ($t.Length -gt $Max) { return $t.Substring(0, $Max) + '[clipped]' }
    return $t
}
function Test-FiOverBudget {
    if ($script:FiClock.Elapsed.TotalSeconds -le $script:FiBudgetSeconds) { return $false }
    $script:FiOutOfTime = $true
    return $true
}
function Get-FiJsonBytes { param($Value) return [Text.Encoding]::UTF8.GetByteCount(($Value | ConvertTo-Json -Compress -Depth 8)) }
function Invoke-FiStep {
    param($Report, [string]$Name, [scriptblock]$Body)
    try { return (& $Body) }
    catch {
        $Report.status = 'partial'
        $Report.errors = @($Report.errors) + ($Name + ':' + $_.Exception.GetType().Name)
    }
}
function Get-FiFamily {
    param([string]$Name)
    $lower = $Name.ToLowerInvariant()
    if ($script:FiIgnoreNames -contains $lower) { return $null }
    $dot = $lower.LastIndexOf('.')
    if ($dot -ge 0) { $x = $lower.Substring($dot); if ($script:FiExtFamily.ContainsKey($x)) { return $script:FiExtFamily[$x] } }
    foreach ($p in $script:FiNameFamily) { if ($Name -match $p[1]) { return $p[0] } }
    return $null
}
function Get-FiRights {
    param($Rights)
    $n = [int64]$Rights
    $core = $n -band (-bnot [int64]1048576)
    foreach ($p in @(@('FullControl', 2032127), @('Modify', 1245631), @('ReadAndExecute', 1179817), @('Read', 1179785), @('Write', 278))) {
        if ($core -eq ([int64]$p[1] -band (-bnot [int64]1048576))) { return $p[0] }
    }
    $named = ''
    try { $named = [Enum]::ToObject([Security.AccessControl.FileSystemRights], [int]$n).ToString() } catch { }
    if ($named -notmatch '^[A-Za-z]') { return ('0x{0:X}' -f $n) }
    return ($named -replace ', ', '+')
}
function Format-FiAce {
    param($Rule)
    $flags = ''
    if ([int]$Rule.InheritanceFlags -ne 0) { $flags += 'I' + [int]$Rule.InheritanceFlags }
    if ([int]$Rule.PropagationFlags -ne 0) { $flags += 'P' + [int]$Rule.PropagationFlags }
    return (Protect-FiText ([string]$Rule.IdentityReference) -Max 60) + '|' + [string]$Rule.AccessControlType + '|' + (Get-FiRights $Rule.FileSystemRights) + '|' + $flags
}
function Test-FiInvalidName {
    param([string]$Name, [int]$Depth, [bool]$IsDir)
    if ($Name -match '^(?i)(CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9])(\..*)?$') { return 'reservedName' }
    if ($Name -ne $Name.Trim()) { return 'edgeSpace' }
    if ($Name.EndsWith('.')) { return 'trailingDot' }
    if ($Name.StartsWith('~$')) { return 'ownerFile' }
    if ($Name -match '(?i)_vti_') { return 'vti' }
    if ($Name -ieq '.lock' -or $Name -ieq 'desktop.ini') { return 'blockedName' }
    if ($IsDir -and $Depth -eq 1 -and $Name -ieq 'forms') { return 'formsAtRoot' }
    return $null
}
function Select-FiPage {
    param([object[]]$Items, [int]$Start, [int]$Budget)
    $rows = [Collections.Generic.List[object]]::new()
    $i = [Math]::Max(0, $Start)
    for (; $i -lt $Items.Count; $i++) {
        $size = (Get-FiJsonBytes $Items[$i]) + 1
        if ($size -gt $Budget -and $rows.Count) { break }
        $Budget -= $size
        $rows.Add($Items[$i])
    }
    $next = $null; if ($i -lt $Items.Count) { $next = $i }
    return @{ Rows = $rows.ToArray(); Next = $next }
}
function Find-FiLargestArray {
    param($Value, [string[]]$Keep)
    $best = $null
    if ($Value -is [Collections.IDictionary]) {
        foreach ($k in @($Value.Keys)) {
            if ($Keep -contains $k) { continue }
            $v = $Value[$k]
            if ($v -is [array] -and $v.Count -gt 0 -and (-not $best -or $v.Count -gt $best.Count)) { $best = @{ Owner = $Value; Key = $k; Count = $v.Count } }
            $inner = Find-FiLargestArray $v $Keep
            if ($inner -and (-not $best -or $inner.Count -gt $best.Count)) { $best = $inner }
        }
    } elseif ($Value -is [array]) {
        foreach ($v in $Value) { $inner = Find-FiLargestArray $v $Keep; if ($inner -and (-not $best -or $inner.Count -gt $best.Count)) { $best = $inner } }
    }
    return $best
}
function ConvertTo-FiLine {
    param($Report, [int]$MaxBytes = $script:FiMaxBytes, [string[]]$Keep = @('rows', 'acl'))
    $Report.elapsedSeconds = [Math]::Round($script:FiClock.Elapsed.TotalSeconds, 1)
    $json = $Report | ConvertTo-Json -Compress -Depth 8
    while ([Text.Encoding]::UTF8.GetByteCount($json) -gt $MaxBytes) {
        $big = Find-FiLargestArray $Report $Keep
        if (-not $big) { return ([ordered]@{ job = $Report.job; section = $Report.section; status = 'error'; error = 'result too large' } | ConvertTo-Json -Compress) }
        $big.Owner[$big.Key] = @($big.Owner[$big.Key] | Select-Object -First ([int][Math]::Floor($big.Count * 0.8)))
        $Report.truncated = $true
        $json = $Report | ConvertTo-Json -Compress -Depth 8
    }
    return $json
}
function Get-FiLongPrefix {
    param([string]$Path)
    if ([IO.Path]::DirectorySeparatorChar -ne '\') { return '' }
    try { if ([IO.DirectoryInfo]::new('\\?\' + $Path).Exists) { return '\\?\' } } catch { }
    return ''
}
function Initialize-FiWalkState {
    $w = @{
        files = 0; dirs = 0; bytes = [int64]0; denied = 0; reparse = 0; tooLong = 0; partial = $false; longPathMode = $false
        ext = @{}; fam = @{}; samples = @{}; largest = [Collections.Generic.List[object]]::new(); excel = @{ files = 0; bytes = [int64]0 }
        maxLocal = 0; maxRel = 0; over250 = 0; over400 = 0; relOver250 = 0; relOver400 = 0; longest = ''
        invalid = @{}; invalidSamples = [Collections.Generic.List[string]]::new()
        age = [ordered]@{}; folders = @{}; dirFiles = @{}; dirFam = @{}; dirDat = @{}; dirDatBytes = @{}; ddfDirs = @{}
    }
    foreach ($b in $script:FiAgeBuckets) { $w.age[$b[0]] = [ordered]@{ files = 0; bytes = [int64]0 } }
    return $w
}
function Merge-FiDirFamily {
    param($W, [string]$Dir, [string]$Family, [int]$Count = 1)
    if (-not $W.dirFam.ContainsKey($Dir)) { $W.dirFam[$Dir] = @{} }
    $W.dirFam[$Dir][$Family] = $Count + [int]$W.dirFam[$Dir][$Family]
}
function Invoke-FiWalk {
    param([string]$Root)
    $w = Initialize-FiWalkState
    $now = [DateTime]::UtcNow
    $sep = [IO.Path]::DirectorySeparatorChar
    $base = $Root.TrimEnd('\', '/')
    $startPath = $base; if ($base.EndsWith(':')) { $startPath = $base + '\' }
    $prefix = Get-FiLongPrefix $startPath
    $w.longPathMode = ($prefix -ne '')
    $baseLen = $prefix.Length + $base.Length
    $w.folders[''] = @{ f = 0; b = [int64]0; s = 0; n = [DateTime]::MinValue }
    $stack = [Collections.Generic.Stack[object]]::new()
    $stack.Push([IO.DirectoryInfo]::new($prefix + $startPath))
    $seen = 0
    while ($stack.Count) {
        if (Test-FiOverBudget) { $w.partial = $true; break }
        $dir = $stack.Pop()
        $entries = $null
        while ($true) {
            try {
                if ($null -eq $entries) { $entries = $dir.EnumerateFileSystemInfos().GetEnumerator() }
                if (-not $entries.MoveNext()) { break }
            } catch {
                $ex = $_.Exception; if ($ex.InnerException) { $ex = $ex.InnerException }
                if ($ex -is [IO.PathTooLongException]) { $w.tooLong++ } else { $w.denied++ }
                break
            }
            $e = $entries.Current
            if ((++$seen % 256) -eq 0 -and (Test-FiOverBudget)) { $w.partial = $true; break }
            $rel = $e.FullName.Substring($baseLen + 1)
            $local = $e.FullName.Length - $prefix.Length
            $segs = $rel.Split($sep)
            $depth = $segs.Length
            $isDir = [bool]($e.Attributes -band [IO.FileAttributes]::Directory)
            if ($local -gt $w.maxLocal) { $w.maxLocal = $local; $w.longest = $rel }
            if ($rel.Length -gt $w.maxRel) { $w.maxRel = $rel.Length }
            if ($local -gt 250) { $w.over250++ }; if ($local -gt 400) { $w.over400++ }
            if ($rel.Length -gt 250) { $w.relOver250++ }; if ($rel.Length -gt 400) { $w.relOver400++ }
            $bad = Test-FiInvalidName $e.Name $depth $isDir
            if ($bad) { $w.invalid[$bad] = 1 + [int]$w.invalid[$bad]; if ($w.invalidSamples.Count -lt 8) { $w.invalidSamples.Add($bad + ':' + (Protect-FiText $rel -Max 100)) } }
            $limit = [Math]::Min($depth, $script:FiMaxDepth + 1)
            if ($isDir) {
                $w.dirs++
                for ($d = 0; $d -lt $limit; $d++) { $k = ''; if ($d) { $k = $segs[0..($d - 1)] -join '\' }; $w.folders[$k].s++ }
                if ($e.Attributes -band [IO.FileAttributes]::ReparsePoint) { $w.reparse++; continue }
                if ($depth -le $script:FiMaxDepth) { $w.folders[($segs -join '\')] = @{ f = 0; b = [int64]0; s = 0; n = [DateTime]::MinValue } }
                $stack.Push($e)
                continue
            }
            $len = [int64]$e.Length
            $lw = $e.LastWriteTimeUtc
            $w.files++; $w.bytes += $len
            $x = $e.Extension.ToLowerInvariant(); if (-not $x) { $x = '(none)' }
            if (-not $w.ext.ContainsKey($x)) { $w.ext[$x] = @{ n = 0; b = [int64]0 } }
            $w.ext[$x].n++; $w.ext[$x].b += $len
            if ($script:FiExcel -contains $x -and -not $e.Name.StartsWith('~$')) { $w.excel.files++; $w.excel.bytes += $len }
            $parent = ''; if ($depth -gt 1) { $parent = $segs[0..($depth - 2)] -join '\' }
            $w.dirFiles[$parent] = 1 + [int]$w.dirFiles[$parent]
            if ($x -eq $script:FiPervasiveData) { $w.dirDat[$parent] = 1 + [int]$w.dirDat[$parent]; $w.dirDatBytes[$parent] = $len + [int64]$w.dirDatBytes[$parent] }
            if ($x -eq '.ddf') { $w.ddfDirs[$parent] = $true }
            $fam = Get-FiFamily $e.Name
            if ($fam) {
                if (-not $w.fam.ContainsKey($fam)) { $w.fam[$fam] = @{ n = 0; b = [int64]0 } }
                $w.fam[$fam].n++; $w.fam[$fam].b += $len
                if ($script:FiClusterFamily[$fam]) {
                    Merge-FiDirFamily $w $parent $fam
                    if (-not $w.samples.ContainsKey($fam)) { $w.samples[$fam] = [Collections.Generic.List[string]]::new() }
                    if ($w.samples[$fam].Count -lt 3) { $w.samples[$fam].Add((Protect-FiText $rel -Max 100) + '|' + $len + '|' + $lw.ToString('yyyy-MM-dd')) }
                }
            }
            $days = ($now - $lw).TotalDays
            foreach ($b in $script:FiAgeBuckets) { if ($days -lt $b[1]) { $w.age[$b[0]].files++; $w.age[$b[0]].bytes += $len; break } }
            if ($w.largest.Count -lt 10) { $w.largest.Add(@($len, $rel)) }
            else {
                $min = 0; for ($i = 1; $i -lt 10; $i++) { if ($w.largest[$i][0] -lt $w.largest[$min][0]) { $min = $i } }
                if ($len -gt $w.largest[$min][0]) { $w.largest[$min] = @($len, $rel) }
            }
            for ($d = 0; $d -lt $limit; $d++) {
                $k = ''; if ($d) { $k = $segs[0..($d - 1)] -join '\' }
                $f = $w.folders[$k]; $f.f++; $f.b += $len; if ($lw -gt $f.n) { $f.n = $lw }
            }
        }
    }
    foreach ($dir in @($w.dirDat.Keys)) {
        if (-not $w.ddfDirs.ContainsKey($dir)) { continue }
        $n = [int]$w.dirDat[$dir]
        if (-not $w.fam.ContainsKey('pervasive')) { $w.fam['pervasive'] = @{ n = 0; b = [int64]0 } }
        $w.fam['pervasive'].n += $n
        $w.fam['pervasive'].b += [int64]$w.dirDatBytes[$dir]
        Merge-FiDirFamily $w $dir 'pervasive' $n
    }
    return $w
}
function Measure-FiTree {
    param([string]$Path)
    $m = @{ files = 0; bytes = [int64]0; dirs = 0; newest = [DateTime]::MinValue; unreadable = 0; partial = $false }
    $prefix = Get-FiLongPrefix $Path
    $stack = [Collections.Generic.Stack[object]]::new()
    $stack.Push([IO.DirectoryInfo]::new($prefix + $Path))
    $seen = 0
    while ($stack.Count) {
        if (Test-FiOverBudget) { $m.partial = $true; break }
        $dir = $stack.Pop()
        $entries = $null
        while ($true) {
            try {
                if ($null -eq $entries) { $entries = $dir.EnumerateFileSystemInfos().GetEnumerator() }
                if (-not $entries.MoveNext()) { break }
            } catch { $m.unreadable++; break }
            $e = $entries.Current
            if ((++$seen % 256) -eq 0 -and (Test-FiOverBudget)) { $m.partial = $true; break }
            if ($e.Attributes -band [IO.FileAttributes]::Directory) {
                $m.dirs++
                if (-not ($e.Attributes -band [IO.FileAttributes]::ReparsePoint)) { $stack.Push($e) }
                continue
            }
            $m.files++; $m.bytes += [int64]$e.Length
            if ($e.LastWriteTimeUtc -gt $m.newest) { $m.newest = $e.LastWriteTimeUtc }
        }
    }
    return $m
}
function Get-FiChildFolders {
    param([string]$Path, [int]$Depth = 1, $Report)
    $out = [Collections.Generic.List[string]]::new()
    $level = @($Path)
    for ($d = 1; $d -le $Depth; $d++) {
        $next = @()
        foreach ($p in $level) {
            if (Test-FiOverBudget) { break }
            try {
                foreach ($c in [IO.DirectoryInfo]::new($p).EnumerateDirectories()) {
                    if (($out.Count % 256) -eq 255 -and (Test-FiOverBudget)) { break }
                    if (-not ($c.Attributes -band [IO.FileAttributes]::ReparsePoint)) { $out.Add($c.FullName); $next += $c.FullName }
                }
            }
            catch { if ($Report) { $Report['unreadable'] = 1 + [int]$Report['unreadable'] } }
        }
        $level = $next
    }
    return @($out | Sort-Object)
}
function Get-FiShareList { return @(Get-SmbShare | Where-Object { -not $_.Special -and $_.Path }) }
function ConvertTo-FiRootPath {
    param([string]$Path)
    if ([IO.Path]::DirectorySeparatorChar -eq '\') { $Path = $Path -replace '/', '\' }
    $t = $Path.TrimEnd('\')
    if ($t -match '^[A-Za-z]:$') { return $t + '\' }
    return $t
}
function Join-FiHexParts {
    param([string[]]$Parts)
    $joined = ''; $gap = $false
    foreach ($p in $Parts) {
        if (-not $p) { $gap = $true; continue }
        if ($gap) { throw [ArgumentException]::new('Bad argument.') }
        $joined += $p
    }
    return $joined
}
function ConvertFrom-FiFolderHex {
    param([string]$Hex)
    $bad = [ArgumentException]::new('Bad argument.')
    if ($Hex -cnotmatch '\A(?:[0-9A-Fa-f]{2}){1,256}\z') { throw $bad }
    $bytes = [byte[]]::new($Hex.Length / 2)
    for ($i = 0; $i -lt $bytes.Length; $i++) { $bytes[$i] = [Convert]::ToByte($Hex.Substring($i * 2, 2), 16) }
    try { $text = [Text.UTF8Encoding]::new($false, $true).GetString($bytes) } catch { throw $bad }
    $rest = $text; $rooted = $true
    if ($text -match '\A[A-Za-z]:[\\/]') { $rest = $text.Substring(3) }
    elseif ([IO.Path]::DirectorySeparatorChar -eq '/' -and $text.StartsWith('/')) { $rest = $text.Substring(1) }
    else { $rooted = $false }
    $rest = $rest.TrimEnd('\', '/')
    if ($rest -match '[\x00-\x1F<>:"|?*]') { throw $bad }
    if ($rest) { foreach ($s in $rest -split '[\\/]') { if ($s -eq '' -or $s -match '\A\.+\z') { throw $bad } } }
    elseif (-not $rooted) { throw $bad }
    return $text
}
function Get-FiCandidates {
    param([string]$Name)
    $seen = [Collections.Generic.List[string]]::new()
    if ($Name -match '\A[A-Za-z]:[\\/]' -or ([IO.Path]::DirectorySeparatorChar -eq '/' -and $Name.StartsWith('/'))) {
        if ([IO.Directory]::Exists($Name)) { $seen.Add((ConvertTo-FiRootPath $Name)) }
        return @($seen)
    }
    $add = { param($p) if ($p -and [IO.Directory]::Exists($p)) { $t = ConvertTo-FiRootPath $p; if (-not @($seen | Where-Object { $_ -ieq $t }).Count) { $seen.Add($t) } } }
    $shares = @(); try { $shares = Get-FiShareList } catch { }
    foreach ($s in $shares) { if ($s.Name -ieq $Name) { & $add $s.Path } }
    foreach ($s in $shares) { & $add ([IO.Path]::Combine([string]$s.Path, $Name)) }
    $volumes = @(); try { $volumes = @(Get-CimInstance -ClassName Win32_LogicalDisk -Filter 'DriveType=3' -OperationTimeoutSec 10) } catch { }
    foreach ($v in $volumes) {
        if (Test-FiOverBudget) { break }
        $root = [string]$v.DeviceID + '\'
        & $add ([IO.Path]::Combine($root, $Name))
        foreach ($d in @(Get-FiChildFolders $root 1)) { & $add ([IO.Path]::Combine($d, $Name)) }
    }
    return @($seen)
}
function Resolve-FiRoot {
    param([string]$Name, [int]$Index, $Report)
    $c = @(Get-FiCandidates $Name)
    $Report.candidates = @($c | ForEach-Object { Protect-FiText $_ -Max 160 })
    if ($c.Count -eq 0) { $Report.rootStatus = 'notFound'; return $null }
    if ($Index -ge $c.Count) { $Report.rootStatus = 'badPick'; return $null }
    $Report.rootStatus = 'found'
    $Report.root = Protect-FiText $c[$Index] -Max 160
    return $c[$Index]
}
function Get-FiContainingShares {
    param([string]$Root)
    $r = ($Root -replace '/', '\').TrimEnd('\') + '\'
    return @(Get-FiShareList | Where-Object { $r.StartsWith((([string]$_.Path) -replace '/', '\').TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase) })
}
function Get-FiShareAccess {
    param([string]$Name)
    return @(Get-SmbShareAccess -Name $Name | ForEach-Object { (Protect-FiText ([string]$_.AccountName) -Max 60) + '|' + [string]$_.AccessControlType + '|' + [string]$_.AccessRight })
}
function Get-FiDiscoverSection {
    param($Report)
    Invoke-FiStep $Report 'shares' {
        $shares = @(Get-SmbShare)
        $Report.shares = @($shares | ForEach-Object { [ordered]@{ name = (Protect-FiText $_.Name -Max 60); path = (Protect-FiText $_.Path -Max 160); special = [bool]$_.Special; caching = [string]$_.CachingMode; abe = [string]$_.FolderEnumerationMode } })
        $Report.shareAccess = [ordered]@{}
        $Report.shareChildren = [ordered]@{}
        foreach ($s in @($shares | Where-Object { -not $_.Special })) {
            if (Test-FiOverBudget) { break }
            $key = Protect-FiText $s.Name -Max 60
            try { $Report.shareAccess[$key] = @(Get-FiShareAccess $s.Name) } catch { $Report.shareAccess[$key] = 'unavailable' }
            if ($s.Path) { $Report.shareChildren[$key] = @(Get-FiChildFolders $s.Path 1 | Select-Object -First 30 | ForEach-Object { Protect-FiText (Split-Path -Leaf $_) -Max 60 }) }
        }
    }
    $policies = Invoke-FiStep $Report 'domain' {
        Import-Module ActiveDirectory
        '\\' + $env:COMPUTERNAME + '\SYSVOL\' + [string](Get-ADDomain).DNSRoot + '\Policies'
    }
    if ($policies) {
        Invoke-FiStep $Report 'driveMaps' { Get-FiDriveMaps $policies $Report }
        Invoke-FiStep $Report 'logonScripts' { $Report.logonScriptLines = @(Get-FiLogonScriptLines @(('\\' + $env:COMPUTERNAME + '\NETLOGON')) $policies) }
    }
    Invoke-FiStep $Report 'homeDrives' {
        $Report.homeDrives = @(Get-ADUser -Filter 'homeDrive -like "*"' -Properties homeDrive, homeDirectory | Group-Object { [string]$_.homeDrive + '|' + $(if ($_.homeDirectory) { $h = ([string]$_.homeDirectory).TrimEnd('\'); $h.Substring(0, [Math]::Max(0, $h.LastIndexOf('\'))) } else { '' }) } | ForEach-Object { (Protect-FiText $_.Name -Max 120) + '|' + $_.Count })
        $Report.scriptPaths = @(Get-ADUser -Filter 'scriptPath -like "*"' -Properties scriptPath | Group-Object { [string]$_.scriptPath } | ForEach-Object { (Protect-FiText $_.Name -Max 80) + '|' + $_.Count })
    }
}
function Get-FiDriveMaps {
    param([string]$Policies, $Report)
    $maps = @(); $cpw = 0
    foreach ($g in @(Get-FiChildFolders $Policies 1)) {
        if (Test-FiOverBudget) { break }
        foreach ($side in @('User', 'Machine')) {
            $file = [IO.Path]::Combine($g, $side, 'Preferences', 'Drives', 'Drives.xml')
            if (-not [IO.File]::Exists($file)) { continue }
            $id = Split-Path -Leaf $g
            $name = $id; try { $name = (Get-GPO -Guid $id.Trim('{', '}')).DisplayName } catch { }
            $x = [xml][IO.File]::ReadAllText($file)
            foreach ($d in @($x.SelectNodes("//*[local-name()='Drive']"))) {
                $p = $d.SelectSingleNode("*[local-name()='Properties']")
                if (-not $p) { continue }
                if ($p.GetAttribute('cpassword')) { $cpw++ }
                $groups = @($d.SelectNodes(".//*[local-name()='FilterGroup']") | ForEach-Object { (Protect-FiText $_.GetAttribute('name') -Max 60) + $(if ($_.GetAttribute('not') -eq '1') { '(not)' } else { '' }) })
                $maps += [ordered]@{ gpo = (Protect-FiText $name -Max 60); side = $side; letter = (Protect-FiText $p.GetAttribute('letter') -Max 4); path = (Protect-FiText $p.GetAttribute('path') -Max 120); action = (Protect-FiText $p.GetAttribute('action') -Max 2); label = (Protect-FiText $p.GetAttribute('label') -Max 40); disabled = ($d.GetAttribute('disabled') -eq '1'); targetGroups = $groups; otherFilters = @($d.SelectNodes(".//*[local-name()='Filters']/*[local-name()!='FilterGroup']")).Count }
            }
        }
    }
    $Report.driveMaps = $maps
    $Report.driveMapCpasswords = $cpw
}
function ConvertTo-FiMapLine {
    param([string]$Line)
    if ($Line -notmatch '(?i)net\s+use|MapNetworkDrive|New-(PSDrive|SmbMapping)|\bsubst\s') { return $null }
    $kind = 'netUse'
    if ($Line -match '(?i)MapNetworkDrive') { $kind = 'wsh' } elseif ($Line -match '(?i)New-(PSDrive|SmbMapping)') { $kind = 'powershell' } elseif ($Line -match '(?i)\bsubst\s') { $kind = 'subst' }
    $letter = ''; if ($Line -match '(?<![A-Za-z0-9\\])([A-Za-z]:)(?![\\/A-Za-z0-9])') { $letter = $Matches[1].ToUpperInvariant() }
    $target = ''
    if ($Line -match '"(\\\\[^"]+)"') { $target = $Matches[1] }
    elseif ($Line -match '(\\\\[^\s"'',;)]+)') { $target = $Matches[1] }
    elseif ($kind -eq 'subst' -and $Line -match '(?<![A-Za-z0-9])([A-Za-z]:\\[^\s"'',;)]*)') { $target = $Matches[1] }
    return $kind + '|' + $letter + '|' + (Protect-FiText $target -Max 120)
}
function Get-FiLogonScriptLines {
    param([string[]]$Roots, [string]$Policies)
    $dirs = @($Roots) + @(Get-FiChildFolders $Policies 1 | ForEach-Object { [IO.Path]::Combine($_, 'User', 'Scripts') })
    $lines = @()
    foreach ($r in $dirs) {
        if (Test-FiOverBudget) { break }
        if (-not [IO.Directory]::Exists($r)) { continue }
        $files = @(Get-ChildItem -LiteralPath $r -Recurse -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.Extension -match '^\.(bat|cmd|vbs|ps1|kix)$' -and $_.Length -lt 262144 } | Select-Object -First 60)
        foreach ($f in $files) {
            try { $text = [IO.File]::ReadAllLines($f.FullName) } catch { continue }
            foreach ($l in $text) { $m = ConvertTo-FiMapLine $l; if ($m) { $lines += (Protect-FiText $f.Name -Max 40) + '|' + $m } }
        }
    }
    return $lines
}
function Merge-FiWalkStatus {
    param($W, $Report)
    if ($W.partial) { $Report.status = 'partial' }
    if ($W.denied + $W.tooLong -gt 0) { $Report.status = 'partial'; $Report.errors = @($Report.errors) + ('walk:unreadableFolders=' + ($W.denied + $W.tooLong)) }
}
function Get-FiSummarySection {
    param([string]$Root, $Report)
    $w = Invoke-FiWalk $Root
    Merge-FiWalkStatus $w $Report
    $Report.totals = [ordered]@{ files = $w.files; folders = $w.dirs; bytes = $w.bytes; denied = $w.denied; tooLong = $w.tooLong; longPathMode = $w.longPathMode; reparsePoints = $w.reparse }
    $Report.excel = $w.excel
    $Report.families = [ordered]@{}
    foreach ($k in @($w.fam.Keys | Sort-Object)) { $Report.families[$k] = [string]$w.fam[$k].n + '|' + $w.fam[$k].b }
    $Report.dbClusters = @(Get-FiDbClusters $w 10)
    $Report.familySamples = [ordered]@{}
    foreach ($k in @($w.samples.Keys | Sort-Object)) { $Report.familySamples[$k] = @($w.samples[$k]) }
    $Report.extensions = @($w.ext.GetEnumerator() | Sort-Object { $_.Value.n } -Descending | Select-Object -First 40 | ForEach-Object { $_.Key + '|' + $_.Value.n + '|' + $_.Value.b })
    $Report.largest = @($w.largest | Sort-Object { $_[0] } -Descending | ForEach-Object { (Protect-FiText $_[1] -Max 100) + '|' + $_[0] })
    $Report.paths = [ordered]@{ maxLocal = $w.maxLocal; maxRelative = $w.maxRel; localOver250 = $w.over250; localOver400 = $w.over400; relativeOver250 = $w.relOver250; relativeOver400 = $w.relOver400; longest = (Protect-FiText $w.longest -Max 160) }
    $Report.invalidNames = $w.invalid
    $Report.invalidSamples = @($w.invalidSamples)
    $Report.age = $w.age
    $Report.formats = [ordered]@{ families = 'files|bytes'; dbClusters = 'folder|dbFiles|filesInFolder|families'; familySamples = 'path|bytes|lastWrite'; extensions = 'ext|files|bytes'; largest = 'path|bytes' }
}
function Get-FiDbClusters {
    param($W, [int]$Top)
    if (-not $W.dirFam.Count) { return @() }
    $rows = foreach ($dir in @($W.dirFam.Keys)) {
        $fams = $W.dirFam[$dir]
        $n = 0; foreach ($v in $fams.Values) { $n += $v }
        [pscustomobject]@{ n = $n; dir = $dir; text = (Protect-FiText $dir -Max 100) + '|' + $n + '|' + [int]$W.dirFiles[$dir] + '|' + ((@($fams.Keys) | Sort-Object) -join '+') }
    }
    return @($rows | Sort-Object @{ Expression = 'n'; Descending = $true }, dir | Select-Object -First $Top | ForEach-Object { $_.text })
}
function Get-FiTopLevelSection {
    param([string]$Root, [int]$Start, $Report)
    $children = @(Get-FiChildFolders $Root 1 $Report)
    $Report.childCount = $children.Count
    $Report.offset = $Start
    $Report.rowFormat = 'name|state|files|bytes|folders|newestWrite|unreadableFolders'
    if ($Report.Contains('unreadable')) { $Report.status = 'partial'; $Report.errors = @($Report.errors) + 'children:unreadable' }
    $budget = $script:FiPageBytes - (Get-FiJsonBytes $Report) - 120
    $rows = [Collections.Generic.List[string]]::new()
    $next = $null
    for ($i = [Math]::Max(0, $Start); $i -lt $children.Count; $i++) {
        if ($rows.Count -and $script:FiClock.Elapsed.TotalSeconds -gt $script:FiBudgetSeconds) { $next = $i; break }
        $m = Measure-FiTree $children[$i]
        if ($m.partial -and $rows.Count) { $script:FiOutOfTime = $false; $next = $i; break }
        $state = 'done'; if ($m.partial) { $state = 'partial' } elseif ($m.unreadable) { $state = 'unreadable' }
        $newest = ''; if ($m.newest -gt [DateTime]::MinValue) { $newest = $m.newest.ToString('yyyy-MM-dd') }
        $row = (Protect-FiText (Split-Path -Leaf $children[$i]) -Max 60) + '|' + $state + '|' + $m.files + '|' + $m.bytes + '|' + $m.dirs + '|' + $newest + '|' + $m.unreadable
        $size = (Get-FiJsonBytes $row) + 1
        if ($size -gt $budget -and $rows.Count) { $next = $i; break }
        $budget -= $size
        $rows.Add($row)
        if ($m.partial -or $m.unreadable) { $Report.status = 'partial' }
    }
    $Report.rows = $rows.ToArray()
    $Report.nextOffset = $next
    if ($null -eq $next) {
        Invoke-FiStep $Report 'rootFiles' {
            $n = 0; $b = [int64]0; $cut = ''
            foreach ($f in [IO.DirectoryInfo]::new($Root).EnumerateFiles()) {
                $n++; $b += [int64]$f.Length
                if (($n % 256) -eq 0 -and (Test-FiOverBudget)) { $cut = '|partial'; break }
            }
            $Report.rootFiles = [string]$n + '|' + $b + $cut
        }
    }
}
function Get-FiTreeSection {
    param([string]$Root, [int]$Start, $Report)
    $w = Invoke-FiWalk $Root
    Merge-FiWalkStatus $w $Report
    $Report.walk = [ordered]@{ denied = $w.denied; tooLong = $w.tooLong; longPathMode = $w.longPathMode }
    $keys = [string[]]@($w.folders.Keys); [Array]::Sort($keys, [StringComparer]::OrdinalIgnoreCase)
    $all = foreach ($k in $keys) {
        $f = $w.folders[$k]
        $d = 0; if ($k) { $d = $k.Split('\').Length }
        $n = ''; if ($f.n -gt [DateTime]::MinValue) { $n = $f.n.ToString('yyyy-MM-dd') }
        (Protect-FiText $k -Max 120) + '|' + $d + '|' + $f.f + '|' + $f.b + '|' + $f.s + '|' + $n
    }
    $Report.totalRows = $keys.Length
    $Report.offset = $Start
    $Report.rowFormat = 'path|depth|files|bytes|subfolders|newestWrite'
    $page = Select-FiPage @($all) $Start ($script:FiPageBytes - (Get-FiJsonBytes $Report))
    $Report.rows = $page.Rows
    $Report.nextOffset = $page.Next
}
function Get-FiAclSection {
    param([string]$Root, [int]$Start, $Report)
    $acl = Get-Acl -LiteralPath $Root
    $rootAces = @($acl.Access)
    $aces = (Select-FiPage @($rootAces | ForEach-Object { (Format-FiAce $_) + '|' + $(if ($_.IsInherited) { 'inh' } else { 'exp' }) }) 0 2000).Rows
    $Report.rootAcl = [ordered]@{ owner = (Protect-FiText ([string]$acl.Owner) -Max 60); protected = [bool]$acl.AreAccessRulesProtected; aceCount = $rootAces.Count; aces = @($aces) }
    if ($aces.Count -lt $rootAces.Count) { $Report.truncated = $true }
    $dirs = @(Get-FiChildFolders $Root 2 $Report)
    $Report.foldersChecked = $dirs.Count
    $rows = @(); $same = 0
    foreach ($dir in $dirs) {
        if (Test-FiOverBudget) { $Report.status = 'partial'; break }
        $p = Protect-FiText $dir.Substring($Root.TrimEnd('\').Length + 1) -Max 100
        try { $a = Get-Acl -LiteralPath $dir } catch { $rows += [ordered]@{ p = $p; error = 'unreadable' }; continue }
        $exp = @($a.Access | Where-Object { -not $_.IsInherited })
        if (-not $a.AreAccessRulesProtected -and $exp.Count -eq 0) { $same++; continue }
        $kept = (Select-FiPage @($exp | ForEach-Object { Format-FiAce $_ }) 0 2800).Rows
        if ($kept.Count -lt $exp.Count) { $Report.truncated = $true }
        $rows += [ordered]@{ p = $p; protected = [bool]$a.AreAccessRulesProtected; owner = (Protect-FiText ([string]$a.Owner) -Max 60); aceCount = $exp.Count; explicit = @($kept) }
    }
    $Report.inheritOnly = $same
    $Report.totalRows = $rows.Count
    $Report.offset = $Start
    $Report.aceFormat = 'identity|type|rights|I<inheritFlags>P<propagateFlags>[|inh or exp]'
    $page = Select-FiPage $rows $Start ($script:FiPageBytes - (Get-FiJsonBytes $Report))
    $Report.acl = $page.Rows
    $Report.nextOffset = $page.Next
}
function Get-FiAccessSection {
    param([string]$Root, $Report)
    Import-Module ActiveDirectory
    $ids = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($r in @((Get-Acl -LiteralPath $Root).Access)) { [void]$ids.Add([string]$r.IdentityReference) }
    foreach ($d in @(Get-FiChildFolders $Root 1 $Report)) {
        try { foreach ($r in @((Get-Acl -LiteralPath $d).Access | Where-Object { -not $_.IsInherited })) { [void]$ids.Add([string]$r.IdentityReference) } } catch { }
    }
    Invoke-FiStep $Report 'shareAccess' { foreach ($s in @(Get-FiContainingShares $Root)) { foreach ($a in @(Get-SmbShareAccess -Name $s.Name)) { [void]$ids.Add([string]$a.AccountName) } } }
    $users = @{}; $principals = @()
    foreach ($id in @($ids | Sort-Object)) {
        if (Test-FiOverBudget) { $Report.status = 'partial'; break }
        $row = [ordered]@{ id = (Protect-FiText $id -Max 60) }
        $sid = $null; try { $sid = [string](& $script:FiResolveSid $id) } catch { }; if (-not $sid) { $sid = $null }
        $row.sid = $sid
        if ($sid -match '^S-1-1-0$|^S-1-5-11$|^S-1-5-32-545$|^S-1-5-21-.+-513$') { $row.broad = $true }
        if (-not $sid -or $sid -match '^S-1-5-18$|^S-1-3-0$|^S-1-1-0$|^S-1-5-11$') { $row.kind = 'wellKnown'; $principals += $row; continue }
        try {
            $o = Get-ADObject -Filter "objectSid -eq '$sid'" -Properties objectClass
            if (-not $o) { $row.kind = 'notInAd' }
            elseif ([string]$o.ObjectClass -eq 'group') {
                $row.kind = 'group'
                $m = @(Get-ADGroupMember -Identity $o.DistinguishedName -Recursive | Where-Object { [string]$_.objectClass -eq 'user' })
                try {
                    $dnEscaped = [string]$o.DistinguishedName -replace '\\', '\5c' -replace '\(', '\28' -replace '\)', '\29' -replace '\*', '\2a'
                    $groupSids = @($sid) + @(Get-ADGroup -LDAPFilter "(memberOf:1.2.840.113556.1.4.1941:=$dnEscaped)" | ForEach-Object { [string]$_.SID })
                    $known = @{}; foreach ($u in $m) { $known[[string]$u.SamAccountName] = $true }
                    foreach ($gs in $groupSids) {
                        $rid = $gs.Substring($gs.LastIndexOf('-') + 1)
                        foreach ($u in @(Get-ADUser -Filter "primaryGroupID -eq $rid")) {
                            if (-not $known.ContainsKey([string]$u.SamAccountName)) { $known[[string]$u.SamAccountName] = $true; $m += $u }
                        }
                    }
                } catch { $row.primaryMembers = 'incomplete'; $Report.status = 'partial' }
                $row.memberCount = $m.Count
                $row.members = @($m | Select-Object -First 40 | ForEach-Object { [string]$_.SamAccountName })
                foreach ($u in $m) { $users[[string]$u.SamAccountName] = $true }
            } else {
                $row.kind = [string]$o.ObjectClass
                if ($row.kind -eq 'user') { $users[[string](Get-ADUser -Identity $o.DistinguishedName).SamAccountName] = $true }
            }
        } catch { $row.kind = 'unresolved'; $row.error = $_.Exception.GetType().Name }
        $principals += $row
    }
    $Report.principals = $principals
    $Report.userFormat = 'sam|enabled|lastLogon|parentOU'
    $Report.userCount = $users.Count
    $Report.users = @(foreach ($sam in @($users.Keys | Sort-Object)) {
            if (Test-FiOverBudget) { $Report.status = 'partial'; break }
            try {
                $u = Get-ADUser -Identity $sam -Properties LastLogonDate
                $last = ''; if ($u.LastLogonDate) { $last = ([datetime]$u.LastLogonDate).ToString('yyyy-MM-dd') }
                $sam + '|' + [string]$u.Enabled + '|' + $last + '|' + (Protect-FiText (([string]$u.DistinguishedName -split ',', 2)[1]) -Max 80)
            } catch { $sam + '|unresolved' }
        })
}
function Get-FiOpenSection {
    param([string]$Root, $Report)
    $prefix = $Root.TrimEnd('\') + '\'
    $open = @(Get-SmbOpenFile | Where-Object { ([string]$_.Path + '\').StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) })
    $rel = { param($p) $s = [string]$p; if ($s.Length -gt $prefix.Length) { $s.Substring($prefix.Length) } else { '' } }
    $Report.openCount = $open.Count
    $Report.openByUser = @($open | Group-Object { [string]$_.ClientUserName } | ForEach-Object { (Protect-FiText $_.Name -Max 60) + '|' + $_.Count })
    $Report.openFamilies = [ordered]@{}
    foreach ($g in @($open | Group-Object { $f = Get-FiFamily (Split-Path -Leaf ([string]$_.Path)); if ($f) { $f } else { 'other' } } | Sort-Object Name)) { $Report.openFamilies[$g.Name] = $g.Count }
    $Report.openFolders = @($open | Group-Object { $r = & $rel $_.Path; $i = $r.LastIndexOf('\'); if ($i -gt 0) { $r.Substring(0, $i) } else { '' } } | Sort-Object Count -Descending | Select-Object -First 10 | ForEach-Object { (Protect-FiText $_.Name -Max 100) + '|' + $_.Count })
    $Report.openFiles = @($open | Select-Object -First 15 | ForEach-Object { (Protect-FiText (& $rel $_.Path) -Max 100) + '|' + (Protect-FiText ([string]$_.ClientUserName) -Max 40) + '|' + [int]$_.Locks })
    Invoke-FiStep $Report 'sessions' {
        $ids = @($open | ForEach-Object { [string]$_.SessionId } | Sort-Object -Unique)
        $sessions = @(Get-SmbSession | Where-Object { $ids -contains [string]$_.SessionId })
        $Report.sessions = [ordered]@{ count = $sessions.Count; users = @($sessions | Group-Object { [string]$_.ClientUserName } | ForEach-Object { (Protect-FiText $_.Name -Max 60) + '|' + $_.Count }) }
    }
    Invoke-FiStep $Report 'containingShares' {
        $Report.containingShares = @(Get-FiContainingShares $Root | ForEach-Object { [ordered]@{ name = (Protect-FiText $_.Name -Max 60); path = (Protect-FiText $_.Path -Max 160); caching = [string]$_.CachingMode; abe = [string]$_.FolderEnumerationMode; currentUsers = [int]$_.CurrentUsers; access = @(Get-FiShareAccess $_.Name) } })
    }
    $Report.formats = [ordered]@{ openByUser = 'user|files'; openFolders = 'folder|files'; openFiles = 'path|user|locks' }
}
function Invoke-FolderInventory {
    param([string]$Section = 'Discover', [string]$Folder = '', [string]$Pick = '0', [string]$Offset = '0', [string]$FolderHex = '')
    if ($script:FiSections -notcontains $Section) { throw [ArgumentException]::new('Unknown section.') }
    if ($Folder -cnotmatch '^[A-Za-z0-9.{}-]{0,64}$' -or $Folder -match '^\.+$' -or $Pick -cnotmatch '^[0-9]{1,2}$' -or $Offset -cnotmatch '^[0-9]{1,5}$') { throw [ArgumentException]::new('Bad argument.') }
    if ($FolderHex) { $Folder = ConvertFrom-FiFolderHex $FolderHex }
    $Section = $script:FiSections | Where-Object { $_ -eq $Section } | Select-Object -First 1
    $report = [ordered]@{ job = 'folder-inventory'; version = $script:FiVersion; section = $Section; status = 'ok'; truncated = $false; errors = @() }
    $root = $null
    if ($Folder) { $root = Resolve-FiRoot $Folder ([int]$Pick) $report }
    if ($Section -eq 'Discover') { Get-FiDiscoverSection $report }
    elseif (-not $Folder) { $report.status = 'folderRequired' }
    elseif (-not $root) { $report.status = $report.rootStatus }
    else {
        switch ($Section) {
            'Summary' { Get-FiSummarySection $root $report }
            'Tree' { Get-FiTreeSection $root ([int]$Offset) $report }
            'Acl' { Get-FiAclSection $root ([int]$Offset) $report }
            'Access' { Get-FiAccessSection $root $report }
            'Open' { Get-FiOpenSection $root $report }
            'TopLevel' { Get-FiTopLevelSection $root ([int]$Offset) $report }
        }
    }
    if ($script:FiOutOfTime -and $report.status -eq 'ok') { $report.status = 'partial' }
    return ConvertTo-FiLine $report
}
if ($env:RELIAN_DEPLOY_TEST -eq '1' -and $MyInvocation.InvocationName -eq '.') { return }
if ($Action -eq 'Uninstall') { [Console]::Out.WriteLine('{"job":"folder-inventory","status":"nothingToUninstall"}'); exit 0 }
if ($Action -and @('Install', 'Update', 'Repair', 'Reinstall') -notcontains $Action) { [Console]::Error.WriteLine('Unsupported action.'); exit 1 }
try {
    $hex = Join-FiHexParts @($FolderHex, $FolderHex2, $FolderHex3, $FolderHex4, $FolderHex5, $FolderHex6, $FolderHex7, $FolderHex8)
    [Console]::Out.WriteLine((Invoke-FolderInventory -Section $Section -Folder $Folder -Pick $Pick -Offset $Offset -FolderHex $hex)); exit 0
}
catch { [Console]::Out.WriteLine('{"job":"folder-inventory","section":"' + ($Section -replace '[^A-Za-z]', '') + '","status":"error","error":"' + ($_.Exception.GetType().Name -replace '[^A-Za-z.]', '') + '"}'); exit 1 }
