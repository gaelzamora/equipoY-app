#!/usr/bin/env bash
# Reemplaza los marcadores de los dos repos con tus datos reales. Se corre UNA vez en el Mac.
#
# Uso (desde la carpeta que contiene equipoY-app/ y equipoY-gitops/):
#   ./equipoY-app/infra/configurar-placeholders.sh <usuario-dockerhub> <usuario-github> <IP-worker1>
# Ejemplo:
#   ./equipoY-app/infra/configurar-placeholders.sh gaelzamora gaelzamora 192.168.14.130
#
# Marcadores: DOCKERHUB_USER, GITHUB_USER, WORKER1_IP. Ninguno es secreto.
set -euo pipefail

[[ $# -eq 3 ]] || { sed -n '4,7p' "$0"; exit 1; }
DH="$1"; GH="$2"; IP="$3"
[[ "$DH" =~ ^[a-z0-9]+([._-][a-z0-9]+)*$ ]] || { echo "Usuario de Docker Hub inválido (solo minúsculas, números, . _ -)"; exit 1; }
[[ "$GH" =~ ^[A-Za-z0-9-]+$ ]] || { echo "Usuario de GitHub inválido"; exit 1; }
[[ "$IP" =~ ^192\.168\.14\.[0-9]{1,3}$ ]] || { echo "La IP debe ser la de worker1 en 192.168.14.0/24"; exit 1; }

RAIZ="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$RAIZ"
[[ -d equipoY-app && -d equipoY-gitops ]] || { echo "No encuentro equipoY-app/ y equipoY-gitops/ en ${RAIZ}"; exit 1; }

ARCHIVOS="$(grep -rlE 'DOCKERHUB_USER|GITHUB_USER|WORKER1_IP' equipoY-app equipoY-gitops \
  --exclude-dir=.git --exclude=configurar-placeholders.sh --exclude='nodes.env*' --exclude='*.sh' || true)"
[[ -n "$ARCHIVOS" ]] || { echo "No quedan marcadores por reemplazar."; exit 0; }

for f in $ARCHIVOS; do
  sed -i.bak -e "s/DOCKERHUB_USER/${DH}/g" -e "s/GITHUB_USER/${GH}/g" -e "s/WORKER1_IP/${IP}/g" "$f"
  rm -f "${f}.bak"
  echo "actualizado: $f"
done
echo
echo "Tienda:  http://equipoy.${IP}.nip.io"
echo "Imágenes: docker.io/${DH}/acasneakers-<servicio>"
