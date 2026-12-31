[CmdletBinding()]
param(
    [string]$DeploymentType,
    [string]$Action,
    [string]$PinVersion,
    [string]$Days = '3',
    [string]$Lines = '60',
    [string]$MaxFiles = '4'
)
$ProgressPreference = 'SilentlyContinue'
$script:SlNamePattern = '(?i)(sentinel|sc-exit-code|install|upgrade)'
$script:SlBudget = 12000
$script:SlPhrases = @(
    'installation completed successfully', 'installation failed', 'installation aborted', 'fatal error during installation', 'upgrade failed', 'upgrade refused'
    'not authorized', 'access denied', 'access is denied', 'do not have sufficient privileges', 'insufficient privileges', 'already installed'
    'another installation is already in progress', 'not supported', 'not found', 'cannot find', 'timed out', 'not enough space'
    'invalid token', 'invalid passphrase', 'invalid signature', 'requires a system restart', 'rolled back'
)
$script:SlNo = '(?<!(?<!\w)(?:no|not|never|without|\w{1,8}n''t)[ \t]{1,3}(?:\w{1,20}[ \t]{1,3}){0,2})(?<!\w)'
$script:SlLevel = '\A(?:\[?20[0-9]{2}-[0-9]{2}-[0-9]{2}[T ][0-9]{2}:[0-9]{2}:[0-9]{2}(?:[.,][0-9]{1,7})?Z?\]?[ \t]{0,3})?\[?(?<l>ERROR|FATAL|CRITICAL|WARNING|WARN)(?=[\]:\s]|\z)|(?i)"level"[ \t]{0,3}:[ \t]{0,3}"(?<l>error|fatal|critical|warning|warn)"'
$script:SlFields = @(
    @('exit[ _]?code|exited with code|(?:error|return)[ _]?(?:code|value|status)|error|hresult|mainenginethread is returning', '0x[0-9a-f]{1,8}|-?[0-9]{1,10}'),
    @('(?:product|agent|file)?version', '[0-9]{1,3}(?:\.[0-9]{1,5}){1,3}')
) | ForEach-Object { '(?i)(?<![\w-])(' + $_[0] + ')["'']?(?=[ \t:=(])[ \t]{0,3}[:=(]?[ \t]{0,3}["'']?(' + $_[1] + ')(?=[.,:;)\]}"'']{0,3}(?:\s|\z)|"?,")' }
$script:SlTime = '\A(?:\[?(20[0-9]{2}-[01][0-9]-[0-3][0-9])[T ]|MSI \([sc]\) \([0-9A-F]{2}[:!][0-9A-F]{2}\) \[|Action (?:start|ended) )([0-2][0-9]:[0-5][0-9]:[0-5][0-9])(?=Z|\W|\z)'
$script:SlNow = { [datetime]::UtcNow }
$script:SlFiles = {
    param([string]$Root, [int]$Depth)
    if (-not (Test-Path -LiteralPath $Root)) { return @() }
    @(Get-ChildItem -LiteralPath $Root -Recurse -Depth $Depth -File -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.Extension -match '^(?i)\.(log|txt)$' } |
        ForEach-Object { [pscustomobject]@{ Path = $_.FullName; Name = $_.Name; Length = $_.Length; LastWriteUtc = $_.LastWriteTimeUtc } })
}
$script:SlTail = {
    param([string]$Path, [int]$Count)
    @(Get-Content -LiteralPath $Path -Tail $Count -ErrorAction Stop)
}
$script:SlEvents = {
    param([datetime]$SinceUtc)
    $providers = @('MsiInstaller') + @(Get-WinEvent -ListProvider '*Sentinel*' -ErrorAction SilentlyContinue |
        Where-Object { @($_.LogLinks | ForEach-Object LogName) -contains 'Application' } | ForEach-Object Name)
    @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = $providers; StartTime = $SinceUtc.ToLocalTime() } -MaxEvents 200 -ErrorAction SilentlyContinue |
        ForEach-Object { [pscustomobject]@{ TimeUtc = $_.TimeCreated.ToUniversalTime(); Provider = $_.ProviderName; Id = $_.Id; Message = [string]$_.Message } })
}
function ConvertTo-SlInt {
    param([string]$Value, [int]$Min, [int]$Max, [string]$Name)
    $n = 0
    if ($Value -cnotmatch '\A[0-9]{1,3}\z' -or -not [int]::TryParse($Value, [ref]$n) -or $n -lt $Min -or $n -gt $Max) {
        throw "$Name must be $Min to $Max."
    }
    return $n
}
function Get-SlFacts {
    param([AllowEmptyString()][string]$Text)
    $facts = @([regex]::Matches($Text, $script:SlLevel) | Select-Object -First 1 | ForEach-Object { $_.Groups['l'].Value.ToUpperInvariant() })
    $facts += @($script:SlFields | ForEach-Object { [regex]::Matches($Text, $_) } | Select-Object -First 5 |
        ForEach-Object { $_.Groups[1].Value.ToLowerInvariant() + ' ' + $_.Groups[2].Value })
    $facts += @($script:SlPhrases | Where-Object { $Text -match "$script:SlNo$_(?!\w)" })
    if (-not $facts) { return '' }
    $time = [regex]::Match($Text, $script:SlTime)
    return ("$($time.Groups[1].Value) $($time.Groups[2].Value) ".TrimStart() + ($facts -join ', '))
}
function Get-SlShownPath {
    param([string]$Root, $File)
    $depth = @($File.Path.Substring($Root.Length).Trim('\') -split '\\').Count - 1
    $words = @([regex]::Matches($File.Name, $script:SlNamePattern) | ForEach-Object { $_.Value })
    return "$Root\" + ('*\' * $depth) + "*$($words -join '*')*" + [IO.Path]::GetExtension($File.Name)
}
function Select-SlFiles {
    param($Files, [datetime]$SinceUtc)
    @(@($Files) | Where-Object { $_ -and $_.Name -match $script:SlNamePattern -and $_.LastWriteUtc -ge $SinceUtc } |
        Sort-Object -Property LastWriteUtc -Descending)
}
function Invoke-SlReport {
    param([int]$Days, [int]$Lines, [int]$MaxFiles)
    $out = New-Object System.Collections.Generic.List[string]
    $since = (& $script:SlNow).AddDays(-$Days)
    $out.Add("s1-install-logs v2 since $($since.ToString('yyyy-MM-dd HH:mm'))Z")
    $found = @()
    foreach ($r in @(@{ Root = 'C:\Windows\Temp'; Depth = 2 }, @{ Root = 'C:\ProgramData\Sentinel'; Depth = 4 })) {
        $found += @(Select-SlFiles (& $script:SlFiles $r.Root $r.Depth) $since |
            Select-Object -Property *, @{ Name = 'Shown'; Expression = { Get-SlShownPath $r.Root $_ } })
    }
    $found = @($found | Sort-Object -Property LastWriteUtc -Descending)
    $out.Add("files: $($found.Count)")
    foreach ($f in $found | Select-Object -First 30) {
        $out.Add(('file {0} {1}B {2}Z' -f $f.Shown, $f.Length, $f.LastWriteUtc.ToString('yyyy-MM-dd HH:mm')))
    }
    foreach ($e in @(& $script:SlEvents $since) | Select-Object -First 25) {
        $facts = @($(if ($e.Message -match '(?<!\w)(?:Product|Product Name|Manufacturer): (?:SentinelOne(?!\w)|Sentinel Agent(?:\.| --))') { 'SentinelOne' }), (Get-SlFacts $e.Message) | Where-Object { $_ }) -join ', '
        if (-not $facts) { $facts = '(text withheld)' }
        $out.Add(('ev {0}Z {1} {2}: {3}' -f $e.TimeUtc.ToString('MM-dd HH:mm'), $e.Provider, $e.Id, $facts))
    }
    foreach ($f in $found | Select-Object -First $MaxFiles) {
        try {
            $read = @(& $script:SlTail $f.Path $Lines | Where-Object { $_ -match '\S' })
            if ($f.Name -eq 'SC-exit-code.txt') { $read = @($read -replace '\A\s*(-?[0-9]{1,10})\s*\z', 'exit code $1') }
            $shown = @($read | ForEach-Object { Get-SlFacts $_ } | Where-Object { $_ })
            $out.Add("== tail $($f.Shown): $($read.Count) non-blank lines, $($read.Count - $shown.Count) withheld")
            foreach ($l in $shown) { $out.Add($l) }
        } catch {
            $out.Add("== tail $($f.Shown): (unreadable: $($_.Exception.GetType().Name))")
        }
    }
    $text = New-Object System.Text.StringBuilder
    foreach ($l in $out) {
        if ($text.Length + $l.Length + 1 -gt $script:SlBudget) { [void]$text.AppendLine('(output cut)'); break }
        [void]$text.AppendLine($l)
    }
    return $text.ToString()
}
if ($env:RELIAN_DEPLOY_TEST -eq '1' -and $MyInvocation.InvocationName -eq '.') { return }
if ($Action -eq 'Uninstall') { Write-Output 'Nothing to uninstall.'; exit 0 }
if (@('Install', 'Update', 'Repair', 'Reinstall') -notcontains $Action) { [Console]::Error.WriteLine('Unsupported action.'); exit 1 }
try {
    $d = ConvertTo-SlInt $Days 1 14 'Days'
    $n = ConvertTo-SlInt $Lines 10 200 'Lines'
    $m = ConvertTo-SlInt $MaxFiles 1 8 'MaxFiles'
} catch { [Console]::Error.WriteLine($_.Exception.Message); exit 1 }
Write-Output (Invoke-SlReport -Days $d -Lines $n -MaxFiles $m)
exit 0
