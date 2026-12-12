<#
.SYNOPSIS
    Estado y actualizacion de varios proyectos instalados con agent-baseline.

.DESCRIPTION
    Recorre las carpetas hijas directas de -Root buscando .baseline.json.
    -Status (defecto) muestra modo, version fijada, version objetivo, targets y skills.
    -Update corre install.ps1 -Update en los proyectos atrasados.
    -Canary limita a proyectos concretos (nombre de carpeta) y -Window a los primeros N.

.EXAMPLE
    .\tools\fleet.ps1 -Root D:\Repo
    .\tools\fleet.ps1 -Root D:\Repo -Update -WhatIf
    .\tools\fleet.ps1 -Root D:\Repo -Update -Canary frontend -Window 1
#>
param(
    [string]$Root = '.',
    [switch]$Update,
    [string[]]$Canary,
    [int]$Window = 0,
    [switch]$WhatIf
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}

$Install = Join-Path $PSScriptRoot 'install.ps1'
if (-not (Test-Path -LiteralPath $Install)) { throw "No encuentro install.ps1 junto a fleet.ps1" }
# En Linux no existe 'powershell' (solo pwsh): usa el ejecutable que corre este script.
$ShellExe = if ($env:OS -eq 'Windows_NT') { 'powershell' } else { 'pwsh' }
try { $shellPath = (Get-Process -Id $PID).Path; if ($shellPath) { $ShellExe = $shellPath } } catch {}
$CatalogVersion = ([System.IO.File]::ReadAllText((Join-Path (Split-Path $PSScriptRoot -Parent) 'VERSION'))).Trim()
$Root = (Resolve-Path -LiteralPath $Root).Path

function Get-TargetVersion {
    param([string]$Mode, [string]$GlobalRoot)
    if ($Mode -eq 'global') {
        if (-not $GlobalRoot) { return '' }
        $v = Join-Path $GlobalRoot 'VERSION'
        if (-not (Test-Path -LiteralPath $v)) { return '' }
        return ([System.IO.File]::ReadAllText($v)).Trim()
    }
    return $CatalogVersion
}

$projects = @()
foreach ($dir in @(Get-ChildItem -LiteralPath $Root -Directory | Sort-Object Name)) {
    $mPath = Join-Path $dir.FullName '.baseline.json'
    if (-not (Test-Path -LiteralPath $mPath)) { continue }
    $state = 'OK'
    $m = $null
    try { $m = [System.IO.File]::ReadAllText($mPath) | ConvertFrom-Json } catch { $m = $null }
    if ($m -eq $null) {
        $projects += [pscustomobject]@{ Name = $dir.Name; Mode = '?'; Pin = ''; Target = ''; Targets = ''; Skills = 0; State = 'manifiesto ilegible'; Path = $dir.FullName; GlobalRoot = '' }
        continue
    }
    $mode = 'local'
    if ($m.PSObject.Properties['mode'] -and $m.mode) { $mode = [string]$m.mode }
    $pin = ''
    if ($m.PSObject.Properties['baselineVersion']) { $pin = [string]$m.baselineVersion }
    $globalRoot = ''
    if ($m.PSObject.Properties['globalRoot'] -and $m.globalRoot) { $globalRoot = [string]$m.globalRoot }
    $targets = @()
    if ($m.PSObject.Properties['targets']) { $targets = @(@($m.targets) | Where-Object { $_ }) }
    $skills = @()
    if ($m.PSObject.Properties['skills']) { $skills = @(@($m.skills) | Where-Object { $_ }) }
    $target = Get-TargetVersion -Mode $mode -GlobalRoot $globalRoot
    if ($mode -eq 'global' -and -not $target) {
        $state = 'sin global'
    } elseif ($pin -and $target) {
        $pinV = $null; $tgtV = $null
        try { $pinV = [version]$pin } catch {}
        try { $tgtV = [version]$target } catch {}
        if ($pinV -ne $null -and $tgtV -ne $null -and $pinV -lt $tgtV) { $state = 'atrasado' }
        elseif ($pinV -ne $null -and $tgtV -ne $null -and $pinV -gt $tgtV) { $state = 'pin adelantado' }
    } else {
        $state = 'sin version'
    }
    $projects += [pscustomobject]@{ Name = $dir.Name; Mode = $mode; Pin = $pin; Target = $target; Targets = ($targets -join ','); Skills = $skills.Count; State = $state; Path = $dir.FullName; GlobalRoot = $globalRoot }
}

Write-Host ""
Write-Host ("Fleet: {0} proyecto(s) en {1} - catalogo v{2}" -f $projects.Count, $Root, $CatalogVersion) -ForegroundColor Cyan
if ($projects.Count -eq 0) {
    Write-Host "No hay .baseline.json en carpetas hijas." -ForegroundColor Yellow
    exit 0
}
$projects | Format-Table Name, Mode, Pin, Target, Targets, Skills, State -AutoSize

if (-not $Update) { exit 0 }

$eligible = @($projects | Where-Object { $_.State -eq 'atrasado' })
if ($Canary -and @($Canary).Count -gt 0) {
    $names = @($Canary | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToLower() } | Where-Object { $_ })
    $eligible = @($eligible | Where-Object { $names -contains $_.Name.ToLower() })
}
if ($Window -gt 0) { $eligible = @($eligible | Select-Object -First $Window) }

if ($eligible.Count -eq 0) {
    Write-Host "Nada que actualizar (sin proyectos atrasados que cumplan el filtro)." -ForegroundColor Green
    exit 0
}

$failed = 0
foreach ($p in $eligible) {
    Write-Host ""
    Write-Host ("[fleet] {0}: {1} -> {2}" -f $p.Name, $p.Pin, $p.Target) -ForegroundColor White
    if ($WhatIf) { Write-Host "  plan: install.ps1 -Project <ruta> -Update" -ForegroundColor Yellow; continue }
    $cliArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Install, '-Project', $p.Path, '-Update')
    if ($p.Mode -eq 'global' -and $p.GlobalRoot) { $cliArgs += @('-GlobalPath', $p.GlobalRoot) }
    & $ShellExe @cliArgs
    if ($LASTEXITCODE -ne 0) { $failed++; Write-Host ("  FALLO en {0}" -f $p.Name) -ForegroundColor Red }
}
if ($failed -gt 0) { Write-Host ("Fleet: {0} fallo(s)" -f $failed) -ForegroundColor Red; exit 1 }
Write-Host "Fleet: OK" -ForegroundColor Green
