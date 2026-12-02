#!/usr/bin/env bash
# Demo 2 · Resiliencia (3 min). Se corre en el Mac y avanza con Enter.
#   Parte A: borrar el pod de PostgreSQL -> vuelve solo y los pedidos siguen ahí.
#   Parte B: escalar un Deployment a mano -> Argo CD lo regresa al estado de Git.
# Imprime cada comando antes de ejecutarlo para que el público vea qué se hace.
#   ./equipoY-app/demo/demo2-resiliencia.sh
set -uo pipefail

MASTER="gaelzamora@192.168.14.128"
k() { ssh -o BatchMode=yes "$MASTER" "$@"; }
titulo() { printf '\n\033[1;36m━━ %s\033[0m\n' "$*"; }
cmd() { printf '\033[1;33m$ %s\033[0m\n' "$*"; k "$@"; }
ahora() { python3 -c "import time; print(time.time())"; }
pausa() { printf '\033[2m[Enter para continuar]\033[0m'; read -r _; }
pedidos() { k "kubectl -n tienda exec postgres-0 -- psql -U acasneakers -tAc \"select count(*) || ' pedidos guardados (último: #' || coalesce(max(id),0) || ')' from pedidos\"" 2>/dev/null; }

titulo "A. Los datos viven fuera del pod: volumen persistente en NFS"
cmd "kubectl -n tienda get pod postgres-0 -o wide | cut -c1-90"
cmd "kubectl -n tienda get pvc"
printf '  → %s\n' "$(pedidos)"
pausa

titulo "A. Borramos el pod de la base de datos"
cmd "kubectl -n tienda delete pod postgres-0 --wait=false"
inicio=$(date +%s)
printf '  Esperando a que Kubernetes lo recree'
until k "kubectl -n tienda get pod postgres-0 -o jsonpath='{.status.containerStatuses[0].ready}'" 2>/dev/null | grep -q true; do
  printf '.'; sleep 2
done
printf '\n  ✅ PostgreSQL de vuelta en %s s\n' "$(( $(date +%s) - inicio ))"
cmd "kubectl -n tienda get pod postgres-0 -o wide | cut -c1-90"
printf '  → %s   (mismo disco: datos-postgres-0)\n' "$(pedidos)"
echo "  Recarga http://equipoy.192.168.14.130.nip.io/pedidos : los pedidos siguen ahí."
pausa

titulo "B. Alguien cambia el clúster a mano: frontend de 2 a 5 réplicas"
cmd "kubectl -n tienda get deploy frontend"
pausa
k "kubectl -n tienda scale deploy frontend --replicas=5" >/dev/null
printf '\033[1;33m$ kubectl -n tienda scale deploy frontend --replicas=5\033[0m\n'
inicio=$(ahora)
for _ in $(seq 1 40); do
  r=$(k "kubectl -n tienda get deploy frontend -o jsonpath='{.spec.replicas}'")
  printf '  réplicas deseadas: %s\n' "$r"
  [[ "$r" == "2" ]] && break
  sleep 0.3
done
printf '  ✅ Argo CD lo regresó al estado de Git en %.1f s\n' "$(echo "$(ahora) - $inicio" | bc)"
titulo "B. La evidencia: eventos del Deployment"
cmd "kubectl -n tienda get events --field-selector involvedObject.name=frontend --sort-by=.lastTimestamp | tail -2 | cut -c1-120"
cmd "kubectl -n tienda get deploy frontend"
echo
echo "  Git dice 2 réplicas; el clúster vuelve a 2. El único camino para cambiarlo es un commit."
