$marker = Join-Path $env:ProgramData 'Relian\ninja-reset\done.txt'
if (Test-Path -LiteralPath $marker) {
    Write-Output 'Relian Ninja reset done'
    exit 0
}
exit 1
