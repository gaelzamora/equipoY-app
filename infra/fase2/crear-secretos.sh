#!/usr/bin/env bash
# Crea en el clúster los Secrets de la tienda. Nunca se suben a Git.
# Ejecutar en el master como root:  sudo ./crear-secretos.sh
#
# postgres-credenciales: contraseña aleatoria de 32 caracteres. Si el Secret ya existe
# NO se toca: PostgreSQL guarda la contraseña al inicializar el volumen, y cambiarla
# en el Secret dejaría a los servicios sin acceso a la base.
set -euo pipefail

export KUBECONFIG="${KUBECONFIG:-/etc/kubernetes/admin.conf}"
NS=tienda
kubectl get namespace "$NS" >/dev/null

if kubectl -n "$NS" get secret postgres-credenciales >/dev/null 2>&1; then
  echo "postgres-credenciales ya existe; no se modifica."
else
  PASS="$(openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | head -c 32)"
  kubectl -n "$NS" create secret generic postgres-credenciales --from-literal=password="$PASS"
  unset PASS
  echo "postgres-credenciales creado."
fi

kubectl -n "$NS" get secrets
