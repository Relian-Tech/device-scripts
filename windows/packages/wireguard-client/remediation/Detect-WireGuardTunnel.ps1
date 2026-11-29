$ErrorActionPreference = 'Stop'
$RelianWireGuardPin = '1.1.1'
$programData = $env:ProgramData
if ([string]::IsNullOrWhiteSpace($programData)) { $programData = 'C:\ProgramData' }
$package = [IO.Path]::Combine($programData, 'Relian', 'WireGuard', 'bin', 'Invoke-WireGuardClient.ps1')
if (-not (Test-Path -LiteralPath $package -PathType Leaf)) {
    Write-Output '{"v":1,"tunnel":null,"publicKey":null,"address":null,"service":"Absent","handshakeAge":null,"wgVersion":null,"onOfficeLan":null,"legacyTunnels":[],"mapState":"none","errors":["package not staged"]}'
    exit 0
}
& $package -DeploymentType Install -Action Report -PinVersion $RelianWireGuardPin
exit $LASTEXITCODE
