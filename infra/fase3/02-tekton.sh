#!/usr/bin/env bash
# Bootstrap de Tekton (Pipelines + Triggers + Dashboard) y del CI de AcaSneakers.
#
# Ejecutar en el MASTER como gaelzamora (sin sudo; usa ~/.kube/config), con el repo
# equipoY-app clonado en ~/equipoY-app:
#   ssh -t gaelzamora@192.168.14.128
#   git clone https://github.com/gaelzamora/equipoY-app.git ~/equipoY-app   (o git -C ~/equipoY-app pull)
#   ~/equipoY-app/infra/fase3/02-tekton.sh
#
# Pide por teclado (sin eco) el token de Docker Hub y el de GitHub: nunca se escriben
# en disco ni en Git, solo en Secrets del namespace ci.
set -euo pipefail

RAIZ="$(cd "$(dirname "$0")/../.." && pwd)"
TEKTON_DIR="${RAIZ}/tekton"
# shellcheck source=/dev/null
source "${RAIZ}/infra/fase1/nodes.env" 2>/dev/null || WORKER1_IP="192.168.14.130"

PIPELINES_VERSION="v1.18.0"   # LTS, requiere Kubernetes >= 1.28
TRIGGERS_VERSION="v0.38.0"    # requiere Kubernetes >= 1.28
DASHBOARD_VERSION="v0.74.0"   # punto extra: Tekton Dashboard expuesto (solo lectura)
REL="https://infra.tekton.dev/tekton-releases"
HOST_DASH="tekton.equipoy.${WORKER1_IP}.nip.io"
log() { printf '\n>>> %s\n' "$*"; }

[[ -d "$TEKTON_DIR" ]] || { echo "No encuentro ${TEKTON_DIR}"; exit 1; }
kubectl auth can-i create namespaces >/dev/null || { echo "kubectl no tiene permisos de administrador"; exit 1; }

log "1. Tekton Pipelines ${PIPELINES_VERSION}, Triggers ${TRIGGERS_VERSION}, Dashboard ${DASHBOARD_VERSION}"
kubectl apply -f "${REL}/pipeline/previous/${PIPELINES_VERSION}/release.yaml"
kubectl -n tekton-pipelines rollout status deploy/tekton-pipelines-webhook --timeout=5m
kubectl apply -f "${REL}/triggers/previous/${TRIGGERS_VERSION}/release.yaml"
kubectl -n tekton-pipelines rollout status deploy/tekton-triggers-webhook --timeout=5m
kubectl apply -f "${REL}/triggers/previous/${TRIGGERS_VERSION}/interceptors.yaml"
kubectl apply -f "${REL}/dashboard/previous/${DASHBOARD_VERSION}/release.yaml"

# Ahorro de RAM: el pipeline usa taskRef locales; no hace falta la resolución remota (Hub/Git/bundles).
kubectl -n tekton-pipelines-resolvers scale deployment tekton-pipelines-remote-resolvers --replicas=0 || true

cat <<EOF | kubectl apply -f -
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: tekton-dashboard
  namespace: tekton-pipelines
spec:
  ingressClassName: nginx
  rules:
    - host: ${HOST_DASH}
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: tekton-dashboard
                port:
                  number: 9097
EOF

for d in tekton-pipelines-controller tekton-pipelines-webhook tekton-triggers-controller \
         tekton-triggers-webhook tekton-triggers-core-interceptors tekton-dashboard; do
  kubectl -n tekton-pipelines rollout status "deploy/${d}" --timeout=5m
done

log "2. Namespace ci, ServiceAccounts y RBAC"
kubectl apply -f "${TEKTON_DIR}/00-namespace-rbac.yaml"

log "3. Secrets del CI (se escriben solo en el clúster)"
if kubectl -n ci get secret dockerhub >/dev/null 2>&1; then
  echo "dockerhub ya existe; no se modifica."
else
  read -rp  "Usuario de Docker Hub: " DH_USER
  read -rsp "Token de Docker Hub (Read & Write; no se mostrará): " DH_TOKEN; echo
  kubectl -n ci create secret docker-registry dockerhub \
    --docker-server=docker.io --docker-username="$DH_USER" --docker-password="$DH_TOKEN"
  unset DH_TOKEN
fi
if kubectl -n ci get secret github-token >/dev/null 2>&1; then
  echo "github-token ya existe; no se modifica."
else
  read -rsp "Token de GitHub (fine-grained, Contents RW en equipoY-gitops; no se mostrará): " GH_TOKEN; echo
  kubectl -n ci create secret generic github-token --from-literal=token="$GH_TOKEN"
  unset GH_TOKEN
fi
if kubectl -n ci get secret github-webhook >/dev/null 2>&1; then
  echo "github-webhook ya existe; no se modifica."
else
  kubectl -n ci create secret generic github-webhook \
    --from-literal=secret="$(openssl rand -hex 32)"
fi

log "4. Tasks, Pipeline, Triggers y túnel del webhook"
kubectl apply -f "${TEKTON_DIR}/10-task-clonar.yaml" -f "${TEKTON_DIR}/11-task-pruebas.yaml" \
  -f "${TEKTON_DIR}/12-task-construir.yaml" -f "${TEKTON_DIR}/13-task-actualizar-gitops.yaml"
kubectl apply -f "${TEKTON_DIR}/20-pipeline.yaml"
kubectl apply -f "${TEKTON_DIR}/30-triggers.yaml"
kubectl apply -f "${TEKTON_DIR}/40-tunel-webhook.yaml"
kubectl -n ci rollout status deploy/el-github --timeout=5m
kubectl -n ci rollout status deploy/tunel-webhook --timeout=5m

log "Listo"
kubectl -n ci get tasks,pipelines,eventlisteners,deploy
echo
echo "Tekton Dashboard: http://${HOST_DASH}"
echo "Siguiente: ${RAIZ}/infra/fase3/03-webhook.sh  (muestra la URL y el secreto para GitHub)"
