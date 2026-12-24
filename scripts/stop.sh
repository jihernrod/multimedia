#!/usr/bin/env bash
set -euo pipefail

export PATH="${HOME}/.rd/bin:${PATH}"
RDCTL="${HOME}/.rd/bin/rdctl"
SERVICES=("media-traefik-forward.service" "media-jellyfin-forward.service")
ONLY_FORWARDS=false

if [[ "${1:-}" == "--only-forwards" ]]; then
  ONLY_FORWARDS=true
elif [[ -n "${1:-}" ]]; then
  echo "Uso: $0 [--only-forwards]"
  echo "  (sin argumentos)  Detiene los port-forwards y apaga limpiamente Rancher Desktop."
  echo "  --only-forwards   Detiene solo los port-forwards (8088 y 8096) dejando Kubernetes activo."
  exit 1
fi

log()  { printf "\n\033[1;34m==>\033[0m %s\n" "$*"; }
ok()   { printf "\033[1;32m  [OK]\033[0m %s\n" "$*"; }
warn() { printf "\033[1;33m  [AVISO]\033[0m %s\n" "$*"; }

log "1/2 Deteniendo servicios systemd de port-forward (8088 y 8096)"
for svc in "${SERVICES[@]}"; do
  if systemctl --user is-active --quiet "${svc}" 2>/dev/null; then
    systemctl --user stop "${svc}"
    ok "${svc} detenido"
  else
    ok "${svc} ya estaba detenido"
  fi
done

if "${ONLY_FORWARDS}"; then
  printf "\n\033[1;32mPort-forwards detenidos.\033[0m Rancher Desktop y Kubernetes siguen activos.\n"
  exit 0
fi

log "2/2 Apagando limpiamente Rancher Desktop (cierra pods y bases de datos SQLite)"
if [[ -x "${RDCTL}" ]] && "${RDCTL}" api /v1/backend_state 2>/dev/null | grep -q '"vmState":"STARTED"'; then
  "${RDCTL}" shutdown --wait
  ok "Rancher Desktop apagado correctamente"
else
  ok "Rancher Desktop ya estaba apagado"
fi

if ss -tln 2>/dev/null | grep -qE ':8088\b|:8096\b'; then
  warn "Sigue habiendo algún proceso manual escuchando en 8088 o 8096:"
  ss -tlnp 2>/dev/null | grep -E ':8088\b|:8096\b' || true
else
  ok "Puertos 8088 y 8096 liberados"
fi

printf "\n\033[1;32mCentro multimedia detenido de forma limpia.\033[0m\n"
