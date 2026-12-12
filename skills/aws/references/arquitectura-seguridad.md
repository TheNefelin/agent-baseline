# AWS — arquitectura, red e identidad

> Detalle de `aws`. Sin cifras volátiles: lo que cambia con el tiempo (límites, precios) se consulta en la fuente oficial.

## VPC mínima

- Planifica el CIDR antes de crear: `/16` por VPC, `/24` por subred. Cambiarlo después obliga a recrear.
- Mínimo **2 AZ** para producción: una subred pública (ALB) y una privada por AZ (app y datos).
- Tabla de ruteo por subred:
  - pública → Internet Gateway; privada → NAT Gateway **o** VPC endpoints.
  - **Gateway endpoints** (S3, DynamoDB) son gratis; **interface endpoints** cobran por hora y GB. En dev, salir por IGW suele alcanzar.
- **Security Group** (stateful, allow-list) para el recurso; **NACL** (stateless) solo como guarda gruesa de subred. Abre únicamente el puerto y el origen necesarios.
  - App detrás de ALB: el SG de la app acepta el SG del ALB, no `0.0.0.0/0`.
  - BD: solo el SG de la app; nunca pública.
- Bases de datos en subred privada con `publicly accessible = false`. Si necesitas administrarla, SSM Session Manager o bastion host, no abrir el puerto.

## IAM

- **Root**: sin uso diario, con MFA y sin access keys. Todo trabajo va con rol.
- **Roles, no usuarios con claves largas**: workloads con instance profile / task role; CI con **OIDC** (sin `AWS_ACCESS_KEY_ID`).
- **Least privilege de verdad**: ARN concreto y condición, no `*`.

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": ["s3:GetObject", "s3:PutObject"],
      "Resource": "arn:aws:s3:::mi-bucket/uploads/*"
    },
    {
      "Effect": "Allow",
      "Action": ["dynamodb:GetItem", "dynamodb:PutItem"],
      "Resource": "arn:aws:dynamodb:us-east-1:123456789012:table/Orders"
    }
  ]
}
```

- **Trust policy acotada**: quien asume el rol se restringe por servicio, cuenta y condición.

```json
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Principal": { "Federated": "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com" },
    "Action": "sts:AssumeRoleWithWebIdentity",
    "Condition": {
      "StringEquals": { "token.actions.githubusercontent.com:aud": "sts.amazonaws.com" },
      "StringLike": { "token.actions.githubusercontent.com:sub": "repo:org/repo:ref:refs/heads/main" }
    }
  }]
}
```

- Para delegar creación de roles, usa **permission boundary**: el rol creado nunca puede exceder el techo.
- Condiciones útiles: `aws:SourceAccount` (evita el confused deputy), `aws:PrincipalOrgID`, `aws:MultiFactorAuthPresent`.
- Revisa con **IAM Access Analyzer** y elimina permisos sin uso antes de ampliar.

## S3

- **Block Public Access** (los 4 flags) en la cuenta y en cada bucket, salvo un bucket público explícito y documentado.
- **Deny por defecto** de HTTP sin TLS y de cifrado no conforme:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    { "Sid": "DenyInsecureTransport", "Effect": "Deny", "Principal": "*", "Action": "s3:*",
      "Resource": ["arn:aws:s3:::mi-bucket", "arn:aws:s3:::mi-bucket/*"],
      "Condition": { "Bool": { "aws:SecureTransport": "false" } } }
  ]
}
```

- Cifrado en reposo: SSE-S3 por defecto; SSE-KMS si necesitas auditoría o claves propias.
- **Versioning** + **Lifecycle** (transición a clases frías, expiración de no-versiones) evitan pagar basura acumulada.
- Datos privados → URLs prefirmadas de TTL corto o proxy; nunca objetos públicos "temporales".
- Un bucket compartido entre equipos: **Access Points** con política propia, no una única política gigante.

## EC2 y cómputo

- **IMDSv2 obligatorio** (`HttpTokens: required`) y hop limit 1: corta el SSRF que roba credenciales.
- SSH solo por SSM Session Manager o, si es imprescindible, puerto 22 restringido a una IP; nunca `0.0.0.0/0`.
- Volúmenes **EBS cifrados por defecto** (cuenta), snapshots con retención y AMI versionada.
- Graviton (`arm64`) suele dar mejor precio/rendimiento; verifica compatibilidad de la imagen.
- Producción con Auto Scaling Group detrás de ALB y health checks reales, no una instancia única.

## Lambda y serverless

- Una función, una responsabilidad; el código compartido va en capas o paquete, no en una función gigante.
- Config por variables de entorno; **secretos en Secrets Manager/SSM**, nunca en la variable.
- **Idempotencia** por clave del evento (retries de Lambda pueden duplicar), y destino de fallos (DLQ o `on-failure`).
- **Reserved concurrency** en lo crítico para no tumbar la BD o un downstream.
- Ajusta memoria y timeout con datos (el coste es GB-s); no dejes 15 minutos por defecto.
- Function URL + CloudFront/OIDC para casos simples; API Gateway cuando necesites throttling, claves o transformación.

## Observabilidad, backup y DR

- CloudWatch: métricas, logs estructurados con `request_id`, alarmas por error/latencia/coste; X-Ray u OpenTelemetry para trazas.
- **AWS Backup** con retención por recurso y **prueba de restauración** periódica: un backup sin restore probado no es un backup.
- Define **RPO/RTO** antes de elegir Multi-AZ (más caro) o Multi-Region (mucho más).
- Well-Architected: excelencia operativa, seguridad, fiabilidad, eficiencia, coste y sostenibilidad; revisa hallazgos antes de escalar.

## Anti-patrones

| Anti-patrón | Problema | Solución |
|---|---|---|
| SG con `0.0.0.0/0` en 22/3389/5432 | Exposición total | SSM o IP concreta; app por SG del ALB |
| Política IAM con `Action: "*"` / `Resource: "*"` | Un compromiso lo puede todo | ARN concreto + condiciones |
| Access keys en CI o en el repo | Rotación imposible, fuga grave | Rol + OIDC |
| Bucket público "para servir archivos" | Fuga de datos | CloudFront + OAC o prefirmadas |
| EBS sin cifrar / snapshots eternos | Datos expuestos y coste acumulado | Cifrado por defecto + lifecycle |
| Sin backup o sin probar restore | Pérdida real ante un incidente | AWS Backup + prueba de restauración |
| NAT Gateway 24/7 en dev | Coste fijo alto | IGW o gateway endpoints |
| Una sola AZ en producción | Caída con la AZ | 2+ AZ y ALB |
| URL prefirmada de horas | Enlace filtrable | TTL corto y mínimo permiso |
