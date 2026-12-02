#!/usr/bin/env bash
# Bootstrap: publica la PRIMERA versión de las 4 imágenes desde el Mac, antes de que
# exista el pipeline de Tekton. A partir de la Fase 3 las imágenes las construye
# Tekton y este script ya no se usa.
#
# Requisitos: Docker Desktop abierto, `docker login` hecho, y el repo equipoY-app con
# al menos un commit (el tag de la imagen es el SHA de ese commit, igual que en Tekton).
#
# Uso (desde la carpeta que contiene equipoY-app/ y equipoY-gitops/):
#   ./equipoY-app/infra/fase2/publicar-imagenes-iniciales.sh <usuario-dockerhub>
set -euo pipefail

[[ $# -eq 1 ]] || { echo "Uso: $0 <usuario-dockerhub>"; exit 1; }
DH="$1"
RAIZ="$(cd "$(dirname "$0")/../../.." && pwd)"
APP="${RAIZ}/equipoY-app"
KUST="${RAIZ}/equipoY-gitops/tienda/kustomization.yaml"

docker info >/dev/null 2>&1 || { echo "Docker Desktop no está corriendo."; exit 1; }
SHA="$(git -C "$APP" rev-parse HEAD)"
[[ -z "$(git -C "$APP" status --porcelain -- frontend svc-*)" ]] \
  || { echo "Hay cambios sin commit en los servicios; haz commit primero para que el tag = SHA sea real."; exit 1; }

# El clúster es ARM64 (VMs de VMware Fusion en Apple Silicon): se construye nativo.
for s in frontend svc-catalogo svc-carrito svc-inventario; do
  IMG="docker.io/${DH}/acasneakers-${s}:${SHA}"
  echo ">>> ${IMG}"
  docker buildx build --platform linux/arm64 --push \
    --build-arg "APP_VERSION=${SHA}" \
    -t "$IMG" -f "${APP}/${s}/Containerfile" "${APP}/${s}"
  # Actualiza newTag del bloque de esta imagen en la kustomization (lo mismo que hará Tekton).
  sed -i.bak "/name: acasneakers\/${s}$/,/newTag:/ s/newTag: .*/newTag: ${SHA}/" "$KUST"
  rm -f "${KUST}.bak"
done

echo
grep -A2 'name: acasneakers/' "$KUST"
echo
echo "Ahora haz commit y push de equipoY-gitops para que Argo CD despliegue esta versión."
