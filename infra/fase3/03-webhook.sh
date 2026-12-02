#!/usr/bin/env bash
# Muestra los datos para configurar el webhook en GitHub (equipoY-app -> Settings -> Webhooks).
# Ejecutar en el master como gaelzamora:  ~/equipoY-app/infra/fase3/03-webhook.sh
#
# La URL del túnel (trycloudflare.com) cambia si el pod tunel-webhook se reinicia:
# vuelve a correr este script y actualiza la URL en GitHub ("Edit" en el webhook).
set -euo pipefail

URL="$(kubectl -n ci logs deploy/tunel-webhook 2>&1 | grep -oE 'https://[a-z0-9-]+\.trycloudflare\.com' | tail -1)"
[[ -n "$URL" ]] || { echo "Todavía no hay URL del túnel; espera unos segundos y reintenta."; exit 1; }

echo "Prueba del túnel (el EventListener debe responder; un 4xx es normal sin firma de GitHub):"
curl -s -o /dev/null -w "  HTTP %{http_code} desde ${URL}\n" -X POST -H 'Content-Type: application/json' -d '{}' "$URL" || true

cat <<EOF

En https://github.com/gaelzamora/equipoY-app/settings/hooks/new :
  Payload URL:   ${URL}
  Content type:  application/json
  Secret:        $(kubectl -n ci get secret github-webhook -o jsonpath='{.data.secret}' | base64 -d)
  SSL:           Enable SSL verification
  Eventos:       Just the push event
  Active:        marcado

(El secreto valida la firma HMAC de cada entrega; no lo subas a Git.)
EOF
