# multimedia

Centro multimedia en Kubernetes gestionado mediante **GitOps** con **Argo CD** y **Kustomize**, desplegado en **Rancher Desktop**.

## Entorno y decisiones técnicas

- **Host:** Linux (`cerebro`, usuario `jesus`), IP local `192.168.1.40` (`192.168.1.0/24`).
- **Clúster:** Rancher Desktop (contexto `rancher-desktop`).
- **Cliente principal:** Google TV en la red local.
- **Servidor multimedia:** Jellyfin (`jellyfin/jellyfin:12.4`) en el namespace `media`, zona horaria `Europe/Madrid`.
- **Transcodificación:** Sin aceleración por hardware inicialmente (priorizando *Direct Play* en Google TV y CPU como respaldo).
- **Almacenamiento:** Carpeta base única en el host (`/home/jesus/media`, montada automáticamente en la VM de Rancher Desktop) para permitir *hardlinks* cuando se añadan servicios de descarga y gestión (*\*arr*). Jellyfin monta únicamente `/home/jesus/media/library` en modo solo lectura.

## Estructura del repositorio

```text
multimedia/
├── README.md
├── .gitignore
├── argocd-app.yaml          # Application de Argo CD (apunta a k8s/ en main)
└── k8s/
    ├── kustomization.yaml
    ├── namespace.yaml       # Namespace media
    └── jellyfin/
        ├── deployment.yaml
        └── service.yaml     # ClusterIP :8096
```

## Preparación del host

Antes del primer despliegue, crea la estructura de directorios con tu usuario para evitar que Kubernetes los cree con propietario `root`:

```bash
mkdir -p /home/jesus/media/{config/jellyfin,downloads,library/movies,library/tv}
```

## Validación y despliegue con Argo CD

Validar los manifiestos localmente con Kustomize:

```bash
kubectl kustomize k8s/
```

Registrar la aplicación en Argo CD (una sola vez):

```bash
kubectl apply -f argocd-app.yaml
```

A partir de ahí, Argo CD sincronizará automáticamente cualquier cambio en `k8s/` de la rama `main` (`prune: true`, `selfHeal: true`).

## Acceso desde Google TV / red local

Como Rancher Desktop enlaza los puertos expuestos a `127.0.0.1` en el host, para exponer Jellyfin temporalmente en la red local:

```bash
kubectl -n media port-forward svc/jellyfin 8096:8096 --address 0.0.0.0
```

- **URL de acceso:** `http://192.168.1.40:8096`
- **Bibliotecas dentro de Jellyfin:** `/media/movies` y `/media/tv`
