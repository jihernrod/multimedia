# 2. Arquitectura Técnica

Este documento detalla el diseño técnico del centro multimedia desplegado en Kubernetes (Rancher Desktop), incluyendo topología de clúster, flujo GitOps, red, exposición HTTP, almacenamiento con *hardlinks*, seguridad e inventario completo de recursos.

---

## 1. Entorno base y plataforma

| Capa | Especificación |
| :--- | :--- |
| **Host físico** | Linux (`cerebro`), usuario `jesus` (`UID=1000`, `GID=1000`) |
| **Red LAN** | Subred `192.168.1.0/24`, interfaz cableada `eno1` (IP observada `192.168.1.40`, DHCP dinámico) |
| **Clúster Kubernetes** | Rancher Desktop `1.22.3` (k3s interno en VM Lima, contexto `rancher-desktop`, `kubectl v1.31.14`, Kustomize `v5.4.2`, Helm `v4.0.5`) |
| **Ingress Controller** | Traefik (integrado en k3s / Rancher Desktop, namespace `kube-system`, `IngressClass: traefik`) |
| **Motor GitOps** | Argo CD instalado vía manifiestos YAML en namespace `argocd` |
| **Aceleración HW** | Desactivada deliberadamente (GPUs Intel Haswell `i915` y NVIDIA Quadro K3100M `nouveau` excluidas; prioridad *Direct Play* + CPU) |
| **Zona horaria** | `Europe/Madrid` |

---

## 2. Diagrama de arquitectura técnica

```mermaid
flowchart TD
    subgraph GIT["Control de versiones (GitHub)"]
        REPO["https://github.com/jihernrod/multimedia.git\nRama: main | Ruta: k8s/"]
    end

    subgraph HOST["Host Linux: cerebro (UID 1000 / GID 1000)"]
        FS["/home/jesus/media\n├── config/<app>/\n├── downloads/{movies,tv}/\n└── library/{movies,tv}/"]
        PF["kubectl port-forward\nTraefik 8088:80 (o sysctl :80)\nJellyfin 8096:8096"]

        subgraph K8S["Clúster Kubernetes (Rancher Desktop / k3s)"]
            subgraph NS_ARGO["Namespace: argocd"]
                ARGO["Argo CD\nApplication: multimedia\n(prune + selfHeal)"]
            end

            subgraph NS_SYS["Namespace: kube-system"]
                TR["Traefik Ingress Controller\n(LoadBalancer :80 / :443)"]
            end

            subgraph NS_MEDIA["Namespace: media"]
                CM["ConfigMap: media-common-env\n(TZ, PUID=1000, PGID=1000, UMASK=002)"]
                ING["Ingress: multimedia\n(*.127.0.0.1.nip.io / *.192.168.1.40.nip.io)"]

                JF["Jellyfin :8096\n(RO /media + emptyDir /cache)"]
                SE["Seerr :5055\n(non-root 1000 + shareProcessNamespace)"]
                PR["Prowlarr :9696"]
                RA["Radarr :7878"]
                SO["Sonarr :8989"]
                BA["Bazarr :6767"]
                QB["qBittorrent :8080 / :6881"]
            end
        end
    end

    subgraph LAN["Red Local Wi-Fi (192.168.1.0/24)"]
        GTV["Google TV\n(App Jellyfin)"]
        CLI["Navegadores / Móviles"]
    end

    REPO -->|"Pull continuo"| ARGO
    ARGO -->|"Aplica Kustomize"| NS_MEDIA
    CLI --> PF --> TR --> ING
    GTV --> PF
    ING --> JF & SE & PR & RA & SO & BA & QB
    JF & SE & PR & RA & SO & BA & QB -.->|"hostPath (Lima VM mount)"| FS
```

---

## 3. Arquitectura GitOps (Argo CD + Kustomize)

- **Manifiesto raíz de Argo CD:** `argocd-app.yaml` define la `Application` `multimedia` en el namespace `argocd`:
  - **Origen:** `https://github.com/jihernrod/multimedia.git`, `targetRevision: main`, `path: k8s`.
  - **Destino:** `https://kubernetes.default.svc`, namespace `media`.
  - **Política de sincronización:**
    - `automated.prune: true` (elimina en el clúster recursos borrados en Git).
    - `automated.selfHeal: true` (revierte cambios manuales fuera de Git).
    - `syncOptions: [CreateNamespace=true]`.
- **Empaquetado con Kustomize:** `k8s/kustomization.yaml` declara los **17 recursos** del despliegue (1 `Namespace`, 1 `ConfigMap`, 7 `Deployment`, 7 `Service`, 1 `Ingress`), permitiendo validar localmente la salida completa mediante `kubectl kustomize k8s/` antes de cada *push*.

### Estructura de archivos en el repositorio

```text
multimedia/
├── README.md
├── .gitignore
├── argocd-app.yaml
├── docs/
│   ├── 01-guia-funcional.md
│   ├── 02-arquitectura-tecnica.md
│   └── 03-memoria-tecnica.md
└── k8s/
    ├── kustomization.yaml
    ├── namespace.yaml
    ├── common/
    │   ├── configmap.yaml           # Variables compartidas para imágenes LinuxServer.io
    │   └── secrets.yaml.example     # Plantilla (excluida de kustomization.yaml)
    ├── jellyfin/{deployment,service}.yaml
    ├── prowlarr/{deployment,service}.yaml
    ├── radarr/{deployment,service}.yaml
    ├── sonarr/{deployment,service}.yaml
    ├── bazarr/{deployment,service}.yaml
    ├── qbittorrent/{deployment,service}.yaml
    ├── seerr/{deployment,service}.yaml
    └── ingress/ingress.yaml
```

---

## 4. Inventario técnico de cargas de trabajo (namespace `media`)

Todas las cargas se despliegan como `Deployment` de 1 réplica con **`strategy.type: Recreate`** para impedir el acceso concurrente de dos pods a las bases de datos **SQLite** locales durante actualizaciones o reinicios.

| App | Imagen | Estrategia | Puertos | Sondas (Probes) | Env / Seguridad |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Jellyfin** | `jellyfin/jellyfin:12.4` | `Recreate` | `8096/TCP` (`http`) | HTTP `GET /health` (readiness 10s, liveness 30s) | `TZ=Europe/Madrid` |
| **Seerr** | `ghcr.io/seerr-team/seerr:v3.5.2` | `Recreate` | `5055/TCP` (`http`) | HTTP `GET /api/v1/status` | `TZ`, `LOG_LEVEL=info`, `PORT=5055`; `runAsUser/Group/fsGroup: 1000`, `shareProcessNamespace: true` |
| **Prowlarr** | `lscr.io/linuxserver/prowlarr:latest` | `Recreate` | `9696/TCP` (`http`) | HTTP `GET /ping` | `envFrom: media-common-env` |
| **Radarr** | `lscr.io/linuxserver/radarr:latest` | `Recreate` | `7878/TCP` (`http`) | HTTP `GET /ping` | `envFrom: media-common-env` |
| **Sonarr** | `lscr.io/linuxserver/sonarr:latest` | `Recreate` | `8989/TCP` (`http`) | HTTP `GET /ping` | `envFrom: media-common-env` |
| **Bazarr** | `lscr.io/linuxserver/bazarr:latest` | `Recreate` | `6767/TCP` (`http`) | TCP `http` | `envFrom: media-common-env` |
| **qBittorrent** | `lscr.io/linuxserver/qbittorrent:latest` | `Recreate` | `8080/TCP` (`http`), `6881/TCP`, `6881/UDP` | TCP `http` | `envFrom: media-common-env`, `WEBUI_PORT=8080`, `TORRENTING_PORT=6881` |

> **Nota sobre `shareProcessNamespace: true` en Seerr:** equivale al parámetro `init: true` recomendado por Seerr en Docker Compose, haciendo que el contenedor `pause` actúe como PID 1 y recoja procesos zombi.

---

## 5. Arquitectura de almacenamiento y *hardlinks*

Rancher Desktop expone `/home/jesus` del host Linux dentro de su VM Lima, permitiendo utilizar volúmenes `hostPath` directamente bajo `/home/jesus/media`.

### Diseño para *hardlinks* atómicos (TRaSH Guides)

Para que Linux permita crear *hardlinks* (dos entradas de directorio apuntando al mismo inodo, sin duplicar espacio en disco), **el origen (`downloads/`) y el destino (`library/`) deben pertenecer al mismo punto de montaje dentro del contenedor**. Si se montaran como dos volúmenes independientes, el kernel los trataría como sistemas de archivos distintos y forzaría copias completas.

| Contenedor | Montaje de configuración | Montaje de datos / medios | Modo |
| :--- | :--- | :--- | :--- |
| **qBittorrent** | `/home/jesus/media/config/qbittorrent` → `/config` | `/home/jesus/media` → `/data` | RW |
| **Radarr** | `/home/jesus/media/config/radarr` → `/config` | `/home/jesus/media` → `/data` | RW |
| **Sonarr** | `/home/jesus/media/config/sonarr` → `/config` | `/home/jesus/media` → `/data` | RW |
| **Bazarr** | `/home/jesus/media/config/bazarr` → `/config` | `/home/jesus/media/library` → `/data/library` | RW |
| **Jellyfin** | `/home/jesus/media/config/jellyfin` → `/config` (+ `emptyDir` en `/cache`) | `/home/jesus/media/library` → `/media` | **RO (`readOnly: true`)** |
| **Prowlarr** | `/home/jesus/media/config/prowlarr` → `/config` | *(ninguno)* | — |
| **Seerr** | `/home/jesus/media/config/seerr` → `/app/config` | *(ninguno)* | — |

- **Coherencia de rutas:** Radarr usa `/data/library/movies` y Sonarr `/data/library/tv`. Al montar Bazarr exactamente en `/data/library`, las rutas coinciden 1:1 sin necesidad de *Path Mappings*.
- **Coherencia de permisos:** Todas las carpetas se precrean con propietario `jesus:jesus` (`1000:1000`), y todas las apps operan como `1000:1000` (`PUID/PGID=1000`, `UMASK=002` en LinuxServer.io; `runAsUser/Group: 1000` en Seerr).

---

## 6. Arquitectura de red y exposición

### 6.1. Comunicación interna (CoreDNS del clúster)
Todos los servicios son `ClusterIP` dentro del namespace `media`, resolviéndose mutuamente por nombre corto de servicio sin salir al exterior:

| Servicio destino | Endpoint interno | Consumidores |
| :--- | :--- | :--- |
| Jellyfin | `http://jellyfin:8096` | Seerr, Radarr, Sonarr |
| Prowlarr | `http://prowlarr:9696` | Radarr, Sonarr |
| Radarr | `http://radarr:7878` | Prowlarr, Bazarr, Seerr |
| Sonarr | `http://sonarr:8989` | Prowlarr, Bazarr, Seerr |
| qBittorrent | `http://qbittorrent:8080` | Radarr, Sonarr |
| Bazarr | `http://bazarr:6767` | Ingress Traefik |
| Seerr | `http://seerr:5055` | Ingress Traefik |

### 6.2. Exposición HTTP mediante Traefik Ingress
El recurso `k8s/ingress/ingress.yaml` (`ingressClassName: traefik`) enruta los 7 frontends web mediante reglas basadas en cabecera `Host` para dos juegos de dominios wildcard `.nip.io`:
- **Acceso local en `cerebro`:** `http://<app>.127.0.0.1.nip.io`
- **Acceso desde la LAN (`192.168.1.0/24`):** `http://<app>.192.168.1.40.nip.io`

### 6.3. Particularidad de puertos en Linux + Rancher Desktop
En Linux, `net.ipv4.ip_unprivileged_port_start` vale por defecto `1024`, por lo que Rancher Desktop (sin privilegios `root`) no enlaza el puerto `80` de Traefik en el host. Se contemplan dos modos de acceso:
- **Modo sin cambios en el host (activo actualmente):** un único `kubectl -n kube-system port-forward svc/traefik 8088:80 --address 0.0.0.0` expone las 7 aplicaciones en el puerto `8088` (y opcionalmente `kubectl -n media port-forward svc/jellyfin 8096:8096 --address 0.0.0.0` para el puerto nativo de Jellyfin en Google TV).
- **Modo puerto 80 nativo en `cerebro`:** configurar `net.ipv4.ip_unprivileged_port_start=80` en `/etc/sysctl.d/99-rancher-desktop-ports.conf` y reiniciar Rancher Desktop.

---

## 7. Seguridad y gestión de secretos

1. **Cero secretos en Git:**
   - `.gitignore` bloquea `.env`, `*.secret.yaml`, `*-secret.yaml`, `config/`, `downloads/` y `library/`.
   - Todas las claves API y contraseñas de aplicación residen exclusivamente en `/home/jesus/media/config/<app>` en el disco local del host.
   - Para futuros secretos de Kubernetes (p. ej. VPN), se provee la plantilla `k8s/common/secrets.yaml.example` (no incluida en `kustomization.yaml`) para creación fuera de Git vía `kubectl create secret`.
2. **Autenticación en todas las interfaces:**
   - Radarr, Sonarr y Prowlarr protegidos con `Forms (Login Page)` y `Authentication Required: Enabled`.
   - qBittorrent protegido con contraseña personalizada para `admin` y `web_ui_reverse_proxy_enabled=true` / `web_ui_host_header_validation_enabled=false` para operar detrás de Traefik.
   - Jellyfin protegido con usuario `admin` y claves API dedicadas para integraciones; Seerr delega autenticación en Jellyfin.
3. **Principio de mínimo privilegio en volúmenes:**
   - Jellyfin monta la biblioteca en modo `readOnly: true`.
   - Prowlarr y Seerr no tienen acceso al sistema de archivos multimedia.
   - Bazarr solo accede a `/data/library`, nunca a `/data/downloads` ni a configuraciones de otras apps.
