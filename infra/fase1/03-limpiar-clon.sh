#!/usr/bin/env bash
# Convierte un clon de Worker1 en un nodo limpio, listo para unirse como worker2.
#
# EJECÚTALO EN LA CONSOLA DE FUSION CON EL ADAPTADOR DE RED DESCONECTADO.
# Motivo: el clon arranca con el certificado y el nombre de k8s-worker01. Si tuviera
# red, su kubelet se presentaría ante el API server como worker1 y correría los
# pods de worker1 por duplicado.
#
# Uso: sudo ./03-limpiar-clon.sh k8s-worker02
set -euo pipefail

[[ $EUID -eq 0 ]] || { echo "Ejecuta como root (sudo)."; exit 1; }
[[ $# -eq 1 ]] || { echo "Uso: $0 <hostname-nuevo>"; exit 1; }
NEW="$1"

if ip route show default | grep -q . && [[ "${FORZAR:-0}" != "1" ]]; then
  echo "La VM tiene red. En Fusion: Configuración -> Adaptador de red -> desmarca"
  echo "'Conectar adaptador de red' y vuelve a correr este script."
  exit 1
fi

echo ">>> Deteniendo kubelet y borrando la identidad de Kubernetes heredada"
systemctl stop kubelet 2>/dev/null || true
kubeadm reset -f 2>/dev/null || true
# Calico guarda el nombre del nodo aquí; si queda, worker2 se haría pasar por worker1.
rm -rf /etc/cni/net.d /var/lib/calico /var/run/calico /var/lib/cni

echo ">>> machine-id nuevo"
rm -f /etc/machine-id
systemd-machine-id-setup

echo ">>> Llaves SSH de host nuevas (sshd las regenera al arrancar)"
rm -f /etc/ssh/ssh_host_*

echo ">>> Hostname: ${NEW}"
hostnamectl set-hostname "$NEW"

if command -v podman >/dev/null 2>&1; then
  echo ">>> Deteniendo contenedores de podman heredados (no se borran)"
  podman stop -a 2>/dev/null || true
fi

cat <<EOF

Listo. Siguientes pasos:
  1. sudo poweroff
  2. En Fusion, vuelve a marcar 'Conectar adaptador de red' y enciende la VM.
  3. Desde la consola: sudo ./01-ip-fija.sh ${WORKER2_IP:-192.168.14.12}
  4. sudo ./02-preparar-nodo.sh ${NEW}
EOF
