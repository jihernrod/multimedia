# multimedia

Centro multimedia automatizado en Kubernetes gestionado mediante **GitOps** con **Argo CD** y **Kustomize**, desplegado en **Rancher Desktop**.

## Arquitectura y servicios

Todos los servicios se despliegan en el namespace `media` con estrategia `Recreate` (protección de bases de datos SQLite), usuario `UID=1000` / `GID=1000` (`jesus`), zona horaria `Europe/Madrid` y comunicación interna por DNS de Kubernetes:

| Servicio | Imagen | DNS interno | URL local (`cerebro`) | Función |
| :--- | :--- | :--- | :--- | :--- |
| **Jellyfin** | `jellyfin/jellyfin:12.4` | `http://jellyfin:8096` | `http://jellyfin.127.0.0.1.nip.io` | Servidor multimedia (Direct Play en Google TV) |
| **Seerr** | `ghcr.io/seerr-team/seerr:v3.5.2` | `http://seerr:5055` | `http://seerr.127.0.0.1.nip.io` | Portal de peticiones de películas y series |
| **Prowlarr** | `lscr.io/linuxserver/prowlarr:latest` | `http://prowlarr:9696` | `http://prowlarr.127.0.0.1.nip.io` | Gestor centralizado de indexadores |
| **Radarr** | `lscr.io/linuxserver/radarr:latest` | `http://radarr:7878` | `http://radarr.127.0.0.1.nip.io` | Automatización y organización de películas |
| **Sonarr** | `lscr.io/linuxserver/sonarr:latest` | `http://sonarr:8989` | `http://sonarr.127.0.0.1.nip.io` | Automatización y organización de series |
| **Bazarr** | `lscr.io/linuxserver/bazarr:latest` | `http://bazarr:6767` | `http://bazarr.127.0.0.1.nip.io` | Descarga y sincronización automática de subtítulos |
| **qBittorrent** | `lscr.io/linuxserver/qbittorrent:latest` | `http://qbittorrent:8080` | `http://qbittorrent.127.0.0.1.nip.io` | Cliente de descargas BitTorrent |

### Entorno y decisiones clave

- **Host:** Linux (`cerebro`, usuario `jesus`, `1000:1000`), IP local `192.168.1.40` (`192.168.1.0/24`).
- **Clúster:** Rancher Desktop (contexto `rancher-desktop`, Traefik como `IngressClass`).
- **Transcodificación:** Sin aceleración por hardware (prioridad a *Direct Play* en Google TV y CPU como respaldo).
- **Hardlinks sin duplicar espacio:** `qbittorrent`, `radarr` y `sonarr` comparten una única raíz montada (`/home/jesus/media` → `/data`), permitiendo *hardlinks* instantáneos entre `/data/downloads` y `/data/library`. `bazarr` monta `/home/jesus/media/library` → `/data/library` y `jellyfin` monta `/home/jesus/media/library` → `/media` en modo solo lectura (`readOnly: true`).
- **Secretos fuera de Git:** Ninguna credencial ni API key se guarda en el repositorio. Las configuraciones de cada app viven en `/home/jesus/media/config/<app>` (fuera de Git), y para secretos de Kubernetes futuros se usa `kubectl create secret` siguiendo la plantilla `k8s/common/secrets.yaml.example` (`*.secret.yaml` está excluido en `.gitignore`).

## Estructura del repositorio

```text
multimedia/
├── README.md
├── .gitignore
├── argocd-app.yaml
└── k8s/
    ├── kustomization.yaml
    ├── namespace.yaml
    ├── common/
    │   ├── configmap.yaml           # TZ, PUID, PGID, UMASK
    │   └── secrets.yaml.example     # Plantilla para secretos fuera de Git
    ├── jellyfin/
    ├── prowlarr/
    ├── radarr/
    ├── sonarr/
    ├── bazarr/
    ├── qbittorrent/
    ├── seerr/
    └── ingress/
        └── ingress.yaml             # Traefik Ingress (*.127.0.0.1.nip.io y *.192.168.1.40.nip.io)
```

## 1. Preparación del host (antes del despliegue)

Crea todas las carpetas con tu usuario `jesus` para evitar problemas de permisos (`root:root`) al crear volúmenes `hostPath`:

```bash
mkdir -p /home/jesus/media/{config/{jellyfin,prowlarr,radarr,sonarr,bazarr,qbittorrent,seerr},downloads/{movies,tv},library/{movies,tv}}
```

## 2. Validación y despliegue GitOps

```bash
# Validar todos los manifiestos con Kustomize
kubectl kustomize k8s/

# Subir cambios para que Argo CD sincronice automáticamente
git add .
git commit -m "feat: add full *arr media stack, seerr, qbittorrent and traefik ingress"
git push origin main

# Verificar pods e ingress en el clúster
kubectl -n media get pods,svc,ingress -w
```

*(Si aún no estaba registrada la aplicación en Argo CD: `kubectl apply -f argocd-app.yaml`).*

## 3. Acceso local y desde la red local (Google TV / móvil)

### Desde `cerebro` (sin port-forward)
Rancher Desktop enlaza Traefik en `127.0.0.1:80`, por lo que todas las interfaces web abren directamente en el navegador con `http://<app>.127.0.0.1.nip.io` (por ejemplo, `http://seerr.127.0.0.1.nip.io`).

### Desde Google TV / dispositivos en `192.168.1.0/24`
- **Opción A — Exponer solo Jellyfin para Google TV** (`http://192.168.1.40:8096`):
  ```bash
  kubectl -n media port-forward svc/jellyfin 8096:8096 --address 0.0.0.0
  ```
- **Opción B — Exponer también Seerr para pedir películas/series desde el móvil** (`http://192.168.1.40:5055`):
  ```bash
  kubectl -n media port-forward svc/seerr 5055:5055 --address 0.0.0.0
  ```
- **Opción C — Exponer Traefik entero en LAN** (permite usar `http://jellyfin.192.168.1.40.nip.io:8080`, `http://seerr.192.168.1.40.nip.io:8080`, etc. con un solo comando):
  ```bash
  kubectl -n kube-system port-forward svc/traefik 8080:80 --address 0.0.0.0
  ```

## 4. Guía de integración inicial (orden recomendado)

1. **qBittorrent (`http://qbittorrent.127.0.0.1.nip.io`)**
   - Obtén la contraseña temporal generada en el primer arranque:
     ```bash
     kubectl -n media logs deploy/qbittorrent | grep -i "temporary password"
     ```
   - Si al abrir por Ingress aparece `Unauthorized`, entra un momento por `kubectl -n media port-forward svc/qbittorrent 8080:8080` (`http://127.0.0.1:8080`), ve a **Options → Web UI**, cambia la contraseña de `admin` y desmarca **Enable Host header validation** (o añade `WebUI\HostHeaderValidation=false` en `/home/jesus/media/config/qbittorrent/qBittorrent/qBittorrent.conf` y reinicia el pod).
   - En **Options → Downloads**:
     - *Default Save Path:* `/data/downloads`
     - *Torrent Management Mode:* `Automatic`
   - Crea dos categorías (clic derecho en el panel lateral → *Categories*):
     - `movies` → `/data/downloads/movies`
     - `tv` → `/data/downloads/tv`

2. **Radarr (`http://radarr.127.0.0.1.nip.io`)**
   - **Settings → Media Management**: activa **Use Hardlinks instead of Copy** y añade Root Folder `/data/library/movies`.
   - **Settings → Download Clients**: añade **qBittorrent** con host `qbittorrent`, puerto `8080`, categoría `movies` y tus credenciales.
   - **Settings → Connect**: añade **Jellyfin / Emby** (`http://jellyfin:8096`) con una API key generada en Jellyfin (*Panel → Claves API*) para refrescar la biblioteca al importar.

3. **Sonarr (`http://sonarr.127.0.0.1.nip.io`)**
   - **Settings → Media Management**: activa **Use Hardlinks instead of Copy** y añade Root Folder `/data/library/tv`.
   - **Settings → Download Clients**: añade **qBittorrent** con host `qbittorrent`, puerto `8080`, categoría `tv` y tus credenciales.
   - **Settings → Connect**: añade **Jellyfin / Emby** (`http://jellyfin:8096`) con tu API key de Jellyfin.

4. **Prowlarr (`http://prowlarr.127.0.0.1.nip.io`)**
   - **Settings → Apps**: añade:
     - **Radarr** → Prowlarr Server: `http://prowlarr:9696`, Radarr Server: `http://radarr:7878` + API key de Radarr (*Settings → General*).
     - **Sonarr** → Prowlarr Server: `http://prowlarr:9696`, Sonarr Server: `http://sonarr:8989` + API key de Sonarr (*Settings → General*).
   - **Indexers**: añade tus indexadores; Prowlarr los sincronizará automáticamente con Radarr y Sonarr.

5. **Bazarr (`http://bazarr.127.0.0.1.nip.io`)**
   - **Settings → Radarr**: activa y conecta a `radarr`, puerto `7878` + API key de Radarr (sin *Path Mappings*, las rutas `/data/library/movies` ya coinciden).
   - **Settings → Sonarr**: activa y conecta a `sonarr`, puerto `8989` + API key de Sonarr (las rutas `/data/library/tv` ya coinciden).
   - **Settings → Languages / Providers**: configura español/inglés y tus proveedores de subtítulos (p. ej. OpenSubtitles, Subdl, etc.).

6. **Seerr (`http://seerr.127.0.0.1.nip.io`)**
   - Inicia sesión seleccionando **Jellyfin** y conecta contra `http://jellyfin:8096` (puedes indicar como *External URL* `http://192.168.1.40:8096`).
   - En **Settings → Services**:
     - Añade **Radarr**: host `radarr`, puerto `7878`, API key, perfil de calidad y Root Folder `/data/library/movies`.
     - Añade **Sonarr**: host `sonarr`, puerto `8989`, API key, perfil de calidad y Root Folder `/data/library/tv`.
