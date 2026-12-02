#!/usr/bin/env bash
# Cambia el túnel del webhook a ngrok (dominio fijo). Ejecutar en el master como gaelzamora:
#   ssh -t gaelzamora@192.168.14.128 'git -C ~/equipoY-app pull -q && ~/equipoY-app/infra/fase3/05-tunel-ngrok.sh'
#
# Antes: cuenta gratis en https://dashboard.ngrok.com/signup y de ahí copia
#   - el Authtoken (menú "Your Authtoken")
#   - tu dominio gratuito (menú "Domains", algo como xxxx-yyyy.ngrok-free.app)
set -euo pipefail
RAIZ="$(cd "$(dirname "$0")/../.." && pwd)"

if kubectl -n ci get secret ngrok >/dev/null 2>&1; then
  echo "El Secret ci/ngrok ya existe; se reutiliza (bórralo con 'kubectl -n ci delete secret ngrok' para cambiarlo)."
else
  read -rsp "Authtoken de ngrok (no se mostrará): " TOKEN; echo
  read -rp  "Tu dominio de ngrok (ej. abcd-1234.ngrok-free.app): " DOMINIO
  DOMINIO="${DOMINIO#https://}"; DOMINIO="${DOMINIO%/}"
  [[ "$DOMINIO" =~ ^[a-z0-9.-]+\.ngrok(-free)?\.(app|dev)$ ]] || { echo "Ese dominio no parece de ngrok."; exit 1; }
  kubectl -n ci create secret generic ngrok --from-literal=authtoken="$TOKEN" --from-literal=url="https://${DOMINIO}"
  unset TOKEN
fi

kubectl apply -f "${RAIZ}/tekton/40-tunel-webhook.yaml"
kubectl -n ci rollout status deploy/tunel-webhook --timeout=120s
URL="$(kubectl -n ci get secret ngrok -o jsonpath='{.data.url}' | base64 -d)"

echo "Esperando a que ngrok publique ${URL} ..."
for _ in $(seq 1 20); do
  kubectl -n ci logs deploy/tunel-webhook | grep -q 'msg="started tunnel"' && break
  sleep 3
done
kubectl -n ci logs deploy/tunel-webhook | grep -E 'started tunnel|ERR|err=' | tail -3
code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 -X POST -H 'Content-Type: application/json' -d '{}' "$URL")"
echo "Prueba internet -> ngrok -> EventListener: HTTP ${code} (202 = OK)"
echo
echo "Último paso (una sola vez): GitHub -> equipoY-app -> Settings -> Webhooks -> Edit"
echo "  Payload URL: ${URL}"
