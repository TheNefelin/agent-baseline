<#
.SYNOPSIS
    Instala, actualiza, diagnostica o quita agent-baseline en un proyecto o workspace.

.DESCRIPTION
    Modo local (recomendado): copia reglas y skills dentro del proyecto, en .baseline/,
    y deja un puntero en AGENTS.md. El modo global queda para una version posterior.

    -Project   instala en un proyecto
    -Workspace instala ruteo en la raiz de un workspace multi-proyecto
    -Mode      auto (por defecto), project o workspace. Fuerza el modo sin preguntar.
    -Update    refresca lo ya instalado segun el manifiesto
    -Doctor    verifica hashes, puntero, target y lista de skills contra el manifiesto
    -Uninstall quita solo lo que agrego, y conserva la memoria del proyecto
    -CheckUpdate consulta el VERSION remoto y avisa si hay una version nueva (solo lectura)

.PARAMETER Skills
    Skills a instalar, separadas por coma. Si se omite, se detectan por marcadores.

.PARAMETER Target
    Cliente a configurar: none (por defecto), opencode, cline o kilo.

.PARAMETER UpdateSource
    Origen del VERSION remoto para -CheckUpdate: URL http(s) o ruta local (espejos internos, tests).
    Por defecto apunta al repositorio oficial de agent-baseline.

.EXAMPLE
    .\tools\install.ps1 -Project D:\Repo\frontend -Skills angular
    .\tools\install.ps1 -Project . -WhatIf
    .\tools\install.ps1 -Workspace D:\Repo
    .\tools\install.ps1 -Mode workspace -Workspace .
    .\tools\install.ps1 -Mode project -Project .
    .\tools\install.ps1 -Project . -Doctor
    .\tools\install.ps1 -Project . -Uninstall -WhatIf
    .\tools\install.ps1 -CheckUpdate
#>
param(
    [string]$Project,
    [string]$Workspace,
    [string[]]$Skills,
    [string[]]$Target = 'none',
    [ValidateSet('auto','project','workspace','global')]
    [string]$Mode = 'auto',
    [switch]$Global,
    [string]$GlobalPath,
    [switch]$Update,
    [switch]$Uninstall,
    [switch]$Doctor,
    [switch]$WhatIf,
    [switch]$DryRun,
    [switch]$ListSkills,
    [switch]$CheckUpdate,
    [switch]$SelfUpdate,
    [string]$UpdateSource = 'https://raw.githubusercontent.com/TheNefelin/agent-baseline/main/VERSION',
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}

if ($DryRun) { $WhatIf = $true }

if ($Skills) {
    $Skills = @($Skills | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

$Root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$Version = ([System.IO.File]::ReadAllText((Join-Path $Root 'VERSION'))).Trim()
$ManifestName = '.baseline.json'
$PayloadDir = '.baseline'
$BackupRoot = '.baseline-backup'
# Skills nucleares: las reglas (AGENTS.md seccion 11) las citan, asi que deben viajar siempre.
$CoreSkills = @('memoria')
$Utf8 = New-Object System.Text.UTF8Encoding($false)
# Junction solo existe en Windows; en Unix el enlace es un symlink. $IsWindows no existe
# en Windows PowerShell 5.1, asi que se detecta por entorno.
$IsWindowsHost = ($env:OS -eq 'Windows_NT')

function Fail { param([string]$Message) Write-Host $Message -ForegroundColor Red; exit 1 }
function Write-Utf8 { param([string]$Path, [string]$Text) [System.IO.File]::WriteAllText($Path, $Text, $Utf8) }
function Get-Sha { param([string]$Path) (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash }

function Get-Template {
    param([string]$RelPath)
    $full = Join-Path $Root $RelPath
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { Fail "Falta la plantilla: $RelPath" }
    if ([string]::IsNullOrWhiteSpace([System.IO.File]::ReadAllText($full))) { Fail "La plantilla esta vacia: $RelPath" }
    return $full
}

function Get-MissingSections {
    param([string]$Path, [string[]]$Required)
    if (-not (Test-Path -LiteralPath $Path)) { return @($Required) }
    $text = [System.IO.File]::ReadAllText($Path)
    return @($Required | Where-Object { $text -notmatch ('(?m)^' + [regex]::Escape($_)) })
}

# Estandariza la memoria sin borrar contenido: recorta espacios, colapsa lineas en
# blanco y agrega las secciones base que falten desde la plantilla.
function Format-MemoryFile {
    param([string]$Path, [string]$TemplateRel, [string[]]$Required, [string]$BackupDir = '')
    $tpl = [System.IO.File]::ReadAllText((Get-Template $TemplateRel))
    $original = [System.IO.File]::ReadAllText($Path)
    $text = ($original -replace "`r`n", "`n")
    $text = (@($text -split "`n" | ForEach-Object { $_.TrimEnd() }) -join "`n")
    $text = [regex]::Replace($text, "(`n){3,}", "`n`n").Trim()
    foreach ($h in @($Required)) {
        if ($text -match ('(?m)^' + [regex]::Escape($h))) { continue }
        $block = [regex]::Match($tpl, ('(?ms)^' + [regex]::Escape($h) + '[^\n]*\n.*?(?=^## |\z)')).Value.Trim()
        if ($block) { $text = $text + "`n`n" + $block }
    }
    $text = $text.TrimEnd() + "`n"
    if ($text -ne $original) {
        if ($BackupDir) { Backup-File -Path $Path -BackupDir $BackupDir }
        Write-Utf8 $Path $text
        return $true
    }
    return $false
}

function Get-RemoteVersion {
    param([string]$Source)
    if (Test-Path -LiteralPath $Source -PathType Leaf) {
        return ([System.IO.File]::ReadAllText($Source)).Trim()
    }
    $resp = Invoke-WebRequest -Uri $Source -UseBasicParsing -TimeoutSec 10
    return ([string]$resp.Content).Trim()
}

function Get-SkillNames {
    Get-ChildItem -LiteralPath (Join-Path $Root 'skills') -Directory |
        Sort-Object Name | Select-Object -ExpandProperty Name
}

function Get-GlobalRoot {
    if ($GlobalPath) { return [System.IO.Path]::GetFullPath($GlobalPath) }
    return (Join-Path $HOME '.agent-baseline')
}

function Show-Skills {
    $skills = @()
    foreach ($dir in (Get-ChildItem -LiteralPath (Join-Path $Root 'skills') -Directory | Sort-Object Name)) {
        $sf = Join-Path $dir.FullName 'SKILL.md'
        $desc = ''
        if (Test-Path -LiteralPath $sf) {
            $text = [System.IO.File]::ReadAllText($sf, [System.Text.Encoding]::UTF8)
            if ($text -match '(?m)^description:\s*(.+)$' -and $text -match '(?ms)^---\n.*?^---') {
                $m = [regex]::Match($text, '(?m)^description:\s*(.+)$')
                if ($m.Success) { $desc = $m.Groups[1].Value.Trim().Trim('"').Trim("'") }
            }
        }
        $skills += [pscustomobject]@{ Name = $dir.Name; Description = $desc }
    }
    Write-Host ""
    Write-Host ("Skills disponibles en el catalogo ({0}):" -f $skills.Count) -ForegroundColor Cyan
    foreach ($s in $skills) {
        if ($s.Description) {
            Write-Host ("  {0,-16} {1}" -f $s.Name, $s.Description)
        } else {
            Write-Host ("  {0,-16}" -f $s.Name)
        }
    }
    Write-Host ""
    Write-Host "Uso: .\tools\install.ps1 -Project . -Skills <skill1,skill2>" -ForegroundColor DarkGray
}

function Assert-Skills {
    param([string[]]$SkillList)
    $valid = @(Get-SkillNames)
    foreach ($s in @($SkillList)) {
        if ([string]::IsNullOrWhiteSpace($s)) { continue }
        if ($valid -notcontains $s) {
            Fail ("Skill desconocida: {0}. Validas: {1}" -f $s, ($valid -join ', '))
        }
    }
}

function Assert-Target {
    param([string]$Value)
    $valid = @('none', 'opencode', 'cline', 'kilo')
    if ($valid -notcontains $Value) {
        Fail ("Target desconocido: {0}. Validos: {1}" -f $Value, ($valid -join ', '))
    }
}

function Normalize-Targets {
    param([string[]]$Values)
    $list = @(@($Values) | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } |
        Where-Object { $_ } | Select-Object -Unique)
    if ($list.Count -eq 0) { $list = @('none') }
    if ($list.Count -gt 1) { $list = @($list | Where-Object { $_ -ne 'none' }) }
    return $list
}

function Detect-Skills {
    param([string]$Path)
    $found = New-Object System.Collections.Generic.List[string]
    if (Test-Path -LiteralPath (Join-Path $Path 'angular.json')) { $found.Add('angular') }
    $hasPy = $false
    $pyContent = ''
    if (Test-Path -LiteralPath (Join-Path $Path 'pyproject.toml')) {
        $hasPy = $true
        try { $pyContent += ([System.IO.File]::ReadAllText((Join-Path $Path 'pyproject.toml'))) + "`n" } catch {}
    }
    if (Test-Path -LiteralPath (Join-Path $Path 'requirements.txt')) {
        $hasPy = $true
        try { $pyContent += ([System.IO.File]::ReadAllText((Join-Path $Path 'requirements.txt'))) + "`n" } catch {}
    }
    if ($hasPy) {
        $lc = $pyContent.ToLower()
        if ($lc -match 'fastapi') { $found.Add('fastapi') }
        if ($lc -match 'sqlalchemy|psycopg|pymysql|aiomysql|asyncpg|django.db|sqlmodel') { $found.Add('sql') }
    }
    if (Test-Path -LiteralPath (Join-Path $Path 'Dockerfile')) { $found.Add('docker') }
    if (Test-Path -LiteralPath (Join-Path $Path 'docker-compose.yml')) { $found.Add('docker') }
    if (Test-Path -LiteralPath (Join-Path $Path '.github/workflows')) { $found.Add('github-actions') }
    if (Test-Path -LiteralPath (Join-Path $Path 'Chart.yaml')) { $found.Add('kubernetes') }
    if ((Test-Path -LiteralPath (Join-Path $Path 'astro.config.mjs')) -or (Test-Path -LiteralPath (Join-Path $Path 'astro.config.ts'))) { $found.Add('astro') }
    Get-ChildItem -LiteralPath $Path -Filter *.csproj -Recurse -Depth 3 -ErrorAction SilentlyContinue | ForEach-Object { if ($found -notcontains 'dotnet') { $found.Add('dotnet') } }
    # Una deteccion sin skill en el catalogo no debe abortar la instalacion.
    $valid = @(Get-SkillNames)
    return @($found | Where-Object { $valid -contains $_ } | Select-Object -Unique)
}

function Ask-Choice {
    param([string]$Question, [string[]]$Options)
    Write-Host ""
    Write-Host $Question -ForegroundColor Cyan
    for ($i = 0; $i -lt $Options.Count; $i++) { Write-Host ("  [{0}] {1}" -f ($i + 1), $Options[$i]) }
    while ($true) {
        $answer = Read-Host "Opcion"
        $n = 0
        if ([int]::TryParse($answer, [ref]$n) -and $n -ge 1 -and $n -le $Options.Count) { return $n }
        Write-Host "  Elige un numero entre 1 y $($Options.Count)" -ForegroundColor Yellow
    }
}

function New-BackupDir {
    param([string]$Path)
    $root = Join-Path $Path $BackupRoot
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
    $dir = Join-Path $root $stamp
    $n = 2
    while (Test-Path -LiteralPath $dir) {
        $dir = Join-Path $root ("{0}-{1}" -f $stamp, $n)
        $n++
    }
    return $dir
}

function Backup-File {
    param([string]$Path, [string]$BackupDir)
    if (-not (Test-Path -LiteralPath $Path)) { return }
    New-Item -ItemType Directory -Force -Path $BackupDir | Out-Null
    $item = Get-Item -LiteralPath $Path -Force
    $dest = Join-Path $BackupDir (Split-Path $Path -Leaf)
    # Dos operaciones en el mismo segundo comparten la carpeta de respaldo: numerar el
    # destino evita que Copy-Item anide (.baseline/.baseline) y pierda el respaldo previo.
    if (Test-Path -LiteralPath $dest) {
        $base = [System.IO.Path]::GetFileNameWithoutExtension($dest)
        $ext = [System.IO.Path]::GetExtension($dest)
        $n = 2
        do {
            $dest = Join-Path $BackupDir ("{0}-{1}{2}" -f $base, $n, $ext)
            $n++
        } while (Test-Path -LiteralPath $dest)
    }
    if ($item.PSIsContainer) {
        Copy-Item -LiteralPath $Path -Destination $dest -Recurse -Force
    } else {
        Copy-Item -LiteralPath $Path -Destination $dest -Force
    }
}

function Test-AdapterExists {
    param([string]$Path)
    # Test-Path da False en un enlace roto. Listar la carpeta padre si que lo ve.
    $parent = Split-Path $Path -Parent
    $leaf = Split-Path $Path -Leaf
    if (-not (Test-Path -LiteralPath $parent)) { return $false }
    $hit = @(Get-ChildItem -LiteralPath $parent -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -eq $leaf })
    return ($hit.Count -gt 0)
}

function Remove-AdapterPath {
    param([string]$Path)
    # Un enlace (junction o symlink) se borra como enlace: nunca se toca su destino.
    $exists = Test-AdapterExists -Path $Path
    if (-not $exists) { return $true }
    $resolves = Test-Path -LiteralPath $Path
    $isLink = $true
    try {
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        $isLink = (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
    } catch {
        $isLink = $true
    }
    if ($isLink) {
        if ($resolves) {
            # Enlace que resuelve: se borra el enlace, nunca el destino.
            try { [System.IO.Directory]::Delete($Path); return $true } catch {}
            try { Remove-Item -LiteralPath $Path -Force -ErrorAction Stop; return $true } catch {}
        }
        # Enlace roto: el destino no existe, asi que -Recurse no puede tocarlo.
        try { Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop; return $true } catch {}
        return $false
    }
    # Directorio real con contenido: reportar si de verdad se borro.
    Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue
    return (-not (Test-AdapterExists -Path $Path))
}

function Test-AdapterLink {
    param([string]$Path)
    # Un enlace sirve solo si resuelve y deja leer el contenido a traves de el.
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    return (Test-Path -LiteralPath (Join-Path $Path 'SKILL.md'))
}

function Get-AdapterKind {
    param([string]$Path)
    try {
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            if ($IsWindowsHost) { return 'junction' }
            return 'symlink'
        }
    } catch {}
    return 'copy'
}

function Copy-AdapterDir {
    param([string]$Src, [string]$Dst)
    # Copia el contenido dentro de $Dst. Crear $Dst primero y copiar cada entrada evita
    # que Copy-Item anide cuando el destino ya existe.
    New-Item -ItemType Directory -Force -Path $Dst | Out-Null
    foreach ($item in @(Get-ChildItem -LiteralPath $Src -Force -ErrorAction SilentlyContinue)) {
        Copy-Item -LiteralPath $item.FullName -Destination $Dst -Recurse -Force
    }
}

function New-AdapterLink {
    param([string]$Src, [string]$Dst)
    # Devuelve el tipo de enlace creado. Cada intento se VERIFICA: New-Item puede no
    # lanzar error y aun asi no dejar un enlace resoluble (Junction se crea pero no
    # resuelve en Unix). Si el enlace no sirve, se retira y se pasa al siguiente.
    # La copia es el ultimo recurso y siempre funciona.
    $srcResolved = (Resolve-Path -LiteralPath $Src).Path
    $kinds = if ($IsWindowsHost) { @('Junction', 'SymbolicLink') } else { @('SymbolicLink', 'Junction') }
    foreach ($kind in $kinds) {
        if (Test-AdapterExists -Path $Dst) { Remove-AdapterPath -Path $Dst | Out-Null }
        try {
            New-Item -ItemType $kind -Path $Dst -Target $srcResolved -ErrorAction Stop | Out-Null
        } catch {
            Remove-AdapterPath -Path $Dst | Out-Null
            continue
        }
        if (Test-AdapterLink -Path $Dst) { return (Get-AdapterKind -Path $Dst) }
        Remove-AdapterPath -Path $Dst | Out-Null
    }
    if (Test-AdapterExists -Path $Dst) { Remove-AdapterPath -Path $Dst | Out-Null }
    Copy-AdapterDir -Src $Src -Dst $Dst
    return 'copy'
}
function Test-AdapterOwned {
    param([string]$Path, [string]$SourceDir)
    # Solo se reemplaza lo que creo este instalador: un enlace hacia SourceDir o una
    # copia cuyo SKILL.md coincide. Un directorio ajeno se conserva.
    if (-not (Test-AdapterExists -Path $Path)) { return $true }
    try {
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            $target = @($item.Target)[0]
            if (-not $target) { return $false }
            $targetFull = [System.IO.Path]::GetFullPath([string]$target)
            $sourceFull = [System.IO.Path]::GetFullPath($SourceDir)
            return $targetFull.StartsWith($sourceFull, [System.StringComparison]::OrdinalIgnoreCase)
        }
        $leaf = Split-Path $Path -Leaf
        $srcSkill = Join-Path (Join-Path $SourceDir $leaf) 'SKILL.md'
        $dstSkill = Join-Path $Path 'SKILL.md'
        if ((Test-Path -LiteralPath $srcSkill) -and (Test-Path -LiteralPath $dstSkill)) {
            return ((Get-Sha $srcSkill) -eq (Get-Sha $dstSkill))
        }
    } catch { return $false }
    return $false
}
function Sync-AdapterSkill {
    param([string]$Skill, [string]$SourceDir, [string]$DestDir)
    $src = Join-Path $SourceDir $Skill
    if (-not (Test-Path -LiteralPath $src)) { return 'none' }
    New-Item -ItemType Directory -Force -Path $DestDir | Out-Null
    $dst = Join-Path $DestDir $Skill
    if (Test-AdapterExists -Path $dst) {
        if (-not (Test-AdapterOwned -Path $dst -SourceDir $SourceDir)) {
            Write-Host ("  AVISO adaptador ajeno conservado: {0}" -f $dst) -ForegroundColor Yellow
            return 'skip'
        }
        Remove-AdapterPath -Path $dst | Out-Null
    }
    return (New-AdapterLink -Src $src -Dst $dst)
}

function Sync-AdapterSkills {
    param([string]$SourceDir, [string]$DestDir, [string[]]$Declared)
    $declared = @(@($Declared) | Where-Object { $_ } | Select-Object -Unique)
    New-Item -ItemType Directory -Force -Path $DestDir | Out-Null
    $children = @(Get-ChildItem -LiteralPath $DestDir -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.PSIsContainer -or $_.LinkType })
    foreach ($d in $children) {
        if ($null -eq $d) { continue }
        if ($declared -contains $d.Name) { continue }
        if (-not (Test-AdapterOwned -Path $d.FullName -SourceDir $SourceDir)) {
            Write-Host ("  AVISO adaptador ajeno conservado: {0}" -f $d.FullName) -ForegroundColor Yellow
            continue
        }
        Remove-AdapterPath -Path $d.FullName | Out-Null
    }
    $kinds = @()
    foreach ($s in $declared) {
        $k = Sync-AdapterSkill -Skill $s -SourceDir $SourceDir -DestDir $DestDir
        if ($k -and $k -ne 'none') { $kinds += $k }
    }
    if ($kinds.Count -gt 0) {
        $summary = (@($kinds | Select-Object -Unique) -join '/')
        Write-Host ("  adaptador: {0} ({1} skill(s), {2})" -f $DestDir, $declared.Count, $summary)
    }
}

function Remove-AdapterSkills {
    param([string]$DestDir, [string[]]$Declared)
    if (-not (Test-Path -LiteralPath $DestDir)) { return }
    foreach ($s in @($Declared)) {
        if ([string]::IsNullOrWhiteSpace($s)) { continue }
        $dst = Join-Path $DestDir $s
        Remove-AdapterPath -Path $dst
    }
    if (@(Get-ChildItem -LiteralPath $DestDir -Force -ErrorAction SilentlyContinue).Count -eq 0) {
        Remove-Item -LiteralPath $DestDir -Force -ErrorAction SilentlyContinue
        $parent = Split-Path $DestDir -Parent
        if ((Test-Path -LiteralPath $parent) -and @(Get-ChildItem -LiteralPath $parent -Force -ErrorAction SilentlyContinue).Count -eq 0) {
            Remove-Item -LiteralPath $parent -Force -ErrorAction SilentlyContinue
        }
    }
}

function Get-FileTextEncoding {
    param([string]$Path)
    $enc = New-Object System.Text.UTF8Encoding($false)
    if (-not (Test-Path -LiteralPath $Path)) { return $enc }
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { return (New-Object System.Text.UTF8Encoding($true)) }
    if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) { return (New-Object System.Text.UnicodeEncoding($false, $true)) }
    try { $null = (New-Object System.Text.UTF8Encoding($false, $true)).GetString($bytes) } catch { return [System.Text.Encoding]::Default }
    return $enc
}

function Write-TextPreservingEncoding {
    param([string]$Path, [string]$Text)
    $enc = Get-FileTextEncoding -Path $Path
    [System.IO.File]::WriteAllText($Path, $Text, $enc)
}

function Add-GitIgnoreEntry {
    param([string]$Path, [string]$BackupDir = '')
    $gitignore = Join-Path $Path '.gitignore'
    $entry = '.baseline-backup/'
    $header = '# agent-baseline: respaldos de instalacion'
    if (Test-Path -LiteralPath $gitignore) {
        $enc = Get-FileTextEncoding -Path $gitignore
        $text = [System.IO.File]::ReadAllText($gitignore, $enc)
        $lines = @($text -split "`r?`n")
        if (@($lines | Where-Object { $_.Trim() -eq $entry }).Count -gt 0) { return $false }
        if ($BackupDir) { Backup-File -Path $gitignore -BackupDir $BackupDir }
        if ([string]::IsNullOrEmpty($text)) {
            Write-TextPreservingEncoding -Path $gitignore -Text ("$header`n$entry`n")
        } else {
            $add = if ($text.EndsWith("`n")) { '' } else { "`n" }
            Write-TextPreservingEncoding -Path $gitignore -Text ($text + $add + "`n" + $header + "`n" + $entry + "`n")
        }
    } else {
        Write-Utf8 $gitignore ("$header`n$entry`n")
    }
    return $true
}

function Add-GitIgnoreAdapters {
    param([string]$Path, [string]$BackupDir = '')
    $gitignore = Join-Path $Path '.gitignore'
    $entries = @('.agents/skills/', '.clinerules/', '.claude/skills/', '.kilocode/')
    $header = '# agent-baseline: adaptadores de descubrimiento (generados)'
    $exists = Test-Path -LiteralPath $gitignore
    $enc = Get-FileTextEncoding -Path $gitignore
    $text = if ($exists) { [System.IO.File]::ReadAllText($gitignore, $enc) } else { '' }
    $missing = @($entries | Where-Object { $text -notmatch [regex]::Escape($_) })
    if ($missing.Count -eq 0) { return $false }
    if ($exists -and $BackupDir) { Backup-File -Path $gitignore -BackupDir $BackupDir }
    $block = $header + "`n" + ($missing -join "`n") + "`n"
    if ([string]::IsNullOrEmpty($text)) {
        Write-TextPreservingEncoding -Path $gitignore -Text $block
    } else {
        $add = if ($text.EndsWith("`n")) { '' } else { "`n" }
        Write-TextPreservingEncoding -Path $gitignore -Text ($text + $add + "`n" + $block)
    }
    return $true
}

function Get-PointerSkills {
    param([string]$Text)
    $m = [regex]::Match($Text, 'Skills instaladas:\s*(.+?)\s+en\s+')
    if (-not $m.Success) { return @() }
    return @([regex]::Matches($m.Groups[1].Value, '`([^`]+)`') | ForEach-Object { $_.Groups[1].Value })
}

function Test-SameSkillSet {
    param([string[]]$Declared, [string[]]$Expected)
    $d = @(@($Declared) | Where-Object { $_ } | Sort-Object -Unique)
    $e = @(@($Expected) | Where-Object { $_ } | Sort-Object -Unique)
    return (($d -join "`n") -eq ($e -join "`n"))
}

function Remove-LegacyPointerLines {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return '' }
    $keep = New-Object System.Collections.Generic.List[string]
    foreach ($line in ($Text -split "`r?`n")) {
        $trim = $line.Trim()
        if ($trim -match '^>\s*Las reglas de este proyecto viven en ') { continue }
        if ($trim -match '^>\s*Instalado con agent-baseline') { continue }
        if ($trim -match '^>\s*Skills instaladas: .*\.baseline/skills') { continue }
        if ($trim -match '^>\s*Sin skills instaladas: solo aplican las reglas de ') { continue }
        $keep.Add($line)
    }
    return (($keep -join "`n").Trim())
}

function Test-GeneratedOnly {
    param([string]$Text)
    $t = $Text.Trim()
    return ($t -eq '' -or $t -eq '# AGENTS.md' -or $t -eq '# Reglas del proyecto')
}

function Remove-PointerHeaderLine {
    param([string]$Text)
    $lines = @($Text -split "`r?`n")
    if ($lines.Count -gt 0 -and $lines[0].Trim() -match '^#\s+(AGENTS\.md|Reglas del proyecto)$') {
        return (@($lines | Select-Object -Skip 1) -join "`n").Trim()
    }
    return $Text
}

function Remove-PointerFile {
    param([string]$Path, [string]$Label)
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $original = [System.IO.File]::ReadAllText($Path).Trim()
    $rest = $original
    if ($rest -match '(?s)<!-- agent-baseline:start -->.*?<!-- agent-baseline:end -->') {
        $rest = ($rest -replace '(?s)<!-- agent-baseline:start -->.*?<!-- agent-baseline:end -->', '').Trim()
    } else {
        $rest = Remove-PointerHeaderLine -Text (Remove-LegacyPointerLines -Text $rest)
    }
    if (Test-GeneratedOnly -Text $rest) {
        Remove-Item -LiteralPath $Path -Force
        Write-Host ("  puntero eliminado: {0}" -f $Label)
        $parentDir = Split-Path $Path -Parent
        if ((Test-Path -LiteralPath $parentDir) -and @(Get-ChildItem -LiteralPath $parentDir -Force).Count -eq 0) {
            Remove-Item -LiteralPath $parentDir -Force
            $grandDir = Split-Path $parentDir -Parent
            if ((Split-Path $grandDir -Leaf) -eq '.kilocode' -and (Test-Path -LiteralPath $grandDir) -and @(Get-ChildItem -LiteralPath $grandDir -Force).Count -eq 0) {
                Remove-Item -LiteralPath $grandDir -Force
            }
        }
    } elseif ($rest -ne $original) {
        Write-Utf8 $Path $rest
        Write-Host ("  bloque del puntero quitado; {0} conservado con tu contenido" -f $Label)
    }
}

function Get-PointerBody {
    param([string]$Header, [string[]]$SkillList, [string]$VersionText = $Version)
    $names = @(@($SkillList) | Where-Object { $_ } | Select-Object -Unique)
    if ($names.Count -gt 0) {
        $listed = ($names | ForEach-Object { '`' + $_ + '`' }) -join ', '
        $skillsLine = "`n> Skills instaladas: $listed en ``.baseline/skills/<nombre>/SKILL.md``. Antes de escribir codigo de ese stack, abre la que corresponda y sigue sus reglas."
    } else {
        $skillsLine = "`n> Sin skills instaladas: solo aplican las reglas de ``.baseline/AGENTS.md``."
    }
    $critical = "`n> Reglas criticas (no negociables): no ejecutar ``git commit/push/add``, no leer ``.env`` real, no ``DROP``/``TRUNCATE``/``DELETE`` masivo. Si una tarea las requiere, detente y consulta."
    $updateLine = "`n> Actualizar: clona ``https://github.com/TheNefelin/agent-baseline`` en una carpeta temporal y corre ``powershell -ExecutionPolicy Bypass -File tools/install.ps1 -Project . -Update``; verifica con ``-Doctor`` y borra el clon."
    return ("# $Header" + "`n`n> Las reglas de este proyecto viven en ``.baseline/AGENTS.md``. Leelas antes de tocar codigo." + $skillsLine + $critical + $updateLine + "`n> Instalado con agent-baseline $VersionText. No edites este bloque: edita ``.baseline/AGENTS.md``.")
}

function Merge-MarkedBlock {
    param([string]$Existing, [string]$Body)
    $startMarker = '<!-- agent-baseline:start -->'
    $endMarker = '<!-- agent-baseline:end -->'
    $block = $startMarker + "`n" + $Body + "`n" + $endMarker
    if ($Existing -match '(?s)<!-- agent-baseline:start -->.*?<!-- agent-baseline:end -->') {
        return ($Existing -replace '(?s)<!-- agent-baseline:start -->.*?<!-- agent-baseline:end -->', $block)
    }
    $cleaned = Remove-PointerHeaderLine -Text (Remove-LegacyPointerLines -Text $Existing)
    if (Test-GeneratedOnly -Text $cleaned) { return $block + "`n" }
    return $block + "`n`n" + $cleaned.TrimStart()
}

function Merge-Pointer {
    param([string]$Existing, [string[]]$SkillList, [string]$VersionText = $Version)
    return (Merge-MarkedBlock -Existing $Existing -Body (Get-PointerBody -Header 'AGENTS.md' -SkillList $SkillList -VersionText $VersionText))
}

function Merge-OpenCode {
    param([string]$ProjectPath)
    $cfgPath = Join-Path $ProjectPath 'opencode.json'
    $templatePath = Join-Path $Root 'templates/targets/opencode.json'
    if (Test-Path -LiteralPath $cfgPath) {
        try {
            $raw = [System.IO.File]::ReadAllText($cfgPath)
            $cfg = $raw | ConvertFrom-Json
        } catch {
            Write-Host "AVISO  opencode.json existe pero no es JSON valido; se omite la fusion con agent-baseline." -ForegroundColor Yellow
            Write-Host "       Se ha creado un respaldo en .baseline-backup/. Corrige el archivo manualmente o eliminelo para que se cree desde la plantilla." -ForegroundColor Yellow
            return 'omitido (json invalido)'
        }
    } else {
        $templatePath = Get-Template 'templates/targets/opencode.json'
        try { $cfg = [System.IO.File]::ReadAllText($templatePath) | ConvertFrom-Json } catch { Fail "Plantilla opencode.json invalida: $templatePath" }
        Write-Utf8 $cfgPath ($cfg | ConvertTo-Json -Depth 10)
        return 'creado'
    }
    $changed = $false
    foreach ($entry in @(
        @{ Key = 'instructions'; Value = '.baseline/AGENTS.md' },
        @{ Key = 'skills'; Value = '.baseline/skills' }
    )) {
        if (-not $cfg.PSObject.Properties[$entry.Key]) {
            $cfg | Add-Member -NotePropertyName $entry.Key -NotePropertyValue @($entry.Value)
            $changed = $true
        } elseif (@($cfg.($entry.Key)) -notcontains $entry.Value) {
            $cfg.($entry.Key) = @(@($cfg.($entry.Key)) + $entry.Value)
            $changed = $true
        }
    }
    if (-not $cfg.PSObject.Properties['permissions']) {
        try {
            $tpl = [System.IO.File]::ReadAllText($templatePath) | ConvertFrom-Json
            $cfg | Add-Member -NotePropertyName 'permissions' -NotePropertyValue $tpl.permissions
            $changed = $true
        } catch {}
    } else {
        try {
            $tpl = [System.IO.File]::ReadAllText($templatePath) | ConvertFrom-Json
            if (($cfg.permissions | ConvertTo-Json -Depth 10 -Compress) -ne ($tpl.permissions | ConvertTo-Json -Depth 10 -Compress)) {
                Write-Host "AVISO  opencode.json ya tenia permissions distintas; no se fusionaron las reglas de agent-baseline (revisa .env y git)." -ForegroundColor Yellow
            }
        } catch {}
    }
    if ($changed) { Write-Utf8 $cfgPath ($cfg | ConvertTo-Json -Depth 10); return 'fusionado' }
    return 'sin cambios'
}

function Install-Project {
    param([string]$Path, [string[]]$SkillList, [string]$InstallMode = 'local')

    if (-not (Test-Path -LiteralPath $Path)) { Fail "No existe la ruta: $Path" }
    # Ruta absoluta: las APIs .NET de escritura no siguen la ubicacion de PowerShell.
    $Path = (Resolve-Path -LiteralPath $Path).Path
    $SkillList = @((@($CoreSkills) + @($SkillList)) | Where-Object { $_ } | Select-Object -Unique)
    $Target = @(Normalize-Targets $Target)
    Assert-Skills -SkillList $SkillList
    foreach ($t in $Target) { Assert-Target -Value $t }
    $payload = Join-Path $Path $PayloadDir
    $manifestPath = Join-Path $Path $ManifestName
    $backupDir = New-BackupDir -Path $Path
    $sourceRoot = $Root
    $pinVersion = $Version
    if ($InstallMode -eq 'global') {
        $sourceRoot = Get-GlobalRoot
        if (-not (Test-Path -LiteralPath (Join-Path $sourceRoot $ManifestName))) {
            Fail ("No hay instalacion global en {0}. Instala primero: `"{1}`" -Global" -f $sourceRoot, $PSCommandPath)
        }
        $pinVersion = ([System.IO.File]::ReadAllText((Join-Path $sourceRoot 'VERSION'))).Trim()
    }

    if ((Test-Path -LiteralPath $payload) -and -not $Update -and -not $Force) {
        Fail "Ya hay una instalacion en $payload. Usa -Update para refrescar o -Uninstall para quitarla."
    }

    $prev = $null
    if (Test-Path -LiteralPath $manifestPath) { try { $prev = [System.IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json } catch { $prev = $null } }

    Write-Host ""
    Write-Host ("Proyecto : {0}" -f $Path)
    if ($InstallMode -eq 'global') { Write-Host ("Origen   : global {0}" -f $sourceRoot) }
    Write-Host ("Version  : {0}" -f $pinVersion)
    Write-Host ("Skills   : {0}" -f ($SkillList -join ', '))
    Write-Host ("Target   : {0}" -f ($Target -join ', '))

    if ($WhatIf) {
        Write-Host ""
        Write-Host "Plan (no se escribe nada):" -ForegroundColor Yellow
        Write-Host ("  crear {0}/AGENTS.md y {0}/VERSION" -f $PayloadDir)
        foreach ($s in $SkillList) { Write-Host ("  copiar {0}/skills/{1}" -f $PayloadDir, $s) }
        if ($Update -or $Force) {
            $existingSkills = @(Get-ChildItem -LiteralPath (Join-Path $payload 'skills') -Directory -ErrorAction SilentlyContinue |
                Select-Object -ExpandProperty Name)
            foreach ($s in $existingSkills) {
                if (@($SkillList) -notcontains $s) { Write-Host ("  quitar {0}/skills/{1}" -f $PayloadDir, $s) }
            }
        }
        Write-Host ("  escribir {0}" -f $ManifestName)
        Write-Host "  crear o fusionar AGENTS.md en la raiz"
        Write-Host "  agregar .baseline-backup/ a .gitignore"
        foreach ($t in $Target) {
            if ($t -eq 'opencode') { Write-Host "  crear o fusionar opencode.json" }
            elseif ($t -eq 'cline' -or $t -eq 'kilo') {
                $rel = '.clinerules/agent-baseline.md'
                if ($t -eq 'kilo') { $rel = '.kilocode/rules/agent-baseline.md' }
                Write-Host ("  crear o fusionar {0}" -f $rel)
            }
        }
        return
    }

    if (Test-Path -LiteralPath $payload) { Backup-File -Path $payload -BackupDir $backupDir }
    New-Item -ItemType Directory -Force -Path $payload | Out-Null
    Copy-Item -LiteralPath (Join-Path $sourceRoot 'AGENTS.md') -Destination (Join-Path $payload 'AGENTS.md') -Force
    Copy-Item -LiteralPath (Join-Path $sourceRoot 'VERSION') -Destination (Join-Path $payload 'VERSION') -Force

    $skillsDst = Join-Path $payload 'skills'
    New-Item -ItemType Directory -Force -Path $skillsDst | Out-Null
    if ($Update -or $Force) {
        # -Force sobre una instalacion existente debe dejar el mismo conjunto que -Update.
        foreach ($dir in @(Get-ChildItem -LiteralPath $skillsDst -Directory)) {
            if (@($SkillList) -notcontains $dir.Name) {
                Remove-Item -LiteralPath $dir.FullName -Recurse -Force
                Write-Host ("  quitar skill no declarada: {0}" -f $dir.Name)
            }
        }
    }
    foreach ($s in $SkillList) {
        $src = Join-Path (Join-Path (Join-Path $sourceRoot 'skills') $s) 'SKILL.md'
        if (-not (Test-Path -LiteralPath $src)) { Fail "Skill desconocida: $s" }
        $srcDir = Split-Path $src -Parent
        $dst = Join-Path $skillsDst $s
        if ($Update -and (Test-Path -LiteralPath $dst)) {
            Remove-Item -LiteralPath $dst -Recurse -Force
        }
        New-Item -ItemType Directory -Force -Path $dst | Out-Null
        Copy-Item -Path (Join-Path $srcDir '*') -Destination $dst -Recurse -Force
        if (-not (Test-Path -LiteralPath (Join-Path $dst 'SKILL.md'))) { Fail "No se pudo copiar la skill: $s" }
    }

    # Adaptadores de descubrimiento (gitignored): materializados desde .baseline/skills
    $agentsSkillsDir = Join-Path $Path '.agents/skills'
    Sync-AdapterSkills -SourceDir $skillsDst -DestDir $agentsSkillsDir -Declared $SkillList
    if ($Target -contains 'cline') {
        $clineSkillsDir = Join-Path $Path '.clinerules/skills'
        Sync-AdapterSkills -SourceDir $skillsDst -DestDir $clineSkillsDir -Declared $SkillList
    }

    $rootAgents = Join-Path $Path 'AGENTS.md'
    $existingPointer = ''
    if (Test-Path -LiteralPath $rootAgents) {
        Backup-File -Path $rootAgents -BackupDir $backupDir
        try { $existingPointer = [System.IO.File]::ReadAllText($rootAgents) } catch { $existingPointer = '' }
    }
    Write-Utf8 $rootAgents (Merge-Pointer -Existing $existingPointer -SkillList $SkillList -VersionText $pinVersion)
    $sessionFile = Join-Path (Join-Path $Path $PayloadDir) 'session.md'
    if (-not (Test-Path -LiteralPath $sessionFile)) {
        $tplSession = Get-Template 'templates/session.md'
        Copy-Item -LiteralPath $tplSession -Destination $sessionFile -Force
    }
    # La memoria es del usuario: se crea si falta y nunca se reescribe.
    $devFile = Join-Path $Path 'DEVELOPMENT.md'
    if (-not (Test-Path -LiteralPath $devFile)) {
        Copy-Item -LiteralPath (Get-Template 'templates/DEVELOPMENT.md') -Destination $devFile -Force
        Write-Host "  DEVELOPMENT.md: creado desde plantilla"
    } elseif (Format-MemoryFile -Path $devFile -TemplateRel 'templates/DEVELOPMENT.md' -Required @('## Mapa del proyecto', '## Decisiones', '## Estado', '## Pendientes') -BackupDir $backupDir) {
        Write-Host "  DEVELOPMENT.md: normalizado contra la plantilla"
    }

    $targetStates = @()
    $targetLabels = @()
    $targetCreated = $false
    $targetPermissionsAdded = $false
    $targetFiles = @()
    $prevTargets = @()
    $prevTargetFiles = @()
    if ($prev -ne $null) {
        if ($prev.PSObject.Properties['targetFileCreated']) { $targetCreated = [bool]$prev.targetFileCreated }
        if ($prev.PSObject.Properties['targetPermissionsAdded']) { $targetPermissionsAdded = [bool]$prev.targetPermissionsAdded }
        if ($prev.PSObject.Properties['targets']) { $prevTargets = @(@($prev.targets) | Where-Object { $_ }) }
        if ($prev.PSObject.Properties['targetFiles']) { $prevTargetFiles = @(@($prev.targetFiles) | Where-Object { $_ }) }
    }

    $newTargets = @($Target | Where-Object { $_ -ne 'none' })
    $removedTargets = @($prevTargets | Where-Object { $newTargets -notcontains $_ })
    if ($Update -and $prev -ne $null -and $removedTargets.Count -gt 0) {
        if ($removedTargets -contains 'opencode') {
            $oldCfg = Join-Path $Path 'opencode.json'
            if (Test-Path -LiteralPath $oldCfg) {
                Backup-File -Path $oldCfg -BackupDir $backupDir
                if ($targetCreated) {
                    Remove-Item -LiteralPath $oldCfg -Force
                    Write-Host "  quitar opencode.json (target anterior)"
                    $targetCreated = $false
                } else {
                    try { $cfg = [System.IO.File]::ReadAllText($oldCfg) | ConvertFrom-Json } catch { $cfg = $null }
                    if ($cfg -ne $null) {
                        foreach ($key in @('instructions', 'skills')) {
                            if ($cfg.PSObject.Properties[$key]) {
                                $cfg.$key = @(@($cfg.$key) | Where-Object { $_ -ne ".baseline/AGENTS.md" -and $_ -ne '.baseline/skills' })
                            }
                        }
                        if ($prev.PSObject.Properties['targetPermissionsAdded'] -and $prev.targetPermissionsAdded -and $cfg.PSObject.Properties['permissions']) {
                            try {
                                $tpl = [System.IO.File]::ReadAllText((Join-Path $Root 'templates/targets/opencode.json')) | ConvertFrom-Json
                                if (($cfg.permissions | ConvertTo-Json -Depth 10 -Compress) -eq ($tpl.permissions | ConvertTo-Json -Depth 10 -Compress)) {
                                    $cfg.PSObject.Properties.Remove('permissions')
                                }
                            } catch {}
                        }
                        Write-Utf8 $oldCfg ($cfg | ConvertTo-Json -Depth 10)
                        Write-Host "  entradas de opencode.json quitadas (target anterior)"
                    }
                }
            } else {
                $targetCreated = $false
            }
            $targetPermissionsAdded = $false
        }
        $newPointerRels = @()
        if ($newTargets -contains 'cline') { $newPointerRels += '.clinerules/agent-baseline.md' }
        if ($newTargets -contains 'kilo') { $newPointerRels += '.kilocode/rules/agent-baseline.md' }
        foreach ($rel in $prevTargetFiles) {
            if ($newPointerRels -contains $rel) { continue }
            $oldPointer = Join-Path $Path ($rel -replace '[\\/]', [IO.Path]::DirectorySeparatorChar)
            if (Test-Path -LiteralPath $oldPointer) {
                Backup-File -Path $oldPointer -BackupDir $backupDir
                Remove-PointerFile -Path $oldPointer -Label $rel
            }
        }
        $knownPointers = @()
        if ($removedTargets -contains 'cline') { $knownPointers += '.clinerules/agent-baseline.md' }
        if ($removedTargets -contains 'kilo') { $knownPointers += '.kilocode/rules/agent-baseline.md' }
        foreach ($rel in $knownPointers) {
            $oldPointer = Join-Path $Path ($rel -replace '[\\/]', [IO.Path]::DirectorySeparatorChar)
            if (Test-Path -LiteralPath $oldPointer) {
                Backup-File -Path $oldPointer -BackupDir $backupDir
                Remove-PointerFile -Path $oldPointer -Label $rel
            }
        }
        if ($removedTargets -contains 'cline') {
            Remove-AdapterSkills -DestDir (Join-Path $Path '.clinerules/skills') -Declared $SkillList
        }
    }

    foreach ($t in $Target) {
        if ($t -eq 'none') {
            $targetLabels += 'cliente'
            $targetStates += 'none'
            continue
        }
        if ($t -eq 'opencode') {
            $targetLabels += 'opencode.json'
            $cfgPath = Join-Path $Path 'opencode.json'
            $hadPermissions = $false
            if (Test-Path -LiteralPath $cfgPath) {
                try { $existingCfg = [System.IO.File]::ReadAllText($cfgPath) | ConvertFrom-Json; $hadPermissions = [bool]$existingCfg.PSObject.Properties['permissions'] } catch { $hadPermissions = $false }
            } else {
                $targetCreated = $true
            }
            if (-not $hadPermissions) { $targetPermissionsAdded = $true }
            Backup-File -Path $cfgPath -BackupDir $backupDir
            $targetStates += (Merge-OpenCode -ProjectPath $Path)
            continue
        }
        if ($t -eq 'cline' -or $t -eq 'kilo') {
            $rel = '.clinerules/agent-baseline.md'
            if ($t -eq 'kilo') { $rel = '.kilocode/rules/agent-baseline.md' }
            $pointerPath = Join-Path $Path ($rel -replace '[\\/]', [IO.Path]::DirectorySeparatorChar)
            $existingPointer = ''
            if (Test-Path -LiteralPath $pointerPath) {
                Backup-File -Path $pointerPath -BackupDir $backupDir
                try { $existingPointer = [System.IO.File]::ReadAllText($pointerPath) } catch { $existingPointer = '' }
            }
            New-Item -ItemType Directory -Force -Path (Split-Path $pointerPath -Parent) | Out-Null
            $body = Get-PointerBody -Header 'Reglas del proyecto' -SkillList $SkillList -VersionText $pinVersion
            Write-Utf8 $pointerPath (Merge-MarkedBlock -Existing $existingPointer -Body $body)
            $targetFiles += $rel
            $targetLabels += $rel
            $targetStates += 'puntero'
            continue
        }
        Fail "Target desconocido: $t. Validos: opencode, cline, kilo, none."
    }

    if (Add-GitIgnoreEntry -Path $Path -BackupDir $backupDir) {
        Write-Host ("  {0}: .baseline-backup/ agregado" -f '.gitignore')
    }
    if (Add-GitIgnoreAdapters -Path $Path -BackupDir $backupDir) {
        Write-Host ("  {0}: adaptadores de descubrimiento agregados" -f '.gitignore')
    }

    $files = [ordered]@{}
    # session.md es memoria editable por el usuario: no se hashea ni se borra con -Uninstall.
    $sessionPath = Join-Path $payload 'session.md'
    foreach ($f in @(Get-ChildItem -LiteralPath $payload -Recurse -File | Where-Object { $_.FullName -ne $sessionPath } | Sort-Object FullName)) {
        $rel = '.baseline/' + (($f.FullName.Substring($payload.Length + 1)) -replace '\\', '/')
        $files[$rel] = Get-Sha $f.FullName
    }

    $manifestMode = if ($InstallMode -eq 'global') { 'global' } else { 'local' }
    $manifest = [ordered]@{
        schemaVersion     = 1
        baselineVersion   = $pinVersion
        mode              = $manifestMode
        installedAt       = (Get-Date).ToString('o')
        skills            = @($SkillList)
        targets           = @($Target)
        targetFileCreated = $targetCreated
        targetPermissionsAdded = $targetPermissionsAdded
        targetFiles       = @($targetFiles)
        files             = $files
    }
    if ($InstallMode -eq 'global') { $manifest['globalRoot'] = $sourceRoot }
    Write-Utf8 $manifestPath ($manifest | ConvertTo-Json -Depth 6)

    Write-Host ""
    Write-Host "Instalado." -ForegroundColor Green
    Write-Host ("  {0}/AGENTS.md" -f $PayloadDir)
    Write-Host ("  {0}/skills/{1}" -f $PayloadDir, ($SkillList -join ','))
    Write-Host ("  {0}" -f $ManifestName)
    Write-Host ("  {0}: {1}" -f ($targetLabels -join ', '), ($targetStates -join ', '))
    Write-Host "Abre el agente dentro del proyecto para que lea AGENTS.md."
}

function Install-Global {
    param([switch]$UpdateOnly)
    $g = Get-GlobalRoot
    $manifestPath = Join-Path $g $ManifestName
    if (Test-Path -LiteralPath $manifestPath) {
        try { $m = [System.IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json } catch { Fail "Manifiesto global corrupto: $manifestPath" }
        if ($m -eq $null -or $m.mode -ne 'global') { Fail ("El manifiesto de {0} no es global (mode={1})." -f $g, $m.mode) }
    } elseif ($UpdateOnly) {
        Fail ("No hay instalacion global en {0}. Instala primero: `"{1}`" -Global" -f $g, $PSCommandPath)
    }

    $skillList = @()
    if ($Skills -and @($Skills).Count -gt 0) {
        $skillList = @((@($CoreSkills) + @($Skills)) | Where-Object { $_ } | Select-Object -Unique)
    } else {
        $skillList = @(Get-SkillNames)
    }
    Assert-Skills -SkillList $skillList

    Write-Host ""
    Write-Host ("Global: {0}" -f $g)
    Write-Host ("Skills: {0}" -f ($skillList -join ', '))
    if ($WhatIf) {
        Write-Host "Plan (no se escribe nada): copiar AGENTS.md, VERSION y skills al directorio global + manifiesto." -ForegroundColor Yellow
        return
    }

    New-Item -ItemType Directory -Force -Path $g | Out-Null
    $backupDir = New-BackupDir -Path $g
    foreach ($item in @('AGENTS.md', 'VERSION', 'skills')) {
        $p = Join-Path $g $item
        if (Test-Path -LiteralPath $p) { Backup-File -Path $p -BackupDir $backupDir }
    }
    Copy-Item -LiteralPath (Join-Path $Root 'AGENTS.md') -Destination (Join-Path $g 'AGENTS.md') -Force
    Copy-Item -LiteralPath (Join-Path $Root 'VERSION') -Destination (Join-Path $g 'VERSION') -Force
    $skillsDst = Join-Path $g 'skills'
    New-Item -ItemType Directory -Force -Path $skillsDst | Out-Null
    foreach ($dir in @(Get-ChildItem -LiteralPath $skillsDst -Directory -ErrorAction SilentlyContinue)) {
        if ($skillList -notcontains $dir.Name) { Remove-Item -LiteralPath $dir.FullName -Recurse -Force }
    }
    foreach ($s in $skillList) {
        $srcDir = Join-Path (Join-Path $Root 'skills') $s
        $dst = Join-Path $skillsDst $s
        if (Test-Path -LiteralPath $dst) { Remove-Item -LiteralPath $dst -Recurse -Force }
        New-Item -ItemType Directory -Force -Path $dst | Out-Null
        Copy-Item -Path (Join-Path $srcDir '*') -Destination $dst -Recurse -Force
    }

    $files = [ordered]@{}
    $files['AGENTS.md'] = Get-Sha (Join-Path $g 'AGENTS.md')
    $files['VERSION'] = Get-Sha (Join-Path $g 'VERSION')
    foreach ($f in @(Get-ChildItem -LiteralPath $skillsDst -Recurse -File | Sort-Object FullName)) {
        $rel = 'skills/' + ($f.FullName.Substring($skillsDst.Length + 1) -replace '\\', '/')
        $files[$rel] = Get-Sha $f.FullName
    }
    $manifest = [ordered]@{
        schemaVersion   = 1
        baselineVersion = $Version
        mode            = 'global'
        installedAt     = (Get-Date).ToString('o')
        skills          = @($skillList)
        targets         = @()
        files           = $files
    }
    Write-Utf8 $manifestPath ($manifest | ConvertTo-Json -Depth 6)
    Write-Host ""
    Write-Host ("Global instalado: {0} ({1} skill(s))" -f $g, $skillList.Count) -ForegroundColor Green
}

function Test-GlobalDoctor {
    $g = Get-GlobalRoot
    $manifestPath = Join-Path $g $ManifestName
    if (-not (Test-Path -LiteralPath $manifestPath)) {
        Fail ("No hay instalacion global en {0}. Instala primero: `"{1}`" -Global" -f $g, $PSCommandPath)
    }
    try { $m = [System.IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json } catch { Fail "Manifiesto global corrupto: $manifestPath" }
    if ($m -eq $null -or $m.mode -ne 'global') { Fail ("El manifiesto de {0} no es global (mode={1})." -f $g, $m.mode) }
    $bad = 0
    Write-Host ""
    Write-Host ("Manifiesto global: v{0}, {1} skill(s)" -f $m.baselineVersion, @($m.skills).Count)
    foreach ($prop in $m.files.PSObject.Properties) {
        $full = Join-Path $g ($prop.Name -replace '[\\/]', [IO.Path]::DirectorySeparatorChar)
        if (-not (Test-Path -LiteralPath $full)) {
            Write-Host ("FALLO  falta {0}" -f $prop.Name) -ForegroundColor Red
            $bad++
            continue
        }
        if ((Get-Sha $full) -ne $prop.Value) {
            Write-Host ("AVISO  modificado a mano: {0}" -f $prop.Name) -ForegroundColor Yellow
        } else {
            Write-Host ("OK     {0}" -f $prop.Name) -ForegroundColor Green
        }
    }
    $skillsRoot = Join-Path $g 'skills'
    $installed = @()
    if (Test-Path -LiteralPath $skillsRoot) { $installed = @(Get-ChildItem -LiteralPath $skillsRoot -Directory | Select-Object -ExpandProperty Name) }
    if (-not (Test-SameSkillSet -Declared $installed -Expected @($m.skills))) {
        Write-Host ("FALLO  skills globales [{0}] != manifiesto [{1}]: corre -Global -Update" -f (@($installed | Sort-Object) -join ', '), (@($m.skills | Sort-Object) -join ', ')) -ForegroundColor Red
        $bad++
    } else {
        Write-Host ("OK     skills globales: {0}" -f $installed.Count) -ForegroundColor Green
    }
    if ($m.baselineVersion -ne $Version) {
        Write-Host ("AVISO  global v{0}, catalogo v{1}. Corre -Global -Update." -f $m.baselineVersion, $Version) -ForegroundColor Yellow
    }
    if ($bad -gt 0) { exit 1 }
}

function Remove-Global {
    $g = Get-GlobalRoot
    $manifestPath = Join-Path $g $ManifestName
    if (-not (Test-Path -LiteralPath $manifestPath)) { Fail "No hay instalacion global en $g" }
    try { $m = [System.IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json } catch { Fail "Manifiesto global corrupto: $manifestPath" }
    if ($m -eq $null -or $m.mode -ne 'global') { Fail ("El manifiesto de {0} no es global (mode={1})." -f $g, $m.mode) }

    Write-Host ""
    Write-Host ("Quitar global de: {0}" -f $g)
    if ($WhatIf) {
        Write-Host "Plan (no se borra nada): respaldar y quitar AGENTS.md, VERSION, skills y manifiesto global." -ForegroundColor Yellow
        return
    }
    $backupDir = New-BackupDir -Path $g
    foreach ($item in @('AGENTS.md', 'VERSION', 'skills', $ManifestName)) {
        $p = Join-Path $g $item
        if (Test-Path -LiteralPath $p) { Backup-File -Path $p -BackupDir $backupDir }
    }
    foreach ($item in @('AGENTS.md', 'VERSION', 'skills', $ManifestName)) {
        $p = Join-Path $g $item
        if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Recurse -Force }
    }
    Write-Host "Global eliminado. Los proyectos existentes conservan su copia local." -ForegroundColor Green
    Write-Host ("Backups disponibles en {0}" -f $BackupRoot)
}

function Get-WorkspaceAgentsBlock {
    $tpl = [System.IO.File]::ReadAllText((Get-Template 'templates/AGENTS-workspace.md'))
    $lines = @($tpl -split "`r?`n")
    if ($lines.Count -gt 0 -and $lines[0].Trim() -match '^#\s+AGENTS\.md') {
        $tpl = (@($lines | Select-Object -Skip 1) -join "`n")
    }
    return $tpl.Trim()
}

function Get-StringSha {
    param([string]$Text)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha.ComputeHash($Utf8.GetBytes($Text))
        return ([System.BitConverter]::ToString($hash) -replace '-', '')
    } finally { $sha.Dispose() }
}

function Get-ManifestMode {
    param([string]$Path)
    $manifestPath = Join-Path $Path $ManifestName
    if (-not (Test-Path -LiteralPath $manifestPath)) { return $null }
    try { $m = [System.IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json } catch { return 'corrupto' }
    if ($m -eq $null) { return 'corrupto' }
    if ($m.PSObject.Properties['mode'] -and $m.mode) { return [string]$m.mode }
    return 'local'
}

function Read-WorkspaceManifest {
    param([string]$Path, [switch]$Required)
    $manifestPath = Join-Path $Path $ManifestName
    if (-not (Test-Path -LiteralPath $manifestPath)) {
        if ($Required) { Fail ("No hay manifiesto de workspace en {0}. Instala primero: `"{1}`" -Mode workspace -Workspace `"{0}`"" -f $Path, $PSCommandPath) }
        return $null
    }
    try { $m = [System.IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json } catch { Fail "Manifiesto corrupto o ilegible: $manifestPath" }
    if ($m -eq $null) { Fail "Manifiesto corrupto o ilegible: $manifestPath" }
    if ($m.mode -ne 'workspace') {
        Fail ("El manifiesto de {0} no es de workspace (mode={1}). Usa el flujo de proyecto (-Mode project)." -f $Path, $m.mode)
    }
    return $m
}

function Install-Workspace {
    param([string]$Path, [switch]$UpdateOnly)
    if (-not (Test-Path -LiteralPath $Path)) { Fail "No existe la ruta: $Path" }
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) { Fail "La ruta no es un directorio: $Path" }
    $Path = (Resolve-Path -LiteralPath $Path).Path
    $manifestPath = Join-Path $Path $ManifestName
    $agents = Join-Path $Path 'AGENTS.md'
    $dev = Join-Path $Path 'DEVELOPMENT.md'

    if (Test-Path -LiteralPath $manifestPath) {
        Read-WorkspaceManifest -Path $Path | Out-Null
    } elseif ($UpdateOnly) {
        Read-WorkspaceManifest -Path $Path -Required | Out-Null
    }

    Write-Host ""
    Write-Host ("Workspace: {0}" -f $Path)
    if ($WhatIf) {
        if ($UpdateOnly) {
            Write-Host "Plan (no se escribe nada): refrescar el bloque de ruteo de AGENTS.md y el manifiesto; DEVELOPMENT.md no se toca." -ForegroundColor Yellow
        } else {
            Write-Host "Plan (no se escribe nada): fusionar AGENTS.md de ruteo + DEVELOPMENT.md de composicion (si falta) + manifiesto. El modo workspace no copia skills." -ForegroundColor Yellow
        }
        return
    }

    $block = Get-WorkspaceAgentsBlock
    $backupDir = New-BackupDir -Path $Path
    if (Add-GitIgnoreEntry -Path $Path -BackupDir $backupDir) {
        Write-Host ("  {0}: .baseline-backup/ agregado" -f '.gitignore')
    }

    $existing = ''
    if (Test-Path -LiteralPath $agents) {
        Backup-File -Path $agents -BackupDir $backupDir
        $existing = [System.IO.File]::ReadAllText($agents)
    }
    $merged = Merge-MarkedBlock -Existing $existing -Body $block
    if ([string]::IsNullOrWhiteSpace($existing) -or $existing.Trim() -eq '# AGENTS.md') {
        $merged = "# AGENTS.md`n`n" + $merged
    }
    Write-Utf8 $agents ($merged.TrimEnd() + "`n")

    $devCreated = $false
    if (Test-Path -LiteralPath $dev) {
        if (Format-MemoryFile -Path $dev -TemplateRel 'templates/DEVELOPMENT-workspace.md' -Required @('## Mapa de proyectos', '## Contratos entre proyectos', '## Decisiones transversales', '## Pendientes') -BackupDir $backupDir) {
            Write-Host "  DEVELOPMENT.md: normalizado contra la plantilla (contenido conservado)." -ForegroundColor Cyan
        } else {
            Write-Host "  DEVELOPMENT.md existente: se conserva sin cambios (es memoria)." -ForegroundColor Cyan
        }
    } else {
        Copy-Item -LiteralPath (Get-Template 'templates/DEVELOPMENT-workspace.md') -Destination $dev -Force
        $devCreated = $true
    }

    $manifest = [ordered]@{
        schemaVersion   = 1
        baselineVersion = $Version
        mode            = 'workspace'
        installedAt     = (Get-Date).ToString('o')
        skills          = @()
        targets         = @()
        files           = [ordered]@{ 'AGENTS.md' = (Get-StringSha -Text $block) }
    }
    Write-Utf8 $manifestPath ($manifest | ConvertTo-Json -Depth 6)

    $agentsState = if ($existing) { 'fusionado' } else { 'creado' }
    $devState = if ($devCreated) { 'creado desde plantilla' } else { 'conservado' }
    Write-Host ""
    if ($UpdateOnly) {
        Write-Host "Workspace actualizado." -ForegroundColor Green
    } else {
        Write-Host "Workspace instalado." -ForegroundColor Green
    }
    Write-Host ("  AGENTS.md: bloque de ruteo {0}" -f $agentsState)
    Write-Host ("  DEVELOPMENT.md: {0}" -f $devState)
    Write-Host ("  {0}: manifiesto de workspace" -f $ManifestName)

    if (-not $UpdateOnly) {
        Write-Host "  Sin skills en la raiz: instala por subproyecto con -Mode project -Project <subproyecto>." -ForegroundColor Cyan
    } else {
        # -Update del workspace tambien refresca los subproyectos ya instalados.
        $children = @(Get-ChildItem -LiteralPath $Path -Directory | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName $ManifestName) })
        $projects = @($children | Where-Object { (Get-ManifestMode -Path $_.FullName) -ne 'workspace' })
        if ($projects.Count -eq 0) {
            Write-Host "  Sin subproyectos instalados que actualizar." -ForegroundColor Cyan
        } else {
            Write-Host ""
            Write-Host ("Subproyectos a actualizar: {0}" -f $projects.Count) -ForegroundColor Cyan
            $failed = 0
            foreach ($c in $projects) {
                Write-Host ("  actualizar {0}" -f $c.Name) -ForegroundColor White
                $childArgs = @{ Project = $c.FullName; Update = $true }
                if ($GlobalPath) { $childArgs.GlobalPath = $GlobalPath }
                & $PSCommandPath @childArgs
                if ($LASTEXITCODE -ne 0) { $failed++ }
            }
            if ($failed -gt 0) { Fail ("{0} subproyecto(s) no se pudieron actualizar." -f $failed) }
            Write-Host ("Subproyectos actualizados: {0}" -f $projects.Count) -ForegroundColor Green
        }
    }
}

function Test-WorkspaceDoctor {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { Fail "No existe la ruta: $Path" }
    $Path = (Resolve-Path -LiteralPath $Path).Path
    $m = Read-WorkspaceManifest -Path $Path -Required
    $bad = 0
    Write-Host ""
    Write-Host ("Manifiesto: v{0}, {1}, sin skills" -f $m.baselineVersion, $m.mode)
    $agents = Join-Path $Path 'AGENTS.md'
    if (-not (Test-Path -LiteralPath $agents)) {
        Write-Host "FALLO  falta AGENTS.md (bloque de ruteo del workspace)" -ForegroundColor Red
        $bad++
    } else {
        $text = [System.IO.File]::ReadAllText($agents)
        $starts = @([regex]::Matches($text, '<!-- agent-baseline:start -->')).Count
        if ($starts -ne 1) {
            Write-Host ("FALLO  AGENTS.md tiene {0} bloques de agent-baseline; debe tener 1: corre -Update" -f $starts) -ForegroundColor Red
            $bad++
        } else {
            $body = [regex]::Match($text, '(?s)<!-- agent-baseline:start -->(.*?)<!-- agent-baseline:end -->').Groups[1].Value.Trim()
            $expected = ''
            if ($m.PSObject.Properties['files'] -and $m.files.PSObject.Properties['AGENTS.md']) { $expected = [string]$m.files.'AGENTS.md' }
            if (-not $expected) {
                Write-Host "AVISO  el manifiesto no declara el hash de AGENTS.md; corre -Update." -ForegroundColor Yellow
            } elseif ((Get-StringSha -Text $body) -ne $expected) {
                Write-Host "AVISO  bloque de AGENTS.md desactualizado o modificado; corre -Update para refrescarlo." -ForegroundColor Yellow
            } else {
                Write-Host "OK     AGENTS.md: bloque de ruteo intacto" -ForegroundColor Green
            }
        }
    }
    $dev = Join-Path $Path 'DEVELOPMENT.md'
    $missing = @(Get-MissingSections -Path $dev -Required @('## Mapa de proyectos', '## Contratos entre proyectos', '## Decisiones transversales'))
    if ($missing.Count -gt 0) {
        Write-Host ("AVISO  DEVELOPMENT.md ausente o sin secciones: {0}. Revisa templates/DEVELOPMENT-workspace.md." -f ($missing -join ', ')) -ForegroundColor Yellow
    } else {
        Write-Host "OK     DEVELOPMENT.md: formato base" -ForegroundColor Green
    }

    # Cada subproyecto se valida con su propio -Doctor.
    $children = @(Get-ChildItem -LiteralPath $Path -Directory | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName $ManifestName) })
    $subBad = 0
    $checked = 0
    foreach ($c in $children) {
        if ((Get-ManifestMode -Path $c.FullName) -eq 'workspace') {
            Write-Host ("AVISO  workspace anidado, se omite: {0}" -f $c.Name) -ForegroundColor Yellow
            continue
        }
        $checked++
        Write-Host ""
        Write-Host ("--- Subproyecto: {0} ---" -f $c.Name) -ForegroundColor Cyan
        $childArgs = @{ Project = $c.FullName; Doctor = $true }
        & $PSCommandPath @childArgs
        if ($LASTEXITCODE -ne 0) { $subBad++ }
    }
    if ($subBad -gt 0) {
        Write-Host ("FALLO  {0} subproyecto(s) con problemas: corre -Update en cada uno." -f $subBad) -ForegroundColor Red
        $bad += $subBad
    } elseif ($checked -gt 0) {
        Write-Host ("OK     subproyectos revisados: {0}" -f $checked) -ForegroundColor Green
    }

    if ($m.baselineVersion -ne $Version) {
        Write-Host ("AVISO  instalado v{0}, disponible v{1}. Corre -Update." -f $m.baselineVersion, $Version) -ForegroundColor Yellow
    }
    if ($bad -gt 0) { exit 1 }
}

function Remove-Workspace {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { Fail "No existe la ruta: $Path" }
    $Path = (Resolve-Path -LiteralPath $Path).Path
    Read-WorkspaceManifest -Path $Path -Required | Out-Null
    $agents = Join-Path $Path 'AGENTS.md'

    Write-Host ""
    Write-Host ("Quitar workspace de: {0}" -f $Path)
    if ($WhatIf) {
        Write-Host "Plan (no se borra nada): quitar el bloque de ruteo de AGENTS.md y el manifiesto; conservar DEVELOPMENT.md (memoria)." -ForegroundColor Yellow
        return
    }

    $backupDir = New-BackupDir -Path $Path
    if (Test-Path -LiteralPath $agents) {
        Backup-File -Path $agents -BackupDir $backupDir
        $text = [System.IO.File]::ReadAllText($agents)
        if ($text -match '(?s)<!-- agent-baseline:start -->.*?<!-- agent-baseline:end -->') {
            $rest = ($text -replace '(?s)<!-- agent-baseline:start -->.*?<!-- agent-baseline:end -->', '').Trim()
            if (Test-GeneratedOnly -Text $rest) {
                Remove-Item -LiteralPath $agents -Force
                Write-Host "  AGENTS.md eliminado (solo tenia el bloque gestionado)"
            } else {
                Write-Utf8 $agents ($rest + "`n")
                Write-Host "  bloque quitado; AGENTS.md conservado con tu contenido"
            }
        } else {
            Write-Host "  AGENTS.md sin marcadores; se conserva" -ForegroundColor Yellow
        }
    }
    Remove-Item -LiteralPath (Join-Path $Path $ManifestName) -Force
    Write-Host "  manifiesto eliminado"
    Write-Host "Listo. La memoria del workspace (DEVELOPMENT.md) no se toco." -ForegroundColor Green
    Write-Host ("Backups disponibles en {0}" -f $BackupRoot)
}

function Remove-Project {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { Fail "No existe la ruta: $Path" }
    $Path = (Resolve-Path -LiteralPath $Path).Path
    if ((Get-ManifestMode -Path $Path) -eq 'workspace') {
        Fail ("{0} es un workspace, no un proyecto. Usa -Mode workspace -Workspace `"{0}`" -Uninstall." -f $Path)
    }
    $payload = Join-Path $Path $PayloadDir
    $manifestPath = Join-Path $Path $ManifestName
    if (-not (Test-Path -LiteralPath $payload)) { Fail "No hay instalacion en $Path" }

    $m = $null
    if (Test-Path -LiteralPath $manifestPath) {
        try { $m = [System.IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json } catch { $m = $null }
    }

    Write-Host ""
    Write-Host ("Quitar de: {0}" -f $Path)
    if ($WhatIf) {
        Write-Host "Plan (no se borra nada): respaldar .baseline/ y quitar solo lo gestionado, conservar memoria del proyecto." -ForegroundColor Yellow
        return
    }

    $backupDir = New-BackupDir -Path $Path
    if (Test-Path -LiteralPath $payload) { Backup-File -Path $payload -BackupDir $backupDir }
    if (Test-Path -LiteralPath $payload) { Remove-Item -LiteralPath $payload -Recurse -Force }
    if (Test-Path -LiteralPath $manifestPath) { Remove-Item -LiteralPath $manifestPath -Force }

    $rootAgents = Join-Path $Path 'AGENTS.md'
    if (Test-Path -LiteralPath $rootAgents) {
        $text = [System.IO.File]::ReadAllText($rootAgents)
        if ($text -match '(?s)<!-- agent-baseline:start -->.*?<!-- agent-baseline:end -->') {
            $rest = ($text -replace '(?s)<!-- agent-baseline:start -->.*?<!-- agent-baseline:end -->', '').Trim()
            if ([string]::IsNullOrWhiteSpace($rest)) {
                Remove-Item -LiteralPath $rootAgents -Force
                Write-Host "  puntero AGENTS.md eliminado"
            } else {
                Write-Utf8 $rootAgents $rest
                Write-Host "  bloque del puntero quitado; AGENTS.md conservado con tu contenido"
            }
        } else {
            Write-Host "  AGENTS.md sin marcadores; se conserva (no se borra)" -ForegroundColor Yellow
        }
    }

    $cfgPath = Join-Path $Path 'opencode.json'
    if (Test-Path -LiteralPath $cfgPath) {
        # Nunca se borra un opencode.json con contenido: se respalda y solo se quitan las entradas propias.
        Backup-File -Path $cfgPath -BackupDir $backupDir
        $cfg = $null
        try { $cfg = [System.IO.File]::ReadAllText($cfgPath) | ConvertFrom-Json } catch { $cfg = $null }
        if ($cfg -eq $null) {
            Write-Host "  opencode.json ilegible o no es JSON; se conserva" -ForegroundColor Yellow
        } else {
            foreach ($key in @('instructions', 'skills')) {
                if ($cfg.PSObject.Properties[$key]) {
                    $remaining = @(@($cfg.$key) | Where-Object { $_ -ne ".baseline/AGENTS.md" -and $_ -ne '.baseline/skills' })
                    if ($remaining.Count -eq 0) { $cfg.PSObject.Properties.Remove($key) } else { $cfg.$key = $remaining }
                }
            }
            if ($m -ne $null -and $m.PSObject.Properties['targetPermissionsAdded'] -and $m.targetPermissionsAdded -and $cfg.PSObject.Properties['permissions']) {
                try {
                    $tpl = [System.IO.File]::ReadAllText((Join-Path $Root 'templates/targets/opencode.json')) | ConvertFrom-Json
                    if (($cfg.permissions | ConvertTo-Json -Depth 10 -Compress) -eq ($tpl.permissions | ConvertTo-Json -Depth 10 -Compress)) {
                        $cfg.PSObject.Properties.Remove('permissions')
                    }
                } catch {}
            }
            $created = ($m -ne $null -and $m.PSObject.Properties['targetFileCreated'] -and $m.targetFileCreated)
            $ownLeft = @($cfg.PSObject.Properties | Where-Object { $_.Name -ne '$schema' })
            if ($created -and $ownLeft.Count -eq 0) {
                Remove-Item -LiteralPath $cfgPath -Force
                Write-Host "  opencode.json eliminado (lo creo el instalador y quedo vacio)"
            } else {
                Write-Utf8 $cfgPath ($cfg | ConvertTo-Json -Depth 10)
                Write-Host "  entradas quitadas de opencode.json"
            }
        }
    }

    if ($m -ne $null -and $m.PSObject.Properties['targetFiles']) {
        foreach ($rel in @($m.targetFiles)) {
            if ([string]::IsNullOrWhiteSpace($rel)) { continue }
            $pointerFile = Join-Path $Path ($rel -replace '[\\/]', [IO.Path]::DirectorySeparatorChar)
            Remove-PointerFile -Path $pointerFile -Label $rel
        }
    }
    foreach ($rel in @('.clinerules/agent-baseline.md', '.kilocode/rules/agent-baseline.md')) {
        $pointerFile = Join-Path $Path ($rel -replace '[\\/]', [IO.Path]::DirectorySeparatorChar)
        Remove-PointerFile -Path $pointerFile -Label $rel
    }

    # Quitar adaptadores de descubrimiento materializados
    $declaredSkills = @()
    if ($m -ne $null -and $m.PSObject.Properties['skills']) { $declaredSkills = @(@($m.skills) | Where-Object { $_ }) }
    Remove-AdapterSkills -DestDir (Join-Path $Path '.agents/skills') -Declared $declaredSkills
    Remove-AdapterSkills -DestDir (Join-Path $Path '.clinerules/skills') -Declared $declaredSkills

    Write-Host "Listo. La memoria del proyecto (DEVELOPMENT.md, README.md) no se toco." -ForegroundColor Green
    Write-Host ("Backups disponibles en {0}" -f $BackupRoot)
}

function Test-DoctorPointer {
    param([string]$Path, [string[]]$Expected)
    $agents = Join-Path $Path 'AGENTS.md'
    if (-not (Test-Path -LiteralPath $agents)) {
        Write-Host "FALLO  falta AGENTS.md (puntero a .baseline/AGENTS.md)" -ForegroundColor Red
        return $false
    }
    $text = [System.IO.File]::ReadAllText($agents)
    $starts = @([regex]::Matches($text, '<!-- agent-baseline:start -->')).Count
    if ($starts -ne 1) {
        Write-Host ("FALLO  AGENTS.md tiene {0} bloques de agent-baseline; debe tener 1: corre -Update" -f $starts) -ForegroundColor Red
        return $false
    }
    # Solo el bloque marcado es del instalador; el resto del archivo es del usuario.
    $blockMatch = [regex]::Match($text, '(?s)<!-- agent-baseline:start -->(.*?)<!-- agent-baseline:end -->')
    $pointerText = if ($blockMatch.Success) { $blockMatch.Groups[1].Value } else { '' }
    $declared = @(Get-PointerSkills -Text $pointerText)
    if (-not (Test-SameSkillSet -Declared $declared -Expected $Expected)) {
        $declaredText = (@($declared) -join ', ')
        $expectedText = (@($Expected) -join ', ')
        Write-Host ("FALLO  el puntero declara [{0}] y el manifiesto [{1}]: corre -Update" -f $declaredText, $expectedText) -ForegroundColor Red
        return $false
    }
    $count = @($declared).Count
    Write-Host ("OK     AGENTS.md declara {0} skill(s)" -f $count) -ForegroundColor Green
    return $true
}

function Test-Doctor {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { Fail "No existe la ruta: $Path" }
    $Path = (Resolve-Path -LiteralPath $Path).Path
    $manifestPath = Join-Path $Path $ManifestName
    if (-not (Test-Path -LiteralPath $manifestPath)) {
        Fail ("No hay manifiesto en {0}. Instala primero: `"{1}`" -Mode project -Project `"{0}`" -Skills <lista>" -f $Path, $PSCommandPath)
    }
    $m = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    if ($m.PSObject.Properties['mode'] -and $m.mode -eq 'workspace') {
        Fail ("{0} es un workspace, no un proyecto. Usa -Mode workspace -Workspace `"{0}`" -Doctor." -f $Path)
    }
    $bad = 0
    if ($m.PSObject.Properties['mode'] -and $m.mode -eq 'global') {
        $gRoot = if ($m.PSObject.Properties['globalRoot'] -and $m.globalRoot) { [string]$m.globalRoot } else { Get-GlobalRoot }
        $gVerFile = Join-Path $gRoot 'VERSION'
        if (-not (Test-Path -LiteralPath $gVerFile)) {
            Write-Host ("FALLO  no existe la instalacion global: {0}" -f $gRoot) -ForegroundColor Red
            $bad++
        } else {
            $gVer = ([System.IO.File]::ReadAllText($gVerFile)).Trim()
            if ($gVer -ne $m.baselineVersion) {
                Write-Host ("AVISO  proyecto pin v{0}, global v{1}. Corre -Update." -f $m.baselineVersion, $gVer) -ForegroundColor Yellow
            } else {
                Write-Host ("OK     global v{0}: {1}" -f $gVer, $gRoot) -ForegroundColor Green
            }
        }
    }
    $skills = @(@($m.skills) | Where-Object { $_ })
    $targets = @()
    if ($m.PSObject.Properties['targets']) { $targets = @(@($m.targets) | Where-Object { $_ }) }
    Write-Host ""
    Write-Host ("Manifiesto: v{0}, {1}, {2} skill(s)" -f $m.baselineVersion, $m.mode, $skills.Count)
    foreach ($prop in $m.files.PSObject.Properties) {
        $rel = $prop.Name
        $full = Join-Path $Path ($rel -replace '[\\/]', [IO.Path]::DirectorySeparatorChar)
        if (-not (Test-Path -LiteralPath $full)) {
            Write-Host ("FALLO  falta {0}" -f $rel) -ForegroundColor Red
            $bad++
            continue
        }
        if ((Get-Sha $full) -ne $prop.Value) {
            Write-Host ("AVISO  modificado a mano: {0}" -f $rel) -ForegroundColor Yellow
        } else {
            Write-Host ("OK     {0}" -f $rel) -ForegroundColor Green
        }
    }
    $manifestFiles = @($m.files.PSObject.Properties | ForEach-Object { $_.Name })
    $payload = Join-Path $Path $PayloadDir
    $incomplete = @()
    if ($manifestFiles -notcontains '.baseline/VERSION') { $incomplete += 'falta .baseline/VERSION' }
    if (Test-Path -LiteralPath $payload) {
        $sessionPath = Join-Path $payload 'session.md'
        $actualFiles = @(Get-ChildItem -LiteralPath $payload -Recurse -File | Where-Object { $_.FullName -ne $sessionPath } |
            ForEach-Object { '.baseline/' + ($_.FullName.Substring($payload.Length + 1) -replace '\\', '/') })
        $extraFiles = @($actualFiles | Where-Object { $manifestFiles -notcontains $_ -and $_ -ne '.baseline/VERSION' })
        if ($extraFiles.Count -gt 0) {
            $sample = ($extraFiles | Select-Object -First 3) -join ', '
            $incomplete += ("{0} archivo(s) sin hash (p. ej. {1})" -f $extraFiles.Count, $sample)
        }
    }
    if ($incomplete.Count -gt 0) {
        Write-Host ("AVISO  manifiesto incompleto: {0}. Corre -Update." -f ($incomplete -join '; ')) -ForegroundColor Yellow
    }

    if (-not (Test-DoctorPointer -Path $Path -Expected $skills)) { $bad++ }

    $skillsRoot = Join-Path $payload 'skills'
    $installedSkills = @()
    if (Test-Path -LiteralPath $skillsRoot) {
        $installedSkills = @(Get-ChildItem -LiteralPath $skillsRoot -Directory | Select-Object -ExpandProperty Name)
    }
    if (-not (Test-SameSkillSet -Declared $installedSkills -Expected $skills)) {
        $installedText = (@($installedSkills | Sort-Object) -join ', ')
        $expectedText = (@($skills | Sort-Object) -join ', ')
        Write-Host ("FALLO  skills instaladas [{0}] != manifiesto [{1}]: corre -Update" -f $installedText, $expectedText) -ForegroundColor Red
        $bad++
    } else {
        Write-Host ("OK     skills instaladas: {0}" -f $skills.Count) -ForegroundColor Green
    }

    # Adaptadores de descubrimiento: preparacion (aviso, no falla el exit code)
    $agentsSkills = Join-Path $Path '.agents/skills'
    if (Test-Path -LiteralPath $agentsSkills) {
        $adapterInstalled = @()
        if (Test-Path -LiteralPath $agentsSkills) { $adapterInstalled = @(Get-ChildItem -LiteralPath $agentsSkills -Directory | Select-Object -ExpandProperty Name) }
        if (Test-SameSkillSet -Declared $adapterInstalled -Expected $skills) {
            Write-Host ("OK     adaptador .agents/skills: {0} skill(s)" -f $skills.Count) -ForegroundColor Green
        } else {
            Write-Host "AVISO  .agents/skills desincronizado; corre -Update" -ForegroundColor Yellow
        }
    } else {
        Write-Host "AVISO  falta .agents/skills (descubrimiento nativo); corre -Update" -ForegroundColor Yellow
    }
    if ($targets -contains 'cline') {
        $clineSkills = Join-Path $Path '.clinerules/skills'
        if (Test-Path -LiteralPath $clineSkills) {
            $cs = @(Get-ChildItem -LiteralPath $clineSkills -Directory | Select-Object -ExpandProperty Name)
            if (Test-SameSkillSet -Declared $cs -Expected $skills) {
                Write-Host ("OK     adaptador .clinerules/skills: {0} skill(s)" -f $skills.Count) -ForegroundColor Green
            } else {
                Write-Host "AVISO  .clinerules/skills desincronizado; corre -Update" -ForegroundColor Yellow
            }
        } else {
            Write-Host "AVISO  falta .clinerules/skills; corre -Update" -ForegroundColor Yellow
        }
    }

    foreach ($t in $targets) {
        if ($t -eq 'none') { continue }
        if ($t -eq 'opencode') {
            $cfgPath = Join-Path $Path 'opencode.json'
            if (-not (Test-Path -LiteralPath $cfgPath)) {
                Write-Host "FALLO  falta opencode.json (target opencode)" -ForegroundColor Red
                $bad++
                continue
            }
            try {
                $cfg = [System.IO.File]::ReadAllText($cfgPath) | ConvertFrom-Json
                $instructions = @()
                if ($cfg.PSObject.Properties['instructions']) { $instructions = @($cfg.instructions) }
                $skillPaths = @()
                if ($cfg.PSObject.Properties['skills']) { $skillPaths = @($cfg.skills) }
                if ($instructions -notcontains '.baseline/AGENTS.md' -or $skillPaths -notcontains '.baseline/skills') {
                    Write-Host "FALLO  opencode.json no apunta a .baseline/AGENTS.md y .baseline/skills" -ForegroundColor Red
                    $bad++
                } else {
                    Write-Host "OK     opencode.json apunta a .baseline/AGENTS.md y .baseline/skills" -ForegroundColor Green
                }
            } catch {
                Write-Host "FALLO  opencode.json no es JSON valido" -ForegroundColor Red
                $bad++
            }
            continue
        }
        if ($t -ne 'cline' -and $t -ne 'kilo') { continue }
        $rel = '.clinerules/agent-baseline.md'
        if ($t -eq 'kilo') { $rel = '.kilocode/rules/agent-baseline.md' }
        $full = Join-Path $Path ($rel -replace '[\\/]', [IO.Path]::DirectorySeparatorChar)
        if (-not (Test-Path -LiteralPath $full)) {
            Write-Host ("FALLO  falta el puntero del target {0}: {1}" -f $t, $rel) -ForegroundColor Red
            $bad++
            continue
        }
        $text = [System.IO.File]::ReadAllText($full)
        if ($text -notmatch '<!-- agent-baseline:start -->' -or $text -notmatch '\.baseline/AGENTS\.md') {
            Write-Host ("FALLO  puntero mal formado para {0}: {1}" -f $t, $rel) -ForegroundColor Red
            $bad++
        } else {
            Write-Host ("OK     puntero de {0}: {1}" -f $t, $rel) -ForegroundColor Green
        }
    }

    $targetFiles = @()
    if ($m.PSObject.Properties['targetFiles']) { $targetFiles = @(@($m.targetFiles) | Where-Object { $_ }) }
    foreach ($rel in $targetFiles) {
        $known = $false
        if (($targets -contains 'cline') -and $rel -eq '.clinerules/agent-baseline.md') { $known = $true }
        if (($targets -contains 'kilo') -and $rel -eq '.kilocode/rules/agent-baseline.md') { $known = $true }
        if ($known) { continue }
        $full = Join-Path $Path ($rel -replace '[\\/]', [IO.Path]::DirectorySeparatorChar)
        if (-not (Test-Path -LiteralPath $full)) {
            Write-Host ("FALLO  falta el archivo del target: {0}" -f $rel) -ForegroundColor Red
            $bad++
        }
    }

    $devFile = Join-Path $Path 'DEVELOPMENT.md'
    $missing = @(Get-MissingSections -Path $devFile -Required @('## Mapa del proyecto', '## Decisiones'))
    if ($missing.Count -gt 0) {
        Write-Host ("AVISO  DEVELOPMENT.md ausente o sin secciones: {0}. Revisa templates/DEVELOPMENT.md." -f ($missing -join ', ')) -ForegroundColor Yellow
    } else {
        Write-Host "OK     DEVELOPMENT.md: formato base" -ForegroundColor Green
    }

    $installed = $m.baselineVersion
    if ($installed -ne $Version) {
        Write-Host ("AVISO  instalado v{0}, disponible v{1}. Corre -Update." -f $installed, $Version) -ForegroundColor Yellow
    }
    if ($bad -gt 0) { exit 1 }
}

# --- Flujo principal ---------------------------------------------------------
Write-Host ("agent-baseline {0}" -f $Version) -ForegroundColor Cyan

if ($CheckUpdate) {
    $remote = ''
    try {
        $remote = (Get-RemoteVersion -Source $UpdateSource).Replace([string][char]0xFEFF, '').Trim()
    } catch {
        Write-Host ("AVISO  no se pudo consultar la version remota: {0}" -f $_.Exception.Message) -ForegroundColor Yellow
        exit 1
    }
    $remoteVersion = $null
    try { $remoteVersion = [version]$remote } catch { $remoteVersion = $null }
    if ($remoteVersion -eq $null) {
        Write-Host ("AVISO  version remota invalida: {0}" -f $remote) -ForegroundColor Yellow
        exit 1
    }
    if ($remoteVersion -gt [version]$Version) {
        Write-Host ("Nueva version disponible: {0} (instalada {1})" -f $remote, $Version) -ForegroundColor Yellow
        Write-Host "Actualiza con: install.ps1 -Project <ruta> -Update"
        Write-Host "Release: https://github.com/TheNefelin/agent-baseline"
    } else {
        Write-Host ("Al dia: {0}" -f $Version) -ForegroundColor Green
    }
    exit 0
}

if ($ListSkills) {
    Show-Skills
    exit 0
}

if ($SelfUpdate) {
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("agent-baseline-self-" + [guid]::NewGuid().ToString('N'))
    if ($WhatIf) {
        Write-Host "Plan (no se escribe nada): clonar https://github.com/TheNefelin/agent-baseline, ejecutar el instalador del clon y borrarlo." -ForegroundColor Yellow
        exit 0
    }
    $childArgs = @{}
    foreach ($k in $PSBoundParameters.Keys) {
        if ($k -eq 'SelfUpdate') { continue }
        $childArgs[$k] = $PSBoundParameters[$k]
    }
    if (-not ($childArgs.ContainsKey('Update') -or $childArgs.ContainsKey('Doctor') -or $childArgs.ContainsKey('Uninstall') -or
            $childArgs.ContainsKey('Global') -or $childArgs.ContainsKey('Workspace') -or $childArgs.ContainsKey('Project'))) {
        $childArgs['Update'] = $true
    }
    $code = 0
    try {
        & git clone --depth 1 https://github.com/TheNefelin/agent-baseline $tmp
        if ($LASTEXITCODE -ne 0) { Fail "No se pudo clonar el catalogo oficial (git)." }
        $child = Join-Path $tmp 'tools/install.ps1'
        if (-not (Test-Path -LiteralPath $child)) { Fail "El clon no trae tools/install.ps1" }
        & $child @childArgs
        $code = $LASTEXITCODE
    } finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }
    exit $code
}

$pathHint = if ($Workspace) { $Workspace } elseif ($Project) { $Project } else { (Get-Location).Path }
$manifestMode = Get-ManifestMode -Path $pathHint

if ($Global) {
    if ($Doctor) { Test-GlobalDoctor; exit 0 }
    if ($Uninstall) { Remove-Global; exit 0 }
    Install-Global -UpdateOnly:$Update
    exit 0
}

# Un workspace se atiende por ruta explicita, por -Mode workspace o por el modo del manifiesto encontrado.
$workspaceRequested = $false
if ($Mode -eq 'workspace') {
    $workspaceRequested = $true
} elseif ($Mode -eq 'auto' -and $Workspace -and -not $Project) {
    $workspaceRequested = $true
} elseif ($Mode -eq 'auto' -and -not $Project -and -not $Workspace -and $manifestMode -eq 'workspace') {
    $workspaceRequested = $true
}

if ($Doctor) {
    if ($workspaceRequested) { Test-WorkspaceDoctor -Path $pathHint } else { Test-Doctor -Path $pathHint }
    exit 0
}

if ($Uninstall) {
    if ($workspaceRequested) { Remove-Workspace -Path $pathHint } else { Remove-Project -Path $pathHint }
    exit 0
}

$interactive = $true
try {
    if (-not [Environment]::UserInteractive) { $interactive = $false }
} catch { $interactive = $false }
try {
    if ([Console]::IsInputRedirected) { $interactive = $false }
} catch { }

if ($workspaceRequested) {
    if ($Update) { Install-Workspace -Path $pathHint -UpdateOnly } else { Install-Workspace -Path $pathHint }
    exit 0
}

$targetPath = if ($Project) { $Project } elseif ($Workspace -and $Mode -eq 'project') { $Workspace } else { (Get-Location).Path }

if (-not (Test-Path -LiteralPath $targetPath -PathType Container)) {
    Fail "La ruta especificada no es un directorio: $targetPath"
}

if ((Get-ManifestMode -Path $targetPath) -eq 'workspace' -and -not $Force) {
    Fail ("Hay una instalacion de workspace en {0} ({1} mode=workspace). Actualizala con -Mode workspace -Workspace `"{0}`" -Update, o usa -Force si de verdad quieres instalar un proyecto encima." -f $targetPath, $ManifestName)
}

if ($Update) {
    $prevManifest = Join-Path $targetPath $ManifestName
    if (-not (Test-Path -LiteralPath $prevManifest)) {
        Fail ("No hay manifiesto en {0}. Instala primero: `"{1}`" -Mode project -Project `"{0}`" -Skills <lista>" -f $targetPath, $PSCommandPath)
    }
    try { $mPrev = [System.IO.File]::ReadAllText($prevManifest) | ConvertFrom-Json } catch { $mPrev = $null }
    if ($mPrev -eq $null) { Fail "Manifiesto corrupto o ilegible" }
    if (-not $Skills -or $Skills.Count -eq 0) { $Skills = @(@($mPrev.skills) | Where-Object { $_ }) }
    if (-not $PSBoundParameters.ContainsKey('Target') -and $mPrev.PSObject.Properties['targets']) {
        $Target = @(@($mPrev.targets) | Where-Object { $_ })
    }
    Write-Host ("Manifiesto: v{0}, skills [{1}], target {2}" -f $mPrev.baselineVersion, (@($Skills) -join ','), (@($Target) -join ',')) -ForegroundColor Cyan
}

if ($Mode -eq 'auto' -and -not $Project -and -not $Workspace -and -not $WhatIf) {
    $children = @(Get-ChildItem -LiteralPath $targetPath -Directory -ErrorAction SilentlyContinue |
        Where-Object {
            $gitPath = Join-Path $_.FullName '.git'
            if (-not (Test-Path -LiteralPath $gitPath)) { return $false }
            try { $item = Get-Item -LiteralPath $gitPath -Force -ErrorAction SilentlyContinue; return ($null -ne $item) } catch { return $false }
        })
    if ($children.Count -ge 2) {
        if (-not $interactive) {
            Fail ("Se detectaron $($children.Count) repositorios git en subcarpetas hijas. Modo ambiguo en entorno no interactivo. Usa -Mode workspace -Workspace . o -Mode project -Project . explicitamente.")
        }
        Write-Host ""
        Write-Host "Detecte varias subcarpetas con .git:" -ForegroundColor Yellow
        $children | ForEach-Object { Write-Host ("  - {0}" -f $_.Name) }
        $choice = Ask-Choice -Question "Que es esta carpeta?" -Options @('Workspace con varios proyectos', 'Un solo proyecto (aunque tenga subcarpetas)', 'Cancelar')
        if ($choice -eq 3) { Write-Host "Cancelado."; exit 0 }
        if ($choice -eq 1) { Install-Workspace -Path $targetPath; exit 0 }
    }
}

if (-not $Skills -or $Skills.Count -eq 0) {
    $detected = Detect-Skills -Path $targetPath
    if ($detected.Count -eq 0) {
        if (-not $interactive) {
            Fail "No se detectaron skills y no se pasaron con -Skills. Usa -Skills <lista> en modo no interactivo. Ejemplo: .\tools\install.ps1 -Mode project -Project . -Skills angular,dotnet"
        }
        Write-Host "No detecte el stack. Skills disponibles:" -ForegroundColor Yellow
        Write-Host ("  " + ((Get-SkillNames) -join ', '))
        $answer = Read-Host "Escribe las skills separadas por coma (vacio = ninguna)"
        $Skills = @($answer -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    } else {
        if (-not $interactive) {
            Write-Host ("Skills detectadas (no interactivo): {0} - instalando automaticamente" -f ($detected -join ', ')) -ForegroundColor Cyan
            $Skills = $detected
        } else {
            Write-Host ("Skills detectadas: {0}" -f ($detected -join ', '))
            $ok = Read-Host "Instalar esas? (s/n)"
            if ($ok -match '^[sS]') { $Skills = $detected }
            else {
                $answer = Read-Host "Escribe las skills separadas por coma"
                $Skills = @($answer -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
            }
        }
    }
}

$installMode = 'local'
if ($Mode -eq 'global') { $installMode = 'global' }
elseif ($Update -and $manifestMode -eq 'global') { $installMode = 'global' }
Install-Project -Path $targetPath -SkillList $Skills -InstallMode $installMode
exit 0
