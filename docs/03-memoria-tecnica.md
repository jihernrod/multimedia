# 3. Memoria Técnica del Proyecto: Centro Multimedia GitOps en Kubernetes

| Campo | Detalle |
| :--- | :--- |
| **Proyecto** | Centro Multimedia Automatizado en Kubernetes (`multimedia`) |
| **Repositorio Git** | `https://github.com/jihernrod/multimedia.git` (rama `main`) |
| **Entorno de ejecución** | Host Linux `cerebro` (`jesus`, `UID/GID 1000`) — Rancher Desktop `1.22.3` (k3s / Kubernetes `v1.31.14`) |
| **Metodología de despliegue** | GitOps declarativo (Argo CD + Kustomize `v5.4.2`) |
| **Estado** | Desplegado, configurado e integrado de extremo a extremo |

---

## 1. Objeto y alcance

El objetivo del proyecto ha sido diseñar, desplegar y configurar un **centro multimedia doméstico completamente automatizado** sobre el clúster local de Kubernetes existente en Rancher Desktop, manteniendo el flujo GitOps con Argo CD y permitiendo consumir películas y series en una **Google TV** dentro de la red Wi-Fi local (`192.168.1.0/24`).

### Requisitos cubiertos
1. Gestión centralizada de indexadores (**Prowlarr**) sincronizada automáticamente con los gestores de contenido.
2. Automatización separada de películas (**Radarr**) y series (**Sonarr**).
3. Cliente de descargas (**qBittorrent**) integrado mediante *hardlinks* sin duplicación de espacio en disco.
4. Gestión y descarga automática de subtítulos en español (**Bazarr**).
5. Portal web estilo catálogo para solicitud de contenido (**Seerr**), autenticado contra **Jellyfin**.
6. Reproducción en Google TV mediante **Jellyfin** priorizando *Direct Play*.
7. Privacidad y seguridad: cero credenciales ni secretos en texto plano en el repositorio Git.

### Elementos fuera de alcance de esta fase
- **Aceleración por hardware (transcodificación GPU):** excluida por las limitaciones de las GPUs disponibles (Intel Haswell `i915` y NVIDIA Quadro K3100M con `nouveau`) y la complejidad del passthrough a la VM de Rancher Desktop.
- **VPN para descargas (Gluetun):** pospuesta para una iteración posterior para simplificar la puesta en marcha inicial.
- **Servidor DNS interno / acceso estable sin depender de la IP dinámica de `cerebro`:** separado deliberadamente como proyecto independiente al tener entidad propia (condicionado a que `cerebro` se enciende y apaga con frecuencia).
- **Proxies de evasión anti-bot / Cloudflare (FlareSolverr/Byparr):** no incluidos; Prowlarr trabaja con indexadores estándar compatibles por API.

---

## 2. Decisiones de diseño y justificación

| Área | Decisión adoptada | Justificación |
| :--- | :--- | :--- |
| **Clúster** | Mantener Rancher Desktop (`1.22.3`) | Evita migraciones innecesarias a k3s nativo y aprovecha Argo CD y Traefik ya operativos. |
| **Servidor multimedia** | **Jellyfin `12.4`** (versión fijada) | 100% open source, sin suscripción para apps de TV y con app oficial para Google TV. |
| **Portal de peticiones** | **Seerr `v3.5.2`** (versión fijada) | Sucesor oficial unificado de Jellyseerr y Overseerr; corre nativamente como no-root (`UID 1000`). |
| **Stack `*arr` y descargas** | Imágenes `lscr.io/linuxserver/*:latest` | Ecosistema estándar y homogéneo con soporte nativo de `PUID`/`PGID`/`UMASK` y `TZ` desde un único `ConfigMap`. |
| **Estrategia de despliegue** | `strategy.type: Recreate` en todos los `Deployment` | Todos los servicios usan bases de datos SQLite en `/config`; `RollingUpdate` podría corromper o bloquear la BD al arrancar dos pods simultáneamente. |
| **Almacenamiento** | `hostPath` bajo `/home/jesus/media` | Visible directamente desde la VM Lima de Rancher Desktop, respaldo sencillo desde el host y soporte real de *hardlinks* al exponer una única raíz (`/data`) en qBittorrent/Radarr/Sonarr. |
| **Aislamiento en Jellyfin** | `/home/jesus/media/library` → `/media` (`readOnly: true`) + `/cache` en `emptyDir` | Impide que Jellyfin modifique la biblioteca o lea `downloads/`/`config/`, y saca la caché temporal de la capa efímera del contenedor. |
| **Gestión de secretos** | Configuraciones en disco local + `kubectl create secret` fuera de Git + plantilla `secrets.yaml.example` | Sencillo y adecuado para un clúster local mononodo sin operadores adicionales, manteniendo el repo 100% libre de credenciales. |
| **Exposición HTTP** | Servicios `ClusterIP` + Traefik `Ingress` (`*.127.0.0.1.nip.io` y `*.192.168.1.40.nip.io`) | Permite operar los 7 servicios desde un único punto de entrada HTTP sin abrir 7 `port-forward` distintos. |

---

## 3. Desarrollo de la implantación e incidencias resueltas

A lo largo de la puesta en marcha se detectaron y resolvieron **6 incidencias técnicas relevantes**, documentadas aquí como referencia operativa:

### Incidencia 1 — Error al conectar con GitHub (`Repository not found`)
- **Síntoma:** `git push` y `git clone` devolvían `repositorio 'https://github.com/jihernrod/multimedia.git~/' no encontrado`.
- **Causa raíz:** Carácter `~` colado al final de la URL al pegar en la terminal (*bracketed paste*).
- **Resolución:** Corrección del remoto con `git remote set-url origin https://github.com/jihernrod/multimedia.git` y verificación de sincronización con `origin/main`.

### Incidencia 2 — Puerto `80` de Traefik inaccesible en `cerebro` y conflicto en `8080`
- **Síntoma:** Al abrir `http://jellyfin.127.0.0.1.nip.io`, Firefox no conectaba. `ss -tlnp` no mostraba ningún proceso escuchando en `:80` ni `:443`, pese a que `traefik`, `svclb-traefik` y el `Ingress` estaban sanos. Además, `port-forward` en `:8080` falló por puerto ya ocupado.
- **Causa raíz:** En Linux, `net.ipv4.ip_unprivileged_port_start = 1024` impide que Rancher Desktop (sin `root`) enlace el puerto `80` en el host.
- **Resolución:** Exposición unificada de Traefik mediante `kubectl -n kube-system port-forward svc/traefik 8088:80 --address 0.0.0.0` (habilitando las 7 apps en `:8088`), dejando documentado el ajuste permanente `net.ipv4.ip_unprivileged_port_start=80` en `/etc/sysctl.d/`.

### Incidencia 3 — `401 Unauthorized` en qBittorrent `5.3.1` detrás de Traefik (y en `:8081`)
- **Síntoma:** qBittorrent devolvía `Unauthorized` tanto vía `qbittorrent.127.0.0.1.nip.io:8088` como vía `127.0.0.1:8081`. Además, al editar manualmente `qBittorrent.conf` y reiniciar el pod, qBittorrent sobrescribía el archivo al cerrarse.
- **Causa raíz:** Validación estricta de cabecera `Host` (`web_ui_host_header_validation_enabled: true`), que exige coincidencia exacta de host y puerto (`:8080`), sumada al volcado de preferencias en memoria al recibir `SIGTERM`.
- **Resolución:** Autenticación contra la API local dentro del pod (`http://127.0.0.1:8080/api/v2/auth/login`) y actualización en caliente vía `/api/v2/app/setPreferences` estableciendo `web_ui_host_header_validation_enabled=false`, `web_ui_reverse_proxy_enabled=true` y `save_path=/data/downloads`. Verificado `HTTP/1.1 200 OK` tras Traefik.

### Incidencia 4 — `403 Forbidden` en el asistente inicial de Jellyfin `12.4`
- **Síntoma:** En el paso de creación de usuario administrador, Jellyfin mostraba *"Ha habido un error procesando la solicitud"* y registraba `AuthenticationScheme: CustomAuthentication was forbidden`.
- **Causa raíz:** Al inspeccionar `jellyfin.db` (SQLite) y `system.xml`, se comprobó que el usuario `root` ya tenía un hash de contraseña de 194 bytes de un intento anterior mientras `<IsStartupWizardCompleted>` seguía en `false`. Jellyfin 12.x bloquea `POST /Startup/User` con `403` si ya existe un usuario con contraseña.
- **Resolución:** Limpieza de `/home/jesus/media/config/jellyfin`, recreación limpia del pod y nuevo registro del usuario `admin` y bibliotecas (`Películas` y `Series`). Tras comprobar que `<IsStartupWizardCompleted>` permaneció en `false` al cerrar el wizard, se actualizó a `true` en `system.xml` y se reinició el pod (`rollout restart`), quedando operativo el acceso completo.

### Incidencia 5 — Validación de `Allowed Hosts` en Radarr `7` / Sonarr `4` / Prowlarr
- **Síntoma:** Al seleccionar `Disabled for Local Addresses` en el asistente de autenticación, Radarr exigía rellenar `Allowed Hosts` y reiniciar el contenedor.
- **Resolución:** Adopción de `Forms (Login Page)` con `Authentication Required: Enabled` en Radarr, Sonarr y Prowlarr, evitando listas cerradas de hosts que se romperían al cambiar de dominio en el futuro.

### Incidencia 6 — Automatización del cableado inicial entre servicios
- **Acción:** Para reducir errores manuales de configuración, se ejecutó un script puntual contra las APIs REST locales leyendo las claves desde `/home/jesus/media/config/<app>` (sin persistir secretos en Git):
  - Activación de `copyUsingHardlinks: true` y alta de *Root Folders* (`/data/library/movies`, `/data/library/tv`) en Radarr y Sonarr.
  - Alta de aplicaciones Radarr (`http://radarr:7878`) y Sonarr (`http://sonarr:8989`) en Prowlarr (`fullSync`).
  - Configuración y verificación de conexión de Bazarr con Radarr y Sonarr.

### Incidencia 7 — Saturación de CPU en Rancher Desktop y desconexión de `port-forward`
- **Síntoma:** La VM de Rancher Desktop alcanzaba `99%` de CPU (`2` vCPUs) y `77%` de RAM (`6 GiB`), y `kubectl port-forward` manual se congelaba tras ~90 minutos.
- **Resolución:**
  - Ampliación de la VM vía `rdctl set --virtual-machine.number-cpus=4 --virtual-machine.memory-in-gb=12` (bajando el uso de RAM al ~`36–43%`).
  - Límite de ancho de banda y conexiones en qBittorrent (`18000 KiB/s` bajada, `10000 KiB/s` subida, `uTPRateLimited=true`, máx. `150` conexiones) para no saturar ni la red doméstica ni `reverse-sshfs`.
  - Creación de dos servicios `systemd` de usuario (`media-traefik-forward.service` en `0.0.0.0:8088` y `media-jellyfin-forward.service` en `0.0.0.0:8096`) con `Restart=always`, además de los scripts operativos `scripts/start.sh` y `scripts/stop.sh`.

### Incidencia 8 — Refresco automático en Jellyfin `12.4` rechazado con `401`
- **Síntoma:** Películas y series importadas correctamente con *hardlinks* por Radarr y Sonarr no aparecían en Jellyfin hasta lanzar un escaneo manual.
- **Causa raíz:** Jellyfin `12.4` eliminó la autenticación heredada mediante cabecera `X-Emby-Token` (y parámetro `?api_key=`) que aún emplea el conector *Emby / Jellyfin* de Radarr/Sonarr, exigiendo `Authorization: MediaBrowser Token="..."`; además, los eventos `inotify` no cruzan `reverse-sshfs`.
- **Resolución:** Sustitución del conector heredado por un *Custom Script* (`Jellyfin 12 Refresh` → `/config/refresh-jellyfin.sh`, permisos `700`, fuera de Git) en Radarr y Sonarr que invoca `POST http://jellyfin:8096/Library/Refresh` con la cabecera `Authorization: MediaBrowser Token="..."`. Probado y verificado (`HTTP 204`).

---

## 4. Estado final verificado del sistema

### Versiones desplegadas y verificadas en ejecución

| Componente | Versión verificada | Estado | Integraciones confirmadas |
| :--- | :--- | :---: | :--- |
| **Jellyfin** | `12.4` | `1/1 Running` | Bibliotecas `Películas` (`/media/movies`) y `Series` (`/media/tv`), API Key activa, usuario `admin` |
| **Seerr** | `v3.5.2` | `1/1 Running` | Autenticado contra Jellyfin (`jellyfin:8096`), bibliotecas sincronizadas, Radarr y Sonarr enlazados |
| **Prowlarr** | `latest` | `1/1 Running` | Indexadores configurados y sincronizados en `Full Sync` con Radarr y Sonarr |
| **Radarr** | `7.1.2.11103` | `1/1 Running` | *Hardlinks* activos, `/data/library/movies`, qBittorrent (`movies`), Jellyfin Connect |
| **Sonarr** | `4.0.20.3014` | `1/1 Running` | *Hardlinks* activos, `/data/library/tv`, qBittorrent (`tv`), Jellyfin Connect |
| **Bazarr** | `1.6.3` | `1/1 Running` | Conectado a Radarr (`7.1.2`) y Sonarr (`4.0.20`), perfil `Español` y proveedores de subtítulos |
| **qBittorrent** | `5.3.1` (`ls495`) | `1/1 Running` | `AutoTMM`, `/data/downloads`, categorías `movies` y `tv`, proxy inverso habilitado |

---

## 5. Operación, verificación y mantenimiento

### Comandos habituales de operación

```bash
# Estado general del namespace media
kubectl -n media get pods,svc,ingress

# Exponer todas las UIs web (cerebro + LAN) a través de Traefik
kubectl -n kube-system port-forward svc/traefik 8088:80 --address 0.0.0.0

# Exponer Jellyfin en su puerto nativo 8096 para Google TV
kubectl -n media port-forward svc/jellyfin 8096:8096 --address 0.0.0.0

# Validar manifiestos antes de hacer push a main
kubectl kustomize k8s/

# Verificar que los hardlinks comparten inodo (sin duplicar espacio)
ls -li /home/jesus/media/downloads/movies/*/* /home/jesus/media/library/movies/*/*
```

### Política de copias de seguridad (Backup)
Toda la configuración persistente del stack (bases de datos, perfiles, historial, usuarios y claves API) está concentrada en un único directorio del host:

```bash
/home/jesus/media/config/
```

Realizar una copia periódica de `/home/jesus/media/config/` (junto con el repositorio Git) permite reconstruir el sistema completo en minutos.

---

## 6. Hoja de ruta y mejoras futuras (Next Steps)

1. **Proyecto independiente de red/DNS doméstico:** Resolver acceso estable sin `nip.io` ni `port-forward` manual teniendo en cuenta que `cerebro` se apaga con frecuencia (opciones evaluadas: **Tailscale**, **reserva DHCP + dominio propio en Cloudflare**, o **AdGuard Home** en dispositivo 24/7 + servicio `systemd` en `cerebro` para arranque automático de la exposición de puertos).
2. **Automatización de perfiles de calidad e idioma (Recyclarr):** Añadir un `CronJob` en Kustomize que sincronice perfiles *TRaSH Guides* y *Custom Formats* en español hacia Radarr y Sonarr de forma declarativa.
3. **Privacidad en descargas (Gluetun VPN):** Añadir sidecar de Gluetun con *kill-switch* en el `Deployment` de qBittorrent inyectando credenciales desde un `Secret` fuera de Git.
4. **Rendimiento SQLite bajo Rancher Desktop:** Si en el futuro aparecieran bloqueos `database is locked` al crecer la biblioteca, migrar únicamente los montajes `/config` de `hostPath` a PVCs `local-path` dentro de la VM, manteniendo `/home/jesus/media` por `hostPath` para los archivos multimedia.
5. **Fijado de etiquetas y actualización controlada:** Fijar versiones exactas también en las imágenes LinuxServer.io mediante Kustomize `images:` o incorporar Renovate/Dependabot para recibir PRs controladas de actualización.
