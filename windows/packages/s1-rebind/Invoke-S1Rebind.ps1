[CmdletBinding()]
param(
    [string]$DeploymentType = '',
    [string]$Action = '',
    [string]$PinVersion = '',
    [string]$Section = '',
    [string]$SiteToken = '',
    [string]$AllowUninstall = '',
    [string]$InstallerPath = '',
    [string]$InstallerSha256 = '',
    [string]$InstallerUrl = '',
    [string]$Reinstall = '',
    [string]$WaitSeconds = '180'
)
$ErrorActionPreference = 'Stop'
$script:SrFindCtl = {
    foreach ($d in @(Get-ChildItem 'C:\Program Files\SentinelOne' -Directory -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)) {
        $p = Join-Path $d.FullName 'SentinelCtl.exe'
        if (Test-Path -LiteralPath $p) { return $p }
    }
    $null
}
$script:SrCtl = {
    param([string]$Ctl, [string[]]$Arguments)
    $text = (& $Ctl @Arguments 2>&1 | Out-String)
    @{ Exit = $LASTEXITCODE; Text = $text }
}
$script:SrRunInstaller = {
    param([string]$Path, [string[]]$Arguments)
    $p = Start-Process -FilePath $Path -ArgumentList $Arguments -Wait -PassThru -WindowStyle Hidden
    [int]$p.ExitCode
}
$script:SrFileSha256 = { param([string]$Path) (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }
$script:SrSleep = { param([int]$Seconds) Start-Sleep -Seconds $Seconds }
$script:SrNewWorkDir = {
    $d = Join-Path $env:SystemRoot ('Temp\relian-s1-' + [guid]::NewGuid().ToString('N'))
    [void](New-Item -ItemType Directory -Path $d)
    & icacls.exe $d /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'icacls failed' }
    $d
}
$script:SrDownload = {
    param([string]$Url, [string]$Path)
    $tlsNow = [int][Net.ServicePointManager]::SecurityProtocol; if ($tlsNow -ne 0 -and ($tlsNow -band 15360) -eq 0) { [Net.ServicePointManager]::SecurityProtocol = $tlsNow -bor 3072 }
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest -Uri $Url -OutFile $Path -UseBasicParsing -TimeoutSec 600
}
$script:SrExpand = {
    param([string]$Zip, [string]$Dir)
    Expand-Archive -LiteralPath $Zip -DestinationPath $Dir -Force
    @(Get-ChildItem -LiteralPath $Dir -Recurse -File -Filter '*.exe' | ForEach-Object { $_.FullName })
}
$script:SrSigner = {
    param([string]$Path)
    $s = Get-AuthenticodeSignature -LiteralPath $Path
    if ($s.Status -eq 'Valid' -and $s.SignerCertificate) { $s.SignerCertificate.Subject } else { '' }
}
$script:SrAgentVersion = {
    $d = @(Get-ChildItem 'C:\Program Files\SentinelOne' -Directory -ErrorAction SilentlyContinue |
        Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'SentinelCtl.exe') } | Sort-Object LastWriteTime -Descending)
    if ($d) { $d[0].Name -replace '^Sentinel Agent ', '' } else { '' }
}
$script:SrRunningVersion = {
    $svc = Get-CimInstance Win32_Service -Filter "Name='SentinelAgent'" -ErrorAction SilentlyContinue
    if ($svc -and $svc.State -eq 'Running' -and [string]$svc.PathName -match 'Sentinel Agent ([0-9][0-9.]*)\\') { return $Matches[1] }
    ''
}
function Test-SrUpgradeTook {
    param([int]$Exit, [string]$Before, [string]$After, [string]$Running)
    if (-not $After -or $After -eq $Before) { return $false }
    if ($Exit -eq 0) { return $true }
    return ($Running -eq $After)
}
$script:SrSecrets = @()
function Protect-SrText {
    param([AllowEmptyString()][string]$Text, [int]$Max = 400)
    $t = [string]$Text
    foreach ($s in $script:SrSecrets) { if ($s) { $t = $t.Replace($s, '[redacted]') } }
    $t = ($t -replace '[A-Za-z0-9+/=_-]{32,}', '[redacted]') -replace '\s+', ' '
    $t = $t.Trim()
    if ($t.Length -gt $Max) { $t = $t.Substring(0, $Max) + '..' }
    $t
}
function Read-SrToken {
    param([AllowEmptyString()][string]$Token)
    if ([string]::IsNullOrWhiteSpace($Token)) { return $null }
    try {
        $o = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Token.Trim())) | ConvertFrom-Json
    } catch { return $null }
    $url = [string]$o.url
    $key = [string]$o.site_key
    if ($url -notmatch '\Ahttps://[a-z0-9-]+(\.[a-z0-9-]+)*\.sentinelone\.net/?\z' -or [string]::IsNullOrWhiteSpace($key)) { return $null }
    @{ Url = $url.TrimEnd('/'); SiteKey = $key }
}
function Get-SrBinding {
    param([string]$Ctl)
    $r = & $script:SrCtl $Ctl @('configure')
    $mgmt = ''; $site = $false
    foreach ($l in ([string]$r.Text -split "`r?`n")) {
        if ($l -match '^\s*server\.mgmtServer\s+(\S+)') { $mgmt = $Matches[1] }
        if ($l -match '^\s*server\.site\s+(\S+)') { $site = $Matches[1] -ne '<EMPTY>' }
    }
    @{ Mgmt = $mgmt; Site = $site }
}
function Test-SrBound {
    param($Binding, [string]$Url)
    $Binding.Site -and $Binding.Mgmt -match '\Ahttps://' -and (-not $Url -or $Binding.Mgmt.TrimEnd('/') -eq $Url)
}
function Test-SrRetryable {
    param($Exception)
    $response = $Exception.PSObject.Properties['Response']
    if ($response -and $response.Value) { return @(408, 429, 500, 502, 503, 504) -contains [int]$response.Value.StatusCode }
    $webTransient = @('Timeout', 'NameResolutionFailure', 'ProxyNameResolutionFailure', 'ConnectFailure', 'ReceiveFailure', 'SendFailure', 'PipelineFailure', 'ConnectionClosed', 'KeepAliveFailure')
    $requestTransient = @('NameResolutionError', 'ConnectionError', 'SecureConnectionError', 'ResponseEnded')
    for ($c = $Exception; $null -ne $c; $c = $c.InnerException) {
        if ($c -is [TimeoutException] -or $c -is [Threading.Tasks.TaskCanceledException] -or $c -is [Net.Sockets.SocketException]) { return $true }
        if ($c -is [Net.WebException] -and $webTransient -contains [string]$c.Status) { return $true }
        $request = $c.PSObject.Properties['HttpRequestError']
        if ($request -and $requestTransient -contains [string]$request.Value) { return $true }
    }
    $false
}
function Invoke-SrMain {
    param([string]$Action, [string]$PinVersion, [string]$Section, [string]$SiteToken, [string]$AllowUninstall,
        [string]$InstallerPath, [string]$InstallerSha256, [string]$InstallerUrl = '', [string]$Reinstall = '', [string]$WaitSeconds = '180')
    $out = [Collections.Generic.List[string]]::new()
    $script:SrSecrets = @($SiteToken)
    function Say([string]$s) { $out.Add((Protect-SrText $s)) }
    function Done([int]$code) { @{ ExitCode = $code; Lines = $out.ToArray() } }
    if ([string]::IsNullOrWhiteSpace($PinVersion)) { Say 'noPin: nothing done'; return Done 0 }
    $report = $Section -eq 'Report'
    if (-not $report -and $Action -ne 'Install') { Say "refused: action '$Action' (only Install binds; uninstall is -AllowUninstall)"; return Done 1 }
    $noInstaller = [string]::IsNullOrWhiteSpace($InstallerSha256)
    if ($noInstaller) { $InstallerUrl = '' }
    if ($Reinstall -eq 'true' -and -not $report -and $noInstaller) { Say 'noPin: empty InstallerSha256; nothing done'; return Done 0 }
    if ($InstallerUrl -match '\A\s*[a-z][a-z0-9+.-]*:[\\/]{2}[^\\/?#]*@') { Say 'refused: InstallerUrl contains userinfo'; return Done 1 }
    $tok = $null
    if (-not $report) {
        $tok = Read-SrToken $SiteToken
        if (-not $tok) { Say 'refused: site token is empty or not a SentinelOne site token'; return Done 1 }
        $script:SrSecrets = @($SiteToken, $tok.SiteKey)
    }
    $reinstalling = $Reinstall -eq 'true' -and -not $report
    $ctl = & $script:SrFindCtl
    if ($ctl) {
        Say "ctl=$ctl"
        Say ('status: ' + (& $script:SrCtl $ctl @('status')).Text)
        $b = Get-SrBinding $ctl
        Say "before: mgmtServer=$($b.Mgmt) site=$(if ($b.Site) { 'set' } else { 'empty' })"
    } elseif ($reinstalling) {
        Say 'no SentinelCtl.exe: agent missing or half removed; installing'
    } else { Say 'refused: SentinelCtl.exe not found (agent not installed)'; return Done 1 }
    if ($report) { return Done 0 }
    $wait = 180; [void][int]::TryParse($WaitSeconds, [ref]$wait)
    function Bind([string]$Ctl) {
        $b = Get-SrBinding $Ctl
        if (Test-SrBound $b $tok.Url) { Say 'bound to the token console'; return $true }
        $r = & $script:SrCtl $Ctl @('bind', $SiteToken)
        Say "bind exit $($r.Exit): $($r.Text)"
        for ($t = 0; $t -le $wait; $t += 15) {
            $b = Get-SrBinding $Ctl
            if (Test-SrBound $b $tok.Url) { break }
            if ($t -lt $wait) { & $script:SrSleep 15 }
        }
        Say "after bind: mgmtServer=$($b.Mgmt) site=$(if ($b.Site) { 'set' } else { 'empty' })"
        Test-SrBound $b $tok.Url
    }
    if (-not $reinstalling) {
        if (Test-SrBound $b $tok.Url) { Say 'already bound to the token console; nothing changed'; return Done 0 }
        if (Bind $ctl) { Say 'bound: agent should register within minutes; check the console'; return Done 0 }
        if ($AllowUninstall -ne 'true') { Say 'not bound; uninstall not allowed (pass AllowUninstall true, or Reinstall true, with an installer)'; return Done 1 }
    }
    if ($InstallerSha256 -cnotmatch '\A[0-9a-f]{64}\z' -or [bool]$InstallerPath -eq [bool]$InstallerUrl) {
        Say 'refused: give one of InstallerPath or InstallerUrl, and a lowercase hex InstallerSha256; nothing changed'; return Done 1
    }
    $exe = $InstallerPath
    if ($InstallerUrl) {
        if ($InstallerUrl -notmatch '\Ahttps://[^/@\s]+/\S+\z') { Say 'refused: InstallerUrl must be https without userinfo'; return Done 1 }
        $dir = & $script:SrNewWorkDir
        $exe = Join-Path $dir ([IO.Path]::GetFileName(([Uri]$InstallerUrl).AbsolutePath))
        for ($n = 1; $n -le 3; $n++) {
            try { & $script:SrDownload $InstallerUrl $exe; break } catch {
                Say "download try $n failed: $($_.Exception.GetType().Name)"
                if ($n -eq 3 -or -not (Test-SrRetryable $_.Exception)) { Say 'refused: download failed; nothing changed'; return Done 1 }
                & $script:SrSleep 10
            }
        }
        Say "downloaded $([IO.Path]::GetFileName($exe))"
    }
    if (-not (Test-Path -LiteralPath $exe) -or (& $script:SrFileSha256 $exe) -cne $InstallerSha256) {
        Say 'refused: installer missing or its SHA256 does not match InstallerSha256; nothing changed'; return Done 1
    }
    if ($exe -match '\.zip\z') {
        $inner = @(& $script:SrExpand $exe (Join-Path (Split-Path $exe) 'x'))
        if ($inner.Count -ne 1) { Say "refused: the zip holds $($inner.Count) .exe files, not one; nothing changed"; return Done 1 }
        $exe = $inner[0]
    }
    if ([string](& $script:SrSigner $exe) -notmatch '\ACN="?SentinelOne\b') { Say 'refused: installer is not validly signed by SentinelOne; nothing changed'; return Done 1 }
    Say "installer $([IO.Path]::GetFileName($exe)) signed by SentinelOne"
    $reboot = @(100, 103, 104)
    $before = [string](& $script:SrAgentVersion)
    $u = & $script:SrRunInstaller $exe @('-t', $SiteToken, '-q', '--dont_fail_on_config_preserving_failures')
    $after = [string](& $script:SrAgentVersion)
    Say "upgrade exit ${u}: agent '$before' -> '$after'"
    if ($reboot -contains $u) { Say "REBOOT NEEDED (exit $u): reboot, then run Section Report"; return Done 0 }
    $running = ''
    if ($u -ne 0 -and $after -and $after -ne $before) {
        for ($n = 0; $n -lt 6; $n++) { $running = [string](& $script:SrRunningVersion); if ($running -eq $after) { break }; & $script:SrSleep 10 }
        Say "running agent service: '$running'"
    }
    if (-not (Test-SrUpgradeTook -Exit $u -Before $before -After $after -Running $running)) {
        if (-not $before) { Say 'install failed and no agent is present; Defender covers; see SC-exit-code.txt in C:\Windows\Temp'; return Done 1 }
        if ($AllowUninstall -ne 'true') { Say 'upgrade did not take; old agent left as it was; clean needs AllowUninstall true'; return Done 1 }
        $c = & $script:SrRunInstaller $exe @('-c', '-t', $SiteToken)
        Say "clean exit $c"
        if ($reboot -contains $c) { Say "PROTECTION OFF until reboot (exit $c): clean done, Defender covers; reboot, then run this again"; return Done 1 }
        if ($c -ne 0) { Say 'clean failed; agent left as it was; install not attempted'; return Done 1 }
        $i = & $script:SrRunInstaller $exe @('-t', $SiteToken, '-q')
        $after = [string](& $script:SrAgentVersion)
        Say "install exit ${i}: agent '$after'"
        if ($reboot -contains $i) { Say "REBOOT NEEDED (exit $i): reboot, then run Section Report"; return Done 0 }
        if ($i -ne 0) { Say 'PROTECTION OFF: clean succeeded but install failed; Defender covers; reinstall now'; return Done 1 }
    }
    $ctl = & $script:SrFindCtl
    if (-not $ctl) { Say 'installer finished but SentinelCtl.exe not found; reboot, then run Section Report'; return Done 1 }
    if (Bind $ctl) { Say "agent $after bound: it should register within minutes; check the console"; return Done 0 }
    Say 'installed but not bound; run again without Reinstall to bind'
    Done 1
}
if ($env:RELIAN_DEPLOY_TEST -eq '1' -and $MyInvocation.InvocationName -eq '.') { return }
try {
    $run = Invoke-SrMain -Action $Action -PinVersion $PinVersion -Section $Section -SiteToken $SiteToken -AllowUninstall $AllowUninstall `
        -InstallerPath $InstallerPath -InstallerSha256 $InstallerSha256 -InstallerUrl $InstallerUrl -Reinstall $Reinstall -WaitSeconds $WaitSeconds
} catch {
    $run = @{ ExitCode = 1; Lines = @('error: ' + $_.Exception.GetType().Name) }
}
$run.Lines | ForEach-Object { Write-Output $_ }
exit $run.ExitCode
