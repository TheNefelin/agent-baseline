# Estado del catálogo

## Qué es

Reglas de operación (`AGENTS.md`) y catálogo de skills: cuerpo corto + referencias bajo demanda.

**19 skills** y **55 casos** de eval.

## Mapa del proyecto

| Área / tema | Dónde mirar | Cuándo leerlo |
|---|---|---|
| Reglas de operación y permisos | `AGENTS.md` | antes de cualquier tarea |
| Catálogo de skills | `skills/` | al crear, editar o revisar una skill |
| Enrutamiento (descripciones y trampas) | `evals/triggers.json` | al cambiar una `description` |
| Verificación del catálogo | `tools/check.ps1` | antes de cerrar un cambio |
| Presupuesto de tokens | `tools/budget.ps1` | al agregar líneas o skills |
| Memoria sin rutas muertas | `tools/memory.ps1` | al editar este archivo |
| Plantillas de proyecto | `templates/` | al iniciar un proyecto nuevo |
| Contribuir al catálogo | `CONTRIBUTING.md` | al proponer una skill o tocar tools/ |

## Convenciones

- `name` del frontmatter = nombre de la carpeta.
- `description` = router (~220 caracteres): disparadores reales y "NO para" con las skills vecinas.
- El cuerpo no repite otra skill: la referencia.
- Referencias: prosa ≤40 líneas; con código, más largas.
- Bloque `> **Frescura:** verificado <fecha> · ámbito · fuente` si se afirman versiones.
- Nombres de un proyecto concreto solo en `references/ejemplo-referencia.md`.
- 2 espacios salvo .NET (C#): 4.

## Decisiones

Historial en `CHANGELOG.md` y `archive/DEVELOPMENT-2026-12-10-full.md`; aquí solo lo vigente.

| Fecha | Estado | Decisión |
|---|---|---|
| 2026-10-23 | Aceptado | Instalación por proyecto, nunca en la raíz del workspace; dos niveles con ruteo documentado, sin orquestador en runtime. |
| 2026-10-23 | Aceptado | Instalación local por defecto; el global versionado queda como opción posterior. |
| 2026-10-23 | Aceptado | `-Uninstall` borra solo lo agregado y conserva `DEVELOPMENT.md` y `README.md`. |
| 2026-10-23 | Aceptado | Copias espejo en la carpeta padre verificadas por hash (`sync.ps1`). |
| 2026-10-23 | Aceptado | El manifiesto hashea todo `.baseline/`; `-Skills` y `-Target` se validan antes de escribir. |
| 2026-10-23 | Aceptado | `-Update` deja `skills/` como espejo y retira el target anterior. |
| 2026-10-31 | Aceptado | Memoria: 4.500 blando / 6.000 duro; auditoría en la skill `memoria`; el título del mapa empieza por `Mapa`. |
| 2026-10-31 | Aceptado | Checkpoint en `.baseline/session.md`; `AGENTS.md` §11 define cuándo no reescribir la memoria. |
| 2026-11-01 | Aceptado | El puntero `AGENTS.md` declara las skills instaladas con su ruta. |
| 2026-11-08 | Aceptado | Punteros de Cline/Kilo en código; `templates/targets/` solo para `opencode.json`. |
| 2026-11-08 | Aceptado | 0.3.0: adaptadores materializados y enlazados; `-Doctor` separa salud de preparación; prohibiciones críticas inline. |
| 2026-11-08 | Aceptado | `-Doctor` sale 1 si falta puntero, target o skill; versión atrasada es aviso. |
| 2026-11-14 | Aceptado | 0.4.2: `angular` y `fastapi` revalidadas en producción; BFF con cookie `HttpOnly`; `commit()` en `get_db()`; UNIQUE = 409. |
| 2026-11-11 | Aceptado | Respaldos en carpeta única por operación, numerados si el destino existe; enlaces rotos se borran sin tocar su destino. |
| 2026-12-10 | Aceptado | 0.8.0 workspace: manifiesto propio, bloque fusionado en `AGENTS.md`, `DEVELOPMENT.md` nunca se pisa; `-Update`/`-Doctor`/`-Uninstall` en la raíz. |

## Instalador

| Comando | Qué hace |
|---|---|
| `-Project <ruta>` | Copia `.baseline/`, manifiesto, puntero `AGENTS.md` y `.gitignore`. |
| `-Target <cliente>` | Uno o varios por coma: `none` (defecto), `opencode`, `cline`, `kilo`. |
| `-Global` | Instala/actualiza/diagnostica/quita la copia global en `~/.agent-baseline` (o `-GlobalPath`). |
| `-Mode global` | Instala el proyecto desde la copia global; el manifiesto fija versión y `globalRoot`. |
| `-Workspace <ruta>` | Fusiona el bloque de ruteo en `AGENTS.md`, crea `DEVELOPMENT.md` si falta y escribe manifiesto de workspace; no copia skills. |
| `-Update` | Refresca el conjunto declarado; retira el target anterior. |
| `-Doctor` | Hashes, puntero, target, skills y adaptadores. |
| `-Uninstall` | Quita solo lo agregado; conserva memoria y `.gitignore`. |
| `-CheckUpdate` | Consulta el `VERSION` remoto (solo lectura); no instala. |
| `-WhatIf` | Imprime el plan sin escribir. |

Uninstall: deja `.baseline-backup/<sello>/` y nunca toca `.git`, `DEVELOPMENT.md` ni `README.md`.

## Adaptadores de descubrimiento

Fuente única `.baseline/skills/`; enlaces en `.agents/skills/` (y `.clinerules/skills/` con Cline), gitignored.

| Cliente | Descubre skills en | Reglas en |
|---|---|---|
| openCode | `.agents/skills/` y `.baseline/skills` | `AGENTS.md` y `opencode.json` |
| Codex, Cursor, Kilo | `.agents/skills/` | `AGENTS.md` |
| Cline | `.clinerules/skills/` | `.clinerules/agent-baseline.md` y `AGENTS.md` |
| DeepSeek Harness | sin verificar | `AGENTS.md` |

## Herramientas

```powershell
.\tools\verify.ps1
.\tools\check.ps1 -MaxBodyLines 300 -MaxDescription 400
.\tools\budget.ps1
.\tools\memory.ps1 -RequireMap
```

- `check.ps1`: frontmatter, referencias, solapamiento, evals, frescura, encoding e inventario.
- `budget.ps1`: tokens por skill y por description.
- `memory.ps1`: rutas del mapa que no existen.
- `sync.ps1`: deriva de las copias espejo.
- `test.ps1`: tests de integración del instalador (47 casos).
- `fleet.ps1`: estado y actualización por lotes de proyectos (`-Canary`, `-Window`, `-WhatIf`).
- `bump.ps1`: sube `VERSION` con cascada semver y prepara la entrada del `CHANGELOG.md`.

## Estado verificado

- `tools/verify.ps1` en verde: check, budget, memory, sync y 47/47 casos del instalador.
- **Sin verificar**: clientes reales (`opencode.json`, punteros, adaptadores), workspace multi-proyecto y Linux/macOS.

## Pendientes

1. Verificar en real: `opencode.json`/adaptadores por cliente, workspace multi-proyecto, global con `$HOME`, `-CheckUpdate` remoto y Linux/macOS.
