[CmdletBinding()]
param([switch]$ReportOnly)
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
Set-StrictMode -Off
function Write-Status {
    param([string]$Message, [string]$Level = "INFO")
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    Write-Host "[$Level] $timestamp - $Message"
}
function Invoke-PrimeSieve {
    param([int]$Limit = 100000)
    $sieve = New-Object bool[] ($Limit + 1)
    for ($i = 2; $i * $i -le $Limit; $i++) {
        if (-not $sieve[$i]) {
            for ($j = $i * $i; $j -le $Limit; $j += $i) {
                $sieve[$j] = $true
            }
        }
    }
    $count = 0
    for ($i = 2; $i -le $Limit; $i++) {
        if (-not $sieve[$i]) { $count++ }
    }
    return $count
}
function Get-SingleThreadScore {
    Write-Status "Running single-thread benchmark..."
    $iterations = 0
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $targetMs = 8000
    while ($sw.ElapsedMilliseconds -lt $targetMs) {
        Invoke-PrimeSieve -Limit 100000 | Out-Null
        $iterations++
    }
    $sw.Stop()
    $elapsed = $sw.Elapsed.TotalSeconds
    $scaleFactor = 2820.0 / 45.0
    $score = [math]::Round($iterations * $scaleFactor)
    Write-Status "Single-thread: $iterations iterations in $([math]::Round($elapsed, 1))s = score $score"
    return $score
}
function Get-MultiThreadScore {
    param([int]$ThreadCount)
    Write-Status "Running multi-thread benchmark ($ThreadCount threads)..."
    $targetMs = 8000
    $scriptBlock = {
        param($Limit, $TargetMs)
        $sieveFunc = {
            param([int]$L)
            $s = New-Object bool[] ($L + 1)
            for ($i = 2; $i * $i -le $L; $i++) {
                if (-not $s[$i]) {
                    for ($j = $i * $i; $j -le $L; $j += $i) {
                        $s[$j] = $true
                    }
                }
            }
            $c = 0
            for ($i = 2; $i -le $L; $i++) {
                if (-not $s[$i]) { $c++ }
            }
            return $c
        }
        $iters = 0
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        while ($sw.ElapsedMilliseconds -lt $TargetMs) {
            & $sieveFunc $Limit | Out-Null
            $iters++
        }
        $sw.Stop()
        return $iters
    }
    $jobs = @()
    for ($t = 0; $t -lt $ThreadCount; $t++) {
        $jobs += Start-Job -ScriptBlock $scriptBlock -ArgumentList 100000, $targetMs
    }
    $jobs | Wait-Job -Timeout 30 | Out-Null
    $totalIterations = 0
    foreach ($job in $jobs) {
        if ($job.State -eq 'Completed') {
            $result = Receive-Job -Job $job
            if ($result -is [int]) {
                $totalIterations += $result
            }
        }
        Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
    }
    $scaleFactor = 18200.0 / 720.0
    $score = [math]::Round($totalIterations * $scaleFactor)
    Write-Status "Multi-thread: $totalIterations total iterations across $ThreadCount threads = score $score"
    return $score
}
function Get-CpuInfo {
    $cpu = Get-CimInstance -ClassName Win32_Processor | Select-Object -First 1
    return @{
        cpuModel     = ($cpu.Name -replace '\s+', ' ').Trim()
        cores        = [int]$cpu.NumberOfCores
        threads      = [int]$cpu.NumberOfLogicalProcessors
        baseClock    = [int]$cpu.MaxClockSpeed
        maxClock     = [int]$cpu.MaxClockSpeed
        architecture = $env:PROCESSOR_ARCHITECTURE
    }
}
try {
    Write-Status "Relian CPU Benchmark v1.0 starting"
    $cpuInfo = Get-CpuInfo
    Write-Status "CPU: $($cpuInfo.cpuModel) ($($cpuInfo.cores)C/$($cpuInfo.threads)T)"
    $singleScore = Get-SingleThreadScore
    $multiScore = Get-MultiThreadScore -ThreadCount $cpuInfo.threads
    $result = @{
        singleThread = $singleScore
        multiThread  = $multiScore
        cpuModel     = $cpuInfo.cpuModel
        cores        = $cpuInfo.cores
        threads      = $cpuInfo.threads
        baseClock    = $cpuInfo.baseClock
        maxClock     = $cpuInfo.maxClock
        architecture = $cpuInfo.architecture
        timestamp    = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
        version      = "1.0"
    }
    $json = $result | ConvertTo-Json -Compress
    Write-Status "Results: $json"
    try {
        if ($ReportOnly) {
            Write-Host "BENCHMARK_RESULT:$json"
        } else {
            $html = '<pre>' + [System.Net.WebUtility]::HtmlEncode($json) + '</pre>'
            if ($html.Length -gt 200000) { throw "Result is $($html.Length) characters; a NinjaOne WYSIWYG field holds 200000, so it is not written truncated" }
            $html | Ninja-Property-Set-Piped relianCpuBenchmark
            Write-Status "Benchmark results written to relianCpuBenchmark custom field"
        }
        [ordered]@{ field = 'relianCpuBenchmark'; written = -not $ReportOnly; bytes = $json.Length } | ConvertTo-Json -Compress
    } catch {
        Write-Status "Could not write to custom field: $_" "WARN"
        Write-Host "BENCHMARK_RESULT:$json"
        throw
    }
} catch {
    Write-Status "Benchmark error: $_" "ERROR"
    Write-Status $_.ScriptStackTrace "ERROR"
    throw
}
