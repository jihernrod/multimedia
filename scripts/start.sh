#!/usr/bin/env bash
set -euo pipefail

export PATH="${HOME}/.rd/bin:${PATH}"
export KUBECONFIG="${KUBECONFIG:-${HOME}/.kube/config}"

RDCTL="${HOME}/.rd/bin/rdctl"
KUBECTL="${HOME}/.rd/bin/kubectl"
MEDIA_ROOT="${HOME}/media"
SERVICES=("media-traefik-forward.service" "media-jellyfin-forward.service")

log()  { printf "\n\033[1;34m==>\033[0m %s\n" "$*"; }
ok()   { printf "\033[1;32m  [OK]\033[0m %s\n" "$*"; }
warn() { printf "\033[1;33m  [AVISO]\033[0m %s\n" "$*"; }
err()  { printf "\033[1;31m  [ERROR]\033[0m %s\n" "$*" >&2; }

command -v "${RDCTL}" >/dev/null 2>&1 || { err "No se encuentra rdctl en ${RDCTL}"; exit 1; }
command -v "${KUBECTL}" >/dev/null 2>&1 || { err "No se encuentra kubectl en ${KUBECTL}"; exit 1; }

log "1/5 Asegurando estructura de directorios en ${MEDIA_ROOT}"
mkdir -p "${MEDIA_ROOT}"/{config/{jellyfin,prowlarr,radarr,sonarr,bazarr,qbittorrent,seerr},downloads/{movies,tv},library/{movies,tv}}
ok "Directorios verificados"

log "2/5 Comprobando estado de Rancher Desktop"
if "${RDCTL}" api /v1/backend_state 2>/dev/null | grep -q '"vmState":"STARTED"'; then
  ok "Rancher Desktop ya estaba arrancado"
else
  echo "  Iniciando Rancher Desktop..."
  "${RDCTL}" start --no-modal-dialogs
  for i in $(seq 1 80); do
    if "${RDCTL}" api /v1/backend_state 2>/dev/null | grep -q '"vmState":"STARTED"'; then
      break
    fi
    sleep 3
  done
  if ! "${RDCTL}" api /v1/backend_state 2>/dev/null | grep -q '"vmState":"STARTED"'; then
    err "Rancher Desktop no alcanzó el estado STARTED a tiempo."
    exit 1
  fi
  ok "VM de Rancher Desktop iniciada"
fi

log "3/5 Esperando a que Kubernetes, Traefik y los pods de 'media' estén listos"
for i in $(seq 1 60); do
  if "${KUBECTL}" get node lima-rancher-desktop -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null | grep -qx 'True'; then
    break
  fi
  sleep 3
done
"${KUBECTL}" get node lima-rancher-desktop >/dev/null
ok "Nodo Kubernetes Ready"

"${KUBECTL}" -n kube-system wait --for=condition=Ready pod -l app.kubernetes.io/name=traefik --timeout=180s >/dev/null
ok "Traefik Ready"

"${KUBECTL}" -n media wait --for=condition=Ready pod --all --timeout=240s >/dev/null
ok "Todos los pods del namespace 'media' están Ready"

log "4/5 Arrancando / refrescando servicios systemd de port-forward"
for svc in "${SERVICES[@]}"; do
  if systemctl --user list-unit-files "${svc}" 2>/dev/null | grep -q "${svc}"; then
    systemctl --user restart "${svc}"
    ok "${svc} activo"
  else
    warn "El servicio ${svc} no está instalado en ~/.config/systemd/user/"
  fi
done

# Pequeña espera para que los listeners TCP abran los puertos
sleep 2

log "5/5 Verificando acceso HTTP a los servicios"
check_url() {
  local name="$1"
  local url="$2"
  local code
  code="$(curl -s --max-time 5 -o /dev/null -w "%{http_code}" "${url}" || echo "000")"
  if [[ "${code}" =~ ^(200|301|302|401)$ ]]; then
    ok "$(printf '%-14s' "${name}") -> HTTP ${code} (${url})"
  else
    warn "$(printf '%-14s' "${name}") -> HTTP ${code} (${url})"
  fi
}

check_url "Jellyfin 8096" "http://127.0.0.1:8096/health"
check_url "Jellyfin 8088" "http://jellyfin.127.0.0.1.nip.io:8088/health"
check_url "Seerr"         "http://seerr.127.0.0.1.nip.io:8088/api/v1/status"
check_url "Prowlarr"      "http://prowlarr.127.0.0.1.nip.io:8088/ping"
check_url "Radarr"        "http://radarr.127.0.0.1.nip.io:8088/ping"
check_url "Sonarr"        "http://sonarr.127.0.0.1.nip.io:8088/ping"
check_url "Bazarr"        "http://bazarr.127.0.0.1.nip.io:8088/"
check_url "qBittorrent"   "http://qbittorrent.127.0.0.1.nip.io:8088/"

LAN_IP="$(hostname -I | awk '{print $1}')"
printf "\n\033[1;32mCentro multimedia arrancado correctamente.\033[0m\n"
echo "  • Google TV (Jellyfin): http://${LAN_IP}:8096"
echo "  • Catálogo (Seerr):     http://seerr.127.0.0.1.nip.io:8088"
echo "  • Estado de pods:       kubectl -n media get pods"
