# English launcher
$Lang = 'EN'
try {
    Invoke-RestMethod `
        'https://raw.githubusercontent.com/Kauno-Kolegija/KK-Azure/main/Lab12/Check-Lab12.ps1' `
        -ErrorAction Stop | Invoke-Expression
} catch {
    Write-Error 'Failed to load LAB 12 validation script.'
    throw
}
