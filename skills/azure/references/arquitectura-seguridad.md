# Azure — arquitectura, red e identidad

> Detalle de `azure`. Sin cifras volátiles: límites y precios se consultan en la fuente oficial.

## Organización mínima

- **Management group → suscripción → resource group** por entorno. Convención de nombres y tags (`project`, `env`, `owner`) desde el día 1.
- Un resource group por ciclo de vida, no por capricho: lo que se crea y se borra junto, vive junto.
- `Location` fija y cercana en dev; multi-región solo con RPO/RTO que lo justifiquen.

## Red

- VNet con CIDR planificado (`/16`), subredes por capa (`/24`): app, datos, endpoints, Bastion.
- **NSG** (stateful, allow-list) por subred o NIC; Application Security Groups para agrupar por rol. Azure Firewall solo si necesitas inspección centralizada (cuesta).
- App detrás de Application Gateway/Load Balancer; el NSG de la app acepta el del balanceador, no Internet.
- Datos con **private endpoint** y `public network access = disabled`; no abras 5432/3306/1433.
- Acceso administrativo con **Azure Bastion** o Just-In-Time de Defender; nunca 22/3389 desde `0.0.0.0/0`.
- Salida a Internet: NAT Gateway o firewall; los **service endpoints** evitan sacar tráfico a Storage/Key Vault por Internet.

## Identidad

- **Microsoft Entra ID** para identidad; **External ID** para clientes (B2C ya no se vende).
- Cargas de trabajo con **managed identity** (system o user assigned), no secretos en código.
- CI/CD: **workload identity federation** (OIDC) en vez de client secrets.
- **RBAC de mínimo privilegio en el scope más pequeño**: rol concreto sobre el recurso, no `Owner` sobre la suscripción.
- Administradores con **PIM** (elevación temporal) y **Conditional Access** con MFA.
- App registrations: sin secretos de larga vida; si hay que usar uno, rotarlo y guardarlo en Key Vault.

## Key Vault y secretos

- RBAC de Key Vault, **soft delete + purge protection** activados.
- App Service/Functions leen secretos por referencia de Key Vault con managed identity; no los pegan en `appsettings`.
- Rotación definida: secreto viejo válido hasta que el nuevo esté desplegado (rotación sin downtime).

## Storage

- **Public blob access deshabilitado** a nivel de cuenta y contenedor.
- Private endpoint + firewall de la cuenta; compartir datos con **SAS corto** o identidad (Entra), nunca claves de cuenta en el cliente.
- Cifrado con clave gestionada/CMK si lo exige compliance; versioning + lifecycle para no acumular coste.
- Static website solo para contenido público por diseño.

## Cómputo y datos

- App Service/Container Apps con managed identity, slots para staging y límites de escalado.
- VM: discos cifrados, patch management, backup, y JIT si hay puerto público.
- SQL/PostgreSQL/MySQL: autenticación de Entra cuando la versión lo permita, private endpoint, backup con PITR, zone redundancy para producción.
- Escala con métricas reales (autoscale por CPU/RPS), no réplicas gigantes “por si acaso”.

## Observabilidad, backup y DR

- Application Insights + Log Analytics con retención y muestreo pensados para el coste; alertas por error, latencia y presupuesto.
- **Azure Backup** con retención por recurso y **prueba de restauración** periódica.
- Define RPO/RTO antes de elegir zone redundancy (más barato) o pares de región (más caro).
- Azure Advisor (coste, seguridad, fiabilidad) revisado antes de escalar.

## Anti-patrones

| Anti-patrón | Problema | Solución |
|---|---|---|
| `Owner` para todos en la suscripción | Un error o compromiso lo puede todo | RBAC mínimo por scope + PIM |
| Client secrets eternos en CI | Rotura y fuga | Workload identity federation |
| NSG `Any` en 22/3389/5432 | Exposición total | Bastion/JIT, private endpoint |
| Storage público “para servir archivos” | Fuga de datos | Private endpoint + SAS corto o CDN |
| Key Vault sin purge protection | Borrado irreversible | Soft delete + purge protection |
| Sin backup o sin probar restore | Pérdida real | Azure Backup + restore de prueba |
| Recursos creados sin tags | Sin desglose de coste | Tags desde el día 1 |
| Una región y un disco único en producción | Caída total | Zone redundancy / 2 regiones según RTO |
