[CmdletBinding()]
param(
    [string]$DeploymentType,
    [string]$Action,
    [string]$PinVersion,
    [string]$Mode = 'Report',
    [string]$SpecJson = ''
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$RfSynchronize = [int64]0x100000
function ConvertTo-RfMask {
    param($Rights)
    $m = [int64]$Rights -band [int64]0xFFFFFFFF
    $out = $m -band [int64]0x0FFFFFFF
    if ($m -band [int64]0x10000000) { $out = $out -bor 0x1F01FF }
    if ($m -band [int64]0x80000000) { $out = $out -bor 0x120089 }
    if ($m -band [int64]0x40000000) { $out = $out -bor 0x120116 }
    if ($m -band [int64]0x20000000) { $out = $out -bor 0x1200A0 }
    return $out
}
function ConvertTo-RfRule {
    param($Ace)
    $inherit = if ($Ace.PSObject.Properties['inheritance']) { [string]$Ace.inheritance } else { 'ContainerInherit, ObjectInherit' }
    $propagate = if ($Ace.PSObject.Properties['propagation']) { [string]$Ace.propagation } else { 'None' }
    [pscustomobject]@{
        Sid       = [string]$Ace.sid
        Rights    = ([int64][Security.AccessControl.FileSystemRights][string]$Ace.rights) -bor $RfSynchronize
        Inherit   = [int][Security.AccessControl.InheritanceFlags]$inherit
        Propagate = [int][Security.AccessControl.PropagationFlags]$propagate
        Required  = -not ($Ace.PSObject.Properties['addToExisting'] -and $Ace.addToExisting -eq $false)
    }
}
function Test-RfCompliance {
    param($Folder, $State)
    if (-not $State.Exists) { return @('missing') }
    if ($State.IsLink) { return @('link') }
    if (-not $State.IsDirectory) { return @('not a folder') }
    $problems = [Collections.Generic.List[string]]::new()
    if ($State.Owner -ne $Folder.owner) { $problems.Add("owner $($State.Owner)") }
    if ($Folder.breakInheritance -and -not $State.Protected) { $problems.Add('inherits from its parent') }
    if ($Folder.hidden -and -not $State.Hidden) { $problems.Add('not hidden') }
    $want = @($Folder.aces | ForEach-Object { ConvertTo-RfRule $_ })
    foreach ($w in @($want | Where-Object Required)) {
        $hit = @($State.Rules | Where-Object { $_.Type -eq 'Allow' -and -not $_.Inherited -and $_.Sid -eq $w.Sid -and
            $_.Inherit -eq $w.Inherit -and $_.Propagate -eq $w.Propagate -and ((ConvertTo-RfMask $_.Rights) -band $w.Rights) -eq $w.Rights })
        if (-not $hit) { $problems.Add("lacks $($w.Sid) $([Security.AccessControl.FileSystemRights]($w.Rights -band 0x1FFFFF))") }
    }
    if ($Folder.removeExtraAces) {
        foreach ($r in @($State.Rules)) {
            $fits = @($want | Where-Object { $r.Type -eq 'Allow' -and $_.Sid -eq $r.Sid -and $_.Inherit -eq $r.Inherit -and
                $_.Propagate -eq $r.Propagate -and ((ConvertTo-RfMask $r.Rights) -band -bnot $_.Rights) -eq 0 })
            if (-not $fits) { $problems.Add("extra $($r.Sid) $($r.Type) $(ConvertTo-RfMask $r.Rights)") }
        }
    }
    return @($problems)
}
function Get-RfPlan {
    param($Folder, $State)
    if ($State.Exists -and ($State.IsLink -or -not $State.IsDirectory)) { throw "$($Folder.path) is a link or not a folder" }
    $rules = [Collections.Generic.List[object]]::new()
    $skipped = [Collections.Generic.List[string]]::new()
    foreach ($w in @($Folder.aces | ForEach-Object { ConvertTo-RfRule $_ })) {
        if ($State.Exists -and -not $w.Required) {
            $has = [int64]0
            foreach ($r in @($State.Rules | Where-Object { $_.Sid -eq $w.Sid -and $_.Type -eq 'Allow' -and $_.Propagate -eq $w.Propagate -and ($_.Inherit -band $w.Inherit) -eq $w.Inherit })) {
                $has = $has -bor (ConvertTo-RfMask $r.Rights)
            }
            if (@($State.Rules | Where-Object { $_.Type -ne 'Allow' }).Count -or ($has -band $w.Rights) -ne $w.Rights) {
                $skipped.Add("$($w.Sid) not added: it has less there today")
                continue
            }
        }
        $rules.Add([pscustomobject]@{ Sid = $w.Sid; Rights = $w.Rights; Inherit = $w.Inherit; Propagate = $w.Propagate; Type = 'Allow' })
    }
    if ($State.Exists -and -not $Folder.removeExtraAces) {
        foreach ($r in @($State.Rules | Where-Object { -not $_.Inherited })) {
            $rules.Add([pscustomobject]@{ Sid = $r.Sid; Rights = $r.Rights; Inherit = $r.Inherit; Propagate = $r.Propagate; Type = $r.Type })
        }
    }
    $protect = [bool]$Folder.breakInheritance -or ($State.Exists -and [bool]$State.Protected)
    [pscustomobject]@{
        Owner         = [string]$Folder.owner
        Protect       = $protect
        KeepInherited = ($State.Exists -and -not $Folder.removeExtraAces)
        Rules         = @($rules)
        Skipped       = @($skipped)
    }
}
function Read-RfSpec {
    param([string]$Json)
    $raw = $Json | ConvertFrom-Json
    $sidPattern = '^S-1-\d+(-\d+)+$'
    if (-not $raw.PSObject.Properties['version'] -or [string]$raw.version -notmatch '^\d+\.\d+\.\d+$') { throw 'spec: version must be like 1.0.0' }
    if (-not $raw.PSObject.Properties['folders'] -or @($raw.folders).Count -eq 0) { throw 'spec: no folders' }
    $folders = [Collections.Generic.List[object]]::new()
    foreach ($f in @($raw.folders)) {
        $p = [string]$f.path
        if ($p -notmatch '^[A-Za-z]:(\\[^\\/:*?"<>|]+)+$' -or @($p.Split('\') | Where-Object { $_.Trim('. ') -eq '' }).Count) { throw "spec: bad path '$p'" }
        foreach ($prev in $folders) {
            if ($prev.path -eq $p) { throw "spec: $p is listed twice" }
            if ($prev.path.StartsWith($p + '\', [StringComparison]::OrdinalIgnoreCase)) { throw "spec: $p must come before $($prev.path)" }
        }
        if ([string]$f.owner -notmatch $sidPattern) { throw "spec: $p owner must be a SID" }
        if (-not $f.PSObject.Properties['aces'] -or @($f.aces).Count -eq 0) { throw "spec: $p has no aces" }
        foreach ($a in @($f.aces)) {
            if ([string]$a.sid -notmatch $sidPattern) { throw "spec: $p ace '$($a.sid)' must be a SID" }
            try { [void](ConvertTo-RfRule $a) } catch { throw "spec: $p ace $($a.sid): $($_.Exception.Message)" }
        }
        $flag = { param($n) [bool]($f.PSObject.Properties[$n] -and $f.$n -eq $true) }
        $desc = if ($f.PSObject.Properties['descendants']) { [string]$f.descendants } else { 'report' }
        if (@('fix', 'report') -cnotcontains $desc) { throw "spec: $p descendants must be fix or report" }
        $folders.Add([pscustomobject]@{
            path = $p; owner = [string]$f.owner; aces = @($f.aces)
            breakInheritance = (& $flag 'breakInheritance'); removeExtraAces = (& $flag 'removeExtraAces'); hidden = (& $flag 'hidden')
            descendants = $desc
        })
    }
    [pscustomobject]@{ version = [string]$raw.version; folders = @($folders) }
}
$RfMarkerKey = 'SOFTWARE\Relian\Folders'
$RfTrusted = @('S-1-5-18', 'S-1-5-32-544', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
$RfScanLimit = 10000
$RfWriteMask = [int64]0xD0156
function Get-RfState {
    param([string]$Path)
    $p = $Path
    while ($p) {
        $i = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
        if ($i -and ($i.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return [pscustomobject]@{ Exists = $true; IsDirectory = $true; IsLink = $true } }
        $p = Split-Path -Parent $p
    }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if (-not $item) { return [pscustomobject]@{ Exists = $false } }
    if (-not $item.PSIsContainer) { return [pscustomobject]@{ Exists = $true; IsDirectory = $false; IsLink = $false } }
    $acl = Get-Acl -LiteralPath $Path
    [pscustomobject]@{
        Exists = $true; IsDirectory = $true; IsLink = $false
        Owner = $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value
        Protected = $acl.AreAccessRulesProtected
        Hidden = [bool]($item.Attributes -band [IO.FileAttributes]::Hidden)
        Sddl = $acl.Sddl
        Rules = @(foreach ($r in $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) {
            [pscustomobject]@{ Sid = $r.IdentityReference.Value; Type = [string]$r.AccessControlType; Rights = [int64][int]$r.FileSystemRights
                Inherit = [int]$r.InheritanceFlags; Propagate = [int]$r.PropagationFlags; Inherited = $r.IsInherited }
        })
    }
}
function Set-RfFolder {
    param([string]$Path, $Plan, [bool]$IsNew)
    if ($Plan.KeepInherited) { $acl = Get-Acl -LiteralPath $Path } else { $acl = New-Object Security.AccessControl.DirectorySecurity }
    $acl.SetOwner([Security.Principal.SecurityIdentifier]$Plan.Owner)
    $acl.SetAccessRuleProtection([bool]$Plan.Protect, [bool]$Plan.KeepInherited)
    foreach ($r in @($Plan.Rules)) {
        $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule([Security.Principal.SecurityIdentifier]$r.Sid,
            [Security.AccessControl.FileSystemRights][int]$r.Rights, [Security.AccessControl.InheritanceFlags]$r.Inherit,
            [Security.AccessControl.PropagationFlags]$r.Propagate, [Security.AccessControl.AccessControlType]$r.Type)))
    }
    Add-RfNative
    if ($IsNew) {
        $rc = [RelianFolders.NativeDir]::IsPlainDirectory((Split-Path -Parent $Path))
        if ($rc -ne 0) { throw "parent of $Path is not a plain folder now ($rc); not created" }
        if ([IO.Directory].GetMethod('CreateDirectory', [type[]]@([string], [Security.AccessControl.DirectorySecurity]))) {
            [void][IO.Directory]::CreateDirectory($Path, $acl)
        } else {
            [IO.FileSystemAclExtensions]::Create([IO.DirectoryInfo]::new($Path), $acl)
        }
    } else {
        $sd = New-Object Security.AccessControl.RawSecurityDescriptor($acl.GetSecurityDescriptorBinaryForm(), 0)
        $owner = New-Object byte[] $sd.Owner.BinaryLength; $sd.Owner.GetBinaryForm($owner, 0)
        $dacl = New-Object byte[] $sd.DiscretionaryAcl.BinaryLength; $sd.DiscretionaryAcl.GetBinaryForm($dacl, 0)
        $rc = [RelianFolders.NativeDir]::SetDirectorySecurity($Path, $owner, $dacl, [bool]$Plan.Protect)
        if ($rc -eq -1) { throw "$Path became a link or is not a folder; not changed" }
        if ($rc -ne 0) { throw "setting the ACL of $Path failed (Win32 error $rc)" }
    }
    if ($Plan.Hidden) { $i = Get-Item -LiteralPath $Path -Force; $i.Attributes = $i.Attributes -bor [IO.FileAttributes]::Hidden }
}
function Add-RfNative {
    if ('RelianFolders.NativeDir' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
namespace RelianFolders {
    public static class NativeDir {
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr sa, uint disposition, uint flags, IntPtr template);
        [StructLayout(LayoutKind.Sequential)]
        struct Info { public uint Attributes; public uint C1, C2, A1, A2, W1, W2; public uint Volume, SizeHigh, SizeLow, Links, IndexHigh, IndexLow; }
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool GetFileInformationByHandle(SafeFileHandle h, out Info info);
        [DllImport("advapi32.dll")]
        static extern uint SetSecurityInfo(SafeFileHandle h, int type, uint info, byte[] owner, byte[] group, byte[] dacl, byte[] sacl);
        const uint Flags = 0x02200000;  // FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT

        // 0 = done; -1 = a reparse point or not a directory (nothing set); otherwise a Win32 error.
        public static int SetDirectorySecurity(string path, byte[] owner, byte[] dacl, bool protect) {
            return SetObjectSecurity(path, owner, dacl, protect, true);
        }

        // As SetDirectorySecurity, for a file or a folder: -1 = a reparse point (or not a directory when one is required).
        public static int SetObjectSecurity(string path, byte[] owner, byte[] dacl, bool protect, bool directory) {
            // READ_CONTROL | WRITE_DAC | WRITE_OWNER | FILE_READ_ATTRIBUTES; share read and write; OPEN_EXISTING.
            using (SafeFileHandle h = CreateFileW(path, 0xE0080, 3, IntPtr.Zero, 3, Flags, IntPtr.Zero)) {
                if (h.IsInvalid) return Marshal.GetLastWin32Error();
                int plain = Plain(h, directory);
                if (plain != 0) return plain;
                // A file with another name (hard link) shares its security descriptor with that name: never set it.
                Info i;
                if (!GetFileInformationByHandle(h, out i)) return Marshal.GetLastWin32Error();
                if ((i.Attributes & 0x10) == 0 && i.Links > 1) return -3;
                // OWNER | DACL | PROTECTED_DACL or UNPROTECTED_DACL; SE_FILE_OBJECT.
                return (int)SetSecurityInfo(h, 1, 1u | 4u | (protect ? 0x80000000u : 0x20000000u), owner, null, dacl, null);
            }
        }

        public static int IsPlainDirectory(string path) {
            using (SafeFileHandle h = CreateFileW(path, 0x80, 7, IntPtr.Zero, 3, Flags, IntPtr.Zero)) {
                if (h.IsInvalid) return Marshal.GetLastWin32Error();
                return Plain(h, true);
            }
        }

        public static int HandleIsPlainDirectory(SafeFileHandle h) {
            return Plain(h, true);
        }

        // Number of names (hard links) of the file at path, link itself not followed; -1 when it cannot be read.
        public static int LinkCount(string path) {
            using (SafeFileHandle h = CreateFileW(path, 0x80, 7, IntPtr.Zero, 3, Flags, IntPtr.Zero)) {
                Info i;
                if (h.IsInvalid || !GetFileInformationByHandle(h, out i)) return -1;
                return (int)i.Links;
            }
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern uint GetFinalPathNameByHandleW(SafeFileHandle h, System.Text.StringBuilder path, uint size, uint flags);
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool WriteFile(SafeFileHandle h, byte[] data, uint size, out uint written, IntPtr overlapped);

        // Appends data to the file at path, created if missing, only when the opened file really is at path (no link on
        // the way): 0 = written; -2 = it resolved elsewhere (nothing written); otherwise a Win32 error.
        public static int AppendFile(string path, byte[] data) {
            // FILE_APPEND_DATA | SYNCHRONIZE; share read; OPEN_ALWAYS; OPEN_REPARSE_POINT (the file itself is never followed).
            using (SafeFileHandle h = CreateFileW(path, 0x100004, 1, IntPtr.Zero, 4, 0x00200000, IntPtr.Zero)) {
                if (h.IsInvalid) return Marshal.GetLastWin32Error();
                System.Text.StringBuilder sb = new System.Text.StringBuilder(1024);
                uint n = GetFinalPathNameByHandleW(h, sb, (uint)sb.Capacity, 0);
                if (n == 0 || n >= sb.Capacity) return Marshal.GetLastWin32Error();
                if (!string.Equals(sb.ToString(), "\\\\?\\" + path, StringComparison.OrdinalIgnoreCase)) return -2;
                uint written;
                if (!WriteFile(h, data, (uint)data.Length, out written, IntPtr.Zero)) return Marshal.GetLastWin32Error();
                return 0;
            }
        }

        static int Plain(SafeFileHandle h, bool directory) {
            Info i;
            if (!GetFileInformationByHandle(h, out i)) return Marshal.GetLastWin32Error();
            return ((i.Attributes & 0x400) != 0 || (directory && (i.Attributes & 0x10) == 0)) ? -1 : 0;
        }
    }
}
'@
}
function Lock-RfPath {
    param([string]$Path)
    Add-RfNative
    $handles = [Collections.Generic.List[object]]::new(); $pinned = $false
    try {
        $parts = $Path.Split('\'); $p = $parts[0]
        foreach ($part in $parts[1..($parts.Count - 1)]) {
            $p = "$p\$part"
            if (-not (Test-Path -LiteralPath $p)) { break }
            $h = [RelianFolders.NativeDir]::CreateFileW($p, 0x81, 3, [IntPtr]::Zero, 3, 0x02200000, [IntPtr]::Zero)
            if ($h.IsInvalid) { throw "$p is in use or cannot be pinned (error $([Runtime.InteropServices.Marshal]::GetLastWin32Error())); not changed" }
            $handles.Add($h)
            if ([RelianFolders.NativeDir]::HandleIsPlainDirectory($h) -ne 0) { throw "$p is a link or not a folder; not changed" }
            $pinned = ($p -eq $Path)
        }
    } catch {
        foreach ($h in $handles) { $h.Dispose() }
        throw
    }
    [pscustomobject]@{ Handles = $handles; Pinned = $pinned }
}
function Unlock-RfPath { param($Lock) foreach ($h in @($Lock.Handles)) { if ($h) { $h.Dispose() } } }
function Get-RfMarker {
    $k = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry64').OpenSubKey($RfMarkerKey)
    if ($k) { try { [string]$k.GetValue('Version') } finally { $k.Close() } }
}
function Set-RfMarker {
    param([string]$Version)
    $k = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry64').CreateSubKey($RfMarkerKey)
    try { $k.SetValue('Version', $Version, 'String') } finally { $k.Close() }
}
function Save-RfBackup {
    param([string]$Path, [string]$Sddl)
    $k = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry64').CreateSubKey("$RfMarkerKey\Backup")
    try {
        $name = "$Path @ " + (Get-Date).ToUniversalTime().ToString('yyyyMMddTHHmmssfffffffZ')
        $k.SetValue($name, $Sddl, 'String')
        if ([string]$k.GetValue($name) -cne $Sddl) { throw "backup of $Path not saved" }
    } finally { $k.Close() }
}
function Remove-RfMarker {
    $k = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry64').OpenSubKey($RfMarkerKey, $true)
    if ($k) { try { $k.DeleteValue('Version', $false) } finally { $k.Close() } }
}
function Test-RfOwnLog {
    param([string]$Path)
    $acl = Get-Acl -LiteralPath $Path
    $mine = @('S-1-5-18', 'S-1-5-32-544')
    if ($mine -notcontains $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value) { return $false }
    -not @($acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) | Where-Object { $mine -notcontains $_.IdentityReference.Value }).Count
}
$RfLogDir = [IO.Path]::Combine([string]$env:ProgramData, 'Relian', 'Logs')
function Write-RfLog {
    param([string]$Line)
    try {
        $log = Join-Path $RfLogDir ('RelianFolders-' + (Get-Date).ToUniversalTime().ToString('yyyyMM') + '.log')
        if (Test-Path -LiteralPath $log) {
            $i = Get-Item -LiteralPath $log -Force
            if ($i.Attributes -band [IO.FileAttributes]::ReparsePoint) { return }
            if (-not ([string](Get-Content -LiteralPath $log -TotalCount 1)).StartsWith('{"package":"Relian Managed - Folders"')) { return }
            if (-not (Test-RfOwnLog $log)) { return }
        }
        [void](Add-RfLogLine $log $Line)
    } catch { }
}
function Add-RfLogLine {
    param([string]$Path, [string]$Line)
    Add-RfNative
    [RelianFolders.NativeDir]::AppendFile($Path, [Text.Encoding]::UTF8.GetBytes($Line + [Environment]::NewLine))
}
function Get-RfChildFindings {
    param($Folder, [string[]]$Skip = @())
    foreach ($a in @($Folder.aces)) { if ($RfTrusted -notcontains $a.sid -and ((ConvertTo-RfRule $a).Rights -band $RfWriteMask)) { return @() } }
    $mask = if (@($Folder.aces | Where-Object { $RfTrusted -notcontains $_.sid }).Count) { $RfWriteMask } else { [int64]0x1F01FF }
    Add-RfNative
    $out = [Collections.Generic.List[object]]::new(); $seen = 0; $gaps = 0
    $queue = [Collections.Generic.Queue[string]]::new(); $queue.Enqueue($Folder.path)
    while ($queue.Count) {
        $dir = $queue.Dequeue()
        try { $entries = @([IO.Directory]::GetFileSystemEntries($dir)) } catch { $gaps++; continue }
        foreach ($e in $entries) {
            if ($Skip -contains $e) { continue }
            if (++$seen -gt $RfScanLimit) { break }
            try {
                $i = Get-Item -LiteralPath $e -Force
                if ($i.Attributes -band [IO.FileAttributes]::ReparsePoint) { $out.Add([pscustomobject]@{ Path = $e; Why = 'link'; Fixable = $true; Blocking = $true }); continue }
                if (-not $i.PSIsContainer) {
                    $n = [RelianFolders.NativeDir]::LinkCount($e)
                    if ($n -lt 0) { $gaps++; continue }
                    if ($n -gt 1) { $out.Add([pscustomobject]@{ Path = $e; Why = "hard link ($n names)"; Fixable = $true; Blocking = $true }); continue }
                }
                $acl = Get-Acl -LiteralPath $e
                $owner = $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value
                $why = @()
                if ($RfTrusted -notcontains $owner) { $why += "owner $owner" }
                if ($null -eq (New-Object Security.AccessControl.RawSecurityDescriptor($acl.GetSecurityDescriptorBinaryForm(), 0)).DiscretionaryAcl) { $why += 'null DACL (everyone full control)' }
                $why += @($acl.GetAccessRules($true, $false, [Security.Principal.SecurityIdentifier]) | Where-Object {
                    $_.AccessControlType -eq 'Allow' -and $RfTrusted -notcontains $_.IdentityReference.Value -and ([int64][int]$_.FileSystemRights -band $mask)
                } | ForEach-Object { "$($_.IdentityReference.Value) has $([int64][int]$_.FileSystemRights)" })
                if ($why.Count) { $out.Add([pscustomobject]@{ Path = $e; Why = ($why -join ', '); Fixable = $true; Blocking = $true; Mask = $mask; Aces = @($Folder.aces) }) }
                if ($i.PSIsContainer -and $Skip -notcontains $e) { $queue.Enqueue($e) }
            } catch { $gaps++ }
        }
        if ($seen -gt $RfScanLimit) { break }
    }
    if ($seen -gt $RfScanLimit) { $out.Add([pscustomobject]@{ Path = $Folder.path; Why = "not fully checked: stopped after $RfScanLimit items"; Fixable = $false; Blocking = $true }) }
    if ($gaps) { $out.Add([pscustomobject]@{ Path = $Folder.path; Why = "not fully checked: $gaps items could not be read"; Fixable = $false; Blocking = $true }) }
    return @($out)
}
function Repair-RfChild {
    param($Item)
    $p = [string]$Item.Path
    $lock = Lock-RfPath (Split-Path -Parent $p)
    try {
        if (-not $lock.Pinned) { throw "the folder of $p could not be pinned" }
        Repair-RfChildPinned $Item
    } finally { Unlock-RfPath $lock }
}
function Repair-RfChildPinned {
    param($Item)
    $p = [string]$Item.Path
    $i = Get-Item -LiteralPath $p -Force
    $isLink = [bool]($i.Attributes -band [IO.FileAttributes]::ReparsePoint)
    if ($isLink -or ($Item.Why -like 'hard link*')) {
        if ($isLink) { $was = 'removed link to ' + (@($i.Target) -join ';') } else {
            Add-RfNative
            $n = [RelianFolders.NativeDir]::LinkCount($p)
            if ($n -le 1) { throw "$p is no longer a hard link; not removed" }
            $was = "removed one name of a file with $n names"
        }
        Save-RfBackup $p $was
        if ($i.PSIsContainer) { [IO.Directory]::Delete($p, $false) } else { [IO.File]::Delete($p) }
        return
    }
    $acl = Get-Acl -LiteralPath $p
    Save-RfBackup $p $acl.Sddl
    if ($RfTrusted -notcontains $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value) { $acl.SetOwner([Security.Principal.SecurityIdentifier]'S-1-5-32-544') }
    $mask = if ($Item.PSObject.Properties['Mask']) { [int64]$Item.Mask } else { $RfWriteMask }
    $wasNull = $null -eq (New-Object Security.AccessControl.RawSecurityDescriptor($acl.GetSecurityDescriptorBinaryForm(), 0)).DiscretionaryAcl
    foreach ($r in @($acl.GetAccessRules($true, $false, [Security.Principal.SecurityIdentifier]))) {
        if ($r.AccessControlType -eq 'Allow' -and $RfTrusted -notcontains $r.IdentityReference.Value -and ([int64][int]$r.FileSystemRights -band $mask)) {
            [void]$acl.RemoveAccessRuleSpecific($r)
        }
    }
    $sd = New-Object Security.AccessControl.RawSecurityDescriptor($acl.GetSecurityDescriptorBinaryForm(), 0)
    $owner = New-Object byte[] $sd.Owner.BinaryLength; $sd.Owner.GetBinaryForm($owner, 0)
    $protect = $acl.AreAccessRulesProtected
    if ($wasNull) {
        $fresh = New-Object Security.AccessControl.DirectorySecurity
        foreach ($a in @($Item.Aces)) {
            $w = ConvertTo-RfRule $a
            $inh = if ($i.PSIsContainer) { $w.Inherit } else { 0 }
            if (-not $i.PSIsContainer -and ($w.Propagate -band 2)) { continue }
            $fresh.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule([Security.Principal.SecurityIdentifier]$w.Sid,
                [Security.AccessControl.FileSystemRights][int]$w.Rights, [Security.AccessControl.InheritanceFlags]$inh, [Security.AccessControl.PropagationFlags]$(if ($i.PSIsContainer) { $w.Propagate } else { 0 }), 'Allow')))
        }
        $fsd = New-Object Security.AccessControl.RawSecurityDescriptor($fresh.GetSecurityDescriptorBinaryForm(), 0)
        $dacl = New-Object byte[] $fsd.DiscretionaryAcl.BinaryLength; $fsd.DiscretionaryAcl.GetBinaryForm($dacl, 0); $protect = $true
    } else {
        $dacl = New-Object byte[] $sd.DiscretionaryAcl.BinaryLength; $sd.DiscretionaryAcl.GetBinaryForm($dacl, 0)
    }
    Add-RfNative
    $rc = [RelianFolders.NativeDir]::SetObjectSecurity($p, $owner, $dacl, $protect, $false)
    if ($rc -eq -1) { throw "$p became a link; not repaired" }
    if ($rc -eq -3) { throw "$p became a hard link; not repaired" }
    if ($rc -ne 0) { throw "repairing $p failed ($rc)" }
}
function Invoke-RfRun {
    param($Spec, [string]$Mode)
    $name = 'Relian Managed - Folders'
    if ($Mode -eq 'Uninstall') {
        Remove-RfMarker
        $left = [string](Get-RfMarker)
        $st = if ($left) { "marker still $left" } else { 'marker removed; folders kept' }
        return [pscustomobject]@{ Code = $(if ($left) { 1 } else { 0 }); Output = (ConvertTo-Json -Compress @{ package = $name; version = $Spec.version; mode = $Mode; status = $st }) }
    }
    $listed = @($Spec.folders | ForEach-Object { [string]$_.path })
    $rows = [Collections.Generic.List[object]]::new(); $ok = $true; $changed = $false; $failed = @(); $locked = $false; $lock = $null
    foreach ($f in @($Spec.folders)) {
        $row = [ordered]@{ path = $f.path; problems = @(); fixed = @(); skipped = @(); findings = @(); error = $null }
        try {
            $parent = @($failed | Where-Object { $f.path.StartsWith($_ + '\', [StringComparison]::OrdinalIgnoreCase) })
            if ($parent.Count) { throw "parent $($parent[0]) failed; not created" }
            if ($Mode -eq 'Apply') { $lock = Lock-RfPath $f.path; $locked = $true }
            $state = Get-RfState $f.path
            if ($locked -and $state.Exists -and -not $lock.Pinned) { throw "$($f.path) appeared while this ran; not changed" }
            $problems = @(Test-RfCompliance $f $state)
            if ($problems.Count -and $Mode -eq 'Apply' -and -not ($state.Exists -and ($state.IsLink -or -not $state.IsDirectory))) {
                $plan = Get-RfPlan $f $state
                $plan | Add-Member -NotePropertyName Hidden -NotePropertyValue $f.hidden
                if ($state.Exists) { Save-RfBackup $f.path $state.Sddl }
                Set-RfFolder $f.path $plan (-not $state.Exists)
                $changed = $true; $row.fixed = $problems; $row.skipped = @($plan.Skipped)
                $state = Get-RfState $f.path
                $problems = @(Test-RfCompliance $f $state)
            }
            if ($state.Exists -and -not $state.IsLink -and $state.IsDirectory -and ($Mode -ne 'Detect' -or $f.descendants -eq 'fix')) {
                $items = @(Get-RfChildFindings $f $listed)
                if ($f.descendants -eq 'fix') {
                    if ($Mode -eq 'Apply' -and @($items | Where-Object Fixable).Count) {
                        foreach ($it in @($items | Where-Object Fixable)) {
                            try { Repair-RfChild $it; $row.fixed += "$($it.Path) $($it.Why)" } catch { $row.fixed += "$($it.Path) not repaired: $($_.Exception.Message)" }
                        }
                        $changed = $true
                        $items = @(Get-RfChildFindings $f $listed)
                    }
                    $unsafe = @($items | Where-Object Blocking).Count
                    if ($unsafe) { $problems += "unsafe contents: $unsafe" }
                }
                $row.findings = @($items | Select-Object -First 10 | ForEach-Object { "$($_.Path) $($_.Why)" })
            }
            $row.problems = $problems
        } catch {
            $row.error = $_.Exception.Message; $problems = @('error')
        } finally {
            if ($locked) { Unlock-RfPath $lock; $locked = $false }
        }
        if ($problems.Count) { $ok = $false; if ($Mode -eq 'Apply') { $failed += $f.path } }
        $rows.Add([pscustomobject]$row)
    }
    $marker = [string](Get-RfMarker)
    if ($Mode -eq 'Detect') {
        if ($ok -and $marker -eq $Spec.version) { return [pscustomobject]@{ Code = 0; Output = "$name $($Spec.version)" } }
        return [pscustomobject]@{ Code = 1; Output = @() }
    }
    if ($Mode -eq 'Apply' -and $ok -and $marker -ne $Spec.version) { Set-RfMarker $Spec.version; $marker = [string](Get-RfMarker); $changed = $true }
    $good = $ok -and $marker -eq $Spec.version
    $status = if ($good -and $changed) { 'fixed' } elseif ($good) { 'compliant' } elseif ($Mode -eq 'Apply') { 'failed' } else { 'drift' }
    $line = ConvertTo-Json -Compress -Depth 5 ([ordered]@{ package = $name; version = $Spec.version; mode = $Mode; status = $status; marker = $marker; folders = @($rows) })
    $logRow = @($rows | Where-Object { $_.path -eq $RfLogDir })
    if ($Mode -eq 'Apply' -and $logRow.Count -and -not @($logRow[0].problems).Count -and -not $logRow[0].error) { Write-RfLog $line }
    [pscustomobject]@{ Code = $(if ($good) { 0 } else { 1 }); Output = $line }
}
if ($env:RELIAN_DEPLOY_TEST -eq '1') { return }
if ([string]::IsNullOrWhiteSpace($PinVersion)) { Write-Output '{"package":"Relian Managed - Folders","status":"off"}'; exit 0 }
try {
    if (-not $SpecJson) { $SpecJson = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'folders.json') -Raw -Encoding UTF8 }
    $spec = Read-RfSpec $SpecJson
    $run = switch ($Action) {
        'Install' { if (@('Apply', 'Report') -ccontains $Mode) { $Mode } else { throw 'Mode must be Apply or Report' } }
        'Detect' { 'Detect' }
        'Uninstall' { 'Uninstall' }
        default { throw 'Action must be Install, Detect or Uninstall' }
    }
    $result = Invoke-RfRun $spec $run
    foreach ($o in @($result.Output)) { Write-Output $o }
    exit $result.Code
} catch {
    if ($Action -ne 'Detect') { Write-Output (ConvertTo-Json -Compress @{ package = 'Relian Managed - Folders'; status = 'failed'; error = $_.Exception.Message }) }
    exit 1
}
