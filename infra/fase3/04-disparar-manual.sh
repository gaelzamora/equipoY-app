#!/usr/bin/env bash
# Plan B de la demo: si el webhook no llega (túnel caído), dispara el pipeline a mano
# para el último commit, con el mismo comportamiento que el webhook: compara con el
# commit anterior y solo construye los servicios que cambiaron.
# Se corre en el Mac, dentro del repo equipoY-app ya con push hecho:
#   ./infra/fase3/04-disparar-manual.sh
set -euo pipefail

cd "$(dirname "$0")/../.."
git fetch -q origin
DESPUES="$(git rev-parse origin/main)"
ANTES="$(git rev-parse origin/main~1)"
echo "Commit: $(git log -1 --format='%h %s' origin/main)  (compara con ${ANTES:0:7})"

ssh -o BatchMode=yes gaelzamora@192.168.14.128 "kubectl create -f -" <<EOF
apiVersion: tekton.dev/v1
kind: PipelineRun
metadata:
  generateName: acasneakers-ci-
  namespace: ci
  labels:
    acasneakers/commit: ${DESPUES}
    acasneakers/origen: manual
spec:
  pipelineRef:
    name: acasneakers-ci
  taskRunTemplate:
    serviceAccountName: tekton-ci
  timeouts:
    pipeline: 30m
  params:
    - {name: revision, value: ${DESPUES}}
    - {name: antes, value: ${ANTES}}
  workspaces:
    - name: fuente
      volumeClaimTemplate:
        spec:
          accessModes: [ReadWriteOnce]
          storageClassName: nfs-client
          resources:
            requests:
              storage: 1Gi
    - name: dockerconfig
      secret:
        secretName: dockerhub
EOF
echo "Síguelo en http://tekton.equipoy.192.168.14.130.nip.io"
