# AWS Amplify (2026) - hosting + backend gestionado

> Verificado **2026-12-09**. Amplify se relanzó el **2026-11-30** (re:Invent) con planes Basic/Pro/Pro Plus. Fuentes: `aws.amazon.com/amplify/pricing/`, What's New 2026-11-30 y 2026-12-07. Los límites cambian: contrastar antes de desplegar.

## Qué es y qué no es

- Hosting de apps web (SSR incluido: Next.js, SvelteKit, Astro, Nuxt y otros) más backend gestionado: **PostgreSQL**, autenticación (Better Auth) y Data API autogenerada.
- **NO es una plataforma de contenedores**: no corre imágenes Docker ni `docker-compose`. Para contenedores: `docker`/`kubernetes` o compute AWS (ECS/Fargate, App Runner, EC2).
- No reemplaza una VM IaaS (como Oracle Always Free) si necesitas máquina para Docker/Compose o un backend propio .NET.

## Planes (verificado 2026-12)

| Plan | Precio | Apps / backends | Incluido |
|---|---|---|---|
| **Basic** | **USD 0 permanente** | 25 apps, 2 backends, 10 branches | 5 vCPU-h + 400 GB-h hosting; 1 GB BD y 100 BCU-h por backend; 100 GB transferencia; 1M requests |
| Pro | USD 20/mes | 50 apps, 10 backends | 100 vCPU-h, 1 TB transferencia, 10 GB BD |
| Pro Plus | USD 45/mes | 100 apps, 20 backends | 150 vCPU-h, 50 TB, 20 GB BD |

- Basic **nunca factura**: al agotar un límite, ese recurso se pausa hasta el mes siguiente.
- Un plan cubre todo el equipo (sin cobro por asiento); overages desactivados por defecto en Pro.
- 9 regiones: us-east-1/2, us-west-2, eu-west-1/2, eu-north-1, ap-south-1, ap-southeast-2, ap-northeast-1. **Sin Sudamérica**: para Chile, `us-east-1`/`us-west-2`.

## Registro y tarjeta

- Amplify Basic permite registrarse con cuenta social (GitHub, Google, Apple, Amazon) **sin tarjeta**.
- Una cuenta AWS general sí puede pedir método de pago para verificar identidad (FAQ AWS). No confundir "Amplify sin tarjeta" con "AWS sin tarjeta".

## Para stack .NET + Angular

- **Angular**: hosting del frontend estático/SPA sin problema (Amplify lo autodetecta como framework). **SSR de Angular no tiene adaptador oficial**: Amplify documenta adaptadores SSR solo para Next.js, Nuxt, Astro y SvelteKit, y admite "cualquier framework SSR con adaptador propio". `@angular/ssr` es un servidor Express/Node: desplegarlo exige adaptador personalizado (avanzado), **no está garantizado**. Verificar en `docs.aws.amazon.com/amplify/latest/userguide/ssr-supported-features.html`.
- **.NET WebApi: NO corre en Amplify.** Mantenerlo en la VM Oracle (Docker) u otro compute AWS.
- **PostgreSQL de Amplify** está pensado para el backend de Amplify. Conectar un .NET remoto a esa BD **no está verificado ni recomendado** sin revisar red, credenciales y egress. Alternativa: PostgreSQL propio en la VM Oracle.
- Diferencia con Oracle Always Free: Oracle da VM IaaS (2 OCPU/12 GB ARM, 200 GB block) para Docker; Amplify da PaaS gestionado **sin contenedores**.

## Gotchas

- Los créditos Free Tier y el plan Free (6 meses) siguen existiendo **aparte** del Basic permanente.
- Data transfer y requests no se facturan como overage; el resto sí si se activan overages en Pro.
- Recursos olvidados y regiones múltiples siguen la regla de `costos.md`.
