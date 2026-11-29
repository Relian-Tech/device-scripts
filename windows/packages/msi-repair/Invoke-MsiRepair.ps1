[CmdletBinding()]
param(
    [string]$DeploymentType = '',
    [string]$Action = '',
    [string]$PinVersion = '',
    [string]$Section = '',
    [string]$ProductCode = '',
    [string]$DisplayName = '',
    [string]$RepairMode = '',
    [string]$SourcePath = ''
)
$ErrorActionPreference = 'Stop'
$script:MrModes = @('/fa', '/fomus')
$script:MrGuid = '\A\{[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\}\z'
$script:MrEventIds = @(1035, 11729, 11728, 1004, 1001, 1016, 1033, 11708, 1040, 1042)
$script:MrEntries = {
    foreach ($p in 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall') {
        foreach ($k in @(Get-ChildItem -LiteralPath $p -ErrorAction SilentlyContinue)) {
            $v = Get-ItemProperty -LiteralPath $k.PSPath -ErrorAction SilentlyContinue
            [pscustomobject]@{ Key = $k.PSChildName; Name = [string]$v.DisplayName; Version = [string]$v.DisplayVersion; Msi = ($v.WindowsInstaller -eq 1 -and $k.PSChildName -match $script:MrGuid) }
        }
    }
}
$script:MrProductInfo = {
    param([string]$Code, [string]$Name)
    $i = $null
    try { $i = New-Object -ComObject WindowsInstaller.Installer; $v = [string]$i.ProductInfo($Code, $Name); if ($v) { $v } else { $null } }
    catch { $null }
    finally { if ($i) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($i) } }
}
$script:MrFileExists = { param([string]$Path) [IO.File]::Exists($Path) }
$script:MrMsiProperty = {
    param([string]$Path, [string]$Name)
    $i = New-Object -ComObject WindowsInstaller.Installer
    $db = $i.OpenDatabase($Path, 0)
    $view = $db.OpenView("SELECT ``Value`` FROM ``Property`` WHERE ``Property``='$Name'")
    $view.Execute()
    $rec = $view.Fetch()
    if ($rec) { $rec.StringData(1) }
    $view.Close()
}
$script:MrEvents = {
    @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'MsiInstaller'; Id = $script:MrEventIds } -MaxEvents 300 -ErrorAction SilentlyContinue |
        ForEach-Object { [pscustomobject]@{ Id = [int]$_.Id; TimeCreated = $_.TimeCreated; Message = [string]$_.Message; Data = @($_.Properties | ForEach-Object { $_.Value }) } })
}
$script:MrLogPath = {
    $dir = Join-Path $env:ProgramData 'Relian\msi-repair'
    [void][IO.Directory]::CreateDirectory($dir)
    Join-Path $dir ((Get-Date).ToUniversalTime().ToString('yyyyMMddTHHmmssZ') + '.log')
}
$script:MrRun = {
    param([string]$ArgumentString)
    (Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\msiexec.exe') -ArgumentList $ArgumentString -Wait -PassThru -WindowStyle Hidden).ExitCode
}
$script:MrLogLines = { param([string]$Path) @(Get-Content -LiteralPath $Path -Tail 600 -ErrorAction Stop) }
function Protect-MrText {
    param([string]$Text, [int]$Max = 300)
    if ($Text -match '(?i)password|passwd|\bpwd\s*=|secret|token|authorization|bearer|credential|api.?key|accountkey|product.?key') { return '[sensitive line omitted]' }
    $t = $Text -replace '(?i)[a-z][a-z0-9+.-]*://\S+', '[url omitted]'
    $t = $t -replace '(?i)([a-z]:\\Users\\)[^\\\s]+', '$1[redacted]'
    $t = ($t -replace '[\x00-\x08\x0B\x0C\x0E-\x1F]', ' ').Trim()
    if ($t.Length -gt $Max) { return $t.Substring(0, $Max) + '[clipped]' }
    return $t
}
function ConvertTo-MrJson {
    param($Result, [int]$MaxBytes = 8000)
    $json = ConvertTo-Json -InputObject $Result -Depth 6 -Compress
    foreach ($key in 'events', 'logErrors', 'candidates') {
        if ([Text.Encoding]::UTF8.GetByteCount($json) -le $MaxBytes) { break }
        if ($Result.Contains($key)) { $Result[$key] = @(); $Result['truncated'] = $true; $json = ConvertTo-Json -InputObject $Result -Depth 6 -Compress }
    }
    if ([Text.Encoding]::UTF8.GetByteCount($json) -gt $MaxBytes) { return '{"package":"msi-repair","status":"error","reason":"output too large"}' }
    return $json
}
function Get-MrArguments {
    param([string]$Mode, [string]$Target, [string]$LogPath)
    "$Mode $Target /qn /norestart /l*v `"$LogPath`""
}
function Resolve-MrProduct {
    param([string]$ProductCode, [string]$DisplayName)
    $entries = @(& $script:MrEntries)
    if ($ProductCode) {
        if ($ProductCode -notmatch $script:MrGuid) { return @{ Error = 'ProductCode must be a GUID in braces' } }
        $hit = @($entries | Where-Object { $_.Msi -and $_.Key -eq $ProductCode })
        if ($hit.Count -eq 0) { return @{ Error = 'ProductCode is not an installed Windows Installer product' } }
        return @{ Product = $hit[0] }
    }
    $named = @($entries | Where-Object { $_.Name -eq $DisplayName } | Sort-Object Key -Unique)
    $msi = @($named | Where-Object { $_.Msi })
    if ($msi.Count -eq 1) { return @{ Product = $msi[0] } }
    $pool = if ($msi.Count -gt 1) { $msi } else { @($entries | Where-Object { $_.Msi -and $_.Name -and $_.Name.IndexOf($DisplayName, [StringComparison]::OrdinalIgnoreCase) -ge 0 }) }
    $cand = @($pool | Select-Object -First 10 | ForEach-Object { [ordered]@{ name = (Protect-MrText $_.Name 120); version = $_.Version; code = $_.Key } })
    $why = if ($msi.Count -gt 1) { 'DisplayName matches more than one Windows Installer product' }
           elseif ($named.Count -gt 0) { 'DisplayName matches no Windows Installer product (not an MSI install)' }
           else { 'DisplayName matches no installed product' }
    return @{ Error = $why; Candidates = $cand }
}
function Get-MrEvents {
    param($Product, [string]$LocalPackage = '')
    $namePattern = if ($Product.Name) { [regex]::Escape($Product.Name) } else { '(?!)' }
    $mine = @(& $script:MrEvents | Where-Object {
        $data = @($_.Data)
        $identity = if ($data.Count -gt 0) { [string]$data[0] } else { '' }
        if ($_.Id -in @(1040, 1042)) {
            $identity -ieq $Product.Key -or ($LocalPackage -and $identity -ieq $LocalPackage)
        } elseif ($identity -and $_.Id -in @(1001, 1004, 1016, 1033, 1035)) {
            $identity -ieq $Product.Key -or $identity -ieq $Product.Name
        } else {
            $message = [string]$_.Message
            $message -match ('(?i)\b(?:Detection of product|Product:)\s*[''"]?' + [regex]::Escape($Product.Key) + '[''"]?(?:[, .]|$)') -or
                $message -match ('(?i)\bProduct Name: ' + $namePattern + '(?:\. Product Version:|\.?\s*\z)') -or
                $message -match ('(?i)\bProduct: ' + $namePattern + ' -- ')
        }
    } | Sort-Object TimeCreated -Descending | Select-Object -First 10)
    foreach ($event in $mine) {
        $row = [ordered]@{ id = $event.Id; time = ([datetime]$event.TimeCreated).ToUniversalTime().ToString('o'); message = (Protect-MrText $event.Message 200) }
        $data = @($event.Data)
        $field = -1; $key = ''
        if ($event.Id -in @(1033, 1035)) { $field = 3; $key = 'statusCode' }
        elseif ($event.Id -in @(1040, 1042)) { $field = 1; $key = 'clientProcessId' }
        if ($field -ge 0 -and $data.Count -gt $field) {
            $text = [string]$data[$field]; $number = [uint32]0
            if ($text -cmatch '\A[0-9]{1,10}\z' -and [uint32]::TryParse($text, [ref]$number)) {
                $row[$key] = $number
            }
        }
        $row
    }
}
function Invoke-MrMain {
    param([string]$PinVersion = '', [string]$Action = '', [string]$Section = '', [string]$ProductCode = '', [string]$DisplayName = '', [string]$RepairMode = '', [string]$SourcePath = '')
    $r = [ordered]@{ package = 'msi-repair'; status = 'error' }
    if (-not $PinVersion) { $r.status = 'noPin'; return @{ ExitCode = 0; Result = $r } }
    $fail = { param($why) $r.reason = $why; return @{ ExitCode = 1; Result = $r } }
    if ($Section -and $Section -ne 'Evidence') { return & $fail 'Section must be empty or Evidence' }
    $evidence = $Section -eq 'Evidence'
    if (-not $evidence) {
        if ($Action -eq 'Uninstall') { $r.status = 'nothingToUninstall'; return @{ ExitCode = 0; Result = $r } }
        if (@('Install', 'Update', 'Repair', 'Reinstall') -notcontains $Action) { return & $fail 'Unsupported action' }
    }
    if ([bool]$ProductCode -eq [bool]$DisplayName) { return & $fail 'Give exactly one of ProductCode or DisplayName' }
    $mode = if ($RepairMode) { $RepairMode.ToLowerInvariant() } else { '/fa' }
    if ($script:MrModes -notcontains $mode) { return & $fail ('RepairMode must be one of: ' + ($script:MrModes -join ', ')) }
    $res = Resolve-MrProduct -ProductCode $ProductCode -DisplayName $DisplayName
    if ($res.Error) {
        $r.reason = $res.Error
        if ($res.Candidates) { $r.candidates = $res.Candidates }
        return @{ ExitCode = 1; Result = $r }
    }
    $p = $res.Product
    $local = & $script:MrProductInfo $p.Key 'LocalPackage'
    $cached = [bool]($local -and (& $script:MrFileExists $local))
    $r.product = [ordered]@{ name = (Protect-MrText $p.Name 200); version = $p.Version; code = $p.Key; installSource = (Protect-MrText ([string](& $script:MrProductInfo $p.Key 'InstallSource')) 200); cachedMsiPresent = $cached }
    if ($evidence) {
        $r.status = 'evidence'
        $r.events = @(Get-MrEvents $p -LocalPackage $local)
        return @{ ExitCode = 0; Result = $r }
    }
    $target = $p.Key
    if (-not $cached) {
        if (-not $SourcePath) { return & $fail 'The cached MSI (LocalPackage) is missing, so repair would need the original install media. Pass SourcePath, an MSI with the same ProductCode.' }
        if ($SourcePath -notmatch '(?i)\.msi\z' -or $SourcePath -notmatch '\A([A-Za-z]:\\|\\\\)' -or -not (& $script:MrFileExists $SourcePath)) { return & $fail 'SourcePath must be an existing absolute path to an .msi file' }
        $code = $null
        try { $code = [string](& $script:MrMsiProperty $SourcePath 'ProductCode') } catch { return & $fail 'SourcePath could not be read as an MSI' }
        if ($code -ne $p.Key) { return & $fail 'SourcePath ProductCode does not match the product' }
        $target = '"' + $SourcePath + '"'
    }
    $log = & $script:MrLogPath
    $exit = [int](& $script:MrRun (Get-MrArguments -Mode $mode -Target $target -LogPath $log))
    $r.exitCode = $exit
    $r.repairMode = $mode
    $r.log = $log
    $r.rebootRequired = $exit -eq 3010
    $r.logErrors = @()
    try {
        $r.logErrors = @(& $script:MrLogLines $log | Where-Object { $_ -match '(?i)return value 3|\berror\b|failed' } | Select-Object -Last 8 | ForEach-Object { Protect-MrText $_ 200 })
    } catch { $r.logNote = 'log not readable' }
    if ($exit -eq 0 -or $exit -eq 3010) { $r.status = 'repaired'; return @{ ExitCode = 0; Result = $r } }
    $r.reason = "msiexec exited $exit"
    return @{ ExitCode = 1; Result = $r }
}
if ($env:RELIAN_DEPLOY_TEST -eq '1' -and $MyInvocation.InvocationName -eq '.') { return }
try {
    $run = Invoke-MrMain -PinVersion $PinVersion -Action $Action -Section $Section -ProductCode $ProductCode -DisplayName $DisplayName -RepairMode $RepairMode -SourcePath $SourcePath
} catch {
    $run = @{ ExitCode = 1; Result = [ordered]@{ package = 'msi-repair'; status = 'error'; reason = $_.Exception.GetType().Name } }
}
Write-Output (ConvertTo-MrJson $run.Result)
exit $run.ExitCode
