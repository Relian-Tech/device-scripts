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
function Get-SafeCimInstance {
    param([string]$ClassName, [string]$Namespace = "root\cimv2")
    try {
        return Get-CimInstance -ClassName $ClassName -Namespace $Namespace -ErrorAction Stop
    } catch {
        Write-Status "CIM query for $ClassName failed: $_" "WARN"
        return $null
    }
}
function Get-CpuDetails {
    $cpus = Get-SafeCimInstance -ClassName Win32_Processor
    if (-not $cpus) { return $null }
    $cpu = $cpus | Select-Object -First 1
    $cacheL1 = $null
    $cacheL2 = $null
    $cacheL3 = $null
    $caches = Get-SafeCimInstance -ClassName Win32_CacheMemory
    if ($caches) {
        foreach ($cache in $caches) {
            switch ($cache.Level) {
                3 { if (-not $cacheL1) { $cacheL1 = [int]$cache.MaxCacheSize } }
                4 { if (-not $cacheL2) { $cacheL2 = [int]$cache.MaxCacheSize } }
                5 { if (-not $cacheL3) { $cacheL3 = [int]$cache.MaxCacheSize } }
            }
        }
    }
    return @{
        model        = ($cpu.Name -replace '\s+', ' ').Trim()
        cores        = [int]$cpu.NumberOfCores
        threads      = [int]$cpu.NumberOfLogicalProcessors
        baseClock    = [int]$cpu.MaxClockSpeed
        stepping     = $cpu.Stepping
        revision     = $cpu.Revision
        cacheL1KB    = $cacheL1
        cacheL2KB    = $cacheL2
        cacheL3KB    = $cacheL3
        architecture = $env:PROCESSOR_ARCHITECTURE
        socketDesignation = $cpu.SocketDesignation
    }
}
function Get-MemoryDetails {
    $dimms = Get-SafeCimInstance -ClassName Win32_PhysicalMemory
    $slots = Get-SafeCimInstance -ClassName Win32_PhysicalMemoryArray
    $dimmList = @()
    if ($dimms) {
        foreach ($dimm in $dimms) {
            $memType = switch ([int]$dimm.SMBIOSMemoryType) {
                20 { "DDR" }
                21 { "DDR2" }
                24 { "DDR3" }
                26 { "DDR4" }
                34 { "DDR5" }
                default { "Unknown ($($dimm.SMBIOSMemoryType))" }
            }
            $dimmList += @{
                capacityGB   = [math]::Round($dimm.Capacity / 1GB, 1)
                speedMHz     = [int]$dimm.ConfiguredClockSpeed
                type         = $memType
                manufacturer = ($dimm.Manufacturer -replace '\s+', ' ').Trim()
                partNumber   = ($dimm.PartNumber -replace '\s+', ' ').Trim()
                slot         = $dimm.DeviceLocator
                formFactor   = $dimm.FormFactor
            }
        }
    }
    $totalSlots = 0
    if ($slots) {
        foreach ($s in $slots) {
            $totalSlots += [int]$s.MemoryDevices
        }
    }
    return @{
        dimms       = $dimmList
        slotsUsed   = $dimmList.Count
        slotsTotal  = $totalSlots
        totalGB     = [math]::Round(($dimmList | ForEach-Object { $_.capacityGB } | Measure-Object -Sum).Sum, 1)
    }
}
function Get-StorageDetails {
    $disks = Get-SafeCimInstance -ClassName Win32_DiskDrive
    $driveList = @()
    if ($disks) {
        foreach ($disk in $disks) {
            $interface = "Unknown"
            if ($disk.InterfaceType) {
                $interface = $disk.InterfaceType
            }
            if ($disk.Model -match 'NVMe' -or $disk.PNPDeviceID -match 'NVME') {
                $interface = "NVMe"
            }
            $smartStatus = "Unknown"
            try {
                $smartData = Get-CimInstance -Namespace "root\wmi" -ClassName MSStorageDriver_FailurePredictStatus -ErrorAction Stop |
                    Where-Object { $_.InstanceName -match [regex]::Escape($disk.PNPDeviceID.Replace('\', '\\')) } |
                    Select-Object -First 1
                if ($smartData) {
                    $smartStatus = if ($smartData.PredictFailure) { "Warning" } else { "Healthy" }
                }
            } catch {
            }
            $driveList += @{
                model        = ($disk.Model -replace '\s+', ' ').Trim()
                serialNumber = ($disk.SerialNumber -replace '\s+', ' ').Trim()
                capacityGB   = [math]::Round($disk.Size / 1GB, 1)
                interface    = $interface
                mediaType    = $disk.MediaType
                firmware     = $disk.FirmwareRevision
                smartStatus  = $smartStatus
            }
        }
    }
    return $driveList
}
function Get-MotherboardDetails {
    $board = Get-SafeCimInstance -ClassName Win32_BaseBoard | Select-Object -First 1
    $bios = Get-SafeCimInstance -ClassName Win32_BIOS | Select-Object -First 1
    if (-not $board -and -not $bios) { return $null }
    return @{
        manufacturer  = if ($board) { ($board.Manufacturer -replace '\s+', ' ').Trim() } else { $null }
        model         = if ($board) { ($board.Product -replace '\s+', ' ').Trim() } else { $null }
        biosVersion   = if ($bios) { $bios.SMBIOSBIOSVersion } else { $null }
        biosDate      = if ($bios -and $bios.ReleaseDate) { $bios.ReleaseDate.ToString("yyyy-MM-dd") } else { $null }
        biosVendor    = if ($bios) { ($bios.Manufacturer -replace '\s+', ' ').Trim() } else { $null }
    }
}
function Get-GpuDetails {
    $gpus = Get-SafeCimInstance -ClassName Win32_VideoController
    if (-not $gpus) { return @() }
    $gpuList = @()
    foreach ($gpu in $gpus) {
        $vramMB = 0
        if ($gpu.AdapterRAM -and $gpu.AdapterRAM -gt 0) {
            $vramMB = [math]::Round($gpu.AdapterRAM / 1MB)
        }
        $gpuList += @{
            model         = ($gpu.Name -replace '\s+', ' ').Trim()
            vramMB        = $vramMB
            driverVersion = $gpu.DriverVersion
            driverDate    = if ($gpu.DriverDate) { $gpu.DriverDate.ToString("yyyy-MM-dd") } else { $null }
            status        = $gpu.Status
        }
    }
    return $gpuList
}
function Get-NetworkDetails {
    $adapters = Get-SafeCimInstance -ClassName Win32_NetworkAdapter |
        Where-Object { $_.PhysicalAdapter -eq $true -and $_.NetConnectionID }
    if (-not $adapters) { return @() }
    $adapterList = @()
    foreach ($adapter in $adapters) {
        $adapterType = "Other"
        if ($adapter.Name -match 'Wi-?Fi|Wireless|802\.11') {
            $adapterType = "WiFi"
        } elseif ($adapter.Name -match 'Ethernet|LAN|Realtek|Intel.*I2[0-9]|Broadcom') {
            $adapterType = "Ethernet"
        } elseif ($adapter.Name -match 'Bluetooth') {
            $adapterType = "Bluetooth"
        }
        $speedMbps = 0
        if ($adapter.Speed) {
            $speedMbps = [math]::Round($adapter.Speed / 1000000)
        }
        $adapterList += @{
            name     = $adapter.Name
            type     = $adapterType
            speedMbps = $speedMbps
            macAddress = $adapter.MACAddress
            status    = $adapter.NetConnectionStatus
        }
    }
    return $adapterList
}
function Get-BatteryDetails {
    $batteries = Get-SafeCimInstance -ClassName Win32_Battery
    if (-not $batteries) { return $null }
    $battery = $batteries | Select-Object -First 1
    $designCapacity = 0
    $fullChargeCapacity = 0
    $healthPercent = 0
    try {
        $staticData = Get-CimInstance -Namespace "root\wmi" -ClassName BatteryStaticData -ErrorAction Stop | Select-Object -First 1
        if ($staticData) {
            $designCapacity = [int]$staticData.DesignedCapacity
        }
    } catch { }
    try {
        $fullData = Get-CimInstance -Namespace "root\wmi" -ClassName BatteryFullChargedCapacity -ErrorAction Stop | Select-Object -First 1
        if ($fullData) {
            $fullChargeCapacity = [int]$fullData.FullChargedCapacity
        }
    } catch { }
    if ($designCapacity -gt 0 -and $fullChargeCapacity -gt 0) {
        $healthPercent = [math]::Round(($fullChargeCapacity / $designCapacity) * 100, 1)
    }
    return @{
        designCapacityMWh     = $designCapacity
        currentCapacityMWh    = $fullChargeCapacity
        healthPercent         = $healthPercent
        status                = $battery.Status
        estimatedChargePercent = [int]$battery.EstimatedChargeRemaining
    }
}
try {
    Write-Status "Relian Hardware Inventory v1.0 starting"
    $inventory = @{
        cpu         = Get-CpuDetails
        memory      = Get-MemoryDetails
        storage     = Get-StorageDetails
        motherboard = Get-MotherboardDetails
        gpu         = Get-GpuDetails
        network     = Get-NetworkDetails
        battery     = Get-BatteryDetails
        timestamp   = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
        version     = "1.0"
    }
    $json = $inventory | ConvertTo-Json -Depth 4 -Compress
    Write-Status "Inventory collected: $($json.Length) bytes"
    try {
        if ($ReportOnly) {
            Write-Host "INVENTORY_RESULT:$json"
        } else {
            $html = '<pre>' + [System.Net.WebUtility]::HtmlEncode($json) + '</pre>'
            if ($html.Length -gt 200000) { throw "Result is $($html.Length) characters; a NinjaOne WYSIWYG field holds 200000, so it is not written truncated" }
            $html | Ninja-Property-Set-Piped relianHardwareInventory
            Write-Status "Hardware inventory written to relianHardwareInventory custom field"
        }
        [ordered]@{ field = 'relianHardwareInventory'; written = -not $ReportOnly; bytes = $json.Length } | ConvertTo-Json -Compress
    } catch {
        Write-Status "Could not write to custom field: $_" "WARN"
        Write-Host "INVENTORY_RESULT:$json"
        throw
    }
} catch {
    Write-Status "Inventory error: $_" "ERROR"
    Write-Status $_.ScriptStackTrace "ERROR"
    throw
}
