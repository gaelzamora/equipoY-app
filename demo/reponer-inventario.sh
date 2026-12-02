#!/usr/bin/env bash
# El tráfico simulado compra de verdad y el stock se acaba. Esto deja 8 pares por talla
# y vacía la caché de Redis. Úsalo antes de cada ensayo y antes de la presentación.
#   ./equipoY-app/demo/reponer-inventario.sh
set -euo pipefail
ssh -o BatchMode=yes gaelzamora@192.168.14.128 '
kubectl -n tienda exec postgres-0 -- psql -U acasneakers -tAc "update inventario set stock = 8" &&
kubectl -n tienda exec deploy/redis -- redis-cli flushdb'
echo "Inventario repuesto: 8 pares por talla en los 22 modelos."
