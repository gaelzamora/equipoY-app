#!/usr/bin/env bash
# Demo 1 · Despliegue automático (4 min). Se corre en el Mac y avanza con Enter.
# Cambio visible (el título del catálogo) -> commit -> PipelineRun en Tekton ->
# imagen nueva con tag = SHA -> commit en GitOps -> Argo CD sincroniza -> se ve en la tienda.
# Nadie toca el clúster: el script solo observa (y, si el webhook falla, usa el plan B).
#   ./equipoY-app/demo/demo1-despliegue.sh "Nueva colección de invierno"
set -uo pipefail

TEXTO="${1:-Nueva colección $(date +%H:%M)}"
case "$TEXTO" in *[\#\&\<\>\\/\"]*) echo "El texto no puede llevar # & < > / \\ ni comillas."; exit 1 ;; esac
RAIZ="$(cd "$(dirname "$0")/../.." && pwd)"
APP="${RAIZ}/equipoY-app"
TIENDA="http://equipoy.192.168.14.130.nip.io"
MASTER="gaelzamora@192.168.14.128"
k() { ssh -o BatchMode=yes "$MASTER" "$@"; }
titulo() { printf '\n\033[1;36m━━ %s\033[0m\n' "$*"; }
pausa() { printf '\033[2m[Enter para continuar]\033[0m'; read -r _; }
ahora() { python3 -c "import time; print(int(time.time()))"; }
h1() { curl -s --max-time 5 "$TIENDA/" | grep -o '<h1>[^<]*</h1>' | sed 's/<[^>]*>//g'; }
version() { curl -s --max-time 5 "$TIENDA/" | grep -oE 'versión [0-9a-f]+' | head -1; }

titulo "0. Revisión previa"
URL="$(k "kubectl -n ci logs deploy/tunel-webhook 2>/dev/null | grep -oE 'https://[a-z0-9-]+\.trycloudflare\.com' | tail -1")"
code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 -X POST -H 'Content-Type: application/json' -d '{}' "$URL")"
if [[ "$code" == "202" ]]; then echo "  ✅ túnel del webhook activo ($URL)"
else echo "  ⚠️  túnel no responde (HTTP $code): si el pipeline no arranca, el script usa el plan B."; fi
[[ -z "$(git -C "$APP" status --porcelain -- frontend)" ]] || { echo "  ❌ hay cambios sin commit en frontend/"; exit 1; }
git -C "$APP" pull -q --rebase

titulo "1. Lo que ve hoy el cliente"
echo "  Título:  $(h1)"
echo "  $(version)   (pie de página = SHA del commit desplegado)"
pausa

titulo "2. El desarrollador cambia el título y hace git push"
sed -i '' "s#<h1>[^<]*</h1>#<h1>${TEXTO}</h1>#" "${APP}/frontend/app/templates/index.html"
git -C "$APP" --no-pager diff --color -- frontend/app/templates/index.html | sed -n '5,9p'
git -C "$APP" commit -q -m "frontend: ${TEXTO}" -- frontend/app/templates/index.html
git -C "$APP" push -q
SHA="$(git -C "$APP" rev-parse HEAD)"
T0=$(ahora)
echo "  ✅ push hecho: ${SHA:0:7}"

titulo "3. GitHub avisa a Tekton (webhook) y arranca el pipeline"
PR=""
for _ in $(seq 1 15); do
  PR="$(k "kubectl -n ci get pipelineruns -l acasneakers/commit=${SHA} -o name 2>/dev/null | head -1")"
  [[ -n "$PR" ]] && break
  sleep 2
done
if [[ -z "$PR" ]]; then
  echo "  ⚠️  el webhook no llegó en 30 s: plan B (mismo pipeline, disparado a mano)"
  "${APP}/infra/fase3/04-disparar-manual.sh" >/dev/null
  sleep 3
  PR="$(k "kubectl -n ci get pipelineruns -l acasneakers/commit=${SHA} -o name | head -1")"
fi
echo "  PipelineRun: ${PR#*/}   →  http://tekton.equipoy.192.168.14.130.nip.io"
ANTERIOR=""
while :; do
  ESTADO="$(k "kubectl -n ci get ${PR} -o jsonpath='{.status.conditions[0].reason}'")"
  TAREAS="$(k "kubectl -n ci get taskruns -l tekton.dev/pipelineRun=${PR#*/} -o jsonpath='{range .items[*]}{.metadata.labels.tekton\.dev/pipelineTask}={.status.conditions[0].reason} {end}'")"
  [[ "$TAREAS" != "$ANTERIOR" ]] && { printf '  %3ss  %s\n' "$(( $(ahora) - T0 ))" "$TAREAS"; ANTERIOR="$TAREAS"; }
  [[ "$ESTADO" == "Succeeded" || "$ESTADO" == "Completed" ]] && break
  [[ "$ESTADO" == "Failed" || "$ESTADO" == "PipelineRunTimeout" ]] && { echo "  ❌ pipeline ${ESTADO}"; exit 1; }
  sleep 4
done
echo "  ✅ pipeline terminado en $(( $(ahora) - T0 )) s: pruebas OK e imagen frontend:${SHA:0:7} en Docker Hub"

titulo "4. Tekton escribió la versión nueva en el repo GitOps"
curl -s "https://api.github.com/repos/gaelzamora/equipoY-gitops/commits?per_page=1" | grep -m1 '"message"' | sed 's/^ */  /'

titulo "5. Argo CD ve el commit y despliega (sin kubectl apply)"
k "kubectl -n argocd annotate application tienda argocd.argoproj.io/refresh=normal --overwrite" >/dev/null  # = botón Refresh
until [[ "$(k "kubectl -n tienda get deploy frontend -o jsonpath='{.spec.template.spec.containers[0].image}'")" == *"${SHA}" ]]; do sleep 2; done
echo "  Argo CD aplicó la imagen ${SHA:0:7}; actualización progresiva (primero arranca el pod nuevo):"
k "kubectl -n tienda rollout status deploy/frontend --timeout=120s" | sed 's/^/  /'
until [[ "$(h1)" == "$TEXTO" ]]; do sleep 2; done

titulo "6. Resultado"
echo "  Título:  $(h1)"
echo "  $(version)"
echo "  ⏱️  Del git push a producción: $(( $(ahora) - T0 )) s, sin tocar el clúster."
