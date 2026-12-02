#!/usr/bin/env bash
# Demo 3 · Observabilidad (4 min). Se corre en el Mac y avanza con Enter.
# Requiere tráfico corriendo en otra terminal:  python3 equipoY-app/demo/trafico.py
#
# 1. Se "cae" svc-inventario (por Git: réplicas 0, Argo CD lo aplica y no lo revierte).
# 2. Las compras fallan: la tienda muestra el código de rastreo (trace_id).
# 3. Grafana: errores 5xx; Loki: logs ERROR; clic en trace_id -> traza en Tempo.
# 4. Telegram: 🔥 MicroservicioCaido (y después Errores5xxAltos).
# 5. Se repara por Git -> ✅ RESUELTA. El script mide detección y recuperación.
#   ./equipoY-app/demo/demo3-observabilidad.sh
set -uo pipefail

RAIZ="$(cd "$(dirname "$0")/../.." && pwd)"
GITOPS="${RAIZ}/equipoY-gitops"
YAML="${GITOPS}/tienda/svc-inventario.yaml"
TIENDA="http://equipoy.192.168.14.130.nip.io"
GRAFANA="http://grafana.equipoy.192.168.14.130.nip.io"
PROM="http://prometheus.equipoy.192.168.14.130.nip.io"
MASTER="gaelzamora@192.168.14.128"
k() { ssh -o BatchMode=yes "$MASTER" "$@"; }
titulo() { printf '\n\033[1;36m━━ %s\033[0m\n' "$*"; }
pausa() { printf '\033[2m[Enter para continuar]\033[0m'; read -r _; }
ahora() { python3 -c "import time; print(int(time.time()))"; }
alerta() {  # estado de una alerta en Prometheus: firing / pending / vacío
  curl -s --max-time 5 "${PROM}/api/v1/alerts" | python3 -c "
import sys, json
e = [a['state'] for a in json.load(sys.stdin)['data']['alerts'] if a['labels']['alertname'] == '$1' and a['labels'].get('servicio') == '$2']
print('firing' if 'firing' in e else (e[0] if e else ''))"
}
replicas_git() {  # cambia las réplicas de svc-inventario en Git y hace push
  git -C "$GITOPS" pull -q --rebase
  sed -i '' "s/^  replicas: [0-9]*$/  replicas: $1/" "$YAML"
  git -C "$GITOPS" commit -q -m "$2" -- tienda/svc-inventario.yaml && git -C "$GITOPS" push -q
  k "kubectl -n argocd annotate application tienda argocd.argoproj.io/refresh=normal --overwrite" >/dev/null  # = botón Refresh
}
enlace_traza() {
  python3 -c "
import json, sys, urllib.parse
panes = {'a': {'datasource': 'tempo', 'queries': [{'refId': 'A', 'datasource': {'type': 'tempo', 'uid': 'tempo'}, 'queryType': 'traceql', 'query': sys.argv[1]}], 'range': {'from': 'now-15m', 'to': 'now'}}}
print('${GRAFANA}/explore?schemaVersion=1&orgId=1&panes=' + urllib.parse.quote(json.dumps(panes, separators=(',', ':'))))" "$1"
}

titulo "0. Revisión previa"
RPS="$(curl -s "${PROM}/api/v1/query" --data-urlencode 'query=sum(rate(http_requests_total{namespace="tienda",route!="/health"}[1m]))' | python3 -c "import sys,json; r=json.load(sys.stdin)['data']['result']; print(f'{float(r[0][\"value\"][1]):.2f}' if r else '0')")"
echo "  Tráfico actual: ${RPS} peticiones/s $( [[ "$RPS" == "0" || "$RPS" == "0.00" ]] && echo '⚠️  arranca: python3 equipoY-app/demo/trafico.py')"
echo "  Abre: ${GRAFANA}/d/acas-app   (AcaSneakers · Aplicación)"
[[ "$(grep -m1 '^  replicas:' "$YAML")" == "  replicas: 1" ]] || { echo "  ❌ ${YAML} no está en replicas: 1"; exit 1; }
[[ -z "$(git -C "$GITOPS" status --porcelain -- tienda/svc-inventario.yaml)" ]] || { echo "  ❌ svc-inventario.yaml tiene cambios sin commit"; exit 1; }
pausa

titulo "1. Provocamos una falla: se cae el servicio de inventario (cambio por Git)"
replicas_git 0 "demo: se cae svc-inventario"
T0=$(ahora)
until [[ "$(k "kubectl -n tienda get deploy svc-inventario -o jsonpath='{.status.availableReplicas}'")" =~ ^0?$ ]]; do sleep 2; done
echo "  ✅ svc-inventario sin réplicas (Argo CD aplicó el commit en $(( $(ahora) - T0 )) s)"

titulo "2. Un cliente intenta comprar"
J="$(mktemp)"
T="$(curl -s "$TIENDA/producto/1" | grep -o 'name="talla" value="[^"]*"' | head -1 | cut -d'"' -f4)"
curl -s -c "$J" -b "$J" -o /dev/null -X POST -d "producto_id=1&talla=${T:-26}&cantidad=1" "$TIENDA/carrito/agregar"
RESP="$(curl -s -c "$J" -b "$J" -w '\n%{http_code}' -X POST -d 'nombre=Cliente Demo&email=demo@ejemplo.mx' "$TIENDA/checkout")"
TRACE="$(echo "$RESP" | grep -oE '<code>[0-9a-f]{32}</code>' | sed 's/<[^>]*>//g')"
echo "  La tienda responde HTTP $(echo "$RESP" | tail -1) y muestra: Código de rastreo ${TRACE}"
echo "  (Hazlo también en el navegador: agrega un tenis y presiona 'Generar pedido'.)"
echo
echo "  En Grafana:"
echo "   • Dashboard Aplicación: sube 'Errores 5xx' y baja 'Targets UP'."
echo "   • Panel 'Logs ERROR de la tienda' (abajo): abre una línea → 'Ver traza en Tempo'."
echo "   • O directo a la traza de esta compra:"
echo "     $(enlace_traza "$TRACE")"
pausa

titulo "3. Esperando la alerta (Prometheus evalúa cada 15 s; for: 30s)"
until [[ "$(alerta MicroservicioCaido svc-inventario)" == "firing" ]]; do sleep 3; done
echo "  🔥 MicroservicioCaido disparada a los $(( $(ahora) - T0 )) s de la falla → llega a Telegram en ~10 s"
echo "     (Errores5xxAltos llega poco después: el síntoma, además de la causa)"
pausa

titulo "4. Reparamos (otro commit) y esperamos el ✅ RESUELTA"
replicas_git 1 "demo: svc-inventario de vuelta"
T1=$(ahora)
k "kubectl -n tienda rollout status deploy/svc-inventario --timeout=180s" | sed 's/^/  /'
echo "  ✅ inventario de vuelta en $(( $(ahora) - T1 )) s"
until [[ -z "$(alerta MicroservicioCaido svc-inventario)" ]]; do sleep 3; done
echo "  ✅ MicroservicioCaido resuelta → '✅ RESUELTA' llega a Telegram en ≤ 30 s"
echo
echo "  ⏱️  Detección (falla → alerta): ver paso 3.  Recuperación total: $(( $(ahora) - T0 )) s"
echo "  Errores5xxAltos se resuelve unos minutos después: mide los errores de los últimos 5 min."
rm -f "$J"
