[CmdletBinding()]
param(
    [string]$PackageUrl,
    [string]$PackageSha256,
    [string]$Job,
    [string]$JobArguments,
    [string]$RequestId,
    [string]$TimeoutSeconds
)
if ($ExecutionContext.SessionState.LanguageMode -ne 'FullLanguage') {
    Write-Output "refused: PowerShell is in $($ExecutionContext.SessionState.LanguageMode) mode"
    exit 1
}
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
Set-StrictMode -Version Latest
$script:UrlPattern = '\Ahttps://(?:raw\.githubusercontent\.com/Relian-Tech/device-scripts/[0-9a-f]{40}/windows/(?:read|change)/(?<job>[a-z0-9-]+)/Invoke-[A-Za-z]+\.ps1|relianpub\.blob\.core\.windows\.net/pub/sec/(?<job>[a-z0-9-]+)-(?<sha>[0-9a-f]{64})\.ps1)\z'
$script:JobPattern = '\A[a-z0-9][a-z0-9-]{0,63}\z'
$script:PackageMaxBytes = 1048576
$script:ResultField = 'relianJobResult'
$script:LineMaxBytes = 8000
$script:StdoutMaxChars = 65536
$script:ChildTimeoutMs = 120000
$script:CacheRoot = Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'Relian\Jobs'
$script:WriteLine = { param($Line) [Console]::Out.WriteLine($Line) }
$script:DownloadFile = {
    param($Url, $Destination)
    $tlsNow = [int][Net.ServicePointManager]::SecurityProtocol; if ($tlsNow -ne 0 -and ($tlsNow -band 15360) -eq 0) { [Net.ServicePointManager]::SecurityProtocol = $tlsNow -bor 3072 }
    $null = Invoke-WebRequest -Uri $Url -OutFile $Destination -UseBasicParsing -TimeoutSec 120 -MaximumRedirection 0
}
$script:RetryDelay = { param($Seconds) [Threading.Thread]::Sleep(1000 * $Seconds) }
$script:ReadSddl = { param($Path) (Get-Acl -LiteralPath $Path).Sddl }
$script:ProtectDirectory = {
    param($Path)
    $acl = [Security.AccessControl.DirectorySecurity]::new()
    $acl.SetSecurityDescriptorSddlForm('D:P(A;OICI;FA;;;SY)')
    Set-Acl -LiteralPath $Path -AclObject $acl
}
$script:SelfSha256 = {
    try {
        $path = $PSCommandPath
        if ([string]::IsNullOrEmpty($path)) { return $null }
        $sha = [Security.Cryptography.SHA256CryptoServiceProvider]::new()
        try { return [BitConverter]::ToString($sha.ComputeHash([IO.File]::ReadAllBytes($path))).Replace('-', '').ToLowerInvariant() } finally { $sha.Dispose() }
    } catch { return $null }
}
$script:SetCustomField = { param($Name, $Value) $Value | Ninja-Property-Set-Piped $Name }
$script:TestCustomFieldCmd = { [bool](Get-Command -Name 'Ninja-Property-Set-Piped' -ErrorAction SilentlyContinue) }
$script:RunChild = {
    param($File, $Arguments, $TimeoutMs)
    $hostPath = (Get-Process -Id $PID).Path
    $line = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $File) + @($Arguments)
    $startInfo = [Diagnostics.ProcessStartInfo]::new()
    $startInfo.FileName = $hostPath
    $startInfo.Arguments = (@($line | ForEach-Object { '"' + $_ + '"' }) -join ' ')
    $startInfo.UseShellExecute = $false
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.CreateNoWindow = $true
    $proc = [Diagnostics.Process]::new()
    $proc.StartInfo = $startInfo
    try {
        [void]$proc.Start()
        $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
        $stderrTask = $proc.StandardError.ReadToEndAsync()
        $timedOut = -not $proc.WaitForExit([int]$TimeoutMs)
        if ($timedOut) { try { $proc.Kill() } catch { } ; [void]$proc.WaitForExit(5000) }
        $stdout = ''
        if (-not $timedOut -and $stdoutTask.Wait(5000)) { $stdout = [string]$stdoutTask.Result }
        return [pscustomobject]@{ TimedOut = $timedOut; ExitCode = $(if ($timedOut) { -1 } else { $proc.ExitCode }); Stdout = $stdout }
    } finally {
        $proc.Dispose()
    }
}
function Test-RelianDownloadRetryable {
    param([Parameter(Mandatory)]$Exception)
    $response = $Exception.PSObject.Properties['Response']
    if ($response -and $response.Value) {
        return @(408, 429, 500, 502, 503, 504) -contains [int]$response.Value.StatusCode
    }
    $webTransient = @('Timeout', 'NameResolutionFailure', 'ProxyNameResolutionFailure', 'ConnectFailure', 'ReceiveFailure', 'SendFailure', 'PipelineFailure', 'ConnectionClosed', 'KeepAliveFailure')
    $requestTransient = @('NameResolutionError', 'ConnectionError', 'SecureConnectionError', 'ResponseEnded')
    for ($current = $Exception; $null -ne $current; $current = $current.InnerException) {
        if ($current -is [TimeoutException] -or $current -is [Threading.Tasks.TaskCanceledException] -or $current -is [Net.Sockets.SocketException]) { return $true }
        if ($current -is [Net.WebException] -and $webTransient -contains [string]$current.Status) { return $true }
        $request = $current.PSObject.Properties['HttpRequestError']
        if ($request -and $requestTransient -contains [string]$request.Value) { return $true }
    }
    return $false
}
function Get-RelianSha256 {
    param([Parameter(Mandatory)][byte[]]$Bytes)
    $sha = [Security.Cryptography.SHA256CryptoServiceProvider]::new()
    try {
        return [BitConverter]::ToString($sha.ComputeHash($Bytes)).Replace('-', '').ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}
function Test-RelianCacheAcl {
    param([AllowEmptyString()][string]$Sddl, [switch]$RequireProtected)
    $match = [regex]::Match($Sddl, '\AO:(SY|BA)G:[^:]*D:([A-Z]*)(\(A;[A-Z]*;[^;()]*;;;SY\))+\z')
    if (-not $match.Success) { return $false }
    return (-not $RequireProtected) -or $match.Groups[2].Value.Contains('P')
}
function Assert-RelianNotReparse {
    param([Parameter(Mandatory)][string[]]$Path)
    foreach ($item in $Path) {
        if ((Test-Path -LiteralPath $item) -and
            ((Get-Item -LiteralPath $item -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'refusing a cache path that is a reparse point'
        }
    }
}
function Test-RelianUrlHasUserInfo {
    param([AllowEmptyString()][string]$Url)
    if ($Url -match '\A\s*[a-z][a-z0-9+.-]*:[\\/]{2}[^\\/?#]*@') { return $true }
    try {
        $uri = [Uri]$Url
        return $uri.IsAbsoluteUri -and -not [string]::IsNullOrEmpty($uri.UserInfo)
    } catch {
        return $false
    }
}
$script:ReservedKeys = @('DeploymentType', 'Action', 'PinVersion', 'Fix', 'Apply', 'Mode', 'ReportOnly',
    'Verbose', 'Debug', 'ErrorAction', 'WarningAction', 'InformationAction', 'ProgressAction', 'ErrorVariable',
    'WarningVariable', 'InformationVariable', 'OutVariable', 'OutBuffer', 'PipelineVariable', 'WhatIf', 'Confirm',
    'vb', 'db', 'ea', 'wa', 'infa', 'proga', 'ev', 'wv', 'iv', 'ov', 'ob', 'pv', 'wi', 'cf')
function ConvertTo-RelianJobArgumentList {
    param([AllowEmptyString()][string]$JobArguments)
    $flat = 'JobArguments is not valid base64 flat JSON'
    if ([string]::IsNullOrEmpty($JobArguments)) { return @{ Error = $null; Arguments = @() } }
    if ($JobArguments.Length -gt 2048 -or $JobArguments -cnotmatch '\A[A-Za-z0-9+/]+={0,2}\z') { return @{ Error = $flat } }
    try {
        $bytes = [Convert]::FromBase64String($JobArguments)
        if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { return @{ Error = $flat } }
        $json = [Text.UTF8Encoding]::new($false, $true).GetString($bytes)
    } catch { return @{ Error = $flat } }
    $ws = '[ \t\r\n]*'
    $pair = '"([^"\\]*)"' + $ws + ':' + $ws + '"([^"\\]*)"'
    if ($json -cnotmatch ('\A' + $ws + '\{' + $ws + '(' + $pair + $ws + '(,' + $ws + $pair + $ws + ')*)?\}' + $ws + '\z')) { return @{ Error = $flat } }
    $pairs = [regex]::Matches($json, $pair)
    if ($pairs.Count -gt 16) { return @{ Error = 'too many argument keys' } }
    $values = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($m in $pairs) {
        $key = $m.Groups[1].Value
        $value = $m.Groups[2].Value
        if ($key -cnotmatch '\A[A-Za-z][A-Za-z0-9]{0,31}\z') { return @{ Error = 'bad argument key' } }
        foreach ($reserved in $script:ReservedKeys) {
            if ($reserved.StartsWith($key, [StringComparison]::OrdinalIgnoreCase)) { return @{ Error = 'reserved argument key' } }
        }
        if ($values.ContainsKey($key)) { return @{ Error = 'duplicate argument key' } }
        if ($value -cnotmatch '\A[A-Za-z0-9{}.][A-Za-z0-9{}.-]{0,63}\z') { return @{ Error = 'bad argument value' } }
        $values[$key] = $value
    }
    $keys = [string[]]@($values.Keys)
    [Array]::Sort($keys, [StringComparer]::Ordinal)
    $list = [Collections.Generic.List[string]]::new()
    foreach ($key in $keys) { [void]$list.Add("-$key"); [void]$list.Add($values[$key]) }
    return @{ Error = $null; Arguments = $list.ToArray() }
}
function Get-RelianCachedPackage {
    param([string]$Url, [string]$Expected)
    $temp = $null
    try {
        $chain = @((Split-Path -Parent $script:CacheRoot), $script:CacheRoot)
        Assert-RelianNotReparse -Path $chain
        if (-not (Test-Path -LiteralPath $script:CacheRoot)) {
            [void](New-Item -ItemType Directory -Path $script:CacheRoot -Force)
            Assert-RelianNotReparse -Path $chain
            & $script:ProtectDirectory $script:CacheRoot
        }
        if (-not (Test-RelianCacheAcl -Sddl (& $script:ReadSddl $script:CacheRoot) -RequireProtected)) { return @{ Error = 'cache refused' } }
        $file = Join-Path $script:CacheRoot "$Expected.ps1"
        if (-not (Test-Path -LiteralPath $file)) {
            $temp = Join-Path $script:CacheRoot ([guid]::NewGuid().ToString('n') + '.tmp')
            for ($attempt = 1; ; $attempt++) {
                try {
                    [void](& $script:DownloadFile $Url $temp)
                    break
                } catch {
                    if ($attempt -ge 3 -or -not (Test-RelianDownloadRetryable $_.Exception)) { return @{ Error = 'download failed' } }
                    [void](& $script:RetryDelay (@(5, 20)[$attempt - 1]))
                }
            }
            if ((Get-Item -LiteralPath $temp -Force).Length -gt $script:PackageMaxBytes) { return @{ Error = 'package too large' } }
            if ((Get-RelianSha256 -Bytes ([IO.File]::ReadAllBytes($temp))) -ne $Expected) { return @{ Error = 'hash mismatch' } }
            Move-Item -LiteralPath $temp -Destination $file -Force
        }
        if (-not (Test-RelianCacheAcl -Sddl (& $script:ReadSddl $file))) { return @{ Error = 'cache refused' } }
        Assert-RelianNotReparse -Path @($file)
        $lock = [IO.File]::Open($file, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
        if ($lock.Length -gt $script:PackageMaxBytes) { $lock.Dispose(); return @{ Error = 'package too large' } }
        $bytes = [byte[]]::new([int]$lock.Length)
        $read = 0
        while ($read -lt $bytes.Length) { $n = $lock.Read($bytes, $read, $bytes.Length - $read); if ($n -le 0) { break }; $read += $n }
        if ($read -ne $bytes.Length -or (Get-RelianSha256 -Bytes $bytes) -ne $Expected) { $lock.Dispose(); return @{ Error = 'cache refused' } }
        return @{ Error = $null; File = $file; Lock = $lock }
    } catch {
        return @{ Error = 'cache refused' }
    } finally {
        if ($temp -and (Test-Path -LiteralPath $temp)) {
            Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue
        }
    }
}
function Format-RelianResultLine {
    param([string]$RequestId, $JobName, $LoaderSha, [int]$ExitCode, $ResultJson, $ErrorText)
    $jobText = if ($JobName) { '"' + $JobName + '"' } else { 'null' }
    $shaText = if ($LoaderSha) { '"' + $LoaderSha + '"' } else { 'null' }
    $resultText = if ($ResultJson) { $ResultJson } else { 'null' }
    $errorJson = if ($ErrorText) { '"' + $ErrorText + '"' } else { 'null' }
    return '{"schemaVersion":1,"requestId":"' + $RequestId + '","job":' + $jobText + ',"loaderSha256":' + $shaText + ',"exitCode":' + $ExitCode + ',"result":' + $resultText + ',"error":' + $errorJson + '}'
}
function Complete-RelianReadJob {
    param([string]$RequestId, $JobName, [int]$ExitCode, $ResultJson, $ErrorText)
    $loaderSha = & $script:SelfSha256
    if ($loaderSha -and $loaderSha -cnotmatch '\A[0-9a-f]{64}\z') { $loaderSha = $null }
    $line = Format-RelianResultLine -RequestId $RequestId -JobName $JobName -LoaderSha $loaderSha -ExitCode $ExitCode -ResultJson $ResultJson -ErrorText $ErrorText
    if ([Text.Encoding]::UTF8.GetByteCount($line) -gt $script:LineMaxBytes) {
        $ErrorText = 'result too large'
        $line = Format-RelianResultLine -RequestId $RequestId -JobName $JobName -LoaderSha $loaderSha -ExitCode $ExitCode -ResultJson $null -ErrorText $ErrorText
    }
    & $script:WriteLine $line
    $code = if ($ErrorText) { 1 } else { 0 }
    $field = [string]$script:ResultField
    if ($field -notmatch '\A[A-Za-z][A-Za-z0-9]{0,39}\z') { Write-Host 'invalid result field name'; return 1 }
    if (-not [bool](& $script:TestCustomFieldCmd)) { Write-Host "result field '$field' not written: custom-field cmdlet not available"; return 1 }
    try { $null = & $script:SetCustomField $field $line } catch { Write-Host "result field '$field' not written: write failed"; return 1 }
    return $code
}
function Invoke-RelianReadJob {
    [CmdletBinding()]
    param([string]$PackageUrl, [string]$PackageSha256, [string]$Job, [AllowEmptyString()][string]$JobArguments, [string]$RequestId, [AllowEmptyString()][string]$TimeoutSeconds)
    if ($RequestId -cnotmatch '\A[0-9a-f]{32}\z') { Write-Host 'RequestId must be 32 lowercase hex characters'; return 1 }
    if ($Job -cnotmatch $script:JobPattern) {
        return Complete-RelianReadJob -RequestId $RequestId -JobName $null -ExitCode -1 -ResultJson $null -ErrorText 'invalid job'
    }
    if (Test-RelianUrlHasUserInfo $PackageUrl) {
        return Complete-RelianReadJob -RequestId $RequestId -JobName $Job -ExitCode -1 -ResultJson $null -ErrorText 'URL has userinfo'
    }
    $url = [regex]::Match($PackageUrl, $script:UrlPattern)
    if (-not $url.Success) {
        return Complete-RelianReadJob -RequestId $RequestId -JobName $Job -ExitCode -1 -ResultJson $null -ErrorText 'package URL is not commit-pinned'
    }
    if ($url.Groups['job'].Value -cne $Job) {
        return Complete-RelianReadJob -RequestId $RequestId -JobName $Job -ExitCode -1 -ResultJson $null -ErrorText 'job does not match package'
    }
    if ($PackageSha256 -cnotmatch '\A[0-9a-f]{64}\z') {
        return Complete-RelianReadJob -RequestId $RequestId -JobName $Job -ExitCode -1 -ResultJson $null -ErrorText 'package hash missing or malformed'
    }
    if ($url.Groups['sha'].Success -and $url.Groups['sha'].Value -cne $PackageSha256) {
        return Complete-RelianReadJob -RequestId $RequestId -JobName $Job -ExitCode -1 -ResultJson $null -ErrorText 'package hash does not match URL'
    }
    $timeoutMs = $script:ChildTimeoutMs
    if ($TimeoutSeconds) {
        if ($TimeoutSeconds -cnotmatch '\A[1-9][0-9]{2,3}\z' -or [int]$TimeoutSeconds -lt 120 -or [int]$TimeoutSeconds -gt 3600) {
            return Complete-RelianReadJob -RequestId $RequestId -JobName $Job -ExitCode -1 -ResultJson $null -ErrorText 'bad timeout'
        }
        $timeoutMs = 1000 * [int]$TimeoutSeconds
    }
    $parsed = ConvertTo-RelianJobArgumentList -JobArguments $JobArguments
    if ($parsed.Error) {
        return Complete-RelianReadJob -RequestId $RequestId -JobName $Job -ExitCode -1 -ResultJson $null -ErrorText $parsed.Error
    }
    $package = Get-RelianCachedPackage -Url $PackageUrl -Expected $PackageSha256
    if ($package.Error) {
        return Complete-RelianReadJob -RequestId $RequestId -JobName $Job -ExitCode -1 -ResultJson $null -ErrorText $package.Error
    }
    $childArguments = @('-DeploymentType', 'Install', '-Action', 'Install', '-PinVersion', '1.0.0') + @($parsed.Arguments)
    try { $child = & $script:RunChild $package.File $childArguments $timeoutMs } finally { $package.Lock.Dispose() }
    if ($child.TimedOut) {
        return Complete-RelianReadJob -RequestId $RequestId -JobName $Job -ExitCode -1 -ResultJson $null -ErrorText ('package timed out after ' + ($timeoutMs / 1000) + ' s')
    }
    $exit = [int]$child.ExitCode
    $text = [string]$child.Stdout
    if ($text.Length -gt $script:StdoutMaxChars) {
        return Complete-RelianReadJob -RequestId $RequestId -JobName $Job -ExitCode $exit -ResultJson $null -ErrorText 'package output too large'
    }
    $last = @($text -split "[\r\n]+" | Where-Object { $_.Trim() })
    $resultJson = $null
    if ($last.Count) {
        $candidate = $last[-1].Trim()
        try {
            if ($candidate.StartsWith('{') -and $candidate.EndsWith('}') -and ($candidate | ConvertFrom-Json) -is [pscustomobject]) { $resultJson = $candidate }
        } catch { $resultJson = $null }
    }
    if ($null -eq $resultJson) {
        return Complete-RelianReadJob -RequestId $RequestId -JobName $Job -ExitCode $exit -ResultJson $null -ErrorText 'package output is not a JSON object'
    }
    $err = if ($exit -ne 0) { 'package exited nonzero' } else { $null }
    return Complete-RelianReadJob -RequestId $RequestId -JobName $Job -ExitCode $exit -ResultJson $resultJson -ErrorText $err
}
if ($env:RELIAN_DEPLOY_TEST -eq '1' -and $MyInvocation.InvocationName -eq '.') { return }
exit ([int](Invoke-RelianReadJob -PackageUrl $PackageUrl -PackageSha256 $PackageSha256 -Job $Job -JobArguments $JobArguments -RequestId $RequestId -TimeoutSeconds $TimeoutSeconds))
