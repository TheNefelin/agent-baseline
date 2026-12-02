# DESIGN.md — fuente única de verdad de diseño

> Inspirado en `better-design` (github.com/Moddingflow/better-design, MIT).

## Propósito

Un archivo `DESIGN.md` en la raíz del proyecto (o `docs/DESIGN.md`) que contiene **todos** los valores de diseño. Nunca se inventan valores: se toman por nombre de token o rol.

## Ubicación

Buscar `DESIGN.md` en: raíz, `docs/`, `design/`, o ruta declarada en `AGENTS.md`. Leerlo completo.

## Contenido mínimo

```markdown
# DESIGN.md

## Dirección de arte
[concepto, sensación, audiencia, marca]

## Tipografía
- Display: [fuente] / pesos / escala
- Body: [fuente] / pesos / escala
- Escala de tamaños: [lista]

## Color
- Roles: primary, secondary, accent, background, surface, text, muted, error, success, warning
- Valores: [hex/oklch]
- Regla: nunca valores no listados

## Espaciado
- Base: 4px
- Escala: 4, 8, 12, 16, 24, 32, 48, 64
- No valores arbitrarios

## Radii / Bordes
[valores]

## Sombras / Profundidad
[valores]

## Motion
- Duraciones: [tokens]
- Easing: [tokens]
- Regla: prefers-reduced-motion respetado

## Componentes
[tamaños, estados, densidad]

## Iconos
[sistema, peso, tamaños]
```

## Regla

Todo valor en código nuevo/cambiado debe venir de DESIGN.md por nombre de token o rol. No "ojear", no redondear, no introducir near-duplicates. Si no existe DESIGN.md, usar tokens del código como sistema, o generar uno.