[CmdletBinding()]
param([string]$DeploymentType, [string]$Action, [string]$PinVersion, [string]$Service = '', [string]$From = '', [string]$To = '', [string]$Source = '')
$ProgressPreference = 'SilentlyContinue'
$script:OutputMaxBytes = 7600
$script:MaxRead = 500
$script:MaxRows = 60
$script:MaxProviders = 10
$script:WerTypes = 'APPCRASH', 'BEX', 'BEX64', 'AppHangB1', 'AppHangXProcB1', 'CLR20r3', 'MoAppCrash', 'MoBEX'
$script:SeService = {
    param([string]$Name)
    Get-CimInstance -ClassName Win32_Service -Filter "Name='$Name'" -OperationTimeoutSec 20 -ErrorAction Stop |
        Select-Object -Property DisplayName, State, StartMode, ExitCode, ServiceSpecificExitCode
}
$script:SeSc = {
    param([string]$Verb, [string]$Name)
    $lines = @(& sc.exe $Verb $Name 2>$null)
    [pscustomobject]@{ Lines = $lines; ExitCode = $LASTEXITCODE }
}
$script:SeEvents = {
    param([hashtable]$Filter, [int]$Max)
    $errs = @(); $noText = [Collections.Generic.List[string]]::new()
    $rows = foreach ($e in @(Get-WinEvent -FilterHashtable $Filter -MaxEvents $Max -ErrorAction SilentlyContinue -ErrorVariable errs)) {
        $text = $null
        try { $text = $e.FormatDescription() } catch { $noText.Add($_.Exception.GetBaseException().Message) }
        [pscustomobject]@{ TimeUtc = $e.TimeCreated.ToUniversalTime(); Id = [int]$e.Id; Provider = $e.ProviderName; Level = $e.Level; Message = [string]$text
            Data = @($e.Properties | ForEach-Object { [string]$_.Value }) }
    }
    @{ Rows = @($rows | Where-Object { $_ }); Errors = @($errs | Where-Object { -not $noText.Remove($_.Exception.Message) }) }
}
$script:SeLogStart = { param([string]$Log) (Get-WinEvent -LogName $Log -MaxEvents 1 -Oldest -ErrorAction SilentlyContinue).TimeCreated.ToUniversalTime() }
$script:SeProviders = {
    param([string]$Text)
    $errs = @()
    $providers = @(Get-WinEvent -ListProvider "*$Text*" -ErrorAction SilentlyContinue -ErrorVariable errs)
    if ($providers.Count -gt $script:MaxProviders) { return @{ Links = @(); Errors = @(); Matched = $providers.Count } }
    $links = foreach ($p in $providers) {
        foreach ($l in @($p.LogLinks | Where-Object { $_ })) {
            $type = try { [string](Get-WinEvent -ListLog $l.LogName -ErrorAction Stop).LogType } catch { '' }
            [pscustomobject]@{ Provider = $p.Name; Log = $l.LogName; Skip = (@('Debug', 'Analytical') -contains $type) }
        }
    }
    @{ Links = @($links | Where-Object { $_ }); Errors = @($errs); Matched = $providers.Count }
}
$script:SeWer = {
    param([datetime]$SinceUtc, [int]$Max)
    $base = Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'Microsoft\Windows\WER'
    $dirs = foreach ($n in 'ReportArchive', 'ReportQueue') {
        $d = Join-Path $base $n
        if (Test-Path -LiteralPath $d -ErrorAction Stop) { Get-ChildItem -LiteralPath $d -Directory -Force -ErrorAction Stop | Where-Object { $_.LastWriteTimeUtc -ge $SinceUtc } }
    }
    foreach ($d in @($dirs | Sort-Object -Property LastWriteTimeUtc | Select-Object -First $Max)) {
        $text = $null
        try { $text = [IO.File]::ReadAllText((Join-Path $d.FullName 'Report.wer')) } catch { }
        [pscustomobject]@{ Name = $d.Name; WrittenUtc = $d.LastWriteTimeUtc; Text = $text }
    }
}
function ConvertTo-SeRequest {
    param([string]$Service, [string]$From, [string]$To, [string]$Source)
    if ($Service -cnotmatch '\A(?![-\s])[^''"\\/*?%\x00-\x1F]{1,256}\z') { throw 'Service must be a service key name.' }
    if ($Source -and $Source -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9 _.-]{2,63}\z') { throw 'Source must be 3 to 64 letters, digits, spaces, dots, dashes or underscores.' }
    $times = foreach ($v in $From, $To) {
        $t = [datetime]::MinValue
        if (-not [datetime]::TryParseExact($v, "yyyyMMdd'T'HHmm'Z'", [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]'AssumeUniversal, AdjustToUniversal', [ref]$t)) {
            throw 'From and To must be UTC times such as 20260131T0845Z.'
        }
        $t
    }
    if ($times[1] -le $times[0] -or ($times[1] - $times[0]).TotalDays -gt 7) { throw 'To must be after From, by at most 7 days.' }
    return [pscustomobject]@{ Service = $Service; FromUtc = $times[0]; ToUtc = $times[1]; Source = $Source }
}
function Protect-SeText {
    param([string]$Text, [int]$Max = 300)
    $t = $Text -replace '(?i)[a-z][a-z0-9+.-]*://\S+', '[redacted]'
    $t = $t -replace '(?<!\\\??)\?+\S+', '?[redacted]'
    $t = $t -replace '(?is)(password|passwd|pwd|(?<![a-z])pass(?=\\*["'']?\s*[=:])|(?<!PublicKey)token|secret|api[-_ ]?key|authorization|bearer|[?&;]sig(?==))\\*["'']?[\s=:].*', '$1 [redacted]'
    $t = $t -replace '[^\s@:;,"''<>=]+@[^\s@]+\.[^\s@]+', '[redacted]'
    $t = $t -replace '(?i)([\\/]Users[\\/]+)[^\\/\r\n"]+', '$1[redacted]'
    $t = [regex]::Replace($t, '(?i)(?:(?<![a-z])[a-z]:[\\/]|\\)[^:*?"<>|\r\n]+', {
            param($m)
            if ($m.Value -match '(?i)[\\/](?:[^\\/]*?\s)?([^\\/\s]+\.(?:exe|dll|sys|ocx|drv|msi))(?![\w.-])[^\\/]*\z') { '[redacted]\' + $Matches[1] } else { '[redacted]' }
        })
    $t = $t -replace 'S-1-(?:5-21|12-1)-[0-9-]+', '[redacted]'
    $t = $t -replace '[A-Za-z0-9+/=_-]{32,}', '[redacted]'
    $t = ($t -replace '[\s\x00-\x1F]+', ' ').Trim()
    if ($t.Length -gt $Max) { $t = $t.Substring(0, $Max) + '..' }
    return $t
}
function Format-SeTime { param([datetime]$Time) $Time.ToString('MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture) }
function Get-SeGroup { param($Items, [bool]$Capped) $g = [ordered]@{ count = @($Items).Count; items = @(@($Items) | Select-Object -First $script:MaxRows) }; if ($Capped) { $g.capped = $true }; return $g }
function Get-SeErrorName {
    param($Record)
    $id = [string]$Record.FullyQualifiedErrorId
    if ($id.Contains(',')) { return Protect-SeText $id.Split(',')[0] 80 }
    return $Record.Exception.GetType().Name
}
function Get-SeLogStart {
    param([string]$Log)
    try { return (& $script:SeLogStart $Log).ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [Globalization.CultureInfo]::InvariantCulture) } catch { return 'unavailable' }
}
function Read-SeRecovery {
    param([string]$Name)
    $r = [ordered]@{ state = 'read'; resetSeconds = $null; actions = @(); command = $null; onNonCrash = $null }
    try { $q = & $script:SeSc 'qfailure' $Name }
    catch { $r.state = 'unavailable: ' + (Get-SeErrorName $_); return $r }
    if ($q.ExitCode -ne 0) { $r.state = "unavailable (sc.exe exit $($q.ExitCode))"; return $r }
    $inActions = $false
    foreach ($line in @($q.Lines)) {
        $row = [string]$line
        if ($row -cmatch '^\s*RESET_PERIOD[^:]*:\s*([0-9]+|INFINITE)') { $r.resetSeconds = $Matches[1]; continue }
        if ($row -cmatch '^\s*COMMAND_LINE\s*:\s*(.*)$') { $r.command = if ($Matches[1].Trim()) { 'set' } else { 'none' }; continue }
        if ($row -cmatch '^\s*FAILURE_ACTIONS\s*:\s*(.*)$') { $inActions = $true; $row = $Matches[1] }
        if (-not $inActions -or -not $row.Trim()) { continue }
        if ($row -cnotmatch '^\s*([A-Z ]+?)\s+--\s+Delay\s*=\s*([0-9]+)\s+milliseconds') { $r.state = 'unrecognised output'; continue }
        $r.actions += $Matches[1].ToLowerInvariant() + ' after ' + $Matches[2] + ' ms'
    }
    if ($null -eq $r.resetSeconds) { $r.state = 'unrecognised output' }
    try { $f = & $script:SeSc 'qfailureflag' $Name } catch { return $r }
    if ($f.ExitCode -eq 0 -and (@($f.Lines) -join ' ') -cmatch 'FAILURE_ACTIONS_ON_NONCRASH_FAILURES\s*:\s*(TRUE|FALSE)') { $r.onNonCrash = $Matches[1] -ceq 'TRUE' }
    return $r
}
function Read-SeEvents {
    param($Request, [hashtable]$Filter)
    $Filter.StartTime = $Request.FromUtc.ToLocalTime()
    $Filter.EndTime = $Request.ToUtc.ToLocalTime()
    $rows = @()
    try { $read = & $script:SeEvents $Filter $script:MaxRead; $rows = @($read.Rows); $errs = @($read.Errors) } catch { $errs = @($_) }
    $errs = @($errs | Where-Object { $_.FullyQualifiedErrorId -notlike 'NoMatchingEventsFound*' })
    $failed = if ($errs.Count) { Get-SeErrorName $errs[0] } else { $null }
    return @{ Rows = @($rows | Sort-Object -Property TimeUtc); Capped = ($rows.Count -ge $script:MaxRead); Error = $failed }
}
function Format-SeEvent {
    param($Event)
    $data = @($Event.Data)
    $text = if ($Event.Id -eq 7045 -and $Event.Provider -eq 'Service Control Manager') {
        $exe = if ($data.Count -gt 1 -and $data[1] -match '(?i)\A(?:"([^"]+\.(?:exe|sys))"|([^\s"]+\.(?:exe|sys)))(?=\s|\z)') { (@($Matches[1], $Matches[2] | Where-Object { $_ })[0] -split '[\\/]')[-1] } else { 'path not shown' }
        "installed: $($data[0]), $exe"
    } elseif ($Event.Id -eq 1001 -and $Event.Provider -eq 'Windows Error Reporting' -and ($data.Count -lt 3 -or $script:WerTypes -notcontains $data[2])) {
        'other report type'
    } elseif ($Event.Message) { $Event.Message } else { $data -join ' | ' }
    return (Format-SeTime $Event.TimeUtc) + ' ' + $Event.Id + ' ' + (Protect-SeText $text)
}
function Get-SeEventGroup {
    param($Request, [hashtable]$Filter, [switch]$CodesOnly)
    $read = Read-SeEvents $Request $Filter
    $g = Get-SeGroup @($read.Rows | ForEach-Object {
            if ($CodesOnly) { ((@(Get-SeSourceRow $_) + @([regex]::Matches([string]$_.Message, '\b0x[0-9a-fA-F]{8}\b') | ForEach-Object { $_.Value } | Select-Object -Unique)) -join ' ') } else { Format-SeEvent $_ }
        }) $read.Capped
    if ($read.Error) { $g.error = $read.Error }
    return $g
}
function Get-SeSourceRow {
    param($Event)
    return (Format-SeTime $Event.TimeUtc) + ' ' + $Event.Provider + ' ' + $Event.Id + ' level ' + $(if ($null -eq $Event.Level) { 'unknown' } else { $Event.Level })
}
function Get-SeSourceGroup {
    param($Request)
    try { $found = & $script:SeProviders $Request.Source } catch { $found = @{ Links = @(); Errors = @($_); Matched = 0 } }
    if ($found.Matched -gt $script:MaxProviders) { $g = Get-SeGroup @() $false; $g.error = "Source matches $($found.Matched) providers (at most $script:MaxProviders)"; return $g }
    $errs = @($found.Errors | Where-Object { $_.FullyQualifiedErrorId -notlike 'NoMatchingProvidersFound*' })
    $links = @($found.Links | Where-Object { $_.Log -and -not $_.Skip -and $_.Log -ne 'Security' -and ($_.Log + ' ' + $_.Provider) -notmatch 'PowerShell|Sysmon' })
    $names = @($links | ForEach-Object { $_.Provider } | Sort-Object -Unique)
    if (-not $names.Count) {
        $g = Get-SeGroup @() $false
        $g.error = if ($errs.Count) { 'provider lookup failed: ' + (Get-SeErrorName $errs[0]) } elseif ($found.Matched) { 'Source matches only providers without a log this reads' } else { 'no provider matches Source' }
        return $g
    }
    $rows = @(); $capped = $false; $starts = [ordered]@{}
    $failed = @(if ($errs.Count) { 'provider lookup: ' + (Get-SeErrorName $errs[0]) })
    foreach ($log in @($links | Group-Object -Property Log)) {
        $read = Read-SeEvents $Request @{ LogName = $log.Name; ProviderName = @($log.Group | ForEach-Object { [WildcardPattern]::Escape($_.Provider) } | Sort-Object -Unique) }
        $rows += $read.Rows
        $starts[$log.Name] = Get-SeLogStart $log.Name
        if ($read.Capped) { $capped = $true }
        if ($read.Error) { $failed += "$($log.Name): $($read.Error)" }
    }
    $g = Get-SeGroup @($rows | Sort-Object -Property TimeUtc | ForEach-Object { Get-SeSourceRow $_ }) $capped
    $g.logStart = $starts
    if ($failed.Count) { $g.error = $failed -join '; ' }
    return $g
}
function Get-SeWerGroup {
    param($Request)
    try { $found = @(& $script:SeWer $Request.FromUtc $script:MaxRead) }
    catch { $g = Get-SeGroup @() $false; $g.error = Get-SeErrorName $_; return $g }
    $undated = 0
    $rows = foreach ($w in $found) {
        $time = $w.WrittenUtc; $note = '(time written) '; $text = [string]$w.Text
        if ($text -match '(?m)^EventTime=([0-9]{17,18})\s*$') { $time = [datetime]::FromFileTimeUtc([long]$Matches[1]); $note = '' }
        elseif ($time -gt $Request.ToUtc) { $undated++; continue }
        if ($time -lt $Request.FromUtc -or $time -gt $Request.ToUtc) { continue }
        $parts = @([regex]::Matches($text, '(?m)^Sig\[[0-9]+\]\.Value=([^\r\n]*)') | ForEach-Object { $_.Groups[1].Value })
        $type = [regex]::Match($text, '(?m)^EventType=([^\r\n]*)').Groups[1].Value
        $parts = if ($null -eq $w.Text) { @('(Report.wer not read)') } elseif ($script:WerTypes -notcontains $type) { @('other report type') } else { @($type) + $parts }
        [pscustomobject]@{ Time = $time; Line = (Format-SeTime $time) + ' ' + $note + (Protect-SeText ($parts -join ' | ')) }
    }
    $g = Get-SeGroup @($rows | Where-Object { $_ } | Sort-Object -Property Time | ForEach-Object { $_.Line }) ($found.Count -ge $script:MaxRead)
    if ($undated) { $g.undated = $undated }
    return $g
}
function Test-SeNamesService {
    param($Event, [string[]]$Names)
    $data = @($Event.Data)
    $fields = switch ($Event.Id) { 7009 { 1 } 7011 { 1 } 7040 { 0, 3 } default { 0 } }
    return @($fields | Where-Object { $_ -lt $data.Count -and $Names -contains $data[$_] }).Count -gt 0
}
function Get-SeReport {
    param($Request)
    $names = @($Request.Service)
    $service = [ordered]@{ name = $Request.Service; state = 'not installed' }
    try {
        $s = & $script:SeService $Request.Service
        if ($s) {
            if ($s.DisplayName) { $names += [string]$s.DisplayName }
            $service = [ordered]@{ name = $Request.Service; displayName = Protect-SeText ([string]$s.DisplayName) 120; state = [string]$s.State; startMode = [string]$s.StartMode
                exitCode = $s.ExitCode; serviceExitCode = $s.ServiceSpecificExitCode }
        }
    } catch { $service.state = 'unavailable: ' + (Get-SeErrorName $_) }
    $logStart = [ordered]@{ System = Get-SeLogStart 'System'; Application = Get-SeLogStart 'Application' }
    $scm = Read-SeEvents $Request @{ LogName = 'System'; ProviderName = 'Service Control Manager'; Id = 7000, 7009, 7011, 7023, 7024, 7031, 7034, 7036, 7040, 7045 }
    $mine = @($scm.Rows | Where-Object { Test-SeNamesService $_ $names })
    $other = @($scm.Rows | Where-Object { -not (Test-SeNamesService $_ $names) })
    $events = [ordered]@{
        service       = Get-SeGroup @($mine | ForEach-Object { Format-SeEvent $_ }) $scm.Capped
        otherServices = Get-SeGroup @($other | ForEach-Object { Format-SeEvent $_ }) $scm.Capped
        crash         = Get-SeEventGroup $Request @{ LogName = 'Application'; ProviderName = 'Application Error', 'Windows Error Reporting'; Id = 1000, 1001 }
        vss           = Get-SeEventGroup $Request @{ LogName = 'Application'; ProviderName = 'VSS' } -CodesOnly
        lowMemory     = Get-SeEventGroup $Request @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Resource-Exhaustion-Detector'; Id = 2004 }
    }
    if ($names.Count -lt 2) { $events.service.error = 'display name unknown: see otherServices' }
    if ($scm.Error) { $events.service.error = $scm.Error; $events.otherServices.error = $scm.Error }
    if ($Request.Source) { $events.source = Get-SeSourceGroup $Request }
    return [ordered]@{ schemaVersion = 1; from = $Request.FromUtc.ToString("yyyy-MM-dd'T'HH:mm'Z'", [Globalization.CultureInfo]::InvariantCulture); to = $Request.ToUtc.ToString("yyyy-MM-dd'T'HH:mm'Z'", [Globalization.CultureInfo]::InvariantCulture)
        service = $service; recovery = Read-SeRecovery $Request.Service; logStart = $logStart; events = $events; wer = Get-SeWerGroup $Request; truncated = $false }
}
function Format-SeJson {
    param($Report)
    return [regex]::Replace(($Report | ConvertTo-Json -Depth 6 -Compress), '[^\x00-\x7E]', { param($m) '\u{0:x4}' -f [int][char]$m.Value })
}
function ConvertTo-SeJson {
    param($Report)
    $groups = @($Report.events.Keys | ForEach-Object { $Report.events[$_] }) + @($Report.wer)
    if (@($groups | Where-Object { $_.count -gt @($_.items).Count }).Count) { $Report.truncated = $true }
    $json = Format-SeJson $Report
    while ([Text.Encoding]::UTF8.GetByteCount($json) -gt $script:OutputMaxBytes) {
        $lists = @(@($Report.events.Keys | Where-Object { $_ -ne 'service' } | ForEach-Object { $Report.events[$_] }) + @($Report.wer) | Where-Object { @($_.items).Count })
        $longest = $lists | Sort-Object -Property { (@($_.items) -join '').Length } -Descending | Select-Object -First 1
        if (-not $longest) { $longest = $Report.events.service }
        if (-not @($longest.items).Count) { return '{"schemaVersion":1,"truncated":true,"error":"report too large"}' }
        $longest.items = @($longest.items | Select-Object -First (@($longest.items).Count - 1))
        $Report.truncated = $true
        $json = Format-SeJson $Report
    }
    return $json
}
if ($env:RELIAN_DEPLOY_TEST -eq '1' -and $MyInvocation.InvocationName -eq '.') { return }
if ($Action -eq 'Uninstall') { Write-Output '{"status":"nothingToUninstall"}'; exit 0 }
if (@('Install', 'Update', 'Repair', 'Reinstall') -notcontains $Action) { [Console]::Error.WriteLine('Unsupported action.'); exit 1 }
try { $request = ConvertTo-SeRequest -Service $Service -From $From -To $To -Source $Source }
catch { [Console]::Out.WriteLine('{"schemaVersion":1,"error":"' + $_.Exception.Message + '"}'); exit 1 }
try { [Console]::Out.WriteLine((ConvertTo-SeJson (Get-SeReport $request))); exit 0 }
catch { [Console]::Out.WriteLine('{"schemaVersion":1,"error":"report failed: ' + $_.Exception.GetType().Name + '"}'); exit 1 }
