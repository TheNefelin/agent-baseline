<#
.SYNOPSIS
    Tests minimos de integracion para el instalador (sin tocar el repo).
#>
$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}

$Root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$Install = Join-Path $Root 'tools\install.ps1'
$Utf8 = New-Object System.Text.UTF8Encoding($false)
$LocalVersion = ([System.IO.File]::ReadAllText((Join-Path $Root 'VERSION'))).Trim()
$failed = 0

function Test-Case {
    param([string]$Name, [scriptblock]$Script)
    Write-Host ("[TEST] {0}" -f $Name)
    try {
        & $Script
        Write-Host "  OK" -ForegroundColor Green
    } catch {
        Write-Host ("  FALLO: {0}" -f $_.Exception.Message) -ForegroundColor Red
        $script:failed++
    }
}

# Las pruebas de exit != 0 corren el instalador en un proceso hijo: asi el 'exit'
# del script no compite con el flujo de este archivo.
$ShellExe = if ($env:OS -eq 'Windows_NT') { 'powershell' } else { 'pwsh' }
try { $shellPath = (Get-Process -Id $PID).Path; if ($shellPath) { $ShellExe = $shellPath } } catch {}

function Invoke-InstallChild {
    param([string[]]$CliArgs)
    $all = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Install) + $CliArgs
    $out = & $ShellExe @all 2>&1
    return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = (@($out) -join "`n") }
}

$temp = Join-Path ([System.IO.Path]::GetTempPath()) ("agent-baseline-test-" + [guid]::NewGuid().ToString())
New-Item -ItemType Directory -Force -Path $temp | Out-Null

try {
    Test-Case "Uninstall conserva AGENTS.md ajeno sin marcadores" {
        $proj = Join-Path $temp 'p1'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        $agents = Join-Path $proj 'AGENTS.md'
        [System.IO.File]::WriteAllText($agents, "# Mi proyecto`nSin marcadores de agent-baseline`n", $Utf8)
        & $Install -Project $proj -Skills angular -Target none -Force | Out-Null
        if (-not (Test-Path (Join-Path $proj '.baseline'))) { throw "No se instalo .baseline" }
        & $Install -Project $proj -Uninstall -Force | Out-Null
        if (-not (Test-Path $agents)) { throw "Se borro AGENTS.md ajeno" }
        $t = [System.IO.File]::ReadAllText($agents)
        if ($t -match 'agent-baseline:start') { throw "Quedo bloque de marcadores" }
    }

    Test-Case "Uninstall quita solo bloque con marcadores" {
        $proj = Join-Path $temp 'p2'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        $agents = Join-Path $proj 'AGENTS.md'
        $txt = "# Mi README`n<!-- agent-baseline:start -->`n> puntero`n<!-- agent-baseline:end -->`nSigue mi texto`n"
        [System.IO.File]::WriteAllText($agents, $txt, $Utf8)
        & $Install -Project $proj -Skills angular -Target none -Force | Out-Null
        & $Install -Project $proj -Uninstall -Force | Out-Null
        if (-not (Test-Path $agents)) { throw "Se borro AGENTS.md con contenido propio" }
        $t2 = [System.IO.File]::ReadAllText($agents)
        if ($t2 -match 'agent-baseline') { throw "Quedo rastro del bloque" }
        if ($t2 -notmatch 'Sigue mi texto') { throw "Se perdio contenido propio" }
    }

    Test-Case "opencode.json fusionado con datos propios NO se borra entero" {
        $proj = Join-Path $temp 'p3'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        $cfg = Join-Path $proj 'opencode.json'
        [System.IO.File]::WriteAllText($cfg, '{"model":"mistral-large","provider":{"name":"ollama"}}', $Utf8)
        & $Install -Project $proj -Skills angular -Target opencode -Force | Out-Null
        & $Install -Project $proj -Uninstall -Force | Out-Null
        if (-not (Test-Path $cfg)) { throw "Se borro opencode.json fusionado" }
        $c = [System.IO.File]::ReadAllText($cfg)
        if ($c -notmatch 'mistral-large') { throw "Se perdio model propio" }
    }

    Test-Case "opencode.json creado por instalador se elimina" {
        $proj = Join-Path $temp 'p4'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        & $Install -Project $proj -Skills angular -Target opencode -Force | Out-Null
        $cfg = Join-Path $proj 'opencode.json'
        if (-not (Test-Path $cfg)) { throw "No se creo opencode.json" }
        & $Install -Project $proj -Uninstall -Force | Out-Null
        if (Test-Path $cfg) { throw "No se elimino opencode.json creado por instalador" }
    }

    Test-Case "memory.ps1 sin replace '/' -> '\\' (multiplataforma)" {
        $mem = Join-Path $Root 'tools\memory.ps1'
        $t = [System.IO.File]::ReadAllText($mem)
        if ($t -match "-replace\s+'/'\s*,\s*'\\\\'") { throw "Sigue usando -replace '/' '\' " }
    }

    Test-Case "UTF-8 con caracteres especiales en opencode.json fusionado" {
        $proj = Join-Path $temp 'p5'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        $cfg = Join-Path $proj 'opencode.json'
        [System.IO.File]::WriteAllText($cfg, '{"model":"mistral-nandu"}', $Utf8)
        & $Install -Project $proj -Skills angular -Target opencode -Force | Out-Null
        $c2 = [System.IO.File]::ReadAllText($cfg)
        if ($c2 -notmatch 'mistral-nandu') { throw "Se perdio caracter especial" }
    }

    Test-Case "-Update quita skill no declarada" {
        $proj = Join-Path $temp 'p6'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        & $Install -Project $proj -Skills angular,docker -Target none -Force | Out-Null
        $m = Join-Path $proj '.baseline.json'
        $json = [System.IO.File]::ReadAllText($m) | ConvertFrom-Json
        $json.skills = @('angular')
        [System.IO.File]::WriteAllText($m, ($json | ConvertTo-Json -Depth 6), $Utf8)
        & $Install -Project $proj -Update -Force | Out-Null
        if (Test-Path (Join-Path $proj '.baseline\skills\docker')) { throw "No se quito skill no declarada con -Update" }
    }

    Test-Case "El puntero AGENTS.md lista las skills instaladas" {
        $proj = Join-Path $temp 'p7'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        & $Install -Project $proj -Skills angular,sql -Target none -Force | Out-Null
        $t3 = [System.IO.File]::ReadAllText((Join-Path $proj 'AGENTS.md'))
        if ($t3 -notmatch 'Skills instaladas') { throw "El puntero no declara skills" }
        if ($t3 -notmatch 'angular' -or $t3 -notmatch 'sql') { throw "El puntero no lista las skills declaradas" }
        if ($t3 -notmatch '\.baseline/skills') { throw "El puntero no indica donde viven" }
        if ($t3 -notmatch 'Actualizar:') { throw "El puntero no indica como actualizar" }
    }

    Test-Case "-Update refresca la lista de skills del puntero" {
        $proj = Join-Path $temp 'p8'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        & $Install -Project $proj -Skills angular,docker -Target none -Force | Out-Null
        $m2 = Join-Path $proj '.baseline.json'
        $json2 = [System.IO.File]::ReadAllText($m2) | ConvertFrom-Json
        $json2.skills = @('angular')
        [System.IO.File]::WriteAllText($m2, ($json2 | ConvertTo-Json -Depth 6), $Utf8)
        & $Install -Project $proj -Update -Force | Out-Null
        $t4 = [System.IO.File]::ReadAllText((Join-Path $proj 'AGENTS.md'))
        if ($t4 -match 'docker') { throw "El puntero conservo una skill no declarada" }
        if ($t4 -notmatch 'angular') { throw "El puntero perdio la skill declarada" }
    }

    Test-Case "-Skills acepta una lista separada por comas en un solo argumento" {
        $proj = Join-Path $temp 'p9'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        & $Install -Project $proj -Skills 'angular,sql' -Target none -Force | Out-Null
        if (-not (Test-Path (Join-Path $proj '.baseline\skills\angular'))) { throw "No instalo angular" }
        if (-not (Test-Path (Join-Path $proj '.baseline\skills\sql'))) { throw "No instalo sql" }
    }

    Test-Case "Target cline crea y quita su puntero" {
        $proj = Join-Path $temp 'p10'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        & $Install -Project $proj -Skills angular -Target cline -Force | Out-Null
        $ptr = Join-Path $proj '.clinerules/agent-baseline.md'
        if (-not (Test-Path -LiteralPath $ptr)) { throw "No se creo el puntero de Cline" }
        $t = [System.IO.File]::ReadAllText($ptr)
        if ($t -notmatch '\.baseline/AGENTS\.md') { throw "El puntero de Cline no deriva a .baseline/AGENTS.md" }
        & $Install -Project $proj -Uninstall -Force | Out-Null
        if (Test-Path -LiteralPath $ptr) { throw "No se elimino el puntero de Cline" }
    }

    Test-Case "Target kilo crea y quita su puntero" {
        $proj = Join-Path $temp 'p11'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        & $Install -Project $proj -Skills angular -Target kilo -Force | Out-Null
        $ptr = Join-Path $proj '.kilocode/rules/agent-baseline.md'
        if (-not (Test-Path -LiteralPath $ptr)) { throw "No se creo el puntero de Kilo" }
        $t = [System.IO.File]::ReadAllText($ptr)
        if ($t -notmatch '\.baseline/AGENTS\.md') { throw "El puntero de Kilo no deriva a .baseline/AGENTS.md" }
        & $Install -Project $proj -Uninstall -Force | Out-Null
        if (Test-Path -LiteralPath $ptr) { throw "No se elimino el puntero de Kilo" }
    }

    Test-Case "Uninstall conserva reglas propias en el puntero de Cline" {
        $proj = Join-Path $temp 'p12'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        $ptr = Join-Path $proj '.clinerules/agent-baseline.md'
        New-Item -ItemType Directory -Force -Path (Split-Path $ptr -Parent) | Out-Null
        [System.IO.File]::WriteAllText($ptr, "# Mis reglas`nNo borrar esta linea`n", $Utf8)
        & $Install -Project $proj -Skills angular -Target cline -Force | Out-Null
        $t = [System.IO.File]::ReadAllText($ptr)
        if ($t -notmatch 'No borrar esta linea') { throw "La instalacion perdio las reglas propias" }
        & $Install -Project $proj -Uninstall -Force | Out-Null
        if (-not (Test-Path -LiteralPath $ptr)) { throw "Se borro el puntero con reglas propias" }
        $t2 = [System.IO.File]::ReadAllText($ptr)
        if ($t2 -notmatch 'No borrar esta linea') { throw "Se perdieron las reglas propias al desinstalar" }
        if ($t2 -match 'agent-baseline') { throw "Quedo rastro del bloque al desinstalar" }
    }

    Test-Case "La skill nuclear memoria viaja siempre" {
        $proj = Join-Path $temp 'p13'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        & $Install -Project $proj -Skills angular -Target none -Force | Out-Null
        if (-not (Test-Path (Join-Path $proj '.baseline\skills\memoria'))) { throw "No se instalo la skill nuclear memoria" }
        $m = [System.IO.File]::ReadAllText((Join-Path $proj '.baseline.json')) | ConvertFrom-Json
        if (@($m.skills) -notcontains 'memoria') { throw "El manifiesto no declara memoria" }
    }

    Test-Case ".gitignore recibe .baseline-backup/ una sola vez" {
        $proj = Join-Path $temp 'p14'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        $gi = Join-Path $proj '.gitignore'
        [System.IO.File]::WriteAllText($gi, "node_modules/`n", $Utf8)
        & $Install -Project $proj -Skills angular -Target none -Force | Out-Null
        $first = [System.IO.File]::ReadAllText($gi)
        if ($first -notmatch 'node_modules') { throw "Se perdio el contenido previo de .gitignore" }
        if (@([regex]::Matches($first, '(?m)^\.baseline-backup/$')).Count -ne 1) { throw "No se agrego .baseline-backup/ una sola vez" }
        if (@([regex]::Matches($first, 'agent-baseline: respaldos')).Count -ne 1) { throw "No se agrego la cabecera de agent-baseline" }
        & $Install -Project $proj -Update -Force | Out-Null
        $second = [System.IO.File]::ReadAllText($gi)
        if (@([regex]::Matches($second, '(?m)^\.baseline-backup/$')).Count -ne 1) { throw "Se duplico .baseline-backup/ al actualizar" }
        if (@([regex]::Matches($second, 'agent-baseline: respaldos')).Count -ne 1) { throw "Se duplico la cabecera al actualizar" }
    }

    Test-Case "Puntero heredado se reemplaza sin duplicar bloques" {
        $proj = Join-Path $temp 'p15'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        $agents = Join-Path $proj 'AGENTS.md'
        $legacy = '# Reglas del proyecto' + "`n`n" +
            '> Las reglas de este proyecto viven en `.baseline/AGENTS.md`. Leelas antes de tocar codigo.' + "`n" +
            '> Instalado con agent-baseline 0.1.1. No edites este bloque: edita `.baseline/AGENTS.md`.' + "`n" +
            '> Skills instaladas: `angular` en `.baseline/skills/<nombre>/SKILL.md`.' + "`n`n" +
            'Mi regla propia.' + "`n"
        [System.IO.File]::WriteAllText($agents, $legacy, $Utf8)
        & $Install -Project $proj -Skills angular -Target none -Force | Out-Null
        $t = [System.IO.File]::ReadAllText($agents)
        if (@([regex]::Matches($t, 'agent-baseline:start')).Count -ne 1) { throw "Se duplico el bloque del puntero" }
        if ($t -match 'Instalado con agent-baseline 0\.1\.1') { throw "Quedo la linea heredada del puntero" }
        if ($t -notmatch 'Mi regla propia') { throw "Se perdio el contenido propio del puntero" }
    }

    Test-Case "-Doctor sano sale 0 y valida puntero, target y skills" {
        $proj = Join-Path $temp 'p16'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        & $Install -Project $proj -Skills angular -Target cline -Force | Out-Null
        $r = Invoke-InstallChild -CliArgs @('-Project', $proj, '-Doctor')
        if ($r.ExitCode -ne 0) { throw ("-Doctor sano salio {0}: {1}" -f $r.ExitCode, $r.Output) }
        if ($r.Output -notmatch 'AGENTS\.md declara') { throw "Doctor no valido el puntero" }
        if ($r.Output -notmatch 'puntero de cline') { throw "Doctor no valido el target" }
        if ($r.Output -notmatch 'skills instaladas') { throw "Doctor no valido las skills instaladas" }
    }

    Test-Case "-Doctor falla si falta el puntero del target" {
        $proj = Join-Path $temp 'p17'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        & $Install -Project $proj -Skills angular -Target cline -Force | Out-Null
        Remove-Item -LiteralPath (Join-Path $proj '.clinerules/agent-baseline.md') -Force
        $r = Invoke-InstallChild -CliArgs @('-Project', $proj, '-Doctor')
        if ($r.ExitCode -ne 1) { throw ("Esperaba exit 1; obtuve {0}" -f $r.ExitCode) }
        if ($r.Output -notmatch 'falta el puntero del target cline') { throw "El mensaje no identifica el target que falta" }
    }

    Test-Case "-Doctor falla si las skills instaladas no coinciden" {
        $proj = Join-Path $temp 'p18'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        & $Install -Project $proj -Skills angular -Target none -Force | Out-Null
        $extra = Join-Path $proj '.baseline\skills\docker'
        New-Item -ItemType Directory -Force -Path $extra | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $extra 'SKILL.md'), "# docker`n", $Utf8)
        $r = Invoke-InstallChild -CliArgs @('-Project', $proj, '-Doctor')
        if ($r.ExitCode -ne 1) { throw ("Esperaba exit 1; obtuve {0}" -f $r.ExitCode) }
        if ($r.Output -notmatch 'skills instaladas') { throw "El mensaje no reporta el desajuste de skills" }
    }

    Test-Case "-Update sin manifiesto indica como instalar" {
        $proj = Join-Path $temp 'p19'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        $r = Invoke-InstallChild -CliArgs @('-Project', $proj, '-Update', '-Skills', 'angular')
        if ($r.ExitCode -ne 1) { throw ("Esperaba exit 1; obtuve {0}" -f $r.ExitCode) }
        if ($r.Output -notmatch 'install\.ps1') { throw "El mensaje no indica el comando de instalacion" }
        if ($r.Output -notmatch '\-Project') { throw "El mensaje no incluye -Project" }
    }

    Test-Case "Los adaptadores exponen las skills instaladas" {
        $proj = Join-Path $temp 'p20'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        & $Install -Project $proj -Skills angular -Target none -Force | Out-Null
        $src = Join-Path $proj '.baseline/skills/angular'
        $adapter = Join-Path $proj '.agents/skills/angular'
        if (-not (Test-Path -LiteralPath $adapter)) { throw "No se materializo el adaptador .agents/skills" }
        if (-not (Test-Path -LiteralPath (Join-Path $adapter 'SKILL.md'))) { throw "El adaptador no expone SKILL.md" }
        $a = (Get-FileHash -LiteralPath (Join-Path $src 'SKILL.md') -Algorithm SHA256).Hash
        $b = (Get-FileHash -LiteralPath (Join-Path $adapter 'SKILL.md') -Algorithm SHA256).Hash
        if ($a -ne $b) { throw "El adaptador no coincide con la fuente" }
        # Si el adaptador es un enlace, un archivo nuevo en la fuente debe verse en el.
        $item = Get-Item -LiteralPath $adapter -Force
        $isLink = (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
        if ($isLink) {
            $marker = Join-Path $src 'PRUEBA_ENLACE.txt'
            [System.IO.File]::WriteAllText($marker, 'x', $Utf8)
            try {
                if (-not (Test-Path -LiteralPath (Join-Path $adapter 'PRUEBA_ENLACE.txt'))) {
                    throw "El adaptador declara ser enlace pero no propaga la fuente"
                }
            } finally {
                Remove-Item -LiteralPath $marker -Force -ErrorAction SilentlyContinue
            }
        }
    }

    Test-Case "Uninstall con junction rota no deja enlaces huerfanos" {
        $proj = Join-Path $temp 'p21'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        & $Install -Project $proj -Skills angular -Target none -Force | Out-Null
        Remove-Item -LiteralPath (Join-Path $proj '.baseline/skills/angular') -Recurse -Force
        & $Install -Project $proj -Uninstall -Force | Out-Null
        $leftovers = @(Get-ChildItem -LiteralPath (Join-Path $proj '.agents/skills') -Force -ErrorAction SilentlyContinue)
        if ($leftovers.Count -gt 0) { throw "Quedaron adaptadores huerfanos: $($leftovers.Name -join ', ')" }
    }

    Test-Case "Los respaldos no se anidan entre si" {
        $proj = Join-Path $temp 'p22'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        for ($i = 0; $i -lt 3; $i++) {
            & $Install -Project $proj -Skills angular -Target none -Force | Out-Null
            & $Install -Project $proj -Uninstall -Force | Out-Null
        }
        $nested = @(Get-ChildItem -LiteralPath (Join-Path $proj '.baseline-backup') -Recurse -Directory -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -eq '.baseline' -and $_.Parent.Name -eq '.baseline' })
        if ($nested.Count -gt 0) { throw "Los respaldos se anidaron: $($nested.FullName -join ', ')" }
    }

    Test-Case "-CheckUpdate avisa de una version nueva" {
        $src = Join-Path $temp 'remote-new'
        [System.IO.File]::WriteAllText($src, "99.0.0`n", $Utf8)
        $r = Invoke-InstallChild -CliArgs @('-CheckUpdate', '-UpdateSource', $src)
        if ($r.ExitCode -ne 0) { throw ("exit {0}: {1}" -f $r.ExitCode, $r.Output) }
        if ($r.Output -notmatch '99\.0\.0') { throw ("No informo la version remota: {0}" -f $r.Output) }
    }

    Test-Case "-CheckUpdate al dia no ofrece actualizar" {
        $src = Join-Path $temp 'remote-same'
        [System.IO.File]::WriteAllText($src, ($LocalVersion + "`n"), $Utf8)
        $r = Invoke-InstallChild -CliArgs @('-CheckUpdate', '-UpdateSource', $src)
        if ($r.ExitCode -ne 0) { throw ("exit {0}: {1}" -f $r.ExitCode, $r.Output) }
        if ($r.Output -match 'Nueva version') { throw ("Ofrecio actualizar sin haber version nueva: {0}" -f $r.Output) }
    }

    Test-Case "Rutas relativas: -Project . instala en el directorio actual y no en el del proceso" {
        $proj = Join-Path $temp 'p-rel'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        $agentsHash = (Get-FileHash -LiteralPath (Join-Path $Root 'AGENTS.md') -Algorithm SHA256).Hash
        $cliArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Install, '-Project', '.', '-Skills', 'angular', '-Target', 'none', '-Force')
        $proc = Start-Process -FilePath $ShellExe -ArgumentList $cliArgs -WorkingDirectory $proj -NoNewWindow -Wait -PassThru
        if ($proc.ExitCode -ne 0) { throw ("exit {0}" -f $proc.ExitCode) }
        if (-not (Test-Path -LiteralPath (Join-Path $proj '.baseline.json'))) { throw "No escribio el manifiesto en el directorio actual" }
        if ((Get-FileHash -LiteralPath (Join-Path $Root 'AGENTS.md') -Algorithm SHA256).Hash -ne $agentsHash) { throw "Escribio en la raiz del repo" }
        $r = Invoke-InstallChild -CliArgs @('-Project', $proj, '-Doctor')
        if ($r.ExitCode -ne 0) { throw ("-Doctor fallo: {0}" -f $r.Output) }
    }

    Test-Case "Detect-Skills ignora stacks sin skill en el catalogo" {
        $proj = Join-Path $temp 'p-detect'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $proj 'go.mod'), "module example.com/x`n", $Utf8)
        [System.IO.File]::WriteAllText((Join-Path $proj 'angular.json'), "{}`n", $Utf8)
        $r = Invoke-InstallChild -CliArgs @('-Project', $proj, '-Target', 'none')
        if ($r.ExitCode -ne 0) { throw ("exit {0}: {1}" -f $r.ExitCode, $r.Output) }
        if ($r.Output -match 'Skill desconocida: go') { throw "Sigue intentando instalar una skill inexistente" }
    }

    Test-Case "-Force deja el mismo conjunto de skills que -Update" {
        $proj = Join-Path $temp 'p-force'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        & $Install -Project $proj -Skills angular,docker -Target none -Force | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Fallo la primera instalacion" }
        & $Install -Project $proj -Skills angular -Target none -Force | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Fallo la reinstalacion con -Force" }
        $r = Invoke-InstallChild -CliArgs @('-Project', $proj, '-Doctor')
        if ($r.ExitCode -ne 0) { throw ("-Doctor fallo: {0}" -f $r.Output) }
    }

    Test-Case "Uninstall conserva opencode.json con datos del usuario" {
        $proj = Join-Path $temp 'p-opencode'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        & $Install -Project $proj -Skills angular -Target opencode -Force | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Fallo la instalacion con target opencode" }
        $cfg = Join-Path $proj 'opencode.json'
        if (-not (Test-Path -LiteralPath $cfg)) { throw "No se creo opencode.json" }
        $j = [System.IO.File]::ReadAllText($cfg) | ConvertFrom-Json
        $j | Add-Member -NotePropertyName 'share' -NotePropertyValue 'disabled' -Force
        [System.IO.File]::WriteAllText($cfg, ($j | ConvertTo-Json -Depth 10), $Utf8)
        & $Install -Project $proj -Uninstall -Force | Out-Null
        if (-not (Test-Path -LiteralPath $cfg)) { throw "Borro opencode.json con datos del usuario" }
        $after = [System.IO.File]::ReadAllText($cfg) | ConvertFrom-Json
        if (-not $after.PSObject.Properties['share']) { throw "Perdio la clave del usuario" }
    }

    Test-Case "Los adaptadores no pisan directorios ajenos" {
        $proj = Join-Path $temp 'p-adapter'
        $foreign = Join-Path $proj '.agents/skills/angular'
        New-Item -ItemType Directory -Force -Path $foreign | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $foreign 'ajeno.txt'), "x`n", $Utf8)
        & $Install -Project $proj -Skills angular -Target none -Force | Out-Null
        if (-not (Test-Path -LiteralPath (Join-Path $foreign 'ajeno.txt'))) { throw "Piso el adaptador ajeno" }
    }

    Test-Case "Multi-target: instala opencode + cline y -Doctor en verde" {
        $proj = Join-Path $temp 'p-multi'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        & $Install -Project $proj -Skills angular -Target 'opencode,cline' -Force | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Fallo la instalacion multi-target" }
        if (-not (Test-Path (Join-Path $proj 'opencode.json'))) { throw "Falta opencode.json" }
        if (-not (Test-Path (Join-Path $proj '.clinerules/agent-baseline.md'))) { throw "Falta el puntero de Cline" }
        $m = [System.IO.File]::ReadAllText((Join-Path $proj '.baseline.json')) | ConvertFrom-Json
        $tg = @(@($m.targets) | Where-Object { $_ })
        if ($tg -notcontains 'opencode' -or $tg -notcontains 'cline') { throw ("targets del manifiesto: {0}" -f ($tg -join ',')) }
        $r = Invoke-InstallChild -CliArgs @('-Project', $proj, '-Doctor')
        if ($r.ExitCode -ne 0) { throw ("-Doctor fallo: {0}" -f $r.Output) }
    }

    Test-Case "Multi-target: -Update a none retira ambos targets" {
        $proj = Join-Path $temp 'p-multi2'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        & $Install -Project $proj -Skills angular -Target 'opencode,cline' -Force | Out-Null
        & $Install -Project $proj -Update -Target none -Force | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Fallo -Update a none" }
        if (Test-Path (Join-Path $proj 'opencode.json')) { throw "Quedo opencode.json" }
        if (Test-Path (Join-Path $proj '.clinerules/agent-baseline.md')) { throw "Quedo el puntero de Cline" }
        $m2 = [System.IO.File]::ReadAllText((Join-Path $proj '.baseline.json')) | ConvertFrom-Json
        $tg2 = @(@($m2.targets) | Where-Object { $_ })
        if ($tg2 -notcontains 'none') { throw "El manifiesto no declara none" }
    }

    Test-Case "Global: instala, -Doctor en verde y -Uninstall lo quita" {
        $g = Join-Path $temp 'global1'
        & $Install -Global -GlobalPath $g -Skills angular -Force | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Fallo la instalacion global" }
        if (-not (Test-Path (Join-Path $g '.baseline.json'))) { throw "Falta el manifiesto global" }
        if (-not (Test-Path (Join-Path $g 'skills/angular/SKILL.md'))) { throw "Falta la skill global" }
        $r = Invoke-InstallChild -CliArgs @('-Global', '-GlobalPath', $g, '-Doctor')
        if ($r.ExitCode -ne 0) { throw ("-Global -Doctor fallo: {0}" -f $r.Output) }
        & $Install -Global -GlobalPath $g -Uninstall -Force | Out-Null
        if (Test-Path (Join-Path $g '.baseline.json')) { throw "Quedo el manifiesto global" }
        if (Test-Path (Join-Path $g 'skills')) { throw "Quedaron las skills globales" }
    }

    Test-Case "Global: un proyecto instala desde la copia global" {
        $g = Join-Path $temp 'global2'
        & $Install -Global -GlobalPath $g -Skills angular -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $g 'VERSION'), "9.9.9`n", $Utf8)
        $proj = Join-Path $temp 'p-global'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        & $Install -Project $proj -Mode global -GlobalPath $g -Skills angular -Force | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Fallo la instalacion global del proyecto" }
        $m = [System.IO.File]::ReadAllText((Join-Path $proj '.baseline.json')) | ConvertFrom-Json
        if ($m.mode -ne 'global') { throw ("mode={0}" -f $m.mode) }
        if (-not $m.PSObject.Properties['globalRoot']) { throw "Falta globalRoot" }
        if ($m.baselineVersion -ne '9.9.9') { throw ("pin={0}" -f $m.baselineVersion) }
        $ptr = [System.IO.File]::ReadAllText((Join-Path $proj 'AGENTS.md'))
        if ($ptr -notmatch '9\.9\.9') { throw "El puntero no declara la version fijada" }
        if (-not (Test-Path (Join-Path $proj '.baseline/skills/angular/SKILL.md'))) { throw "No copio la skill desde global" }
        $r = Invoke-InstallChild -CliArgs @('-Project', $proj, '-Doctor')
        if ($r.ExitCode -ne 0) { throw ("-Doctor fallo: {0}" -f $r.Output) }
    }

    Test-Case "Global: -Update del proyecto refresca el pin" {
        $g = Join-Path $temp 'global3'
        & $Install -Global -GlobalPath $g -Skills angular -Force | Out-Null
        $proj = Join-Path $temp 'p-global2'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        & $Install -Project $proj -Mode global -GlobalPath $g -Skills angular -Force | Out-Null
        $mPath = Join-Path $proj '.baseline.json'
        $m = [System.IO.File]::ReadAllText($mPath) | ConvertFrom-Json
        $m.baselineVersion = '0.0.1'
        [System.IO.File]::WriteAllText($mPath, ($m | ConvertTo-Json -Depth 6), $Utf8)
        & $Install -Project $proj -Update -GlobalPath $g -Force | Out-Null
        $m2 = [System.IO.File]::ReadAllText($mPath) | ConvertFrom-Json
        if ($m2.baselineVersion -eq '0.0.1') { throw "No se refresco el pin" }
    }

    Test-Case "Global: -Uninstall del proyecto conserva la copia global" {
        $g = Join-Path $temp 'global4'
        & $Install -Global -GlobalPath $g -Skills angular -Force | Out-Null
        $proj = Join-Path $temp 'p-global3'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        & $Install -Project $proj -Mode global -GlobalPath $g -Skills angular -Force | Out-Null
        & $Install -Project $proj -Uninstall -Force | Out-Null
        if (-not (Test-Path (Join-Path $g '.baseline.json'))) { throw "Se borro la global" }
        if (Test-Path (Join-Path $proj '.baseline')) { throw "Quedo el baseline del proyecto" }
    }

    Test-Case "Fleet: detecta atrasados y -Canary actualiza solo el elegido" {
        $g = Join-Path $temp 'fleet-global'
        & $Install -Global -GlobalPath $g -Skills angular -Force | Out-Null
        $ws = Join-Path $temp 'fleet-ws'
        $p1 = Join-Path $ws 'proj-a'
        $p2 = Join-Path $ws 'proj-b'
        New-Item -ItemType Directory -Force -Path $p1, $p2 | Out-Null
        & $Install -Project $p1 -Mode global -GlobalPath $g -Skills angular -Force | Out-Null
        & $Install -Project $p2 -Mode global -GlobalPath $g -Skills angular -Force | Out-Null
        foreach ($p in @($p1, $p2)) {
            $mp = Join-Path $p '.baseline.json'
            $j = [System.IO.File]::ReadAllText($mp) | ConvertFrom-Json
            $j.baselineVersion = '0.0.1'
            [System.IO.File]::WriteAllText($mp, ($j | ConvertTo-Json -Depth 6), $Utf8)
        }
        $fleet = Join-Path $Root 'tools\fleet.ps1'
        & $fleet -Root $ws -Update -Canary 'proj-a' | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Fallo fleet" }
        $a = [System.IO.File]::ReadAllText((Join-Path $p1 '.baseline.json')) | ConvertFrom-Json
        $b = [System.IO.File]::ReadAllText((Join-Path $p2 '.baseline.json')) | ConvertFrom-Json
        if ($a.baselineVersion -eq '0.0.1') { throw "No actualizo el canary" }
        if ($b.baselineVersion -ne '0.0.1') { throw "Actualizo fuera del canary" }
    }

    Test-Case "La instalacion de proyecto crea DEVELOPMENT.md desde plantilla" {
        $proj = Join-Path $temp 'p-memoria'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        & $Install -Project $proj -Skills angular -Target none -Force | Out-Null
        $dev = Join-Path $proj 'DEVELOPMENT.md'
        if (-not (Test-Path -LiteralPath $dev)) { throw "No se creo DEVELOPMENT.md" }
        $t = [System.IO.File]::ReadAllText($dev)
        if ($t -notmatch '## Mapa del proyecto') { throw "No tiene el formato esperado" }
    }

    Test-Case "La instalacion normaliza un DEVELOPMENT.md existente" {
        $proj = Join-Path $temp 'p-memoria2'
        New-Item -ItemType Directory -Force -Path $proj | Out-Null
        $dev = Join-Path $proj 'DEVELOPMENT.md'
        [System.IO.File]::WriteAllText($dev, "# Memoria`n`n## Estado`n`n- algo   `n`n`n`n", $Utf8)
        & $Install -Project $proj -Skills angular -Target none -Force | Out-Null
        $t = [System.IO.File]::ReadAllText($dev)
        if ($t -notmatch '## Mapa del proyecto') { throw "No agrego las secciones base" }
        if ($t.Contains("`n`n`n")) { throw "No colapso las lineas en blanco" }
        if (-not (@($t -split "`n") -contains '- algo')) { throw "No recorto espacios finales" }
        if ($t -notmatch '## Estado') { throw "Perdio el contenido propio" }
    }

    Test-Case "Las plantillas del catalogo son validas" {
        $tplDir = Join-Path $Root 'templates'
        $md = @(Get-ChildItem -LiteralPath $tplDir -Filter *.md -File)
        if ($md.Count -eq 0) { throw "No hay plantillas markdown" }
        foreach ($f in $md) {
            if ([string]::IsNullOrWhiteSpace([System.IO.File]::ReadAllText($f.FullName))) { throw ("Plantilla vacia: {0}" -f $f.Name) }
        }
        $cfg = [System.IO.File]::ReadAllText((Join-Path $tplDir 'targets/opencode.json')) | ConvertFrom-Json
        if (-not $cfg.PSObject.Properties['instructions'] -or -not $cfg.PSObject.Properties['skills']) { throw "opencode.json sin instructions/skills" }
    }

    Test-Case "Workspace: instala bloque, manifiesto y DEVELOPMENT.md" {
        $ws = Join-Path $temp 'ws1'
        New-Item -ItemType Directory -Force -Path $ws | Out-Null
        & $Install -Mode workspace -Workspace $ws -Force | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Fallo la instalacion de workspace" }
        $m = Join-Path $ws '.baseline.json'
        if (-not (Test-Path -LiteralPath $m)) { throw "No se creo el manifiesto" }
        $j = [System.IO.File]::ReadAllText($m) | ConvertFrom-Json
        if ($j.mode -ne 'workspace') { throw "El manifiesto no es de workspace" }
        if (-not (Test-Path -LiteralPath (Join-Path $ws 'DEVELOPMENT.md'))) { throw "No se creo DEVELOPMENT.md" }
        $t = [System.IO.File]::ReadAllText((Join-Path $ws 'AGENTS.md'))
        if ($t -notmatch 'agent-baseline:start') { throw "No se creo el bloque de ruteo" }
        if (Test-Path -LiteralPath (Join-Path $ws '.baseline')) { throw "El workspace copio skills" }
    }

    Test-Case "Workspace: fusiona AGENTS.md existente sin perder contenido" {
        $ws = Join-Path $temp 'ws2'
        New-Item -ItemType Directory -Force -Path $ws | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $ws 'AGENTS.md'), "# Mi workspace`n`nNota propia`n", $Utf8)
        & $Install -Workspace $ws -Force | Out-Null
        $t = [System.IO.File]::ReadAllText((Join-Path $ws 'AGENTS.md'))
        if ($t -notmatch 'Nota propia') { throw "Se perdio el contenido propio" }
        if ($t -notmatch 'agent-baseline:start') { throw "No se fusiono el bloque" }
    }

    Test-Case "Workspace: -Update refresca el bloque y conserva DEVELOPMENT.md" {
        $ws = Join-Path $temp 'ws3'
        New-Item -ItemType Directory -Force -Path $ws | Out-Null
        & $Install -Workspace $ws -Force | Out-Null
        $dev = Join-Path $ws 'DEVELOPMENT.md'
        Add-Content -LiteralPath $dev -Value 'memoria propia'
        $agents = Join-Path $ws 'AGENTS.md'
        $t = [System.IO.File]::ReadAllText($agents)
        [System.IO.File]::WriteAllText($agents, ($t -replace 'Regla de ruteo', 'Regla cambiada'), $Utf8)
        & $Install -Workspace $ws -Update -Force | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Fallo -Update" }
        $t2 = [System.IO.File]::ReadAllText($agents)
        if ($t2 -notmatch 'Regla de ruteo') { throw "No se refresco el bloque" }
        if ([System.IO.File]::ReadAllText($dev) -notmatch 'memoria propia') { throw "Piso la memoria" }
    }

    Test-Case "Workspace: -Doctor en verde tras instalar" {
        $ws = Join-Path $temp 'ws4'
        New-Item -ItemType Directory -Force -Path $ws | Out-Null
        & $Install -Workspace $ws -Force | Out-Null
        $r = Invoke-InstallChild -CliArgs @('-Workspace', $ws, '-Doctor')
        if ($r.ExitCode -ne 0) { throw ("-Doctor fallo: {0}" -f $r.Output) }
    }

    Test-Case "Workspace: -Uninstall quita el bloque y conserva DEVELOPMENT.md" {
        $ws = Join-Path $temp 'ws5'
        New-Item -ItemType Directory -Force -Path $ws | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $ws 'AGENTS.md'), "# Mi workspace`n`nNota propia`n", $Utf8)
        & $Install -Workspace $ws -Force | Out-Null
        & $Install -Workspace $ws -Uninstall -Force | Out-Null
        if (Test-Path -LiteralPath (Join-Path $ws '.baseline.json')) { throw "Quedo el manifiesto" }
        if (-not (Test-Path -LiteralPath (Join-Path $ws 'DEVELOPMENT.md'))) { throw "Borro la memoria" }
        $t = [System.IO.File]::ReadAllText((Join-Path $ws 'AGENTS.md'))
        if ($t -match 'agent-baseline') { throw "Quedo rastro del bloque" }
        if ($t -notmatch 'Nota propia') { throw "Se perdio contenido propio" }
    }

    Test-Case "Workspace: -Update actualiza los subproyectos" {
        $ws = Join-Path $temp 'ws7'
        New-Item -ItemType Directory -Force -Path $ws | Out-Null
        & $Install -Mode workspace -Workspace $ws -Force | Out-Null
        $child = Join-Path $ws 'sub'
        New-Item -ItemType Directory -Force -Path $child | Out-Null
        & $Install -Project $child -Skills angular -Target none -Force | Out-Null
        $cm = Join-Path $child '.baseline.json'
        $j = [System.IO.File]::ReadAllText($cm) | ConvertFrom-Json
        $j.baselineVersion = '0.0.1'
        [System.IO.File]::WriteAllText($cm, ($j | ConvertTo-Json -Depth 6), $Utf8)
        & $Install -Mode workspace -Workspace $ws -Update -Force | Out-Null
        $j2 = [System.IO.File]::ReadAllText($cm) | ConvertFrom-Json
        if ($j2.baselineVersion -eq '0.0.1') { throw "No actualizo el subproyecto" }
    }

    Test-Case "Workspace: -WhatIf no escribe nada" {
        $ws = Join-Path $temp 'ws6'
        New-Item -ItemType Directory -Force -Path $ws | Out-Null
        & $Install -Workspace $ws -WhatIf | Out-Null
        if (Test-Path -LiteralPath (Join-Path $ws '.baseline.json')) { throw "Escribio el manifiesto con -WhatIf" }
        if (Test-Path -LiteralPath (Join-Path $ws 'AGENTS.md')) { throw "Escribio AGENTS.md con -WhatIf" }
    }
} finally {
    try { Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue } catch {}
}

Write-Host ""
if ($failed -gt 0) {
    Write-Host ("FALLOS: {0}" -f $failed) -ForegroundColor Red
    exit 1
}
Write-Host "RESULTADO: OK" -ForegroundColor Green
exit 0
