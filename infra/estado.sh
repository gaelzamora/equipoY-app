#!/usr/bin/env bash
# Revisión rápida de AcaSneakers desde el Mac. SOLO LECTURA: no cambia nada.
# Úsalo después de encender las VMs y antes de cada ensayo o de la demo:
#   ./equipoY-app/infra/estado.sh
set -uo pipefail

MASTER="gaelzamora@192.168.14.128"
IP="192.168.14.130"
SSH="ssh -o BatchMode=yes -o ConnectTimeout=5 ${MASTER}"
bien() { printf '  ✅ %s\n' "$*"; }
mal()  { printf '  ❌ %s\n' "$*"; }
espera() { printf '  ⏳ %s\n' "$*"; }

echo "1. Máquinas virtuales"
for n in 192.168.14.128:master 192.168.14.130:worker01 192.168.14.12:worker02; do
  ip="${n%%:*}"; nombre="${n#*:}"
  ping -c1 -t2 "$ip" >/dev/null 2>&1 && bien "${nombre} (${ip}) encendida" || mal "${nombre} (${ip}) no responde: ¿la VM está encendida?"
done

echo "2. Kubernetes (nodos)"
NODOS="$($SSH 'kubectl get nodes --no-headers' 2>/dev/null)" || { mal "no hay respuesta del master (¿sigue arrancando? espera 2 min)"; exit 1; }
while read -r nombre estado _; do
  [[ "$estado" == "Ready" ]] && bien "${nombre} Ready" || espera "${nombre} ${estado} (espera 1-2 min)"
done <<< "$NODOS"

echo "3. Argo CD (lo desplegado = lo que dice Git)"
$SSH 'kubectl -n argocd get applications --no-headers -o custom-columns=N:.metadata.name,S:.status.sync.status,H:.status.health.status' 2>/dev/null |
while read -r app sync salud; do
  [[ "$sync" == "Synced" && "$salud" == "Healthy" ]] && bien "${app} Synced/Healthy" || espera "${app} ${sync}/${salud}"
done

echo "4. Pods con problemas"
PROBLEMAS="$($SSH "kubectl get pods -A --no-headers | awk '\$1 != \"bootcamp\" && \$4 != \"Completed\" { split(\$3, a, \"/\"); if (a[1] != a[2] || \$4 != \"Running\") print \"     \" \$1 \"/\" \$2 \" \" \$3 \" \" \$4 }'" 2>/dev/null)"
[[ -z "$PROBLEMAS" ]] && bien "ninguno" || { espera "todavía arrancando o con error:"; echo "$PROBLEMAS"; }

echo "5. Sitios web"
for s in equipoy:Tienda argocd.equipoy:"Argo CD" grafana.equipoy:Grafana prometheus.equipoy:Prometheus \
         alertmanager.equipoy:Alertmanager tekton.equipoy:"Tekton Dashboard"; do
  host="${s%%:*}"; nombre="${s#*:}"; url="http://${host}.${IP}.nip.io/"
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$url")"
  [[ "$code" =~ ^(200|302)$ ]] && bien "${nombre}: ${url}" || mal "${nombre}: ${url} (HTTP ${code})"
done

echo "6. Relojes (deben coincidir con el Mac: $(date +%H:%M:%S))"
for ip in 192.168.14.128 192.168.14.130 192.168.14.12; do
  h="$(ssh -o BatchMode=yes -o ConnectTimeout=5 "gaelzamora@${ip}" 'date +%s' 2>/dev/null)"
  [[ -n "$h" ]] || continue
  d=$(( h - $(date +%s) )); d=${d#-}
  (( d <= 5 )) && bien "${ip} sincronizado" || mal "${ip} desfasado ${d} s (espera 1 min; chrony lo corrige)"
done

echo "7. Webhook de GitHub (túnel cloudflared)"
URL="$($SSH "kubectl -n ci logs deploy/tunel-webhook 2>/dev/null | grep -oE 'https://[a-z0-9-]+\.trycloudflare\.com' | tail -1" 2>/dev/null)"
LISTO="$($SSH "kubectl -n ci get pods -l app=tunel-webhook -o jsonpath='{.items[0].status.containerStatuses[0].ready}'" 2>/dev/null)"
if [[ -z "$URL" ]]; then
  espera "el túnel aún no tiene URL"
else
  # Prueba real de punta a punta: internet -> Cloudflare -> túnel -> EventListener.
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 -X POST -H 'Content-Type: application/json' -d '{}' "$URL")"
  if [[ "$LISTO" == "true" && "$code" =~ ^(202|400|401|403)$ ]]; then
    bien "túnel funcionando: ${URL}"
  else
    mal "túnel caído (pod listo=${LISTO:-?}, HTTP ${code}). Cloudflare lo cerró; se reinicia solo en ~3 min con URL NUEVA."
  fi
  echo "     Esta URL debe ser la misma que en GitHub (equipoY-app → Settings → Webhooks)."
  echo "     Cambia cada vez que se reinicia el túnel: si no coincide, edítala ahí y usa \"Redeliver\"."
fi
