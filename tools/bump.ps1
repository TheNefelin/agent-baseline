<#
.SYNOPSIS
    Sube VERSION con cascada semver y prepara la entrada del CHANGELOG.

.DESCRIPTION
    -Patch  corrige sin capacidad nueva      0.8.0 -> 0.8.1
    -Minor  agrega capacidad o skill         0.8.10 -> 0.9.0
    -Major  cambia como trabaja el agente     0.9.25 -> 1.0.0
    Al subir un numero superior, los inferiores se resetean a 0.

.EXAMPLE
    .\tools\bump.ps1 -Patch -WhatIf
#>
param(
    [switch]$Patch,
    [switch]$Minor,
    [switch]$Major,
    [switch]$WhatIf
)
$ErrorActionPreference = 'Stop'

$Root = Split-Path -Parent $PSScriptRoot
$versionPath = Join-Path $Root 'VERSION'
$changelogPath = Join-Path $Root 'CHANGELOG.md'
$utf8 = New-Object System.Text.UTF8Encoding($false)

$current = ([System.IO.File]::ReadAllText($versionPath)).Trim()
$v = $null
try { $v = [version]$current } catch { throw "VERSION invalida: $current" }

$count = 0
if ($Patch) { $count++ }
if ($Minor) { $count++ }
if ($Major) { $count++ }
if ($count -ne 1) { throw "Usa exactamente uno: -Patch, -Minor o -Major" }

$nMajor = [int]$v.Major
$nMinor = [int]$v.Minor
$nBuild = [int]$v.Build
if ($Major) {
    $nMajor++
    $nMinor = 0
    $nBuild = 0
} elseif ($Minor) {
    $nMinor++
    $nBuild = 0
} else {
    $nBuild++
}
$new = "$nMajor.$nMinor.$nBuild"

$changelog = [System.IO.File]::ReadAllText($changelogPath)
if ($changelog -notmatch ('(?m)^## \[' + [regex]::Escape($current) + '\]')) {
    throw "La version actual $current no tiene entrada en CHANGELOG.md. Registrala antes de subir."
}
if ($changelog -match ('(?m)^## \[' + [regex]::Escape($new) + '\]')) {
    throw "CHANGELOG.md ya tiene una entrada para $new"
}

Write-Host ("VERSION: {0} -> {1}" -f $current, $new) -ForegroundColor Cyan
if ($WhatIf) {
    Write-Host "Plan (no se escribe nada): actualizar VERSION y agregar la entrada del CHANGELOG." -ForegroundColor Yellow
    return
}

$date = (Get-Date).ToString('yyyy-MM-dd')
$skeleton = "## [$new] - $date`n`n### Agregado`n- (describir)`n`n### Corregido`n- (describir)`n`n"
$idx = [regex]::Match($changelog, '(?m)^## \[').Index
$updated = $changelog.Substring(0, $idx) + $skeleton + $changelog.Substring($idx)

[System.IO.File]::WriteAllText($versionPath, $new + "`n", $utf8)
[System.IO.File]::WriteAllText($changelogPath, $updated, $utf8)
Write-Host ("Listo: {0}. Completa la entrada del CHANGELOG." -f $new) -ForegroundColor Green
