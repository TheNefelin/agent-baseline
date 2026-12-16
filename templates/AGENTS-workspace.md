# AGENTS.md — workspace multi-proyecto

> Esta carpeta **no es un proyecto**: es un workspace con varios proyectos independientes, cada uno con su repositorio y su stack. Aquí no se instalan dependencias, no se compila y no se corre nada.

## Regla de ruteo

Antes de tocar código, identifica a qué proyecto pertenece la tarea y lee, en este orden:

1. `<proyecto>/AGENTS.md` — reglas de ese proyecto: alcance, permisos, comandos.
2. `<proyecto>/DEVELOPMENT.md` — su mapa: área → dónde mirar → cuándo.
3. Las skills instaladas en `.baseline/skills/<nombre>/SKILL.md`, si la tarea toca ese stack.

**El stack del subproyecto manda.** Este archivo solo aporta lo transversal; si hay conflicto, gana el del proyecto.

## Proyectos

La lista de proyectos (ruta, stack, qué hace, puerto, dependencias) vive en `DEVELOPMENT.md` → «Mapa de proyectos». Léela antes de rutear y actualízala al agregar uno; no se duplica aquí para que el bloque gestionado no pise tus datos.

## Reglas transversales

- Los comandos (`install`, `build`, `test`) se ejecutan **dentro** de cada proyecto, nunca en la raíz.
- Un cambio que cruza proyectos (contrato de API, tipos compartidos) se hace en los dos y se anota en el `DEVELOPMENT.md` de la raíz.
- No toques el `.git` de un subproyecto desde otro.
- Si el pedido no dice a qué proyecto pertenece y hay más de uno posible, pregunta antes de asumir.
- Los pendientes y decisiones de composición viven en el `DEVELOPMENT.md` de la raíz; los de cada proyecto, en el suyo.

> Actualizar: clona `https://github.com/TheNefelin/agent-baseline` en una carpeta temporal y corre `powershell -ExecutionPolicy Bypass -File tools/install.ps1 -Mode workspace -Workspace . -Update`; verifica con `-Doctor` y borra el clon.

> Bloque gestionado por agent-baseline: se reemplaza con `-Update`. Tu contenido va fuera de los marcadores.
