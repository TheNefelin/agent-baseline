# Contribuir a agent-baseline

> Reglas de operación y catálogo de skills. Los cambios se verifican con `tools/verify.ps1`; sin eso en verde no hay merge.

## Requisitos

- PowerShell 5.1 (Windows) o PowerShell 7+ (Windows/Linux/macOS).
- Git. Sin dependencias externas: el catálogo es texto y PowerShell puro.
- Si la política de ejecución bloquea scripts:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\verify.ps1
```

## Estructura

| Ruta | Qué contiene |
|---|---|
| `skills/<nombre>/SKILL.md` | Cuerpo corto: cuándo usar, cuándo no, criterios, checklist |
| `skills/<nombre>/references/` | Detalle bajo demanda, citado desde el cuerpo |
| `evals/triggers.json` | Casos de enrutamiento (positivo, negativo, ambiguo, frontera) |
| `tools/` | Instalador y verificación del catálogo |
| `templates/` | Plantillas para proyectos y workspaces |
| `DEVELOPMENT.md` | Inventario y decisiones vigentes del catálogo |

## Criterios para una skill

- **Un problema, un dominio.** Si dos skills compiten por el mismo pedido, resuélvelo con negativos explícitos en la `description`, no acortando el vocabulario.
- **`name` = nombre de la carpeta.** Sin excepciones.
- **`description` = router** (≤300 caracteres): disparadores reales que escribiría el usuario y un bloque `NO para ...` con las skills vecinas en backticks. Es lo único que se lee antes de cargar la skill y se paga en cada request.
- **Cuerpo ≤300 líneas.** El detalle va en `references/`; cada referencia debe estar citada desde el cuerpo.
- **Referencias**: prosa ≤40 líneas; con código pueden ser más largas.
- **Genérico por defecto.** Los nombres de un proyecto concreto solo van en `references/ejemplo-referencia.md`.
- **Vigencia**: si afirmas versiones, APIs o límites, agrega `> **Frescura:** verificado YYYY-MM-DD · ámbito · fuente` y revalida contra documentación oficial. Corrige solo lo verificado.
- **Idioma**: español neutro con "tú" o impersonal. Términos técnicos en inglés cuando sean el estándar.
- **Indentación**: 2 espacios; 4 solo en C# (.NET).

## Agregar una skill

1. Crea `skills/<nombre>/SKILL.md` con frontmatter (`name`, `description`).
2. Escribe el cuerpo: cuándo usar, cuándo no, criterios, anti-patrones y checklist.
3. Mueve el detalle a `references/` y cítalo con su ruta relativa.
4. Agrega al menos un caso positivo y uno negativo en `evals/triggers.json`.
5. Actualiza el inventario en `DEVELOPMENT.md` (**N skills**, **N casos**).
6. Corre `.\tools\verify.ps1` y déjalo en verde.

## Tocar el instalador

- Cambia `tools/install.ps1` y agrega el caso correspondiente en `tools/test.ps1`.
- Los `.ps1` van en ASCII puro; los `.md` en UTF-8 sin BOM y LF.
- Respalda antes de borrar: `-Uninstall` quita solo lo agregado y conserva la memoria (`DEVELOPMENT.md`, `README.md`).

## Verificación

```powershell
.\tools\verify.ps1
```

Corre, en orden: `check.ps1` (estructura, referencias, solapamiento, evals, frescura, encoding, inventario), `budget.ps1`, `memory.ps1`, `sync.ps1` y `test.ps1` (integración del instalador).

## Commits

Conventional Commits (`feat(workspace): ...`, `fix(skills): ...`, `docs(memoria): ...`). Un mensaje por cambio, con bullets en el cuerpo y los números reales de la corrida al final (`suite N/N tests`). Nunca inventes resultados.

## Versiones

Semver con cascada: el último número es el contador de cambios.

- `-Patch` (0.8.0 → 0.8.1): corrección sin capacidad nueva.
- `-Minor` (0.8.10 → 0.9.0): capacidad o skill nueva/ampliada.
- `-Major` (0.9.25 → 1.0.0): cambia cómo trabaja el agente.

Al subir un número superior, los inferiores se resetean. Cada cambio de contenido sube `VERSION` antes del commit:

```powershell
.\tools\bump.ps1 -Patch -WhatIf
.\tools\bump.ps1 -Patch
```

`bump.ps1` valida que la versión actual tenga entrada en `CHANGELOG.md`, actualiza `VERSION` y crea el esqueleto de la nueva entrada.
