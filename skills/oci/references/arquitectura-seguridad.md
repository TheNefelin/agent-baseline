# OCI — arquitectura, red e identidad

> Detalle de `oci`. Sin cifras volátiles: límites y precios se consultan en la fuente oficial.

## Organización de la tenancy

- **Compartimentos** por entorno/proyecto (`dev`, `prod`, `shared`), no todo en el root. El root es para facturación y administración.
- Nombres y **tags** (`project`, `env`, `owner`) desde el día 1; los tags también alimentan el desglose de costes.
- **Quotas** por compartimento para poner techo a familias de recursos y evitar sorpresas.

## Identidad

- Grupos por función y políticas sobre compartimentos concretos:
  `Allow group admins to manage all-resources in compartment prod where request.region = 'sa-santiago-1'`.
- Cargas de trabajo con **instance principals** o **resource principals**, no claves de usuario en la VM.
- **Dynamic groups** para agrupar instancias por compartment/tag y darles permisos sin credenciales.
- Administradores con MFA; usuarios de servicio solo si no hay alternativa, con claves rotadas y permitidas por política.
- Revisa políticas como código (Terraform) y evita `manage all-resources in tenancy`.

## Red (VCN)

- VCN con CIDR planificado; subredes regionales pública (Bastion/LB) y privada (app, BD).
- Gateway por tipo: **Internet Gateway** para público, **NAT Gateway** para salida privada, **Service Gateway** para Object Storage y servicios OCI sin salir a Internet.
- **NSG** por recurso (recomendado) además de las Security Lists de subred; abre solo puerto y origen necesarios.
- **OCI Bastion** (gratis) para SSH sin IP pública; si expones 22, restringe a una IP y usa llave.
- El firewall del SO es segunda capa: los puertos de contenedores Docker se abren en la Security List/NSG, no en `iptables` (ver `consola.md`).

## Cómputo y almacenamiento

- Instancias Always Free en la **home region**; verifica capacidad de la región antes de planificar.
- **Block Volume**: cifrado por defecto; backups programados y copia a otra región si el RPO lo pide. Los backups Always Free son finitos (ver `always-free.md`).
- Object Storage: buckets privados, **Pre-Authenticated Requests** de TTL corto para compartir, lifecycle a Archive, versioning si aplica.
- Vault para claves y secretos: rotación definida y permisos por política, no secretos en el compose.

## Base de datos

- En subred privada, sin puerto público. Conexión desde la app por la red interna.
- Backups con retención y **prueba de restauración**; wallet/credenciales rotadas.
- Autonomous Database: el Always Free tiene su propio ciclo de vida; no confíes en que el dato está a salvo sin backup propio.

## Observabilidad, backup y DR

- Monitoring con alarmas de CPU, disco, red y coste; Logging centralizado; Notifications a un canal real.
- Backups fuera de la VM (Object Storage) y **restore probado**: un backup que no se restauró no es un backup.
- Define RPO/RTO: backup cross-region y AD/fault domain solo cuando el negocio lo justifique.

## Anti-patrones

| Anti-patrón | Problema | Solución |
|---|---|---|
| `manage all-resources in tenancy` | Un compromiso lo puede todo | Políticas por compartimento y grupo |
| Claves de usuario API dentro de la VM | Fuga y rotación imposible | Instance/resource principal |
| Security List abierta a `0.0.0.0/0` en 22/22-3306 | Exposición total | Bastion, NSG, IP concreta |
| BD con puerto publicado en el compose | Fuga de datos | Red interna de Docker, sin `ports:` |
| Bucket público “para compartir” | Fuga de datos | PAR de TTL corto o proxy |
| Backups en la misma VM | Se pierden con ella | Object Storage + copia fuera |
| Recursos fuera de la home region | Cargo inesperado | Desplegar en la home region |
| Sin budget ni quotas | Sorpresa de factura | Budget con alertas + quotas |
