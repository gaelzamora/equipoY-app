#!/usr/bin/env bash
# Prueba de punta a punta Alertmanager -> Telegram, sin provocar una falla real.
# Se corre en el Mac: envía una alerta de prueba que se resuelve sola en 2 minutos.
# En el grupo deben llegar dos mensajes: 🔥 ALERTA y, ~2-3 min después, ✅ RESUELTA.
#   ./equipoY-app/infra/fase4/02-probar-telegram.sh
set -euo pipefail
AM="http://alertmanager.equipoy.192.168.14.130.nip.io"
INICIO="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
FIN="$(date -u -v+2M +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d '+2 min' +%Y-%m-%dT%H:%M:%SZ)"

curl -fsS -X POST "${AM}/api/v2/alerts" -H 'Content-Type: application/json' -d "[{
  \"labels\": {\"alertname\": \"PruebaTelegram\", \"severity\": \"info\", \"equipo\": \"acasneakers\",
               \"namespace\": \"tienda\", \"servicio\": \"prueba-manual\"},
  \"annotations\": {\"summary\": \"Alerta de prueba enviada a mano; se resuelve sola en 2 minutos.\"},
  \"startsAt\": \"${INICIO}\", \"endsAt\": \"${FIN}\"}]"
echo "Alerta de prueba enviada (resuelve a las ${FIN} UTC). Revisa el grupo de Telegram."
echo "Si no llega: kubectl -n monitoring logs alertmanager-kps-alertmanager-0 -c alertmanager --tail=20"
