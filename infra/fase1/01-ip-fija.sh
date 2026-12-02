#!/usr/bin/env bash
# Fija la IP de un nodo en la red NAT de VMware Fusion (vmnet8, 192.168.14.0/24).
#
# Dos modos:
#   sudo ./01-ip-fija.sh                 # convierte la IP ACTUAL (de DHCP) en fija. No corta SSH.
#   sudo ./01-ip-fija.sh 192.168.14.12   # asigna una IP nueva (.3 a .127). Hazlo desde la CONSOLA.
#
# Master y Worker1 usan el primer modo: su IP no puede cambiar porque el clúster ya
# existe y los certificados de kubeadm están ligados a ella. Worker2 usa el segundo.
set -euo pipefail

[[ $EUID -eq 0 ]] || { echo "Ejecuta como root (sudo)."; exit 1; }
PREFIX=24
GATEWAY="192.168.14.2"   # NAT de Fusion: gateway en .2 (vmnet8/nat.conf del Mac)
# DNS públicos en lugar del DNS del NAT de Fusion (.2): ese proxy devuelve paquetes
# malformados a las consultas con EDNS, que es lo que usan los programas en Go
# (containerd, kubelet, CoreDNS, Argo CD, Tekton). dnf sí funciona porque glibc no usa EDNS.
DNS="1.1.1.1 8.8.8.8"

DEV="$(ip route show default | awk '{print $5; exit}')"
[[ -n "$DEV" ]] || { echo "No hay ruta por defecto; ¿el adaptador de red está conectado?"; exit 1; }
CON="$(nmcli -g GENERAL.CONNECTION device show "$DEV")"
CURRENT="$(ip -4 -o addr show "$DEV" | awk '{print $4}' | cut -d/ -f1 | head -1)"

IP="${1:-$CURRENT}"
[[ "$IP" =~ ^192\.168\.14\.([0-9]{1,3})$ ]] || { echo "La IP debe estar en 192.168.14.0/24 (recibí: $IP)"; exit 1; }
LAST="${BASH_REMATCH[1]}"

if (( LAST >= 128 )); then
  if [[ "$IP" != "$CURRENT" ]]; then
    echo "Una IP NUEVA debe ir entre .3 y .127: de .128 a .254 es el rango DHCP de Fusion."
    exit 1
  fi
  echo "Aviso: ${IP} está dentro del rango DHCP. Se conserva porque es la IP actual del nodo."
  echo "       Mantén apagadas Examen01 y Examen1 para que el DHCP no se la dé a otra VM."
fi
(( LAST >= 3 )) || { echo "Usa .3 o mayor (.1 es el Mac y .2 el gateway)."; exit 1; }

echo "Interfaz: ${DEV}  Conexión: ${CON}  ${CURRENT} -> ${IP}/${PREFIX} (fija)"
nmcli con mod "$CON" ipv4.method manual ipv4.addresses "${IP}/${PREFIX}" \
  ipv4.gateway "$GATEWAY" ipv4.dns "$DNS" ipv4.ignore-auto-dns yes connection.autoconnect yes
nmcli con up "$CON" >/dev/null
sleep 2

ip -br -4 addr show "$DEV"
echo "resolv.conf: $(grep -E '^nameserver' /etc/resolv.conf | tr '\n' ' ')"
ping -c 2 -W 2 "$GATEWAY" >/dev/null && echo "Gateway OK" || echo "FALLA: no hay gateway"
getent hosts registry.k8s.io >/dev/null && echo "DNS OK" || echo "FALLA: DNS no resuelve registry.k8s.io"
