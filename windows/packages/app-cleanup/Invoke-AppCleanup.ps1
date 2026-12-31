[CmdletBinding()]
param(
    [string]$DeploymentType,
    [string]$Action,
    [string]$PinVersion,
    [string]$Target = 'all',
    [string]$Fix = '',
    [string]$CurrentMajor = '150',
    [string]$IdleDays = '90'
)
$ProgressPreference = 'SilentlyContinue'
$AcFirefoxFiles = @(
    'AccessibleMarshal.dll', 'CoreMessagingXP.dll', 'InstallationDirLayout.dll', 'Microsoft.InputStateManager.dll', 'Microsoft.Internal.FrameworkUdk.dll',
    'Microsoft.UI.Composition.OSSupport.dll', 'Microsoft.UI.Input.dll', 'Microsoft.UI.Windowing.Core.dll', 'Microsoft.UI.Windowing.dll',
    'Microsoft.WindowsAppRuntime.Insights.Resource.dll', 'Microsoft.WindowsAppRuntime.dll', 'application.ini',
    'browser/VisualElements/PrivateBrowsing_150.png', 'browser/VisualElements/PrivateBrowsing_70.png', 'browser/VisualElements/VisualElements_150.png',
    'browser/VisualElements/VisualElements_70.png', 'browser/blank.pdf', 'browser/components/shell/assets/kit.gif', 'browser/confused_fox.pdf',
    'browser/omni.ja', 'crashhelper.exe', 'crashreporter.exe', 'default-browser-agent.exe', 'defaults/pref/channel-prefs.js', 'dependentlibs.list',
    'desktop-launcher/desktop-launcher.exe', 'dxcompiler.dll', 'firefox.VisualElementsManifest.xml', 'firefox.exe', 'firefox.exe.sig',
    'fonts/TwemojiMozilla.ttf', 'freebl3.dll', 'gkcodecs.dll', 'gmp-clearkey/0.1/clearkey.dll', 'gmp-clearkey/0.1/clearkey.dll.sig',
    'gmp-clearkey/0.1/manifest.json', 'install.log', 'installation_dir_layout/versioned/InstallationDirLayout.dll', 'installation_telemetry.json',
    'lgpllibs.dll', 'libEGL.dll', 'libGLESv2.dll', 'maintenanceservice.exe', 'maintenanceservice_installer.exe', 'marshal.dll', 'mozavcodec.dll',
    'mozavutil.dll', 'mozglue.dll', 'mozinference.dll', 'mozwer.dll', 'msixcomserver.dll', 'msvcp140.dll', 'msvcp140_atomic_wait.dll', 'nmhproxy.exe',
    'notification-helper.exe', 'notificationserver.dll', 'nss3.dll', 'omni.ja', 'onnxruntime.dll', 'pingsender.exe', 'platform.ini',
    'plugin-container.exe', 'plugin-container.exe.sig', 'postSigningData', 'precomplete', 'private_browsing.VisualElementsManifest.xml',
    'private_browsing.exe', 'removed-files', 'softokn3.dll', 'uninstall/helper.exe', 'uninstall/shortcuts_log.ini', 'uninstall/uninstall.log',
    'update-settings.ini', 'updater.exe', 'updater.ini', 'vcruntime140.dll', 'vcruntime140_1.dll', 'wmfclearkey.dll', 'xul.dll', 'xul.dll.sig',
    'zoneIdProvenanceData'
)
$AcServiceFiles = '^(maintenanceservice\.exe|Uninstall\.exe|updater\.ini|logs/maintenanceservice[^/]*\.log)$'
$AcTeamsCodes = @('{731F6BAA-A986-45A4-8936-7C3AAAAA760B}', '{39AF0813-FA7B-4860-ADBE-93B9B214B914}')
function Get-AcMode {
    param([string]$Action, [string]$Fix, [string]$Target, [string]$PinVersion = '1.0.0')
    if ([string]::IsNullOrWhiteSpace($PinVersion)) { return 'none' }
    if (@('Install', 'Update', 'Repair', 'Reinstall', 'Uninstall') -notcontains $Action) {
        throw 'Action must be Install, Update, Repair, Reinstall, or Uninstall.'
    }
    if (@('firefox', 'teams', 'all') -notcontains $Target) { throw 'Target must be firefox, teams or all.' }
    if ($Fix -ne '' -and $Fix -ne 'true' -and $Fix -ne 'false') { throw 'Fix must be true or false.' }
    if ($Action -eq 'Uninstall') { return 'none' }
    if ($Fix -eq 'true') { return 'fix' }
    return 'check'
}
function Get-AcFirefoxPlan {
    param($Installs, [hashtable]$IdleByUser, [string[]]$RunningPaths, [int]$CurrentMajor, [int]$IdleDays)
    $isCurrent = { param($i) $v = $null; [version]::TryParse([string]$i.Version, [ref]$v) -and $v.Major -ge $CurrentMajor }
    $plan = @()
    foreach ($i in @($Installs)) {
        $act = 'keep'; $why = 'current'
        if (-not (& $isCurrent $i)) {
            $other = @($Installs | Where-Object { $_.Id -ne $i.Id -and (& $isCurrent $_) -and ($_.Scope -eq 'machine' -or ($i.Scope -eq 'user' -and $_.User -eq $i.User)) })
            if (@($RunningPaths) -contains ([string]$i.Path).ToLowerInvariant()) {
                $act = 'skip-running'; $why = 'old copy is running'
            } elseif ($other.Count -gt 0) {
                $act = 'remove'; $why = 'a current copy exists: ' + $other[0].Version
            } else {
                $users = if ($i.Scope -eq 'user') { @($i.User) } else { @($IdleByUser.Keys) }
                $days = @($users | ForEach-Object { if ($IdleByUser.ContainsKey($_) -and $null -ne $IdleByUser[$_]) { [int]$IdleByUser[$_] } else { 9999 } })
                $min = if ($days.Count -gt 0) { ($days | Measure-Object -Minimum).Minimum } else { 9999 }
                if ($min -ge $IdleDays) { $act = 'remove'; $why = "unused for $min days" }
                else { $act = 'upgrade'; $why = "in use ($min days since last use), no current copy" }
            }
        }
        $plan += [pscustomobject]@{ Id = $i.Id; Action = $act; Reason = $why }
    }
    return $plan
}
function Get-AcUserDirs {
    @(Get-ChildItem -LiteralPath "$env:SystemDrive\Users" -Directory -ErrorAction SilentlyContinue |
        Where-Object { @('Public', 'Default', 'Default User', 'All Users') -notcontains $_.Name })
}
function Get-AcRunning {
    @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object { $_.ExecutablePath } |
        ForEach-Object { [pscustomobject]@{ Name = $_.Name; Path = [string]$_.ExecutablePath } })
}
function Get-AcMachineKeys {
    param([string]$OnError = 'SilentlyContinue')
    foreach ($root in 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall') {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        Get-ChildItem -LiteralPath $root -ErrorAction $OnError | ForEach-Object {
            $p = Get-ItemProperty -LiteralPath $_.PSPath -ErrorAction $OnError
            if ($p) { [pscustomobject]@{ Key = $_.PSChildName; Name = [string]$p.DisplayName; Version = [string]$p.DisplayVersion; Uninstall = [string]$p.UninstallString; Location = [string]$p.InstallLocation; RegPath = $_.PSPath } }
        }
    }
}
function Get-AcFileVersion { param([string]$Path) try { return [string](Get-Item -LiteralPath $Path).VersionInfo.ProductVersion } catch { return '' } }
function Get-AcLastWrite {
    param([string]$Dir)
    $f = @(Get-ChildItem -LiteralPath $Dir -File -ErrorAction SilentlyContinue) +
        @(Get-ChildItem -LiteralPath (Join-Path $Dir 'sessionstore-backups') -File -ErrorAction SilentlyContinue)
    if ($f.Count -eq 0) { return $null }
    return ($f | Sort-Object LastWriteTime -Descending | Select-Object -First 1).LastWriteTime
}
function Invoke-AcProcess {
    param([string]$File, [string]$Arguments)
    $p = Start-Process -FilePath $File -ArgumentList $Arguments -Wait -PassThru -WindowStyle Hidden
    return [int]$p.ExitCode
}
function Test-AcBlocked { param($ErrorRecord) ([string]$ErrorRecord.Exception.Message).Contains(([System.ComponentModel.Win32Exception]4551).Message) }
function Test-AcMozillaSigned {
    param([string]$Path)
    $s = Get-AuthenticodeSignature -LiteralPath $Path
    return ($s.Status -eq 'Valid' -and $s.SignerCertificate -and $s.SignerCertificate.Subject -match '(^|, )O=Mozilla Corporation(,|$)')
}
function Get-AcShortcuts {
    $shell = New-Object -ComObject WScript.Shell
    foreach ($root in @('CommonStartMenu', 'CommonDesktopDirectory' | ForEach-Object { [Environment]::GetFolderPath($_) } | Where-Object { $_ })) {
        Get-ChildItem -LiteralPath $root -Recurse -File -Filter '*.lnk' -ErrorAction SilentlyContinue | ForEach-Object {
            [pscustomobject]@{ Path = $_.FullName; Target = [string]$shell.CreateShortcut($_.FullName).TargetPath }
        }
    }
}
function Get-AcMaintenanceService { Get-CimInstance Win32_Service -Filter "Name='MozillaMaintenance'" }
function Get-AcNow { Get-Date }
function Test-AcProgramFiles {
    param([string]$Path)
    try { $full = [System.IO.Path]::GetFullPath($Path) } catch { return $false }
    foreach ($root in @($env:ProgramFiles, ${env:ProgramFiles(x86)})) {
        if (-not $root) { continue }
        try { $r = [System.IO.Path]::GetFullPath($root).TrimEnd([char]92, [char]47) } catch { continue }
        if (-not $full.StartsWith($r + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        for ($d = $full; $d.Length -gt $r.Length; $d = Split-Path -Parent $d) {
            if ((Test-Path -LiteralPath $d) -and ((Get-Item -LiteralPath $d -Force).Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { return $false }
        }
        return $true
    }
    return $false
}
function Get-AcFirefoxInventory {
    $installs = @(); $n = 0
    foreach ($k in @(Get-AcMachineKeys | Where-Object { $_.Name -like 'Mozilla Firefox*' })) {
        $n++
        $loc = $k.Location
        if (-not $loc -and $k.Uninstall -match '"?([^"]+)\\uninstall\\helper\.exe') { $loc = $Matches[1] }
        $exe = if ($loc) { Join-Path $loc 'firefox.exe' } else { '' }
        $ver = if ($exe -and (Test-Path -LiteralPath $exe)) { Get-AcFileVersion -Path $exe } else { '' }
        if (-not $ver) { $ver = $k.Version -replace '\s.*', '' }
        $msi = ($k.Key -match '^\{[0-9A-Fa-f-]{36}\}$')
        $probe = if ($exe) { $exe } elseif (-not $msi) { ([string]$k.Uninstall).Trim('"') } else { '' }
        $scope = 'user'; $owner = ''
        if ($probe -and (Test-AcProgramFiles -Path $probe)) { $scope = 'machine' }
        elseif ($probe -match '(?i)[\\/]Users[\\/]([^\\/]+)') { $owner = $Matches[1] }
        $installs += [pscustomobject]@{ Id = "m$n"; Version = $ver; Scope = $scope; User = $owner; Path = $exe; Uninstall = $k.Uninstall; Key = $k.Key; Msi = $msi }
    }
    foreach ($u in Get-AcUserDirs) {
        foreach ($rel in 'AppData\Local\Mozilla Firefox', 'AppData\Local\Programs\Mozilla Firefox') {
            $exe = Join-Path (Join-Path $u.FullName $rel) 'firefox.exe'
            if (Test-Path -LiteralPath $exe) {
                $n++
                $installs += [pscustomobject]@{ Id = "u$n"; Version = (Get-AcFileVersion -Path $exe); Scope = 'user'; User = $u.Name; Path = $exe; Uninstall = (Join-Path (Split-Path $exe) 'uninstall\helper.exe'); Key = ''; Msi = $false }
            }
        }
    }
    $seen = @{}; $out = @()
    foreach ($i in $installs) { $p = $i.Path.ToLowerInvariant(); if ($p -and $seen[$p]) { continue }; if ($p) { $seen[$p] = $true }; $out += $i }
    return $out
}
function Get-AcIdleByUser {
    $now = Get-AcNow; $h = @{}
    foreach ($u in Get-AcUserDirs) {
        $last = $null
        foreach ($pd in @(Get-ChildItem -LiteralPath (Join-Path $u.FullName 'AppData\Roaming\Mozilla\Firefox\Profiles') -Directory -ErrorAction SilentlyContinue)) {
            $t = Get-AcLastWrite -Dir $pd.FullName
            if ($t -and (-not $last -or $t -gt $last)) { $last = $t }
        }
        $h[$u.Name] = if ($last) { [int]($now - $last).TotalDays } else { $null }
    }
    return $h
}
function Remove-AcFirefox {
    param($Install)
    if ($Install.Scope -eq 'user') { return 4 }
    if ($Install.Msi) { return Invoke-AcProcess -File "$env:SystemRoot\System32\msiexec.exe" -Arguments "/x $($Install.Key) /qn /norestart" }
    $helper = if ($Install.Uninstall -match '"?([^"]+helper\.exe)') { $Matches[1] } else { '' }
    if (-not $helper) { return 2 }
    if (-not (Test-Path -LiteralPath $helper)) {
        $dir = Split-Path -Parent (Split-Path -Parent $helper)
        if ((Test-Path -LiteralPath $dir) -and @(Get-ChildItem -LiteralPath $dir -Recurse -File -Force -ErrorAction Stop).Count) { return 2 }
        return Remove-AcBlockedFirefox -Install $Install -Helper $helper
    }
    if (-not (Test-AcProgramFiles -Path $helper)) { return 4 }
    try { return Invoke-AcProcess -File $helper -Arguments '/S' }
    catch { if (-not (Test-AcBlocked $_)) { throw } }
    return Remove-AcBlockedFirefox -Install $Install -Helper $helper
}
function Remove-AcBlockedFirefox {
    param($Install, [string]$Helper)
    $ErrorActionPreference = 'Stop'
    $dir = Split-Path -Parent (Split-Path -Parent $Helper)
    $roots = @($env:ProgramFiles, ${env:ProgramFiles(x86)} | Where-Object { $_ })
    if (@($roots | ForEach-Object { Join-Path $_ 'Mozilla Firefox' }) -notcontains $dir) { throw "not the default Firefox folder: $dir" }
    if ($Install.Path -ne (Join-Path $dir 'firefox.exe')) { throw "the uninstaller and the copy are in different folders: $($Install.Path)" }
    $keys = @(Get-AcMachineKeys -OnError Stop)
    $entry = @($keys | Where-Object { $_.Key -eq $Install.Key -and $_.Name -like 'Mozilla Firefox*' -and $_.Uninstall -match ('^"?' + [regex]::Escape($Helper) + '"?(\s|$)') })
    if ($entry.Count -ne 1) { throw 'no single uninstall entry for this Firefox copy' }
    $service = $null; $serviceDir = ''; $serviceKeys = @()
    if ((Test-Path -LiteralPath $Helper) -and @($keys | Where-Object { $_.RegPath -ne $entry[0].RegPath -and $_.Name -ne 'Mozilla Maintenance Service' -and $_.Name -match '^(Mozilla|Firefox|Nightly|SeaMonkey)' }).Count -eq 0) {
        $service = Get-AcMaintenanceService
        $serviceKeys = @($keys | Where-Object { $_.Name -eq 'Mozilla Maintenance Service' })
        $serviceDirs = @($roots | ForEach-Object { Join-Path $_ 'Mozilla Maintenance Service' })
        if ($service) {
            $serviceDirs = @($serviceDirs | Where-Object { (Join-Path $_ 'maintenanceservice.exe') -eq ([string]$service.PathName).Trim('"') })
            if (-not $serviceDirs.Count) { throw "unexpected Maintenance Service path: $($service.PathName)" }
        }
        $serviceDirs = @($serviceDirs | Where-Object { Test-Path -LiteralPath $_ })
        if ($serviceDirs.Count -eq 1) { $serviceDir = $serviceDirs[0] } elseif ($serviceDirs.Count) { $serviceKeys = @() }
    }
    $sep = [System.IO.Path]::DirectorySeparatorChar
    $dirs = @($dir, $serviceDir | Where-Object { $_ -and (Test-Path -LiteralPath $_) })
    foreach ($d in $dirs) {
        if (-not (Test-AcProgramFiles -Path $d)) { throw "not a plain Program Files folder: $d" }
        $items = @(Get-ChildItem -LiteralPath $d -Recurse -Force)
        if (@($items | Where-Object { $_.Attributes -band [System.IO.FileAttributes]::ReparsePoint }).Count) { throw "link inside $d" }
        foreach ($rel in @($items | Where-Object { -not $_.PSIsContainer } | ForEach-Object { $_.FullName.Substring($d.Length + 1).Replace('\', '/') })) {
            if (-not $(if ($d -eq $dir) { $AcFirefoxFiles -contains $rel } else { $rel -match $AcServiceFiles })) { throw "not installed by Mozilla: $rel in $d" }
        }
    }
    foreach ($f in @($Helper, (Join-Path $dir 'firefox.exe'), $(if ($serviceDir) { Join-Path $serviceDir 'maintenanceservice.exe' }) | Where-Object { $_ -and (Test-Path -LiteralPath $_) })) {
        if (-not (Test-AcMozillaSigned -Path $f)) { throw "not signed by Mozilla: $f" }
    }
    $links = @(Get-AcShortcuts | Where-Object { $_.Target.StartsWith($dir + $sep, [System.StringComparison]::OrdinalIgnoreCase) })
    foreach ($p in @(Get-AcRunning)) {
        if ($p.Name -ieq 'firefox.exe' -or @($dirs | Where-Object { $p.Path.StartsWith($_ + $sep, [System.StringComparison]::OrdinalIgnoreCase) }).Count) { throw "running, nothing removed: $($p.Path)" }
    }
    if ($service) {
        $code = Invoke-AcProcess -File "$env:SystemRoot\System32\sc.exe" -Arguments 'delete MozillaMaintenance'
        if ($code -ne 0 -and $code -ne 1072) { throw "sc delete MozillaMaintenance exited $code" }
    }
    foreach ($l in $links) { Remove-Item -LiteralPath $l.Path -Force }
    if ($serviceDir) { Remove-Item -LiteralPath $serviceDir -Recurse -Force }
    foreach ($k in $serviceKeys) { Remove-Item -LiteralPath $k.RegPath -Recurse -Force }
    if (Test-Path -LiteralPath $dir) {
        Get-ChildItem -LiteralPath $dir -Recurse -File -Force | Where-Object { $_.FullName -ne $Helper } | Remove-Item -Force
        if (Test-Path -LiteralPath $Helper) { Remove-Item -LiteralPath $Helper -Force }
        Remove-Item -LiteralPath $dir -Recurse -Force
    }
    Remove-Item -LiteralPath $entry[0].RegPath -Recurse -Force
    Write-Host "App Control blocked Mozilla's uninstaller; removed directly: $dir"
    return 0
}
function Invoke-AcFirefox {
    param([bool]$Fix, [int]$CurrentMajor, [int]$IdleDays)
    $running = @(Get-AcRunning | Where-Object { $_.Name -ieq 'firefox.exe' } | ForEach-Object { $_.Path.ToLowerInvariant() })
    $installs = @(Get-AcFirefoxInventory)
    $idle = Get-AcIdleByUser
    $plan = @(Get-AcFirefoxPlan -Installs $installs -IdleByUser $idle -RunningPaths $running -CurrentMajor $CurrentMajor -IdleDays $IdleDays)
    $failed = 0; $rows = @()
    for ($x = 0; $x -lt $installs.Count; $x++) {
        $i = $installs[$x]; $p = $plan[$x]; $res = ''
        if ($Fix -and $p.Action -eq 'remove') {
            try {
                $code = Remove-AcFirefox -Install $i
                $res = "exit $code"
                if ($code -ne 0 -and $code -ne 3010 -and $code -ne 4) { $failed++ }
            } catch { $res = "error: $_"; $failed++ }
        }
        $rows += [ordered]@{ scope = $i.Scope; user = $i.User; version = $i.Version; path = $i.Path; msi = $i.Msi; action = $p.Action; reason = $p.Reason; result = $res }
    }
    $after = $null
    if ($Fix) {
        $left = @(Get-AcFirefoxInventory)
        $after = @($left | ForEach-Object { "$($_.Version) $($_.Path)" })
        for ($x = 0; $x -lt $installs.Count; $x++) {
            if ($rows[$x].result -ne 'exit 0' -and $rows[$x].result -ne 'exit 3010') { continue }
            $i = $installs[$x]
            if (@($left | Where-Object { ($i.Key -and $_.Key -eq $i.Key) -or ($i.Path -and $_.Path -eq $i.Path) }).Count -gt 0) { $failed++; $rows[$x].result += ' but still present' }
        }
    }
    return [ordered]@{ installs = $rows; idleDays = $idle; remaining = $after; failed = $failed }
}
function Invoke-AcTeams {
    param([bool]$Fix)
    $procs = @(Get-AcRunning)
    $rows = @(); $failed = 0
    foreach ($code in $AcTeamsCodes) {
        $present = (Test-Path -LiteralPath "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$code") -or (Test-Path -LiteralPath "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\$code")
        if (-not $present) { continue }
        $res = ''
        if ($Fix) {
            $c = Invoke-AcProcess -File "$env:SystemRoot\System32\msiexec.exe" -Arguments "/x $code /qn /norestart"
            $res = "exit $c"
            $still = (Test-Path -LiteralPath "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$code") -or (Test-Path -LiteralPath "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\$code")
            if (($c -ne 0 -and $c -ne 3010) -or $still) { $failed++; if ($still) { $res += ' but still present' } }
        }
        $rows += [ordered]@{ kind = 'machine-wide installer'; id = $code; action = 'remove'; result = $res }
    }
    foreach ($u in Get-AcUserDirs) {
        $dir = Join-Path $u.FullName 'AppData\Local\Microsoft\Teams'
        $upd = Join-Path $dir 'Update.exe'
        if (-not (Test-Path -LiteralPath $upd)) { continue }
        $run = @($procs | Where-Object { $_.Path.ToLowerInvariant().StartsWith($dir.ToLowerInvariant() + [System.IO.Path]::DirectorySeparatorChar) })
        $row = [ordered]@{ kind = 'user copy'; id = $u.Name; action = 'remove'; result = '' }
        if ($run.Count -gt 0) { $row.action = 'skip-running' }
        elseif ($Fix) {
            $row.action = 'user-context'
            $row.result = 'not removed: per-user copy, remove it in the user session'
        }
        $rows += $row
    }
    return [ordered]@{ items = $rows; failed = $failed }
}
function Invoke-Main {
    param([switch]$Fix, [string]$Target, [int]$CurrentMajor, [int]$IdleDays)
    try {
        $rec = [ordered]@{ mode = $(if ($Fix) { 'fix' } else { 'check' }); host = $env:COMPUTERNAME; version = '1.0' }
        $failed = 0
        if ($Target -ne 'teams') { $rec.firefox = Invoke-AcFirefox -Fix:$Fix -CurrentMajor $CurrentMajor -IdleDays $IdleDays; $failed += $rec.firefox.failed }
        if ($Target -ne 'firefox') { $rec.teams = Invoke-AcTeams -Fix:$Fix; $failed += $rec.teams.failed }
        $rec.timestamp = (Get-AcNow).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        Write-Output ($rec | ConvertTo-Json -Depth 6 -Compress)
        exit $(if ($failed -gt 0) { 1 } else { 0 })
    } catch {
        Write-Host "app-cleanup error: $_"
        exit 1
    }
}
if ($env:RELIAN_DEPLOY_TEST -ne '1') {
    try { $acMode = Get-AcMode -Action $Action -Fix $Fix -Target $Target -PinVersion $PinVersion }
    catch { [Console]::Error.WriteLine($_.Exception.Message); exit 1 }
    if ($acMode -eq 'none') { Write-Output 'Nothing to change. Nothing was installed.'; exit 0 }
    Invoke-Main -Fix:($acMode -eq 'fix') -Target $Target -CurrentMajor ([int]$CurrentMajor) -IdleDays ([int]$IdleDays)
}
