#!/usr/bin/env bash
# Servidor NFS en el master, sobre un disco virtual DEDICADO (el que agregas en Fusion).
#
# Uso: sudo ./04-nfs-servidor.sh /dev/nvme0n2      (identifica el disco con: lsblk)
#
# Usa un disco aparte para que (a) un NFS lleno no tumbe etcd en el disco raíz y
# (b) la alerta "disco NFS > 80%" mida algo real.
# Seguro de repetir: si /srv/nfs ya está montado, no formatea nada.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
[[ $EUID -eq 0 ]] || { echo "Ejecuta como root (sudo)."; exit 1; }
[[ $# -eq 1 ]] || { echo "Uso: $0 <disco>   ej. $0 /dev/nvme0n2  (ver lsblk)"; exit 1; }
DISK="$1"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/nodes.env"
: "${NFS_PATH:?Falta NFS_PATH en nodes.env}" "${NFS_CLIENTS:?Falta NFS_CLIENTS en nodes.env}"
MOUNT=/srv/nfs

dnf install -y nfs-utils xfsprogs

if findmnt -n "$MOUNT" >/dev/null; then
  echo ">>> ${MOUNT} ya está montado; no se formatea."
else
  [[ -b "$DISK" ]] || { echo "${DISK} no es un disco."; exit 1; }
  # Protección: solo se formatea un disco vacío (sin particiones ni sistema de archivos).
  if [[ "$(lsblk -n "$DISK" | wc -l)" -gt 1 ]] || blkid "$DISK" >/dev/null 2>&1; then
    echo "${DISK} tiene particiones o un sistema de archivos. No lo toco."
    lsblk -f "$DISK"
    exit 1
  fi
  echo ">>> Formateando ${DISK} (XFS) y montándolo en ${MOUNT}"
  mkfs.xfs -L nfsdata "$DISK"
  mkdir -p "$MOUNT"
  UUID="$(blkid -s UUID -o value "$DISK")"
  grep -q "$UUID" /etc/fstab || echo "UUID=${UUID} ${MOUNT} xfs defaults,nofail 0 0" >> /etc/fstab
  systemctl daemon-reload
  mount "$MOUNT"
fi

mkdir -p "$NFS_PATH"
chmod 0777 "$NFS_PATH"

# no_root_squash: el provisioner crea subdirectorios como root, y PostgreSQL necesita
# hacer chown de su directorio de datos. Exportado solo a la red NAT del Mac.
mkdir -p /etc/exports.d
cat > /etc/exports.d/k8s.exports <<EOF
${NFS_PATH} ${NFS_CLIENTS}(rw,sync,no_subtree_check,no_root_squash)
EOF

if systemctl is-active -q firewalld; then
  firewall-cmd --permanent --add-service={nfs,rpc-bind,mountd}
  firewall-cmd --reload
fi

systemctl enable --now nfs-server
exportfs -rav

echo ">>> Verificación"
df -h "$MOUNT"
showmount -e localhost
