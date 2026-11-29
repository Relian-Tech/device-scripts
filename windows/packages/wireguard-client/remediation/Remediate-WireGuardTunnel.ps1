$ErrorActionPreference = 'Stop'
$RelianWireGuardPin = '1.1.1'
$programData = $env:ProgramData
if ([string]::IsNullOrWhiteSpace($programData)) { $programData = 'C:\ProgramData' }
$package = [IO.Path]::Combine($programData, 'Relian', 'WireGuard', 'bin', 'Invoke-WireGuardClient.ps1')
if (-not (Test-Path -LiteralPath $package -PathType Leaf)) {
    Write-Output '{"mode":"Apply","errors":["package not staged"]}'
    exit 1
}
& $package -DeploymentType Install -Action Apply -PinVersion $RelianWireGuardPin
exit $LASTEXITCODE
