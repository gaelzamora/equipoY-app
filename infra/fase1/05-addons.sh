#!/usr/bin/env bash
# Bootstrap del clúster (único lugar donde se permite instalar sin pasar por Git):
# Helm, aprovisionador NFS + StorageClass por defecto, ingress-nginx y namespaces.
#
# Ejecutar en el MASTER, como root, después de 04-nfs-servidor.sh y con los 3 nodos Ready.
#   sudo ./05-addons.sh
# Seguro de repetir (helm upgrade --install).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
[[ $EUID -eq 0 ]] || { echo "Ejecuta como root (sudo)."; exit 1; }
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/nodes.env"
: "${NFS_IP:?Falta NFS_IP}" "${NFS_PATH:?Falta NFS_PATH}"
export KUBECONFIG="${KUBECONFIG:-/etc/kubernetes/admin.conf}"
# sudo en Rocky usa un PATH reducido (secure_path) sin /usr/local/bin, donde queda helm.
export PATH="/usr/local/bin:${PATH}"

# Versiones fijadas (compatibles con Kubernetes 1.30; ver README-fase1.md)
HELM_VERSION="v3.22.1"
NFS_CHART_VERSION="4.0.18"          # imagen nfs-subdir-external-provisioner v4.0.2 (arm64 OK)
INGRESS_CHART_VERSION="4.14.5"      # controller v1.14.5, probado en 1.30-1.34 (arm64 OK)

log() { printf '\n>>> %s\n' "$*"; }

log "1. Helm ${HELM_VERSION}"
if ! command -v helm >/dev/null || [[ "$(helm version --template '{{.Version}}')" != "$HELM_VERSION" ]]; then
  case "$(uname -m)" in aarch64) ARCH=arm64 ;; x86_64) ARCH=amd64 ;; *) echo "Arquitectura no soportada"; exit 1 ;; esac
  TMP="$(mktemp -d)"
  TGZ="helm-${HELM_VERSION}-linux-${ARCH}.tar.gz"
  curl -fsSL -o "${TMP}/${TGZ}" "https://get.helm.sh/${TGZ}"
  curl -fsSL -o "${TMP}/${TGZ}.sha256sum" "https://get.helm.sh/${TGZ}.sha256sum"
  (cd "$TMP" && sha256sum -c "${TGZ}.sha256sum")
  tar -xzf "${TMP}/${TGZ}" -C "$TMP"
  install -m 0755 "${TMP}/linux-${ARCH}/helm" /usr/local/bin/helm
  rm -rf "$TMP"
fi
helm version --short

log "2. Namespaces de la plataforma"
for ns in tienda monitoring tekton-pipelines argocd; do
  kubectl create namespace "$ns" --dry-run=client -o yaml | kubectl apply -f -
done

log "3. Aprovisionador NFS dinámico + StorageClass nfs-client (por defecto)"
helm repo add nfs-subdir-external-provisioner https://kubernetes-sigs.github.io/nfs-subdir-external-provisioner/ >/dev/null 2>&1 || true
helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx >/dev/null 2>&1 || true
helm repo update >/dev/null
helm upgrade --install nfs-provisioner nfs-subdir-external-provisioner/nfs-subdir-external-provisioner \
  --version "$NFS_CHART_VERSION" --namespace nfs-provisioner --create-namespace \
  --set nfs.server="$NFS_IP" \
  --set nfs.path="$NFS_PATH" \
  --set storageClass.name=nfs-client \
  --set storageClass.defaultClass=true \
  --set storageClass.archiveOnDelete=true \
  --set resources.requests.cpu=10m --set resources.requests.memory=32Mi \
  --set resources.limits.memory=64Mi \
  --wait --timeout 5m

OTHER_DEFAULTS="$(kubectl get sc -o jsonpath='{range .items[?(@.metadata.annotations.storageclass\.kubernetes\.io/is-default-class=="true")]}{.metadata.name}{"\n"}{end}' | grep -v '^nfs-client$' || true)"
if [[ -n "$OTHER_DEFAULTS" ]]; then
  echo "Aviso: hay otro StorageClass marcado por defecto: ${OTHER_DEFAULTS}"
  echo "       Con dos 'default' los PVC sin storageClassName quedan ambiguos. Quítale la marca con:"
  echo "       kubectl annotate sc <nombre> storageclass.kubernetes.io/is-default-class=false --overwrite"
fi

log "4. ingress-nginx (DaemonSet con hostNetwork en los workers)"
EXISTING_CLASS="$(kubectl get ingressclass -o name 2>/dev/null || true)"
if [[ -n "$EXISTING_CLASS" ]] && ! helm status ingress-nginx -n ingress-nginx >/dev/null 2>&1; then
  echo "Ya existe un Ingress controller que no instaló este script: ${EXISTING_CLASS}"
  echo "No instalo otro para evitar dos controladores peleando por los puertos 80/443."
  echo "Mándame: kubectl get ingressclass,pods -A -o wide | grep -i ingress"
else
  helm upgrade --install ingress-nginx ingress-nginx/ingress-nginx \
    --version "$INGRESS_CHART_VERSION" --namespace ingress-nginx --create-namespace \
    -f "${SCRIPT_DIR}/ingress-nginx-values.yaml" \
    --wait --timeout 10m
fi

log "Resumen"
kubectl get nodes -o wide
kubectl get sc
kubectl get ingressclass
kubectl -n ingress-nginx get pods -o wide
kubectl -n nfs-provisioner get pods -o wide
