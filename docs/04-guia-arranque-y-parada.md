# 4. Guía de Arranque y Parada Paso a Paso

Esta guía explica cómo **arrancar** y **parar** limpiamente todo el centro multimedia en `cerebro`, tanto de forma automatizada mediante los scripts del repositorio como de forma manual paso a paso si necesitas diagnosticar o recuperar el sistema.

---

## 1. Uso rápido (automatizado con scripts)

### Arrancar todo
```bash
cd /home/jesus/repo/multimedia
./scripts/start.sh
```

Qué hace `scripts/start.sh` automáticamente:
1. Comprueba/crea la estructura de carpetas en `/home/jesus/media`.
2. Arranca **Rancher Desktop** si estaba apagado (`rdctl start --no-modal-dialogs`).
3. Espera a que el nodo Kubernetes (`lima-rancher-desktop`), **Traefik** y los **7 pods** de `media` estén `Ready`.
4. Reinicia los dos servicios `systemd` de usuario (`media-traefik-forward` en `:8088` y `media-jellyfin-forward` en `:8096`) para asegurar conexiones limpias.
5. Verifica por HTTP que las 7 aplicaciones responden y muestra la IP actual de `cerebro` para la Google TV.

### Parar todo limpiamente
```bash
cd /home/jesus/repo/multimedia
./scripts/stop.sh
```

Qué hace `scripts/stop.sh` automáticamente:
1. Detiene los dos servicios `systemd` de `port-forward` (`8088` y `8096`).
2. Apaga limpiamente **Rancher Desktop** (`rdctl shutdown --wait`), lo que cierra ordenadamente los contenedores para que las bases de datos **SQLite** (Jellyfin, Radarr, Sonarr, Prowlarr, Bazarr, Seerr) y **qBittorrent** guarden su estado sin corrupción y libera por completo la CPU y los `12 GiB` de RAM asignados a la VM.

> **Solo cerrar puertos sin apagar Kubernetes:**
> ```bash
> ./scripts/stop.sh --only-forwards
> ```

---

## 2. Arranque manual paso a paso (si no usas el script)

### Paso 1 — Comprobar que Rancher Desktop está arrancado
```bash
rdctl api /v1/backend_state
```
- Si responde `{"vmState":"STARTED","locked":false}`, pasa al Paso 2.
- Si da error o no está iniciado, arráncalo con:
  ```bash
  rdctl start --no-modal-dialogs
  ```
  *(O abre la aplicación **Rancher Desktop** desde el menú gráfico y espera ~45–90 segundos).*

### Paso 2 — Verificar que el nodo Kubernetes está `Ready`
```bash
kubectl get nodes
```
Debe aparecer `lima-rancher-desktop` en estado **`Ready`** (con `4` CPUs y `12 GiB` de RAM).

### Paso 3 — Esperar a que Traefik y los 7 pods de `media` estén `1/1 Running`
```bash
kubectl -n kube-system get pods
kubectl -n media get pods -w
```
Espera hasta que los 7 pods (`jellyfin`, `seerr`, `prowlarr`, `radarr`, `sonarr`, `bazarr`, `qbittorrent`) muestren `1/1` y `Running` (pulsa `Ctrl+C` para salir del `-w`).

> **Nota:** Justo tras arrancar la VM es normal ver algunos pods en `0/1 Error` durante los primeros 30–60 segundos mientras kubelet los vuelve a arrancar; no hace falta borrarlos a mano.

### Paso 4 — Comprobar o reiniciar los servicios `systemd` de exposición
Los servicios `media-traefik-forward` (`:8088`) y `media-jellyfin-forward` (`:8096`) están habilitados para arrancar solos al iniciar sesión en `cerebro`. Para comprobarlos o refrescarlos:

```bash
systemctl --user status media-traefik-forward media-jellyfin-forward
# Si alguno se quedó colgado tras reiniciar la VM:
systemctl --user restart media-traefik-forward media-jellyfin-forward
```

### Paso 5 — Verificar acceso desde `cerebro` y Google TV
- **IP actual de `cerebro` en la red local:**
  ```bash
  hostname -I | awk '{print $1}'
  ```
- **En Google TV (app Jellyfin):** `http://<IP_ACTUAL>:8096` (habitualmente `http://192.168.1.40:8096`).
- **En el navegador de `cerebro`:**
  - Catálogo (Seerr): `http://seerr.127.0.0.1.nip.io:8088`
  - Jellyfin: `http://jellyfin.127.0.0.1.nip.io:8088`
  - Radarr: `http://radarr.127.0.0.1.nip.io:8088`
  - Sonarr: `http://sonarr.127.0.0.1.nip.io:8088`
  - Prowlarr: `http://prowlarr.127.0.0.1.nip.io:8088`
  - Bazarr: `http://bazarr.127.0.0.1.nip.io:8088`
  - qBittorrent: `http://qbittorrent.127.0.0.1.nip.io:8088`

---

## 3. Parada manual paso a paso

> **Importante:** No intentes parar los servicios haciendo `kubectl scale --replicas=0`, porque **Argo CD** tiene `selfHeal: true` y volverá a levantarlos en pocos segundos. La forma correcta de apagar todo limpiamente es cerrar los *forwards* y apagar Rancher Desktop:

1. **Detener los `port-forward` de `systemd`:**
   ```bash
   systemctl --user stop media-traefik-forward media-jellyfin-forward
   ```
2. **Apagar limpiamente Rancher Desktop:**
   ```bash
   rdctl shutdown --wait
   ```
3. **Verificar que no queda nada escuchando en `8088` ni `8096`:**
   ```bash
   ss -tlnp | grep -E ':8088\b|:8096\b'
   ```

---

## 4. Qué hacer si cambia la IP local de `cerebro`

Como `cerebro` usa DHCP, si algún día el router le asigna otra IP (por ejemplo `192.168.1.55` en lugar de `192.168.1.40`):
1. Averigua la nueva IP ejecutando `./scripts/start.sh` (la imprime al final) o `hostname -I`.
2. **En tu Google TV:** cambia el servidor de Jellyfin a `http://<NUEVA_IP>:8096`.
3. **En `cerebro`:** todas las URLs `*.127.0.0.1.nip.io:8088` siguen funcionando exactamente igual sin tocar nada.
4. *(Opcional)* Si usabas `*.192.168.1.40.nip.io:8088` desde el móvil, actualiza la IP en `k8s/ingress/ingress.yaml`, haz `git commit && git push` y Argo CD actualizará el Ingress automáticamente.

---

## 5. Resolución rápida de incidencias comunes

| Síntoma | Causa probable | Solución rápida |
| :--- | :--- | :--- |
| Las webs en `:8088` o Jellyfin en `:8096` se quedan cargando indefinidamente | El túnel `kubectl port-forward` se congeló tras horas activo | `systemctl --user restart media-traefik-forward media-jellyfin-forward` |
| Error `bind: address already in use` | Hay un `kubectl port-forward` manual abierto en otra terminal | `pkill -f "kubectl.*port-forward"` y luego `systemctl --user restart media-traefik-forward media-jellyfin-forward` |
| Un pod no responde tras un corte de luz | Contenedor atascado al arrancar | `kubectl -n media rollout restart deploy/<app>` |
| Todo va lento durante descargas grandes | Saturación temporal de CPU/RAM en la VM | Revisar `kubectl top nodes` y `kubectl -n media top pods` (la VM está configurada con `4 CPUs / 12 GiB RAM`) |
| Google TV no conecta pero en `cerebro` sí va | Firewall o cambio de IP en `cerebro` | Verificar IP con `hostname -I` y que `ss -tlnp \| grep 8096` muestre `0.0.0.0:8096` |
