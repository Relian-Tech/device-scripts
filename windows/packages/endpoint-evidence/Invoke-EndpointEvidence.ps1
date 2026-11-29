[CmdletBinding()]
param(
    [string]$DeploymentType,
    [string]$Action,
    [string]$PinVersion,
    [string]$Sections = 'all',
    [string]$AppRegex = '',
    [string]$ShortcutRegex = '',
    [string]$ClickOnceRegex = '',
    [string]$Paths = ''
)
$ProgressPreference = 'SilentlyContinue'
$script:EeSectionNames = @('Start', 'Outlook', 'Edge', 'Session', 'Cis', 'Apps', 'Intune', 'Edition', 'Taskbar', 'DefaultApps',
    'QuietWindows', 'Notifications', 'Acrobat', 'EdgeExtras', 'OneDrive', 'Drives', 'Join', 'OfficeLicence', 'Kfm', 'UserPrt')
$script:EeOptInSections = @('UserPrt')
$script:EeUserPrtSeconds = 30
$script:EeKfmMaxEntries = 50000
$script:EeKfmSeconds = 20
$script:EeWatchedTypes = @('.pdf', 'http', 'https', 'mailto')
$script:EeProgramData = $env:ProgramData
$script:EePublic = $env:PUBLIC
$script:EeBudgetSeconds = 90
$script:EeClock = [Diagnostics.Stopwatch]::StartNew()
$HKLM = 'HKEY_LOCAL_MACHINE'
function Protect-EeText {
    param([AllowEmptyString()][string]$Text, [int]$Max = 160)
    if ($Text -match '(?i)password|secret|token|credential|bearer|api.?key') { return '[sensitive value omitted]' }
    $t = ($Text -replace '[\x00-\x1F]', ' ').Trim()
    if ($t.Length -gt $Max) { return $t.Substring(0, $Max) + '[clipped]' }
    return $t
}
function Get-EeValues {
    param([string]$Path)
    $r = [ordered]@{}
    $key = Get-Item -LiteralPath ('Registry::' + $Path) -ErrorAction SilentlyContinue
    if (-not $key) { return $r }
    foreach ($n in $key.GetValueNames()) { $r[$n] = $key.GetValue($n, $null, 'DoNotExpandEnvironmentNames') }
    return $r
}
function Get-EeSubKeys {
    param([string]$Path)
    $key = Get-Item -LiteralPath ('Registry::' + $Path) -ErrorAction SilentlyContinue
    if (-not $key) { return @() }
    return @($key.GetSubKeyNames())
}
function ConvertTo-EeValue {
    param($Value, [int]$Max = 160)
    if ($Value -is [string]) { return Protect-EeText $Value -Max $Max }
    if ($Value -is [byte[]]) { return "$($Value.Length) bytes" }
    if ($Value -is [array]) { return Protect-EeText (($Value | ForEach-Object { [string]$_ }) -join '|') -Max $Max }
    return $Value
}
function Get-EeTree {
    param([string]$Path, [int]$Max = 40, [string]$Prefix = '', $Out)
    if ($null -eq $Out) { $Out = [ordered]@{} }
    $values = Get-EeValues $Path
    foreach ($n in @($values.Keys)) {
        if ($Out.Count -ge $Max) { $Out['_truncated'] = $true; return $Out }
        $label = $n; if (-not $label) { $label = '(default)' }
        $value = '[sensitive value omitted]'
        if ((Protect-EeText $label) -ne $value) { $value = ConvertTo-EeValue $values[$n] }
        $Out[$Prefix + $label] = $value
    }
    foreach ($s in @(Get-EeSubKeys $Path)) {
        [void](Get-EeTree -Path "$Path\$s" -Max $Max -Prefix "$Prefix$s\" -Out $Out)
    }
    return $Out
}
function Get-EeValue { param([string]$Path, [string]$Name) $v = Get-EeValues $Path; if ($v.Contains($Name)) { return $v[$Name] } return $null }
function Get-EeUsers {
    foreach ($sid in @(Get-EeSubKeys 'HKEY_USERS' | Where-Object { $_ -match '^S-1-(5-21|12-1)-[\d-]+$' })) {
        $profilePath = [string](Get-EeValue "$HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\$sid" 'ProfileImagePath')
        if ($profilePath) { $profilePath = [Environment]::ExpandEnvironmentVariables($profilePath) }
        $name = $sid
        if ($profilePath) { $name = Split-Path -Leaf $profilePath }
        [pscustomobject]@{ Sid = $sid; Name = $name; Profile = $profilePath; Hive = "HKEY_USERS\$sid" }
    }
}
function Test-EeDir { param([string]$Path) return ($Path -and [IO.Directory]::Exists($Path)) }
function Test-EeLocalPath { param([string]$Path) return ($Path -and $Path -notmatch '^[\\/]{2}') }
function Get-EeFileNames {
    param([string]$Dir, [string]$Regex, [switch]$Recurse)
    if (-not $Regex -or -not (Test-EeDir $Dir)) { return @() }
    $files = @(Get-ChildItem -LiteralPath $Dir -File -Recurse:$Recurse -ErrorAction SilentlyContinue | Where-Object { $_.Extension -match '^\.(lnk|rdp|appref-ms)$' })
    return @($files | Where-Object { $_.BaseName -match $Regex } | ForEach-Object { $_.Name } | Sort-Object -Unique)
}
function ConvertFrom-EeStartPins {
    param([AllowEmptyString()][string]$Json)
    if (-not $Json) { return $null }
    try { $p = $Json | ConvertFrom-Json } catch { return [ordered]@{ status = 'invalidJson'; length = $Json.Length } }
    $pins = @()
    if ($p.PSObject.Properties['pinnedList']) {
        $pins = @($p.pinnedList | ForEach-Object { foreach ($prop in $_.PSObject.Properties) { [string]$prop.Value } })
    }
    $text = $pins -join '|'
    return [ordered]@{
        count = $pins.Count
        storePinned = ($text -match '(?i)Microsoft\.WindowsStore')
        outlookClassicPinned = ($text -match '(?i)Outlook \(classic\)|\\Outlook\.lnk|OUTLOOK\.EXE')
        newOutlookPinned = ($text -match '(?i)Microsoft\.OutlookForWindows')
        pins = @($pins | ForEach-Object { Protect-EeText ($_ -replace '^.*\\', '') -Max 60 })
    }
}
function Get-EeStart {
    $pm = "$HKLM\SOFTWARE\Microsoft\PolicyManager\current"
    $r = [ordered]@{
        devicePolicy = ConvertFrom-EeStartPins ([string](Get-EeValue "$pm\device\Start" 'ConfigureStartPins'))
        gpoPolicy = ConvertFrom-EeStartPins ([string](Get-EeValue "$HKLM\SOFTWARE\Policies\Microsoft\Windows\Explorer" 'ConfigureStartPins'))
        allUsersShortcuts = @()
        users = @()
    }
    $names = '^Outlook( \(classic\)| \(new\))?$'
    $r.allUsersShortcuts = @(Get-EeFileNames (Join-Path $script:EeProgramData 'Microsoft\Windows\Start Menu\Programs') $names)
    foreach ($u in @(Get-EeUsers)) {
        $row = [ordered]@{ user = $u.Name; policy = ConvertFrom-EeStartPins ([string](Get-EeValue "$pm\$($u.Sid)\Start" 'ConfigureStartPins')); shortcuts = @() }
        if ($u.Profile) { $row.shortcuts = @(Get-EeFileNames (Join-Path $u.Profile 'AppData\Roaming\Microsoft\Windows\Start Menu\Programs') $names) }
        $r.users += $row
    }
    return $r
}
function Get-EeOutlook {
    $users = @()
    foreach ($u in @(Get-EeUsers)) {
        $users += [ordered]@{
            user = $u.Name
            outlookPolicy = Get-EeTree "$($u.Hive)\Software\Policies\Microsoft\Office\16.0\Outlook"
            commonPolicy = Get-EeTree "$($u.Hive)\Software\Policies\Microsoft\Office\16.0\Common"
            useNewOutlook = Get-EeValue "$($u.Hive)\Software\Microsoft\Office\16.0\Outlook\Preferences" 'UseNewOutlook'
            hideNewOutlookToggle = Get-EeValue "$($u.Hive)\Software\Microsoft\Office\16.0\Outlook\Options\General" 'HideNewOutlookToggle'
        }
    }
    return [ordered]@{ users = $users }
}
function Get-EeEdge {
    $edge = "$HKLM\SOFTWARE\Policies\Microsoft\Edge"
    $values = Get-EeValues $edge
    $r = [ordered]@{ policyValueCount = $values.Count }
    foreach ($n in @('HideFirstRunExperience', 'AutoImportAtFirstRun', 'NonMicrosoftAccountSignInEnabled', 'RestoreOnStartup', 'ExtensionManifestV2Availability')) {
        $r[$n] = $null; if ($values.Contains($n)) { $r[$n] = ConvertTo-EeValue $values[$n] }
    }
    $settings = [ordered]@{}
    if ($values.Contains('ExtensionSettings')) {
        try {
            $json = [string]$values['ExtensionSettings'] | ConvertFrom-Json
            foreach ($p in $json.PSObject.Properties) {
                $mode = $null; $bar = $null
                if ($p.Value.PSObject.Properties['installation_mode']) { $mode = [string]$p.Value.installation_mode }
                if ($p.Value.PSObject.Properties['toolbar_state']) { $bar = [string]$p.Value.toolbar_state }
                $settings[$p.Name] = [ordered]@{ mode = $mode; toolbar = $bar }
            }
        } catch { $settings['_error'] = 'invalidJson' }
    }
    foreach ($id in @(Get-EeSubKeys "$edge\ExtensionSettings")) {
        $v = Get-EeValues "$edge\ExtensionSettings\$id"
        $settings[$id] = [ordered]@{ mode = $v['installation_mode']; toolbar = $v['toolbar_state'] }
    }
    $r.extensionSettings = $settings
    $force = Get-EeValues "$edge\ExtensionInstallForcelist"
    $r.forcelist = @($force.Values | ForEach-Object { ([string]$_ -split ';')[0] })
    $r.users = @()
    foreach ($u in @(Get-EeUsers)) {
        if (-not $u.Profile) { continue }
        $root = Join-Path $u.Profile 'AppData\Local\Microsoft\Edge\User Data'
        if ( -not (Test-EeDir $root)) { continue }
        $profiles = [ordered]@{}
        foreach ($d in @(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^(Default|Profile \d+)$' })) {
            $ext = Join-Path $d.FullName 'Extensions'
            $profiles[$d.Name] = @()
            if (Test-EeDir $ext) { $profiles[$d.Name] = @(Get-ChildItem -LiteralPath $ext -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^[a-p]{32}$' } | ForEach-Object Name) }
        }
        $r.users += [ordered]@{ user = $u.Name; installedExtensions = $profiles }
    }
    return $r
}
function Get-EeSession {
    $users = @()
    foreach ($u in @(Get-EeUsers)) {
        $users += [ordered]@{
            user = $u.Name
            restartApps = Get-EeValue "$($u.Hive)\Software\Microsoft\Windows NT\CurrentVersion\Winlogon" 'RestartApps'
            persistBrowsers = Get-EeValue "$($u.Hive)\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" 'PersistBrowsers'
        }
    }
    return [ordered]@{ users = $users }
}
function ConvertFrom-EeFileTime {
    param($Value)
    if ($null -eq $Value) { return $null }
    try { return [DateTime]::FromFileTimeUtc([int64]$Value).ToString('o') } catch { return [string]$Value }
}
function Get-EeCis {
    $sys = Get-EeValues "$HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System"
    $caption = [string]$sys['LegalNoticeCaption']; $text = [string]$sys['LegalNoticeText']
    $lapsCsp = Get-EeValues "$HKLM\SOFTWARE\Microsoft\Policies\LAPS"
    $lapsGpo = Get-EeValues "$HKLM\SOFTWARE\Policies\Microsoft Windows\LAPS"
    $state = Get-EeValues "$HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\LAPS\State"
    $policy = $lapsCsp; $source = 'csp'
    if ($lapsCsp.Count -eq 0) { $policy = $lapsGpo; $source = 'gpo' }
    if ($policy.Count -eq 0) { $source = $null }
    return [ordered]@{
        legalNotice = [ordered]@{ caption = (Protect-EeText $caption -Max 80); textLength = $text.Length }
        laps = [ordered]@{
            policySource = $source
            backupDirectory = $policy['BackupDirectory']
            passwordAgeDays = $policy['PasswordAgeDays']
            lastPasswordUpdate = ConvertFrom-EeFileTime $state['LastPasswordUpdateTime']
        }
        rdp = [ordered]@{
            fDenyTSConnections = Get-EeValue "$HKLM\SYSTEM\CurrentControlSet\Control\Terminal Server" 'fDenyTSConnections'
            policyDeny = Get-EeValue "$HKLM\SOFTWARE\Policies\Microsoft\Windows NT\Terminal Services" 'fDenyTSConnections'
        }
    }
}
function Get-EeApps {
    param([string]$AppRegex, [string]$ShortcutRegex, [string]$ClickOnceRegex, [string]$Paths)
    $r = [ordered]@{ installed = @(); paths = [ordered]@{}; shortcuts = @(); clickOnce = @() }
    $users = @(Get-EeUsers)
    if ($AppRegex) {
        $roots = @(
            @{ scope = 'machine'; path = "$HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall" }
            @{ scope = 'machine32'; path = "$HKLM\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall" }
        ) + @($users | ForEach-Object { @{ scope = $_.Name; path = "$($_.Hive)\Software\Microsoft\Windows\CurrentVersion\Uninstall" } })
        foreach ($root in $roots) {
            foreach ($k in @(Get-EeSubKeys $root.path)) {
                $v = Get-EeValues "$($root.path)\$k"
                $name = [string]$v['DisplayName']
                if ($name -and $name -match $AppRegex) { $r.installed += [ordered]@{ name = (Protect-EeText $name -Max 80); version = [string]$v['DisplayVersion']; scope = $root.scope } }
            }
        }
    }
    foreach ($p in @($Paths -split '\|' | Where-Object { $_.Trim() })) { $r.paths[$p.Trim()] = Test-Path -LiteralPath $p.Trim() }
    if ($ShortcutRegex) {
        $dirs = @(
            @{ where = 'publicDesktop'; dir = (Join-Path $script:EePublic 'Desktop'); recurse = $false }
            @{ where = 'allUsersStartMenu'; dir = (Join-Path $script:EeProgramData 'Microsoft\Windows\Start Menu\Programs'); recurse = $true }
        )
        foreach ($u in @($users | Where-Object { $_.Profile })) {
            $dirs += @{ where = "$($u.Name):desktop"; dir = (Join-Path $u.Profile 'Desktop'); recurse = $false }
            $dirs += @{ where = "$($u.Name):startMenu"; dir = (Join-Path $u.Profile 'AppData\Roaming\Microsoft\Windows\Start Menu\Programs'); recurse = $true }
            if (Test-EeDir $u.Profile) {
                foreach ($od in @(Get-ChildItem -LiteralPath $u.Profile -Directory -Filter 'OneDrive*' -ErrorAction SilentlyContinue)) {
                    $dirs += @{ where = "$($u.Name):oneDriveDesktop"; dir = (Join-Path $od.FullName 'Desktop'); recurse = $false }
                }
            }
        }
        foreach ($d in $dirs) {
            $names = @(Get-EeFileNames $d.dir $ShortcutRegex -Recurse:$d.recurse)
            if ($names.Count) { $r.shortcuts += [ordered]@{ where = $d.where; names = @($names | ForEach-Object { Protect-EeText $_ -Max 80 }) } }
        }
    }
    if ($ClickOnceRegex) {
        foreach ($u in @($users | Where-Object { $_.Profile })) {
            $apps = Join-Path $u.Profile 'AppData\Local\Apps\2.0'
            if (-not (Test-EeDir $apps)) { continue }
            $names = @(Get-ChildItem -LiteralPath $apps -Directory -ErrorAction SilentlyContinue | ForEach-Object { Get-ChildItem -LiteralPath $_.FullName -Directory -ErrorAction SilentlyContinue } |
                    ForEach-Object { Get-ChildItem -LiteralPath $_.FullName -Directory -ErrorAction SilentlyContinue } |
                    Where-Object { $_.Name -match $ClickOnceRegex } | ForEach-Object { ($_.Name -split '_')[0] } | Sort-Object -Unique)
            if ($names.Count) { $r.clickOnce += [ordered]@{ user = $u.Name; names = $names } }
        }
    }
    return $r
}
function Read-EeTail {
    param([string]$Path, [int]$MaxBytes = 2097152)
    $s = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    try {
        $start = [Math]::Max(0L, $s.Length - $MaxBytes)
        [void]$s.Seek($start, [IO.SeekOrigin]::Begin)
        $buf = [byte[]]::new([int]($s.Length - $start))
        $n = $s.Read($buf, 0, $buf.Length)
        return [Text.Encoding]::UTF8.GetString($buf, 0, $n)
    } finally { $s.Dispose() }
}
function Select-EeLogLines {
    param([AllowEmptyString()][string]$Text, [string]$Regex, [int]$Max = 8)
    $out = @()
    foreach ($m in [regex]::Matches($Text, '<!\[LOG\[(.*?)\]LOG\]!><time="([\d:.]+)[^"]*" date="([\d-]+)"', 'Singleline')) {
        if ($m.Groups[1].Value -match $Regex) { $out += ($m.Groups[3].Value + ' ' + $m.Groups[2].Value.Split('.')[0] + ' ' + (Protect-EeText $m.Groups[1].Value -Max 200)) }
    }
    return @($out | Select-Object -Last $Max)
}
$script:EeEnforcementStates = @{ 1000 = 'Success'; 1003 = 'SuccessFastNotify'; 2000 = 'InProgress'; 2008 = 'InProgressPendingReboot'; 3000 = 'RequirementsNotMet'; 4000 = 'Unknown'
    5000 = 'Error'; 5003 = 'ErrorDownloadingContent'; 5006 = 'ErrorConflictsPreventInstallation'; 5999 = 'ErrorWithImmediateRetry'; 6000 = 'NotAttempted'; 6002 = 'NotAttemptedPendingReboot' }
$script:EeComplianceStates = @{ 1 = 'Installed'; 2 = 'NotInstalled'; 4 = 'Error'; 5 = 'Unknown'; 100 = 'Cleanup' }
function Get-EeWin32StateName {
    param([hashtable]$Map, $Code)
    if ($null -eq $Code) { return 'noStateMessage' }
    if ($Map.ContainsKey([int]$Code)) { return $Map[[int]$Code] }
    return "code$([int]$Code)"
}
function Read-EeWin32Message {
    param([string]$AppKey, [string]$Name)
    $raw = Get-EeValue "$AppKey\$Name" $Name
    if ($null -eq $raw) { $raw = Get-EeValue $AppKey $Name }
    if (-not $raw) { return $null }
    try { return ([string]$raw | ConvertFrom-Json) } catch { return $null }
}
function Get-EeIntune {
    param([string]$AppRegex)
    $logs = Join-Path $script:EeProgramData 'Microsoft\IntuneManagementExtension\Logs'
    $r = [ordered]@{ imeLogLastWrite = $null; appWorkloadLastWrite = $null; win32Apps = [ordered]@{}; failed = @(); logMatches = @() }
    foreach ($pair in @(@('imeLogLastWrite', 'IntuneManagementExtension.log'), @('appWorkloadLastWrite', 'AppWorkload.log'))) {
        $f = Join-Path $logs $pair[1]
        if ([IO.File]::Exists($f)) { $r[$pair[0]] = [IO.File]::GetLastWriteTimeUtc($f).ToString('o') }
    }
    $w = "$HKLM\SOFTWARE\Microsoft\IntuneManagementExtension\Win32Apps"
    $rows = @()
    foreach ($scope in @(Get-EeSubKeys $w | Where-Object { $_ -match '^(S-1-[\d-]+|[0-9a-fA-F]{8}-[0-9a-fA-F-]{27})$' })) {
        foreach ($app in @(Get-EeSubKeys "$w\$scope" | Where-Object { $_ -match '^[0-9a-f]{8}-[0-9a-f-]{27}_\d+$' })) {
            $enf = Read-EeWin32Message "$w\$scope\$app" 'EnforcementStateMessage'
            $cmp = Read-EeWin32Message "$w\$scope\$app" 'ComplianceStateMessage'
            $code = $null; $stateName = 'noStateMessage'
            if ($enf) { $stateName = Get-EeWin32StateName $script:EeEnforcementStates $enf.EnforcementState; $code = $enf.ErrorCode }
            $failed = [bool]($enf -and (([int]$enf.EnforcementState -ge 5000 -and [int]$enf.EnforcementState -lt 6000) -or ($null -ne $code -and [int64]$code -ne 0)))
            $rows += [pscustomobject]@{ App = ($app -split '_')[0]; Rev = [int]($app -split '_')[1]; Scope = $scope; State = $stateName; Code = $code; Failed = $failed
                Compliance = $(if ($cmp) { Get-EeWin32StateName $script:EeComplianceStates $cmp.ComplianceState } else { $null }) }
        }
    }
    $states = @{}
    foreach ($g in @($rows | Group-Object App)) {
        $top = @($g.Group | Sort-Object @{ Expression = 'Rev'; Descending = $true }, @{ Expression = 'Failed'; Descending = $true })[0]
        $states[$top.State] = 1 + [int]$states[$top.State]
        if ($top.Failed) {
            $r.failed += [ordered]@{ app = $top.App; revision = $top.Rev; state = $top.State; errorCode = $top.Code; compliance = $top.Compliance; userScopes = @($g.Group | Select-Object -ExpandProperty Scope -Unique).Count }
        }
    }
    foreach ($k in @($states.Keys | Sort-Object)) { $r.win32Apps[$k] = $states[$k] }
    if ($AppRegex) {
        foreach ($name in @('AppWorkload.log', 'IntuneManagementExtension.log')) {
            $f = Join-Path $logs $name
            if (-not [IO.File]::Exists($f)) { continue }
            $lines = @(Select-EeLogLines (Read-EeTail $f) $AppRegex)
            if ($lines.Count) { $r.logMatches = $lines; $r.logFile = $name; break }
        }
    }
    return $r
}
function Get-EePolicy {
    param([string]$Path, [string[]]$Names)
    $values = Get-EeValues $Path
    $r = [ordered]@{}
    foreach ($n in @($values.Keys)) {
        if ($n -match '_(ProviderSet|WinningProvider|LastWrite|ADMXInstanceData)$') { continue }
        if ($Names -and $Names -notcontains $n) { continue }
        $r[$n] = ConvertTo-EeValue $values[$n]
    }
    return $r
}
function Get-EeEdition {
    $v = Get-EeValues "$HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion"
    return [ordered]@{ editionId = $v['EditionID']; installationType = $v['InstallationType']; displayVersion = $v['DisplayVersion']; build = $v['CurrentBuildNumber']; ubr = $v['UBR'] }
}
function ConvertFrom-EeTaskbarLayout {
    param([AllowEmptyString()][string]$Xml)
    if (-not $Xml) { return $null }
    $r = [ordered]@{ length = $Xml.Length; taskbar = ($Xml -match '(?i)TaskbarPinList'); pinListPlacement = $null; pinGeneration = $null; pins = @() }
    if ($Xml -match '(?i)PinListPlacement\s*=\s*"([^"]*)"') { $r.pinListPlacement = $Matches[1] }
    if ($Xml -match '(?i)PinGeneration\s*=\s*"([^"]*)"') { $r.pinGeneration = $Matches[1] }
    foreach ($m in [regex]::Matches($Xml, '(?i)(DesktopApplicationLinkPath|DesktopApplicationID|AppUserModelID)\s*=\s*"([^"]*)"')) {
        $r.pins += Protect-EeText ($m.Groups[2].Value -replace '^.*\\', '') -Max 60
    }
    return $r
}
function Get-EeTaskbar {
    $pm = "$HKLM\SOFTWARE\Microsoft\PolicyManager\current"
    $r = [ordered]@{
        devicePolicy = ConvertFrom-EeTaskbarLayout ([string](Get-EeValue "$pm\device\Start" 'StartLayout'))
        gpoPolicy = Get-EePolicy "$HKLM\SOFTWARE\Policies\Microsoft\Windows\Explorer" @('LockedStartLayout', 'StartLayoutFile')
        hideTaskViewButton = Get-EeValue "$pm\device\Start" 'HideTaskViewButton'
        users = @()
    }
    foreach ($u in @(Get-EeUsers)) {
        $row = [ordered]@{ user = $u.Name; policy = ConvertFrom-EeTaskbarLayout ([string](Get-EeValue "$pm\$($u.Sid)\Start" 'StartLayout')); pinned = @() }
        if ($u.Profile) { $row.pinned = @(Get-EeFileNames (Join-Path $u.Profile 'AppData\Roaming\Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar') '.' | ForEach-Object { Protect-EeText $_ -Max 60 }) }
        $r.users += $row
    }
    return $r
}
function ConvertFrom-EeAssociations {
    param([byte[]]$Bytes)
    $text = [Text.Encoding]::UTF8.GetString($Bytes)
    if ($Bytes.Length -ge 2 -and $Bytes[0] -eq 0xFF -and $Bytes[1] -eq 0xFE) { $text = [Text.Encoding]::Unicode.GetString($Bytes) }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $hash = -join ($sha.ComputeHash($Bytes)[0..7] | ForEach-Object { $_.ToString('x2') }) } finally { $sha.Dispose() }
    $r = [ordered]@{ sha256Prefix = $hash; count = 0; suggested = 0; watched = [ordered]@{} }
    foreach ($m in [regex]::Matches($text, '(?i)<Association\b[^>]*>')) {
        $r.count++
        $tag = $m.Value
        if ($tag -match '(?i)\bSuggested\s*=\s*"true"') { $r.suggested++ }
        if ($tag -match '(?i)\bIdentifier\s*=\s*"([^"]*)"' -and $script:EeWatchedTypes -contains $Matches[1].ToLowerInvariant()) {
            $id = $Matches[1].ToLowerInvariant()
            if ($tag -match '(?i)\bProgId\s*=\s*"([^"]*)"') { $r.watched[$id] = Protect-EeText $Matches[1] -Max 60 }
        }
    }
    return $r
}
function Get-EeDefaultApps {
    $r = [ordered]@{ mdmPolicy = $null; gpoPolicy = $null; users = @() }
    $b64 = [string](Get-EeValue "$HKLM\SOFTWARE\Microsoft\PolicyManager\current\device\ApplicationDefaults" 'DefaultAssociationsConfiguration')
    if ($b64) {
        try { $r.mdmPolicy = ConvertFrom-EeAssociations ([Convert]::FromBase64String($b64)) } catch { $r.mdmPolicy = [ordered]@{ status = 'invalidBase64'; length = $b64.Length } }
    }
    $file = [string](Get-EeValue "$HKLM\SOFTWARE\Policies\Microsoft\Windows\System" 'DefaultAssociationsConfiguration')
    if ($file) {
        $r.gpoPolicy = [ordered]@{ path = Protect-EeText $file -Max 120; readable = $false }
        if ((Test-EeLocalPath $file) -and [IO.File]::Exists($file) -and [IO.FileInfo]::new($file).Length -lt 1MB) {
            $r.gpoPolicy = ConvertFrom-EeAssociations ([IO.File]::ReadAllBytes($file))
            $r.gpoPolicy.path = Protect-EeText $file -Max 120
        }
    }
    foreach ($u in @(Get-EeUsers)) {
        $row = [ordered]@{ user = $u.Name }
        foreach ($t in $script:EeWatchedTypes) {
            $base = "$($u.Hive)\Software\Microsoft\Windows\Shell\Associations\UrlAssociations\$t"
            if ($t.StartsWith('.')) { $base = "$($u.Hive)\Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts\$t" }
            $progId = Get-EeValue "$base\UserChoice" 'ProgId'
            if (-not $progId) { $latest = Get-EeTree "$base\UserChoiceLatest" -Max 6; foreach ($k in @($latest.Keys)) { if ($k -match '(^|\\)ProgId$' -and $latest[$k]) { $progId = $latest[$k] } } }
            $row[$t] = $progId
        }
        $r.users += $row
    }
    return $r
}
function Get-EeQuietWindows {
    $pm = "$HKLM\SOFTWARE\Microsoft\PolicyManager\current"
    $r = [ordered]@{
        experiencePolicy = Get-EePolicy "$pm\device\Experience"
        cloudContentGpo = Get-EePolicy "$HKLM\SOFTWARE\Policies\Microsoft\Windows\CloudContent"
        startPolicy = Get-EePolicy "$pm\device\Start" @('HideRecommendedPersonalizedSites', 'HideRecommendedSection')
        users = @()
    }
    foreach ($u in @(Get-EeUsers)) {
        $cdm = [ordered]@{}
        $values = Get-EeValues "$($u.Hive)\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"
        foreach ($n in @($values.Keys | Where-Object { $_ -match '(Enabled|Allowed)$' } | Sort-Object)) { $cdm[$n] = ConvertTo-EeValue $values[$n] }
        $r.users += [ordered]@{
            user = $u.Name
            contentDelivery = $cdm
            engagement = Get-EePolicy "$($u.Hive)\Software\Microsoft\Windows\CurrentVersion\UserProfileEngagement"
            experiencePolicy = Get-EePolicy "$pm\$($u.Sid)\Experience"
            cloudContentGpo = Get-EePolicy "$($u.Hive)\Software\Policies\Microsoft\Windows\CloudContent"
        }
    }
    return $r
}
function Get-EeNotifications {
    $users = @()
    foreach ($u in @(Get-EeUsers)) {
        $apps = [ordered]@{}
        $settings = "$($u.Hive)\Software\Microsoft\Windows\CurrentVersion\Notifications\Settings"
        foreach ($k in @(Get-EeSubKeys $settings)) { $e = Get-EeValue "$settings\$k" 'Enabled'; if ($null -ne $e) { $apps[(Protect-EeText $k -Max 80)] = $e } }
        $users += [ordered]@{ user = $u.Name; toastEnabled = Get-EeValue "$($u.Hive)\Software\Microsoft\Windows\CurrentVersion\PushNotifications" 'ToastEnabled'; apps = $apps }
    }
    return [ordered]@{ users = $users }
}
function Get-EeAcrobat {
    $r = [ordered]@{}
    foreach ($product in @('Adobe Acrobat', 'Acrobat Reader')) {
        foreach ($root in @('SOFTWARE', 'SOFTWARE\WOW6432Node')) {
            $p = "$HKLM\$root\Policies\Adobe\$product\DC\FeatureLockDown"
            $t = Get-EeTree $p -Max 30
            $label = $product; if ($root -like '*WOW6432Node') { $label += ' (wow64)' }
            if ($t.Count) { $r[$label] = $t }
        }
    }
    return $r
}
$script:EeEdgeExtraNames = @('ShowPDFDefaultRecommendationsEnabled', 'ShowRecommendationsEnabled', 'DefaultBrowserSettingsCampaignEnabled', 'ShowMicrosoftRewards',
    'EdgeShoppingAssistantEnabled', 'NewTabPageContentEnabled', 'SpotlightExperiencesAndRecommendationsEnabled', 'WhatsNewPageForEntraProfilesEnabled',
    'DefaultPopupsSetting', 'ForceSync', 'SyncDisabled', 'BrowserSignin', 'OrganizationalBrandingOnWorkProfileUIEnabled', 'OrganizationLogoOverlayOnAppIconEnabled')
function Get-EeEdgeScope {
    param([string]$Path)
    $r = Get-EePolicy $Path $script:EeEdgeExtraNames
    foreach ($list in @('SyncTypesListDisabled', 'PopupsAllowedForUrls', 'PopupsBlockedForUrls')) {
        $v = Get-EeValues "$Path\$list"
        if ($v.Count) { $r[$list] = @($v.Values | ForEach-Object { [string]$_ }) }
    }
    $fav = [string](Get-EeValue $Path 'ManagedFavorites')
    if ($fav) {
        try {
            $parsed = $fav | ConvertFrom-Json
            $items = @($parsed)
            $top = @($items | Where-Object { $_.PSObject.Properties['toplevel_name'] } | ForEach-Object { [string]$_.toplevel_name })
            $r['ManagedFavorites'] = [ordered]@{ count = @($items | Where-Object { $_.PSObject.Properties['url'] -or $_.PSObject.Properties['children'] }).Count; topLevelName = $null }
            if ($top.Count) { $r['ManagedFavorites'].topLevelName = Protect-EeText $top[0] -Max 60 }
        } catch { $r['ManagedFavorites'] = [ordered]@{ status = 'invalidJson'; length = $fav.Length } }
    }
    return $r
}
function Get-EeEdgeExtras {
    $r = [ordered]@{ device = Get-EeEdgeScope "$HKLM\SOFTWARE\Policies\Microsoft\Edge"; users = @() }
    foreach ($u in @(Get-EeUsers)) {
        $p = Get-EeEdgeScope "$($u.Hive)\Software\Policies\Microsoft\Edge"
        if ($p.Count) { $r.users += [ordered]@{ user = $u.Name; policy = $p } }
    }
    return $r
}
function Get-EeAddressId {
    param([AllowEmptyString()][string]$Address)
    $a = ([string]$Address).Trim().ToLowerInvariant()
    if (-not $a) { return $null }
    $sha = [Security.Cryptography.SHA256]::Create()
    $hex = (($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($a)) | ForEach-Object { $_.ToString('x2') }) -join '').Substring(0, 12)
    $domain = $null; if ($a.Contains('@')) { $domain = Protect-EeText $a.Substring($a.LastIndexOf('@') + 1) -Max 80 }
    return [ordered]@{ domain = $domain; id = $hex }
}
function Hide-EeAddress { param($Value) if ($Value -is [string]) { return ($Value -replace '[^\s@|;,<>"'']+@[^\s|;,<>"'']+', '[email omitted]') } return $Value }
function Get-EeUrlParts {
    param([string]$Url)
    $u = $null
    if (-not [uri]::TryCreate($Url, [UriKind]::Absolute, [ref]$u)) { return [ordered]@{ urlHost = $null; urlPath = $null } }
    $path = [uri]::UnescapeDataString($u.AbsolutePath) -replace '^/personal/[^/]+', '/personal/[user]'
    return [ordered]@{ urlHost = $u.Host; urlPath = (Protect-EeText (Hide-EeAddress $path) -Max 120) }
}
function Get-EeAutoMount {
    param([string]$PolicyRoot)
    $r = [ordered]@{}
    $v = Get-EeValues "$PolicyRoot\TenantAutoMount"
    foreach ($n in @($v.Keys)) { $r[(Protect-EeText (Hide-EeAddress $n) -Max 60)] = Hide-EeAddress (ConvertTo-EeValue $v[$n] -Max 400) }
    return $r
}
function Get-EeOneDrivePolicy {
    param([string]$PolicyRoot, [int]$Max)
    $t = Get-EeTree $PolicyRoot -Max $Max
    foreach ($k in @($t.Keys | Where-Object { $_ -like 'TenantAutoMount\*' })) { $t.Remove($k) }
    return $t
}
function Get-EeOneDrive {
    $deviceRoot = "$HKLM\SOFTWARE\Policies\Microsoft\OneDrive"
    $r = [ordered]@{ devicePolicy = Get-EeOneDrivePolicy $deviceRoot -Max 30; autoMount = [ordered]@{ device = Get-EeAutoMount $deviceRoot }; users = @() }
    $policyTenants = @()
    $dv = Get-EeValues $deviceRoot
    if ($dv['KFMSilentOptIn']) { $policyTenants += [string]$dv['KFMSilentOptIn'] }
    $policyTenants += @((Get-EeValues "$deviceRoot\AllowTenantList").Values | ForEach-Object { [string]$_ }) + @((Get-EeValues "$deviceRoot\AllowTenantList").Keys)
    foreach ($u in @(Get-EeUsers)) {
        $accounts = "$($u.Hive)\Software\Microsoft\OneDrive\Accounts"
        $business = @()
        foreach ($k in @(Get-EeSubKeys $accounts | Where-Object { $_ -match '^Business\d+$' })) {
            $v = Get-EeValues "$accounts\$k"
            $tenant = [string]$v['ConfiguredTenantId']
            $match = $null; if ($policyTenants.Count -and $tenant) { $match = [bool]($policyTenants -contains $tenant) }
            $row = [ordered]@{ account = $k; tenantId = $tenant; tenantMatchesPolicy = $match; user = Get-EeAddressId ([string]$v['UserEmail']); signedIn = [bool]$v['UserEmail']; hasFolder = [bool]$v['UserFolder'] }
            foreach ($n in @($v.Keys | Where-Object { $_ -match '^(Kfm|FilesOnDemand|Timerautomount|AutoMount)|Error' })) { $row[$n] = Hide-EeAddress (ConvertTo-EeValue $v[$n]) }
            $business += $row
        }
        $folders = [ordered]@{}
        $shell = Get-EeValues "$($u.Hive)\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders"
        foreach ($pair in @(@('desktop', 'Desktop'), @('documents', 'Personal'), @('pictures', 'My Pictures'))) {
            $where = $null
            if ($shell.Contains($pair[1])) { $where = 'local'; if ([string]$shell[$pair[1]] -match '(?i)\\OneDrive') { $where = 'oneDrive' } }
            $folders[$pair[0]] = $where
        }
        $version = Get-EeValue "$($u.Hive)\Software\Microsoft\OneDrive" 'Version'
        if (-not $version -and $u.Profile) {
            $exe = Join-Path $u.Profile 'AppData\Local\Microsoft\OneDrive\OneDrive.exe'
            if ([IO.File]::Exists($exe)) { $version = [Diagnostics.FileVersionInfo]::GetVersionInfo($exe).FileVersion }
        }
        $libs = @()
        $prov = "$($u.Hive)\Software\SyncEngines\Providers\OneDrive"
        foreach ($id in @(Get-EeSubKeys $prov)) {
            $v = Get-EeValues "$prov\$id"
            $mount = [string]$v['MountPoint']; $leaf = $null; if ($mount) { $leaf = Protect-EeText (Hide-EeAddress (Split-Path -Leaf $mount.TrimEnd('\', '/'))) -Max 80 }
            $row = [ordered]@{ mount = $leaf; exists = (Test-EeDir ([Environment]::ExpandEnvironmentVariables($mount))); libraryType = (Protect-EeText ([string]$v['LibraryType']) -Max 40); shortcut = [bool](@($v.Keys) -match '(?i)shortcut') }
            foreach ($p in (Get-EeUrlParts ([string]$v['UrlNamespace'])).GetEnumerator()) { $row[$p.Key] = $p.Value }
            $libs += $row
        }
        $r.users += [ordered]@{
            user = $u.Name; version = (Protect-EeText (Hide-EeAddress ([string]$version)) -Max 40); policy = Get-EeOneDrivePolicy "$($u.Hive)\Software\Policies\Microsoft\OneDrive" -Max 20
            autoMount = Get-EeAutoMount "$($u.Hive)\Software\Policies\Microsoft\OneDrive"; business = $business; knownFolders = $folders; libraries = $libs
        }
    }
    return $r
}
function Invoke-EeNative {
    param([string]$Name, [string[]]$Arguments)
    $psi = [Diagnostics.ProcessStartInfo]::new((Join-Path $env:SystemRoot "System32\$Name.exe"))
    $psi.Arguments = ($Arguments -join ' ')
    $psi.RedirectStandardOutput = $true; $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $p = [Diagnostics.Process]::Start($psi)
    $out = $p.StandardOutput.ReadToEndAsync()
    if (-not $p.WaitForExit(20000)) { $p.Kill(); throw 'timeout' }
    if ($p.ExitCode -ne 0) { throw "exit $($p.ExitCode)" }
    return @($out.Result -split '\r?\n')
}
function Get-EeJoin {
    $device = [ordered]@{}
    try {
        $kv = @{}
        foreach ($line in @(Invoke-EeNative 'dsregcmd' @('/status'))) { if ($line -match '^\W*(\w+)\s*:\s*(\S.*?)\s*$' -and -not $kv.ContainsKey($Matches[1])) { $kv[$Matches[1]] = $Matches[2] } }
        foreach ($n in @('AzureAdJoined', 'EnterpriseJoined', 'DomainJoined', 'DomainName', 'TenantId')) { $device[$n] = $null; if ($kv.ContainsKey($n)) { $device[$n] = Protect-EeText $kv[$n] -Max 80 } }
        if (-not $kv.ContainsKey('AzureAdJoined')) { throw 'no device state in output' }
        $device.deviceIdPresent = $kv.ContainsKey('DeviceId')
    } catch { $device = [ordered]@{ status = 'unavailable'; error = $_.Exception.Message.Substring(0, [Math]::Min(40, $_.Exception.Message.Length)) } }
    $dc = [ordered]@{ status = 'notDomainJoined' }
    $domain = [string]$device['DomainName']
    if ($domain -match '^[A-Za-z0-9._-]{1,255}$') {
        try {
            $dc = [ordered]@{ name = $null; site = $null }
            foreach ($line in @(Invoke-EeNative 'nltest' @("/dsgetdc:$domain"))) {
                if ($line -match '^\s*DC:\s*\\\\(\S+)') { $dc.name = Protect-EeText $Matches[1] -Max 80 }
                if ($line -match '^\s*Dc Site Name:\s*(\S+)') { $dc.site = Protect-EeText $Matches[1] -Max 60 }
            }
        } catch { $dc = [ordered]@{ status = 'unavailable' } }
    }
    $users = @()
    foreach ($u in @(Get-EeUsers)) {
        $wj = @()
        $root = "$($u.Hive)\Software\Microsoft\Windows NT\CurrentVersion\WorkplaceJoin\JoinInfo"
        foreach ($k in @(Get-EeSubKeys $root)) {
            $v = Get-EeValues "$root\$k"
            $wj += [ordered]@{ user = Get-EeAddressId ([string]$v['UserEmail']); tenantId = (Protect-EeText (Hide-EeAddress ([string]$v['TenantId'])) -Max 60) }
        }
        $users += [ordered]@{ user = $u.Name; workplaceJoin = $wj }
    }
    return [ordered]@{ device = $device; dc = $dc; users = $users }
}
function Add-EeLicenceFields {
    param($Node, [string]$Prefix, $Out)
    if ($null -eq $Node -or $Out.Count -ge 20) { return }
    if ($Node -is [Management.Automation.PSCustomObject]) { foreach ($p in $Node.PSObject.Properties) { Add-EeLicenceFields $p.Value ($Prefix + '.' + $p.Name) $Out }; return }
    if ($Node -is [array]) { $i = 0; foreach ($e in $Node) { Add-EeLicenceFields $e ($Prefix + "[$i]") $Out; $i++ }; return }
    $s = [string]$Node
    if ($Node -is [datetime]) { $s = $Node.ToUniversalTime().ToString('o') }
    if ($Prefix -notmatch '(?i)[^.\]]*(product|sku|expir|licensetype|licensecategory|tenant|userid|email|upn|acid|status|issued)[^.\[]*$' -or $s.Length -ge 200) { return }
    $name = $Prefix.TrimStart('.')
    if ($s -match '^[^\s@]+@[^\s@]+$') { $Out[$name] = Get-EeAddressId $s } else { $Out[$name] = Protect-EeText (Hide-EeAddress $s) -Max 80 }
}
function Get-EeOfficeLicence {
    $c2r = Get-EeValues "$HKLM\SOFTWARE\Microsoft\Office\ClickToRun\Configuration"
    $r = [ordered]@{ device = [ordered]@{}; users = @() }
    foreach ($n in @('ProductReleaseIds', 'SharedComputerLicensing')) { $r.device[$n] = $null; if ($c2r.Contains($n)) { $r.device[$n] = ConvertTo-EeValue $c2r[$n] } }
    foreach ($u in @(Get-EeUsers)) {
        $next = Get-EeTree "$($u.Hive)\Software\Microsoft\Office\16.0\Common\Licensing\LicensingNext" -Max 15
        foreach ($k in @($next.Keys)) { $next[$k] = Hide-EeAddress $next[$k] }
        $files = @()
        $dir = if ($u.Profile) { Join-Path $u.Profile 'AppData\Local\Microsoft\Office\Licenses' } else { $null }
        if (Test-EeDir $dir) {
            foreach ($f in @(Get-ChildItem -LiteralPath $dir -File -Recurse -ErrorAction SilentlyContinue | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 3)) {
                $row = [ordered]@{ name = Protect-EeText $f.Name -Max 60; written = $f.LastWriteTimeUtc.ToString('s'); fields = [ordered]@{} }
                try {
                    if ($f.Length -gt 262144) { throw 'too large' }
                    $b = [IO.File]::ReadAllBytes($f.FullName)
                    $enc = [Text.Encoding]::UTF8; if ($b.Length -gt 1 -and ($b[1] -eq 0 -or ($b[0] -eq 0xFF -and $b[1] -eq 0xFE))) { $enc = [Text.Encoding]::Unicode }
                    $j = $enc.GetString($b).Trim([char]0xFEFF, [char]0) | ConvertFrom-Json
                    Add-EeLicenceFields $j '' $row.fields
                    if ($j.PSObject.Properties['License']) { Add-EeLicenceFields ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String([string]$j.License)) | ConvertFrom-Json) 'License' $row.fields }
                } catch { $row.status = 'unreadable' }
                $files += $row
            }
        }
        $r.users += [ordered]@{ user = $u.Name; licensingNext = $next; files = $files }
    }
    return $r
}
function Measure-EeFolder {
    param([string]$Dir, $Budget)
    $r = [ordered]@{ files = 0; mb = 0; pst = 0; oneNote = 0; longPath = 0; badName = 0; over250GB = 0; reparse = 0; unreadable = 0; complete = $true }
    $bytes = 0L
    $stack = [Collections.Generic.Stack[IO.DirectoryInfo]]::new(); $stack.Push([IO.DirectoryInfo]::new($Dir))
    :walk while ($stack.Count) {
        $d = $stack.Pop()
        if ($d.Attributes -band [IO.FileAttributes]::ReparsePoint) { $r.reparse++; continue }
        try {
            foreach ($i in $d.EnumerateFileSystemInfos()) {
                if ($Budget.Entries -le 0 -or $Budget.Clock.Elapsed.TotalSeconds -gt $script:EeKfmSeconds) { $r.complete = $false; break walk }
                $Budget.Entries--
                if ($i.FullName.Length -gt 250) { $r.longPath++ }
                if ($i.Name -match '(?i)^(\.lock|(CON|PRN|AUX|NUL|COM\d|LPT\d)(\..*)?)$|_vti_|^~\$|["*:<>?|]') { $r.badName++ }
                if ($i.Attributes -band [IO.FileAttributes]::Directory) { $stack.Push($i); continue }
                $r.files++; $bytes += $i.Length
                if ($i.Extension -eq '.pst') { $r.pst++ }
                if ($i.Extension -match '^\.(one|onetoc2)$') { $r.oneNote++ }
                if ($i.Length -gt 250GB) { $r.over250GB++ }
            }
        } catch { $r.unreadable++ }
    }
    $r.mb = [Math]::Round($bytes / 1MB, 1)
    return $r
}
function Get-EeKfm {
    $budget = @{ Entries = $script:EeKfmMaxEntries; Clock = [Diagnostics.Stopwatch]::StartNew() }
    $users = @()
    foreach ($u in @(Get-EeUsers)) {
        $od = [ordered]@{}
        $v = Get-EeValues "$($u.Hive)\Software\Microsoft\OneDrive"
        foreach ($n in @($v.Keys | Where-Object { $_ -match '(?i)kfm|silent' })) { $od[$n] = Hide-EeAddress (ConvertTo-EeValue $v[$n]) }
        $shell = [ordered]@{}
        $v = Get-EeValues "$($u.Hive)\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders"
        foreach ($n in @('Desktop', 'Personal', 'My Pictures', '{754AC886-DF64-4CBA-86B5-F7FBF4FBCEF5}', '{F42EE2D3-909F-4907-8871-4C22FC0BF756}', '{0DDD015D-B06C-45D5-8C4C-F59713854639}')) {
            if (-not $v.Contains($n)) { continue }
            $p = [string]$v[$n]
            if ($u.Profile -and $p.StartsWith($u.Profile, [StringComparison]::OrdinalIgnoreCase)) { $p = '%USERPROFILE%' + $p.Substring($u.Profile.Length) }
            $shell[$n] = Protect-EeText (Hide-EeAddress $p) -Max 120
        }
        $folders = @()
        if ($u.Profile) {
            foreach ($f in @('Desktop', 'Documents', 'Pictures')) {
                $dir = Join-Path $u.Profile $f
                $row = [ordered]@{ folder = $f; exists = (Test-EeDir $dir) }
                if ($row.exists) { foreach ($e in (Measure-EeFolder $dir $budget).GetEnumerator()) { $row[$e.Key] = $e.Value } }
                $folders += $row
            }
        }
        $users += [ordered]@{ user = $u.Name; oneDrive = $od; shellFolders = $shell; folders = $folders }
    }
    return [ordered]@{ users = $users }
}
function Get-EeSessionSids {
    return @(Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" -ErrorAction SilentlyContinue |
            ForEach-Object { (Invoke-CimMethod -InputObject $_ -MethodName GetOwnerSid -ErrorAction SilentlyContinue).Sid } | Where-Object { $_ } | Sort-Object -Unique)
}
function Get-EeTaskService {
    $s = [Activator]::CreateInstance([type]::GetTypeFromProgID('Schedule.Service'))
    $s.Connect()
    return $s
}
function Invoke-EeAsUser {
    param([string]$Sid, [string]$Dir)
    if (-not (Test-EeDir $Dir)) { throw 'noTempDir' }
    $id = [guid]::NewGuid().ToString('N')
    $name = "Relian-EndpointEvidence-$id"; $out = Join-Path $Dir "ee-$id.txt"; $vbs = Join-Path $Dir "ee-$id.vbs"
    $account = $Sid
    try { $account = [Security.Principal.SecurityIdentifier]::new($Sid).Translate([Security.Principal.NTAccount]).Value } catch { }
    $folder = $null; $task = $null
    try {
        [IO.File]::WriteAllText($vbs, ('CreateObject("WScript.Shell").Run "cmd /c %SystemRoot%\System32\dsregcmd.exe /status > ""' + $out + '""", 0, True'), [Text.Encoding]::Unicode)
        $svc = Get-EeTaskService
        $folder = $svc.GetFolder('\')
        $def = $svc.NewTask(0)
        $def.Settings.Hidden = $true
        $def.Settings.ExecutionTimeLimit = 'PT1M'
        $def.Settings.DisallowStartIfOnBatteries = $false
        $def.Settings.StopIfGoingOnBatteries = $false
        $def.Principal.UserId = $account
        $def.Principal.LogonType = 3
        $def.Principal.RunLevel = 0
        $action = $def.Actions.Create(0)
        $action.Path = "$env:SystemRoot\System32\wscript.exe"
        $action.Arguments = '//B //NoLogo "' + $vbs + '"'
        $task = $folder.RegisterTaskDefinition($name, $def, 6, $account, $null, 3)
        [void]$task.Run($null)
        $clock = [Diagnostics.Stopwatch]::StartNew()
        while ($clock.Elapsed.TotalSeconds -lt $script:EeUserPrtSeconds) {
            if ([IO.File]::Exists($out) -and $task.State -ne 4) { return @([IO.File]::ReadAllLines($out)) }
            [Threading.Thread]::Sleep(500)
        }
        throw 'timeout'
    } finally {
        if ($task) { try { [void]$task.Stop(0) } catch { } }
        if ($folder) { try { $folder.DeleteTask($name, 0) } catch { } }
        foreach ($f in @($vbs, $out)) { try { [IO.File]::Delete($f) } catch { } }
    }
}
$script:EeUserPrtNames = @('AzureAdPrt', 'AzureAdPrtUpdateTime', 'AzureAdPrtExpiryTime', 'EnterprisePrt', 'WorkplaceJoined', 'WamDefaultSet', 'OnPremTgt', 'CloudTgt')
function Get-EeUserPrt {
    $sessions = @(Get-EeSessionSids)
    $users = @()
    foreach ($u in @(Get-EeUsers)) {
        $row = [ordered]@{ user = $u.Name }
        if ($sessions -notcontains $u.Sid -or -not $u.Profile) { $row.status = 'notSignedIn'; $users += $row; continue }
        try {
            $kv = @{}
            foreach ($line in @(Invoke-EeAsUser -Sid $u.Sid -Dir (Join-Path $u.Profile 'AppData\Local\Temp'))) {
                if ($line -match '^\s*(\w[\w ]*?)\s*:\s*(\S.*?)\s*$' -and -not $kv.ContainsKey($Matches[1])) { $kv[$Matches[1]] = $Matches[2] }
            }
            if (-not $kv.ContainsKey('AzureAdPrt')) { throw 'no SSO state in output' }
            foreach ($n in $script:EeUserPrtNames) { $row[$n] = $null; if ($kv.ContainsKey($n)) { $row[$n] = Protect-EeText (Hide-EeAddress $kv[$n]) -Max 60 } }
            $row.account = $null
            if ([string]$kv['Executing Account Name'] -match '[^\s,@]+@[^\s,@]+') { $row.account = Get-EeAddressId $Matches[0] }
        } catch { $row.status = 'unavailable'; $row.error = $_.Exception.Message.Substring(0, [Math]::Min(40, $_.Exception.Message.Length)) }
        $users += $row
    }
    return [ordered]@{ users = $users }
}
function Get-EeLnkIcon {
    param([string]$Path)
    $b = [IO.File]::ReadAllBytes($Path)
    if ($b.Length -lt 0x4C -or [BitConverter]::ToUInt32($b, 0) -ne 0x4C) { return 'invalidLink' }
    $flags = [BitConverter]::ToUInt32($b, 0x14)
    $pos = 0x4C
    if ($flags -band 0x1) { $pos += 2 + [BitConverter]::ToUInt16($b, $pos) }
    if ($flags -band 0x2) { $pos += [BitConverter]::ToUInt32($b, $pos) }
    $unicode = [bool]($flags -band 0x80)
    $index = [BitConverter]::ToInt32($b, 0x38)
    foreach ($bit in @(0x4, 0x8, 0x10, 0x20, 0x40)) {
        if (-not ($flags -band $bit)) { continue }
        if ($pos + 2 -gt $b.Length) { return 'invalidLink' }
        $chars = [BitConverter]::ToUInt16($b, $pos); $pos += 2
        $len = $chars; if ($unicode) { $len = $chars * 2 }
        if ($pos + $len -gt $b.Length) { return 'invalidLink' }
        if ($bit -eq 0x40) {
            $text = if ($unicode) { [Text.Encoding]::Unicode.GetString($b, $pos, $len) } else { [Text.Encoding]::Default.GetString($b, $pos, $len) }
            return (Protect-EeText "$text,$index" -Max 160)
        }
        $pos += $len
    }
    return $null
}
function Get-EeDrives {
    $icons = [ordered]@{}
    $di = "$HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\DriveIcons"
    foreach ($l in @(Get-EeSubKeys $di)) {
        $icons[$l] = [ordered]@{ icon = ConvertTo-EeValue (Get-EeValue "$di\$l\DefaultIcon" ''); label = ConvertTo-EeValue (Get-EeValue "$di\$l\DefaultLabel" '') }
    }
    $users = @()
    foreach ($u in @(Get-EeUsers)) {
        $mapped = [ordered]@{}
        foreach ($l in @(Get-EeSubKeys "$($u.Hive)\Network")) { $mapped[$l] = ConvertTo-EeValue (Get-EeValue "$($u.Hive)\Network\$l" 'RemotePath') }
        $userIcons = [ordered]@{}
        $ud = "$($u.Hive)\Software\Classes\Applications\Explorer.exe\Drives"
        foreach ($l in @(Get-EeSubKeys $ud)) { $userIcons[$l] = ConvertTo-EeValue (Get-EeValue "$ud\$l\DefaultIcon" '') }
        $places = @()
        $ns = if ($u.Profile) { Join-Path $u.Profile 'AppData\Roaming\Microsoft\Windows\Network Shortcuts' } else { $null }
        if (Test-EeDir $ns) {
            foreach ($d in @(Get-ChildItem -LiteralPath $ns -Directory -ErrorAction SilentlyContinue)) {
                $lnk = Join-Path $d.FullName 'target.lnk'
                $icon = $null
                if ([IO.File]::Exists($lnk)) { try { $icon = Get-EeLnkIcon $lnk } catch { $icon = 'unreadable' } }
                $places += [ordered]@{ name = Protect-EeText $d.Name -Max 80; targetLnk = [IO.File]::Exists($lnk); desktopIni = [IO.File]::Exists((Join-Path $d.FullName 'desktop.ini')); icon = $icon }
            }
        }
        $users += [ordered]@{ user = $u.Name; mapped = $mapped; driveIcons = $userIcons; networkPlaces = $places }
    }
    return [ordered]@{ driveIcons = $icons; users = $users }
}
function Find-EeLargestArray {
    param($Value)
    $best = $null
    if ($Value -is [Collections.IDictionary]) {
        foreach ($k in @($Value.Keys)) {
            $item = $Value[$k]
            if ($item -is [array] -and $item.Count -gt 0 -and ($null -eq $best -or $item.Count -gt $best.Count)) { $best = @{ Container = $Value; Key = $k; Count = $item.Count } }
            $inner = Find-EeLargestArray $item
            if ($inner -and ($null -eq $best -or $inner.Count -gt $best.Count)) { $best = $inner }
        }
    } elseif ($Value -is [array]) {
        foreach ($item in $Value) {
            $inner = Find-EeLargestArray $item
            if ($inner -and ($null -eq $best -or $inner.Count -gt $best.Count)) { $best = $inner }
        }
    }
    return $best
}
function ConvertTo-EeBoundedJson {
    param($Report, [int]$MaxBytes = 8000)
    $json = $Report | ConvertTo-Json -Depth 8 -Compress
    while ([Text.Encoding]::UTF8.GetByteCount($json) -gt $MaxBytes) {
        $Report['truncated'] = $true
        $largest = Find-EeLargestArray $Report
        if (-not $largest) {
            $big = $null; $bigSize = 0
            foreach ($k in @($script:EeSectionNames | ForEach-Object { $_.ToLowerInvariant() } | Where-Object { $Report.Contains($_) })) {
                $size = ($Report[$k] | ConvertTo-Json -Depth 8 -Compress).Length
                if ($size -gt $bigSize) { $big = $k; $bigSize = $size }
            }
            if (-not $big) { throw 'Report exceeds the output budget.' }
            $Report[$big] = [ordered]@{ status = 'omitted'; reason = 'outputBudget'; bytes = $bigSize }
            $json = $Report | ConvertTo-Json -Depth 8 -Compress
            continue
        }
        $keep = $largest.Count - [Math]::Max(1, [int][Math]::Ceiling($largest.Count / 8))
        $largest.Container[$largest.Key] = @($largest.Container[$largest.Key] | Select-Object -First $keep)
        $json = $Report | ConvertTo-Json -Depth 8 -Compress
    }
    return $json
}
function Invoke-EndpointEvidence {
    param([string]$Sections = 'all', [string]$AppRegex = '', [string]$ShortcutRegex = '', [string]$ClickOnceRegex = '', [string]$Paths = '')
    $wanted = @($Sections -split '[,|\s]+' | Where-Object { $_ })
    if (-not $wanted.Count -or ($wanted.Count -eq 1 -and $wanted[0] -eq 'all')) { $wanted = @($script:EeSectionNames | Where-Object { $script:EeOptInSections -notcontains $_ }) }
    foreach ($s in $wanted) { if ($script:EeSectionNames -notcontains $s) { throw "Unknown section $s." } }
    foreach ($rx in @($AppRegex, $ShortcutRegex, $ClickOnceRegex)) { [void][regex]::new($rx) }
    $report = [ordered]@{ version = '2'; timestamp = [datetime]::UtcNow.ToString('o'); status = 'collected'; users = @(Get-EeUsers | ForEach-Object Name) }
    if (-not @($report.users).Count) { $report.noUserHivesLoaded = $true }
    foreach ($s in $script:EeSectionNames) {
        if ($wanted -notcontains $s) { continue }
        $key = $s.ToLowerInvariant()
        if ($script:EeClock.Elapsed.TotalSeconds -gt $script:EeBudgetSeconds) { $report[$key] = @{ status = 'skipped'; reason = 'timeBudget' }; continue }
        try {
            switch ($s) {
                'Apps' { $report[$key] = Get-EeApps -AppRegex $AppRegex -ShortcutRegex $ShortcutRegex -ClickOnceRegex $ClickOnceRegex -Paths $Paths }
                'Intune' { $report[$key] = Get-EeIntune -AppRegex $AppRegex }
                default { $report[$key] = & "Get-Ee$s" }
            }
        } catch { $report[$key] = @{ status = 'unavailable'; error = $_.Exception.GetType().Name } }
    }
    $report.elapsedSeconds = [Math]::Round($script:EeClock.Elapsed.TotalSeconds, 1)
    return ConvertTo-EeBoundedJson $report
}
if ($env:RELIAN_DEPLOY_TEST -eq '1' -and $MyInvocation.InvocationName -eq '.') { return }
if ([string]::IsNullOrWhiteSpace($PinVersion)) { Write-Output '{"status":"emptyPin"}'; exit 0 }
if ($Action -eq 'Uninstall') { Write-Output '{"status":"nothingToUninstall"}'; exit 0 }
if (@('Install', 'Update', 'Repair', 'Reinstall') -notcontains $Action) { [Console]::Error.WriteLine('Unsupported action.'); exit 1 }
try { Write-Output (Invoke-EndpointEvidence -Sections $Sections -AppRegex $AppRegex -ShortcutRegex $ShortcutRegex -ClickOnceRegex $ClickOnceRegex -Paths $Paths); exit 0 }
catch { Write-Output ('{"status":"failed","error":"' + $_.Exception.GetType().Name + '"}'); exit 1 }
