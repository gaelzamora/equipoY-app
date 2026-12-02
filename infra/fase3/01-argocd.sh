#!/usr/bin/env bash
# Bootstrap de Argo CD (único kubectl apply permitido para CD) y del patrón app-of-apps.
# Después de esto, todo cambio en el clúster entra por el repo equipoY-gitops.
#
# Ejecutar en el MASTER como root, con nodes.env en el mismo directorio:
#   sudo ./01-argocd.sh <usuario-github>
#
# Requisitos: repo público https://github.com/<usuario>/equipoY-gitops con apps/ y tienda/,
# y el Secret postgres-credenciales ya creado (infra/fase2/crear-secretos.sh).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
[[ $EUID -eq 0 ]] || { echo "Ejecuta como root (sudo)."; exit 1; }
[[ $# -eq 1 && "$1" =~ ^[A-Za-z0-9-]+$ ]] || { echo "Uso: $0 <usuario-github>"; exit 1; }
GH="$1"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/nodes.env"
export KUBECONFIG="${KUBECONFIG:-/etc/kubernetes/admin.conf}"
export PATH="/usr/local/bin:${PATH}"

ARGOCD_VERSION="v3.0.23"   # Argo CD 3.0: probado con Kubernetes 1.29-1.32 (clúster en 1.30.14)
REPO="https://github.com/${GH}/equipoY-gitops.git"
HOST="argocd.equipoy.${WORKER1_IP}.nip.io"
log() { printf '\n>>> %s\n' "$*"; }

log "0. Revisiones previas"
curl -fsS -o /dev/null "https://github.com/${GH}/equipoY-gitops" \
  || { echo "No encuentro ${REPO}. ¿Ya hiciste push y el repo es público?"; exit 1; }
kubectl -n tienda get secret postgres-credenciales >/dev/null 2>&1 \
  || { echo "Falta el Secret tienda/postgres-credenciales: corre primero crear-secretos.sh"; exit 1; }

log "1. Argo CD ${ARGOCD_VERSION}"
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
# server-side: los CRDs de Argo CD 3.x exceden el límite de la anotación de kubectl apply clásico.
kubectl apply -n argocd --server-side --force-conflicts \
  -f "https://raw.githubusercontent.com/argoproj/argo-cd/${ARGOCD_VERSION}/manifests/install.yaml"

log "2. Configuración"
# TLS lo termina el Ingress (HTTP en nip.io): el servidor de Argo CD responde sin TLS.
kubectl -n argocd patch configmap argocd-cmd-params-cm --type merge -p '{"data":{"server.insecure":"true"}}'
# Revisar Git cada 60 s (default 180 s) para que la demo de despliegue no espere 3 minutos.
kubectl -n argocd patch configmap argocd-cm --type merge -p '{"data":{"timeout.reconciliation":"60s"}}'

# Ahorro de RAM (16 GB en todo el Mac): sin SSO, sin notificaciones, sin ApplicationSets.
for d in argocd-dex-server argocd-notifications-controller argocd-applicationset-controller; do
  kubectl -n argocd scale deployment "$d" --replicas=0
done
kubectl -n argocd rollout restart deployment argocd-server deployment argocd-repo-server
kubectl -n argocd rollout restart statefulset argocd-application-controller

log "3. Ingress http://${HOST}"
cat <<EOF | kubectl apply -f -
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: argocd-server
  namespace: argocd
spec:
  ingressClassName: nginx
  rules:
    - host: ${HOST}
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: argocd-server
                port:
                  name: http
EOF

log "4. Esperando a que Argo CD esté listo"
kubectl -n argocd rollout status deployment argocd-server --timeout=5m
kubectl -n argocd rollout status deployment argocd-repo-server --timeout=5m
kubectl -n argocd rollout status statefulset argocd-application-controller --timeout=5m

log "5. App-of-apps: Application 'raiz' -> ${REPO} (carpeta apps/)"
# Es la misma definición que equipoY-gitops/apps/raiz.yaml: Argo CD la adopta y desde
# ahí se administra a sí misma desde Git.
cat <<EOF | kubectl apply -f -
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: raiz
  namespace: argocd
spec:
  project: default
  source:
    repoURL: ${REPO}
    targetRevision: main
    path: apps
  destination:
    server: https://kubernetes.default.svc
    namespace: argocd
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
EOF

log "Listo"
echo "Argo CD:   http://${HOST}"
echo "Usuario:   admin"
echo "Password:  $(kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d)"
echo "           (cámbiala en User Info -> Update password; no la subas a Git)"
echo
kubectl -n argocd get applications
