# English launcher, consistent with LAB11.
$Lang = 'EN'
try {
    if ($PSScriptRoot -and (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'Check-Lab12.ps1'))) {
        & (Join-Path $PSScriptRoot 'Check-Lab12.ps1')
    } else {
        Invoke-RestMethod `
            'https://raw.githubusercontent.com/Kauno-Kolegija/KK-Azure/main/Lab12/Check-Lab12.ps1' `
            -ErrorAction Stop | Invoke-Expression
    }
} catch {
    Write-Error 'Failed to load LAB 12 validation script.'
    throw
}
