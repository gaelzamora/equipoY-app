#!/usr/bin/env bash
# Checklist de la Fase 1 (rubro "Clúster", 10 pts). Ejecutar en el master como root.
#   sudo ./06-verificar.sh
# Crea una prueba temporal en el namespace fase1-prueba: PVC en NFS + 2 nginx en
# workers distintos + Ingress en nip.io. Al final la borra (salvo CONSERVAR=1).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/nodes.env"
export KUBECONFIG="${KUBECONFIG:-/etc/kubernetes/admin.conf}"
NS=fase1-prueba
HOST="prueba.${WORKER1_IP}.nip.io"
FALLAS=0
ok()   { printf '  [OK]    %s\n' "$*"; }
fail() { printf '  [FALLA] %s\n' "$*"; FALLAS=$((FALLAS+1)); }

echo "== 1. Nodos"
kubectl get nodes -o wide
READY="$(kubectl get nodes --no-headers | awk '$2=="Ready"' | wc -l)"
[[ "$READY" -ge 3 ]] && ok "${READY} nodos Ready" || fail "solo ${READY} nodos Ready (se requieren 3)"

echo "== 2. Pods de la plataforma que no están Running/Completed"
BAD="$(kubectl get pods -A --no-headers | awk '$1 ~ /^(kube-system|ingress-nginx|nfs-provisioner)$/ && $4!="Running" && $4!="Completed"')"
[[ -z "$BAD" ]] && ok "pods de kube-system, ingress-nginx y nfs-provisioner sanos" || { echo "$BAD"; fail "hay pods con problemas"; }
OTROS="$(kubectl get pods -A --no-headers | awk '$1 !~ /^(kube-system|ingress-nginx|nfs-provisioner|fase1-prueba)$/ && $4!="Running" && $4!="Completed"')"
[[ -n "$OTROS" ]] && { echo "  (aviso, no cuenta como falla) pods de otros namespaces sin arrancar:"; echo "$OTROS"; }

echo "== 2b. Calico no debe usar la red de las VMs (192.168.14.0/24)"
# El clúster de clase usa podSubnet 192.168.0.0/16, que CONTIENE la red NAT de Fusion.
BLOQUES="$(kubectl get blockaffinities.crd.projectcalico.org -o jsonpath='{range .items[*]}{.spec.cidr}{"\n"}{end}' 2>/dev/null)"
if grep -q '^192\.168\.14\.' <<<"$BLOQUES"; then
  fail "Calico asignó un bloque dentro de 192.168.14.0/24: $(grep '^192\.168\.14\.' <<<"$BLOQUES" | tr '\n' ' ')"
else
  ok "bloques de Calico fuera de la red de las VMs: $(tr '\n' ' ' <<<"$BLOQUES")"
fi

echo "== 3. StorageClass e IngressClass"
kubectl get sc nfs-client >/dev/null 2>&1 && ok "StorageClass nfs-client existe" || fail "falta StorageClass nfs-client"
kubectl get ingressclass nginx >/dev/null 2>&1 && ok "IngressClass nginx existe" || fail "falta IngressClass nginx"

echo "== 4. Namespaces"
for ns in tienda monitoring tekton-pipelines argocd; do
  kubectl get ns "$ns" >/dev/null 2>&1 && ok "namespace $ns" || fail "falta namespace $ns"
done

echo "== 5. Prueba integral: PVC en NFS + pods en ambos workers + Ingress"
kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
cat <<EOF | kubectl apply -n "$NS" -f - >/dev/null
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: datos}
spec:
  accessModes: [ReadWriteMany]
  resources: {requests: {storage: 10Mi}}
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: web}
spec:
  replicas: 2
  selector: {matchLabels: {app: web}}
  template:
    metadata: {labels: {app: web}}
    spec:
      topologySpreadConstraints:
        - {maxSkew: 1, topologyKey: kubernetes.io/hostname, whenUnsatisfiable: DoNotSchedule, labelSelector: {matchLabels: {app: web}}}
      initContainers:
        - name: escribe
          image: docker.io/library/busybox:1.36
          command: ["sh", "-c", "echo 'NFS + Ingress OK' > /datos/index.html"]
          volumeMounts: [{name: datos, mountPath: /datos}]
          resources: {requests: {cpu: 10m, memory: 16Mi}, limits: {memory: 32Mi}}
      containers:
        - name: nginx
          image: docker.io/library/nginx:1.27-alpine
          ports: [{containerPort: 80}]
          volumeMounts: [{name: datos, mountPath: /usr/share/nginx/html}]
          resources: {requests: {cpu: 10m, memory: 16Mi}, limits: {memory: 64Mi}}
      volumes:
        - {name: datos, persistentVolumeClaim: {claimName: datos}}
---
apiVersion: v1
kind: Service
metadata: {name: web}
spec:
  selector: {app: web}
  ports: [{port: 80, targetPort: 80}]
---
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata: {name: web}
spec:
  ingressClassName: nginx
  rules:
    - host: ${HOST}
      http:
        paths:
          - {path: /, pathType: Prefix, backend: {service: {name: web, port: {number: 80}}}}
EOF

if kubectl -n "$NS" wait --for=jsonpath='{.status.phase}'=Bound pvc/datos --timeout=90s >/dev/null; then
  ok "PVC Bound en NFS ($(kubectl -n "$NS" get pvc datos -o jsonpath='{.spec.volumeName}'))"
else
  fail "el PVC no pasó a Bound: kubectl -n $NS describe pvc datos; kubectl -n nfs-provisioner logs deploy/nfs-provisioner-nfs-subdir-external-provisioner"
fi
if kubectl -n "$NS" rollout status deploy/web --timeout=180s >/dev/null; then
  NODES="$(kubectl -n "$NS" get pods -l app=web -o jsonpath='{range .items[*]}{.spec.nodeName}{" "}{end}')"
  ok "2 réplicas Running en: ${NODES}"
else
  fail "el Deployment de prueba no arrancó: kubectl -n $NS get pods -o wide; kubectl -n $NS describe pods"
fi

sleep 5
for ip in "$WORKER1_IP" "$WORKER2_IP"; do
  for _ in 1 2 3; do
    OUT="$(curl -s --max-time 5 -H "Host: ${HOST}" "http://${ip}/")"
    [[ "$OUT" == "NFS + Ingress OK" ]] || break
  done
  [[ "$OUT" == "NFS + Ingress OK" ]] && ok "Ingress responde en ${ip}:80 (red de pods entre nodos OK)" \
    || fail "Ingress no responde en ${ip}:80 (¿firewalld activo? ¿pod del controller en ese nodo?)"
done
echo "  Desde el Mac abre: http://${HOST}/"

echo "== 6. Disco NFS"
ssh_df="$(df -h /srv/nfs 2>/dev/null | tail -1)"
[[ -n "$ssh_df" ]] && ok "NFS montado: ${ssh_df}" || fail "/srv/nfs no está montado en este nodo"

if [[ "${CONSERVAR:-0}" != "1" ]]; then
  kubectl delete namespace "$NS" --wait=false >/dev/null
  echo "(prueba borrada; usa CONSERVAR=1 para dejarla y abrirla desde el Mac)"
fi

echo
[[ "$FALLAS" -eq 0 ]] && echo "FASE 1 COMPLETA" || echo "FASE 1 CON ${FALLAS} FALLA(S)"
exit "$FALLAS"
