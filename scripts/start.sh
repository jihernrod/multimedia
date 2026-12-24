#!/usr/bin/env bash
set -euo pipefail

export PATH="${HOME}/.rd/bin:${PATH}"
export KUBECONFIG="${KUBECONFIG:-${HOME}/.kube/config}"

RDCTL="${HOME}/.rd/bin/rdctl"
KUBECTL="${HOME}/.rd/bin/kubectl"
MEDIA_ROOT="${HOME}/media"
SERVICES=("media-traefik-forward.service" "media-jellyfin-forward.service")
COLD_BOOT=false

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
  COLD_BOOT=true
  echo "  Iniciando Rancher Desktop (en frío tarda ~2-3 minutos)..."
  "${RDCTL}" start --no-modal-dialogs >/dev/null 2>&1 &
  for i in $(seq 1 90); do
    state="$("${RDCTL}" api /v1/backend_state 2>/dev/null || true)"
    if echo "${state}" | grep -q '"vmState":"STARTED"'; then
      break
    fi
    printf "\r  Esperando VM de Rancher Desktop... (%ds)" "$((i * 3))"
    sleep 3
  done
  printf "\n"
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
  printf "\r  Esperando nodo Kubernetes Ready... (%ds)" "$((i * 3))"
  sleep 3
done
printf "\n"
"${KUBECTL}" get node lima-rancher-desktop >/dev/null
ok "Nodo Kubernetes Ready"

# Tras un arranque en frío, dar unos segundos a kubelet para actualizar estados previos
if "${COLD_BOOT}"; then
  echo "  Esperando a que kubelet reinicie los contenedores tras el arranque en frío..."
  sleep 15
fi

# Esperar Traefik y todos los pods de 'media' con contador de progreso real
for i in $(seq 1 90); do
  traefik_ok="$("${KUBECTL}" -n kube-system get pod -l app.kubernetes.io/name=traefik -o jsonpath='{.items[0].status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)"
  total="$("${KUBECTL}" -n media get pods --no-headers 2>/dev/null | wc -l || echo 0)"
  ready="$("${KUBECTL}" -n media get pods --no-headers 2>/dev/null | awk '$2=="1/1" && $3=="Running" {c++} END {print c+0}')"
  printf "\r  Traefik: %-5s | Pods 'media' listos: %d/%d (%ds)" "${traefik_ok:-...}" "${ready}" "${total}" "$((i * 4))"
  if [[ "${traefik_ok}" == "True" && "${total}" -gt 0 && "${ready}" -eq "${total}" ]]; then
    break
  fi
  sleep 4
done
printf "\n"

if [[ "${ready:-0}" -lt "${total:-1}" || "${total:-0}" -eq 0 ]]; then
  err "No todos los pods de 'media' llegaron a Running a tiempo:"
  "${KUBECTL}" -n media get pods
  exit 1
fi
ok "Traefik y los ${ready}/${total} pods de 'media' están 1/1 Running"

log "4/5 Arrancando / refrescando servicios systemd de port-forward"
for svc in "${SERVICES[@]}"; do
  if systemctl --user list-unit-files "${svc}" 2>/dev/null | grep -q "${svc}"; then
    systemctl --user restart "${svc}"
    ok "${svc} activo"
  else
    warn "El servicio ${svc} no está instalado en ~/.config/systemd/user/"
  fi
done

sleep 3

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
