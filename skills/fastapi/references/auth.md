## 8. Auth transversal (OAuth + JWT + Refresh Rotation)

Siempre presente en cualquier API: se reutiliza en todos los proyectos. Componentes:

### 8.0 Hashing de contraseñas — usar `pwdlib`, NO `passlib`

> **⚠️ `passlib` está sin mantenimiento (último release 2020) y está ROTO con `bcrypt` ≥ 4.1** (intenta leer `bcrypt.__about__`, eliminado en bcrypt 4.1+, y falla con `ValueError`/`MissingBackendError` incluso con contraseñas cortas). El reemplazo oficial y mantenido —y el que usa la documentación actual de FastAPI— es **`pwdlib`**.

```python
# src/core/security.py
from pwdlib import PasswordHash
from pwdlib.hashers.bcrypt import BcryptHasher

# bcrypt explícito; para argon2id: PasswordHash.recommended() + pwdlib[argon2]
pwd_context = PasswordHash((BcryptHasher(),))

def get_password_hash(password: str) -> str:
    return pwd_context.hash(password)

def verify_password(plain_password: str, hashed_password: str) -> bool:
    return pwd_context.verify(plain_password, hashed_password)
```

- **Dependencia:** `pwdlib[bcrypt]` + `bcrypt` (o `pwdlib[argon2]` si se prefiere argon2id).
- `pwdlib` soporta **rotación de algoritmo** (`verify_and_update`): útil para migrar hashes viejos sin forzar re-login.
- Cambiar de `passlib` a `pwdlib` **invalida los hashes viejos**; solo migrar con lógica de rehash o si aún no hay usuarios con password.

### 8.0.1 Roles: el enum es el CONTRATO, la BD es el catálogo

Un error común es tener roles en la BD que el código no "conoce" (o al revés): si alguien cambia `'admin'` → `'Admins'` en `user_roles`, el `require_admin` del código deja de pasar y **todos los admins quedan fuera en silencio**.

Dos mitigaciones (usar según criticidad):
1. **Enum en código como contrato** (`core/roles.py`): `class UserRole(str, Enum): ADMIN = "admin"; USER = "user"`. El código nunca usa strings mágicos (`"admin"`), y el seed del DDL usa **los mismos valores**.
2. **Validación al arranque (recomendada)**: comprobar que los roles del enum existan en `user_roles`; si no, **abortar el arranque** (`lifespan`) en vez de fallar silenciosamente. Convierte un fallo silencioso (usuario no entra, nadie sabe por qué) en uno ruidoso y claro.

> **Cuándo migrar a permisos (patrón escalable):** si los roles deben crearse **sin deploy** (dinámicos), separar **roles (datos, tabla)** de **permisos (código, enum)** con una tabla `role_permissions`: el código pregunta `user.can("users.delete")`, nunca `role == "admin"`. Es más complejo; solo vale si de verdad hay roles dinámicos, no para un `admin`/`user` fijo.

### 8.1 `src/core/security.py` — JWT identifica, el rol se lee de la BD

**Punto clave**: el rol embebido en el token es una *pista*, no una autoridad. En cada request protegido se lee el rol real del usuario desde la BD (`users_service.get_role_name_by_id`): un cambio de rol, una baja de usuario o un refresh de permisos se refleja al instante, sin esperar que expire el token (2h).

```python
from datetime import datetime, timedelta, timezone
from typing import Callable, Optional
from uuid import UUID

from fastapi import Depends
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from jose import jwt, JWTError
from sqlalchemy.ext.asyncio import AsyncSession

from src.api.users import service as users_service
from src.core.config import settings
from src.core.database import get_db
from src.core.exceptions import ForbiddenError, UnauthorizedError

SECRET_KEY = settings.SECRET_KEY
ALGORITHM = "HS256"
ACCESS_TOKEN_EXPIRE_MINUTES = 60 * 2
bearer_scheme = HTTPBearer(auto_error=False)


def create_access_token(user_id: UUID, role: str = '') -> str:
  now = datetime.now(tz=timezone.utc)
  payload = {
    "sub": str(user_id),
    "role": role,
    "exp": now + timedelta(minutes=ACCESS_TOKEN_EXPIRE_MINUTES),
    "iat": now,
  }
  return jwt.encode(payload, SECRET_KEY, algorithm=ALGORITHM)


def verify_token(token: str) -> dict:
  try:
    return jwt.decode(token, SECRET_KEY, algorithms=[ALGORITHM])
  except JWTError:
    raise UnauthorizedError()


def get_current_user(required_roles: Optional[list[str]] = None):
  async def _get_user(
    credentials: HTTPAuthorizationCredentials | None = Depends(bearer_scheme),
    db: AsyncSession = Depends(get_db),
  ):
    if credentials is None:
      raise UnauthorizedError()

    payload = verify_token(credentials.credentials)

    try:
      user_id = UUID(payload["sub"])
    except (ValueError, KeyError, TypeError):
      raise UnauthorizedError()

    # El rol REAL se lee de la BD, no se confía en el rol del token.
    role = await users_service.get_role_name_by_id(db, user_id)
    if role is None:
      raise UnauthorizedError(message="User no longer exists")

    if required_roles is not None and role not in required_roles:
      raise ForbiddenError()

    payload["role"] = role
    return payload
  return _get_user
```

### 8.2 `src/core/security.py` — Auth + API Key (BFF → API)

**`verify_api_key`** vive en `security.py` (es seguridad, no una "dependency transversal"):

```python
# src/core/security.py
import logging
import secrets

from fastapi import Header

from src.core.config import settings
from src.core.exceptions import InvalidApiKeyError

logger = logging.getLogger("auth-unificado")

async def verify_api_key(x_api_key: str | None = Header(None, alias="X-API-Key")) -> bool:
    if not x_api_key or not secrets.compare_digest(x_api_key, settings.API_KEY):
        logger.warning("API Key inválida recibida")
        raise InvalidApiKeyError()
    return True
```

Se aplica a **nivel de router** para que ninguna ruta nueva quede sin proteger:

```python
# routes.py
from src.core.security import verify_api_key

router = APIRouter(
    prefix="/auth",
    tags=["auth"],
    dependencies=[Depends(verify_api_key)],  # toda la API exige la Key
)
```

`dependencies.py` queda como fachada **opcional** para que los imports existentes sigan funcionando. Si tu proyecto no la tiene, las dependencias viven en `security.py` (ambas son válidas):

```python
# src/core/dependencies.py (opcional)
from src.core.security import get_current_user, verify_api_key

require_admin = get_current_user(required_roles=["admin"])
require_user = get_current_user()
```

- **Comparación en tiempo constante**: `if not x_api_key or not secrets.compare_digest(x_api_key, settings.API_KEY): raise InvalidApiKeyError()` (evita timing attacks y convierte la ausencia de cabecera en 401, no en 500).
- **Cabecera opcional en la firma**: `x_api_key: str | None = Header(None, alias="X-API-Key")`; el guardia anterior decide el fallo (401 `invalid-api-key`), no la validación de FastAPI (422, que además expone el nombre del header en el schema público).
- **`API_KEY` es requerida**: la variable no puede tener default (Pydantic: `API_KEY: str` sin default; implementación propia: un `_required("API_KEY")` que falle al arrancar). Un default vacío permitiría que una clave vacía pasara.
- **Gotcha de config**: la capa de configuración puede ser `pydantic-settings` o una clase propia con `python-dotenv` + `_required()`. Ambas son válidas; lo importante es que las variables requeridas **fallen al arrancar** si faltan (nunca valores hardcodeados ni secretos ficticios). El proyecto decide cuál usar.
- **Rutas públicas por diseño**: `/health`, `/docs`, `/openapi.json` quedan fuera del router de auth. Si la API se consume **solo desde un BFF** (el navegador nunca habla con la API), login/register/refresh pueden exigir la API Key como el resto: es la opción más simple y deja una sola superficie protegida. Usa un sub-router separado solo cuando existan clientes sin API Key (apps móviles, integraciones de terceros).
- **Logging de seguridad**: `logger.warning("API Key inválida recibida")` en cada intento fallido.

### 8.2.1 Logging de eventos de seguridad

Loguear los eventos críticos para detectar ataques:

```python
# service.py
logger.warning("Login fallido: usuario no encontrado o inactivo — email=%s", credentials.email)
logger.warning("Login fallido: contraseña incorrecta — email=%s", credentials.email)
logger.warning("Google login fallido: token inválido")
logger.warning("Reuso de refresh token detectado — user_id=%s, sesiones revocadas", session.user_id)
logger.warning("Reuso concurrente de refresh token — user_id=%s", session.user_id)
```

- Usar `logger = logging.getLogger("auth-unificado")` (o el nombre del proyecto).
- `LOG_LEVEL` configurable por `.env` (default `INFO`).
- No silenciar en producción (a diferencia del frontend, que puede silenciar en dev).

### 8.3 Flujo de login (Google OAuth) en `src/api/auth/`

El `users.service.get_or_create_user` recibe identidad primaria (`google_sub`) y email. `verify_google_token` valida contra Google **aud == GOOGLE_CLIENT_ID** (sin ese check, cualquier token de otra app de Google da acceso).

```python
# routes.py — router con dependencies=[Depends(verify_api_key)]
@router.post("/google", response_model=schemas.AuthGoogleResponse, status_code=HTTP_200_OK)
@limiter.limit("10/minute")  # siempre rate-limit el login
async def auth_google(request: Request, auth_data: schemas.AuthGoogleRequest, db: AsyncSession = Depends(database.get_db)):
  return await service.auth_service(db, auth_data.googleToken)
```

```python
# google_service.py — cliente OAuth (httpx async, sin SDK del proveedor)
async def verify_google_token(access_token: str) -> schemas.GoogleUserInfo:
  async with httpx.AsyncClient(timeout=10) as client:
    response = await client.get(
      GOOGLE_TOKEN_INFO_URL,
      params={"access_token": access_token},
    )
  if response.status_code != 200:
    raise UnauthorizedError(message="Invalid Google token")

  token_info = response.json()
  if settings.GOOGLE_CLIENT_ID and token_info.get("aud") != settings.GOOGLE_CLIENT_ID:
    raise UnauthorizedError(message="Invalid Google token")

  email_verified = token_info.get("email_verified")
  if email_verified not in (True, "true"):
    raise UnauthorizedError(message="Email not verified")
  # /tokeninfo con un access token no garantiza name/picture: si faltan, se
  # consulta /userinfo (misma validez: el token ya fue validado por aud).
  return schemas.GoogleUserInfo(google_id=token_info["sub"], email=token_info["email"], ...)
```

**Dos credenciales, dos parámetros**: si el proveedor acepta un `id_token` (JWT) y un `access_token` (opaco), detéctalos por formato (un JWT tiene 2 puntos) y usa un parámetro distinto en cada caso. Valida `iss` **solo en el JWT**: el endpoint `tokeninfo` no devuelve `iss` para un access token opaco y rechazarías logins válidos.

**Separa la llamada que DECIDE el acceso de la que solo ENRIQUECE el perfil**: la validación del token falla duro (401); el `userinfo` es degradación suave — si falla, devuelve `None` y el login sigue con los valores por defecto. Esa segunda llamada nunca debe hacer fallar el login.

**Identidad federada en tabla puente**: `user_identities (provider_id, provider_user_id, user_id, is_primary)` en vez de una columna `google_sub` en `users`. Permite N proveedores por usuario (local + google + github), deja la FK del proveedor en datos y no en config, y hace trivial el unlink futuro. La identidad primaria es `(provider_id, provider_user_id)`, única en BD.

**Nunca enlazar automáticamente una cuenta federada con una local por coincidencia de email**: si el email ya existe, responde 409 y exige un flujo explícito de vinculación (`/auth/connect`) con reautenticación. Un merge por email es un *account takeover*: el atacante registra el email de la víctima con Google y lo reclama.

**Guard de seeds**: si falta un catálogo (rol, estado, proveedor), lanza `RuntimeError` con el nombre de la tabla y el valor esperado, no un 500 genérico. Es un fallo de despliegue, no de petición: debe verse en el arranque o en el log, no escondido en el `detail` de una respuesta.

```python
# service.py — orquesta el flujo completo
async def auth_service(db: AsyncSession, google_token: str) -> schemas.AuthGoogleResponse:
  info = await google_service.verify_google_token(google_token)

  user = await users_service.get_or_create_user(db, info.email, info.google_id)

  token = security.create_access_token(user.id)
  refresh_token = secrets.token_urlsafe(32)
  expires_at = datetime.now(tz=timezone.utc) + timedelta(days=REFRESH_TOKEN_DAYS)
  # Guardar SOLO el hash: si la BD se filtra, los refresh tokens no son usables.
  await session_repository.create(db, user.id, hash_token(refresh_token), expires_at)

  return schemas.AuthGoogleResponse(token=token, refresh_token=refresh_token, user=...)
```

> **El token puede llevar o no el `role`**. Como el rol se lee siempre de la BD (§8.1), incluirlo en el JWT es redundante: el token lleva `sub`, `exp` e `iat`. Si lo incluyes, trátalo como *pista*, nunca como autoridad. `create_access_token` puede aceptar `expires_delta` para emitir tokens de corta duración en tests.

```python
# users/service.py — get_or_create_user (identidad primaria por google_sub)
async def get_or_create_user(db: AsyncSession, email: str, google_id: str) -> dtos.UserResponse:
  entity = await repository.get_by_google_sub(db, google_id)
  if not entity:
    entity = await repository.get_by_email(db, email)

  if not entity:
    role = await roles_service.get_by_name(db, DEFAULT_ROLE_NAME)  # "user"
    if not role:
      raise NotFoundError("Role")  # el rol por defecto se resuelve por nombre, no con ID en duro
    entity = await repository.create(db, {"email": email, "role_id": role.id, "google_sub": google_id})
  return dtos.UserResponse.model_validate(entity)
```

> Si el provider devuelve una identidad federada (tabla `user_identities`), la query vive en el **repository** (`get_by_provider_user`), nunca en el service: el service sigue sin tocar entidades.

```python
# refresh rotation: el refresh viejo se revoca y se emite uno nuevo
async def refresh_session(db, refresh_token):
  # Buscar por hash (nunca se guarda el token en claro).
  session = await session_repository.get_by_token_hash(db, hash_token(refresh_token))
  if not session or session.expires_at < datetime.now(tz=timezone.utc):
    raise UnauthorizedError("Invalid or expired refresh token")
  user_id, role_name = session.user_id, session.user.role.name
  # Rotación ATÓMICA: revocar de forma condicional (UPDATE ... SET revoked=true WHERE id=:id AND revoked=false).
  # Si no afecta filas, el token ya se usó → dos refresh concurrentes no emiten dos pares válidos.
  if not await session_repository.revoke_if_active(db, session.id):
    raise UnauthorizedError("Invalid or expired refresh token")
  new_refresh = secrets.token_urlsafe(32)
  await session_repository.create(db, user_id, hash_token(new_refresh), datetime.now(tz=timezone.utc) + timedelta(days=REFRESH_TOKEN_DAYS))
  return schemas.AuthRefreshResponse(token=security.create_access_token(user_id, role_name), refresh_token=new_refresh)
```

> **Refresh token — decisión explícita de seguridad y concurrencia**:
> - **Almacenar el hash** (`sha256(token)`), nunca el token en claro; declarar `UNIQUE` sobre esa columna.
> - **Rotación de un solo uso y atómica**: la revocación debe ser condicional (`UPDATE … WHERE revoked = false`); si afecta 0 filas, rechazar.
> - **Detección de reuso**: si llega un token ya revocado, revocar toda la familia de sesiones del usuario (posible robo). *Trade-off conocido*: un atacante con tokens viejos podría forzar logout del usuario legítimo (DoS); se acepta porque prioriza la protección contra robo (patrón Auth0).
> - **Expiración absoluta + idle timeout (recomendado)**: la sesión caduca como máximo en `expires_at` (fijo desde el login) **y además** por inactividad, con una columna `last_used_at` que se actualiza en cada uso. Sin idle timeout, un refresh robado puede permanecer válido todo el techo absoluto aunque el usuario real ya no use la app.
>
>   ```python
>   now = datetime.now(tz=timezone.utc)
>   if session.expires_at <= now:
>     await session_repository.revoke(db, session)          # techo absoluto
>     raise UnauthorizedError("Refresh token has expired")
>   if session.last_used_at <= now - timedelta(minutes=REFRESH_IDLE_MINUTES):
>     await session_repository.revoke(db, session)          # inactividad
>     raise UnauthorizedError("Session expired due to inactivity")
>   if not await session_repository.revoke_if_active(db, session.id):  # reuso concurrente
>     await session_repository.revoke_all_for_user(db, session.user_id)
>     raise UnauthorizedError("Refresh token reuse detected; sessions revoked")
>   ```
>   El `expires_at` de la rotación **conserva** el techo absoluto original (no se extiende en cada refresh); solo el login fija uno nuevo.

### 8.4 Endpoints de usuario autenticado

El `user_id` **nunca viene del body**: se extrae del token o del perfil que resuelve la dependencia.

```python
# src/api/user_favorites/routes.py (ejemplo transversal de feature "del usuario")
from uuid import UUID
from fastapi import APIRouter, Depends

from src.core.dependencies import verify_api_key, require_user

router = APIRouter(prefix="/user-favorites", tags=["user-favorites"], dependencies=[Depends(verify_api_key)])


def get_user_id(user: dict = Depends(require_user)) -> UUID:
  return UUID(user["sub"])
```

**Dos formas de `require_user`, elige una y no las mezcles**: si devuelve el **payload del token**, existe `sub`; si devuelve el **perfil del usuario** (`id`, `email`, `role`, `status`), el feature usa `user["id"]`. Con la segunda, `get_user_id` es `UUID(user["id"])`.

**Regla de dependencia**: la dependency `get_user_id` es del feature (rutas del feature), **no** de `core/dependencies.py` — la reutilización del feature evita que `core/` se acople a dominios.

Patrón `upsert` en el repository (no falla por PK duplicada): si la fila existe se actualiza, si no se crea.

**Features `roles`**: catálogo de roles (solo `repository.py` + `service.py`; `routes.py` solo si el catálogo se administra desde la API). Lo consumen `users` y `security` (resolución de rol por nombre y de nombre de rol del usuario). El `"role"` default se resuelve por **nombre** (`service.get_by_name(db, "user")`), nunca con ID en duro.

### 8.5 Revocación de sesiones

La rotación no basta: hace falta poder cortar una sesión o todas.

```python
# session_repository.py
async def revoke(db: AsyncSession, session_id: UUID) -> None:
  await db.execute(
    update(SessionModel).where(SessionModel.id == session_id)
    .values(revoked=True, revoked_at=func.now())
  )
  await db.flush()

async def revoke_if_active(db: AsyncSession, session_id: UUID) -> bool:
  result = await db.execute(
    update(SessionModel)
    .where(SessionModel.id == session_id, SessionModel.revoked.is_(False))
    .values(revoked=True, revoked_at=func.now())
  )
  await db.flush()
  return result.rowcount == 1

async def revoke_all_for_user(
  db: AsyncSession, user_id: UUID, *, except_session_id: UUID | None = None
) -> int:
  stmt = update(SessionModel).where(
    SessionModel.user_id == user_id, SessionModel.revoked.is_(False)
  )
  if except_session_id:
    stmt = stmt.where(SessionModel.id != except_session_id)
  result = await db.execute(stmt.values(revoked=True, revoked_at=func.now()))
  await db.flush()
  return result.rowcount
```

Reglas:
- **Logout idempotente**: siempre 204, exista o no el token. Se busca por hash y se revoca si existe. Un token viejo en logout **no** dispara detección de reuso (romperías todas las sesiones por un logout repetido).
- **Logout-all** exige access token y revoca todas las sesiones del usuario.
- **Cambio de contraseña**: revoca todas (o todas menos la actual, si quieres mantener la sesión que hizo el cambio) y reemite el par. Un **reset por email** revoca todas.
- **Usuario desactivado/eliminado**: revoca todas. Un cambio de rol **no** requiere revocar: el rol se lee de la BD en cada request (§8.1).

```python
@router.post("/logout", status_code=status.HTTP_204_NO_CONTENT)
async def logout(
  response: Response,
  refresh_token: str | None = Cookie(None, alias=REFRESH_COOKIE),
  db: AsyncSession = Depends(get_db),
):
  if refresh_token:
    session = await session_repository.get_by_token_hash(db, hash_token(refresh_token))
    if session:
      await session_repository.revoke(db, session.id)
  response.delete_cookie(REFRESH_COOKIE, path=REFRESH_COOKIE_PATH)
  return Response(status_code=status.HTTP_204_NO_CONTENT)
```

> **Gotcha**: `delete_cookie` debe usar el mismo `path` (y `domain`) que `set_cookie`; si no coinciden, el navegador conserva la cookie.

### 8.6 Cookies del refresh

| Token | Dónde vive | Por qué |
|---|---|---|
| Access (corto) | memoria del cliente | XSS no lo persiste; se reemite con el refresh |
| Refresh | cookie `HttpOnly` del origen que atiende al navegador | JS no lo lee; se rota en cada uso |

- Atributos: `HttpOnly`, `Secure` (salvo localhost), `SameSite=Lax` (`Strict` rompe el retorno de OAuth cross-site), `Path=/auth` (no viaja en cada request), `Max-Age` alineado con el techo absoluto. Sin `Domain` (host-only).
- **CORS**: `allow_credentials=True` con lista explícita de orígenes; `allow_origins=["*"]` con credenciales es inválido y el navegador lo rechaza.
- **CSRF**: `SameSite` mitiga, no elimina. En endpoints que mutan (`/auth/refresh`, `/auth/logout`) valida `Origin`/`Referer` contra una allowlist o exige un token double-submit. El access token en `Authorization` no es vulnerable a CSRF; la cookie sí.
- La rotación también rota la cookie: cada refresh setea la nueva y, al detectar reuso, bórrala.

```python
REFRESH_COOKIE = "gg_refresh"
REFRESH_COOKIE_PATH = "/auth"

def set_refresh_cookie(response: Response, token: str) -> None:
  response.set_cookie(
    key=REFRESH_COOKIE,
    value=token,
    max_age=REFRESH_TOKEN_DAYS * 24 * 3600,
    httponly=True,
    secure=settings.ENVIRONMENT != "development",
    samesite="lax",
    path=REFRESH_COOKIE_PATH,
  )
```

### 8.7 Bloqueo por intentos fallidos

Dos capas: **rate limit** por IP/identidad (`slowapi`, §rate-limiting) y **bloqueo temporal** por cuenta. Nunca bloqueo permanente: convierte la cuenta en un DoS gratuito.

- Columnas: `failed_login_attempts int not null default 0`, `locked_until timestamptz null`.
- Tras 5 fallos: 15 minutos; cada fallo extra duplica el bloqueo (tope 1 hora). Un login correcto resetea ambos.
- Un reset de contraseña desbloquea y revoca sesiones.
- **Respuesta uniforme** ante email inexistente, contraseña incorrecta o cuenta bloqueada: mismo `401` y mismo mensaje (`Invalid credentials`). El detalle va al log, no al cliente.
- Para email inexistente, verifica contra un hash dummy: iguala el tiempo de respuesta y evita enumerar usuarios.
- Nunca loguear contraseñas ni tokens (solo `user_id`/email enmascarado).

```python
# service.py
if not user:
  verify_password(credentials.password, DUMMY_HASH)  # mismo costo que un usuario real
  raise UnauthorizedError("Invalid credentials")
if user.locked_until and user.locked_until > now:
  raise UnauthorizedError("Invalid credentials")  # no reveles el bloqueo
if not verify_password(credentials.password, user.password_hash):
  await users_repository.register_failed_login(db, user.id)  # +1 y fija locked_until
  raise UnauthorizedError("Invalid credentials")
await users_repository.reset_failed_login(db, user.id)
```

### 8.8 Tests de auth

Con BD real aislada (ver `tests.md`) y `httpx.AsyncClient` contra la app:

| Caso | Aserción |
|---|---|
| Refresh rota | el token viejo devuelve 401; el nuevo emite par válido |
| Reuso de refresh revocado | 401 y **todas** las sesiones del usuario quedan revocadas |
| Refresh concurrente | dos requests con el mismo token: exactamente uno obtiene 200 |
| Techo absoluto | pasada `expires_at`, 401 aunque el token no se haya usado |
| Idle timeout | pasada la inactividad, 401 y sesión revocada |
| Logout | 204; solo esa sesión muere; repetirlo sigue siendo 204 |
| Logout-all | todas las sesiones devuelven 401 menos la actual si se conserva |
| Cambio/reset de contraseña | sesiones previas revocadas; el login nuevo funciona |
| Cookie | `HttpOnly`, `Secure` (no en dev), `SameSite=Lax`, `Path=/auth` y borrado con el mismo path |
| CSRF/Origin | `Origin` ajeno en `/auth/refresh` o `/auth/logout` → 403 |
| Bloqueo | 5 fallos → 401 uniforme aun con la contraseña correcta; tras el tiempo, entra |
| Enumeración | email inexistente y contraseña incorrecta: mismo status, mensaje y tiempo aproximado |
| Token expirado | access vencido → 401; rol cambiado en BD se refleja sin re-login |

```python
@pytest.mark.asyncio
async def test_refresh_reuse_revokes_family(client, db, user_session):
  first = await client.post("/auth/refresh", cookies={REFRESH_COOKIE: user_session.refresh})
  assert first.status_code == 200
  new_token = first.cookies[REFRESH_COOKIE]

  reused = await client.post("/auth/refresh", cookies={REFRESH_COOKIE: user_session.refresh})
  assert reused.status_code == 401

  # el token más nuevo también quedó revocado por la familia
  after = await client.post("/auth/refresh", cookies={REFRESH_COOKIE: new_token})
  assert after.status_code == 401
```
