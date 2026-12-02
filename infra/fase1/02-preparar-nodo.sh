#!/usr/bin/env bash
# Prepara un nodo Rocky Linux 9 o 10 (aarch64 o x86_64) para kubeadm + containerd.
# Probado para el caso del proyecto: Rocky 10.2 aarch64 en VMware Fusion (Apple Silicon).
# Idempotente: se puede volver a ejecutar en nodos ya preparados para alinearlos.
#
# Uso (como root, con nodes.env en el mismo directorio):
#   sudo ./02-preparar-nodo.sh <hostname-de-este-nodo>
# Ejemplo:
#   sudo ./02-preparar-nodo.sh k8s-worker02
#
# Se corre en los 3 nodos para dejarlos iguales (en master y worker1 con su
# hostname actual). No ejecuta kubeadm init/join.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
[[ $EUID -eq 0 ]] || { echo "Ejecuta como root (sudo)."; exit 1; }
[[ $# -eq 1 ]] || { echo "Uso: $0 <hostname-de-este-nodo>"; exit 1; }
THIS_HOST="$1"

[[ -f "${SCRIPT_DIR}/nodes.env" ]] || { echo "Falta ${SCRIPT_DIR}/nodes.env (copia nodes.env.example)."; exit 1; }
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/nodes.env"

for v in K8S_VERSION MASTER_NAME MASTER_IP WORKER1_NAME WORKER1_IP WORKER2_NAME WORKER2_IP NFS_NAME NFS_IP; do
  [[ -n "${!v:-}" ]] || { echo "Falta el valor de $v en nodes.env"; exit 1; }
done
[[ "$K8S_VERSION" =~ ^1\.[0-9]+\.[0-9]+$ ]] || { echo "K8S_VERSION debe tener formato X.Y.Z (ej. 1.35.11)"; exit 1; }
K8S_MINOR="v${K8S_VERSION%.*}"   # 1.35.11 -> v1.35

log() { printf '\n>>> %s\n' "$*"; }

OS_ID="$(. /etc/os-release; echo "$ID")"
OS_MAJOR="$(. /etc/os-release; echo "${VERSION_ID%%.*}")"
[[ "$OS_ID" == "rocky" && ( "$OS_MAJOR" == "9" || "$OS_MAJOR" == "10" ) ]] \
  || { echo "Este script espera Rocky Linux 9 o 10 (detectado: ${OS_ID} ${OS_MAJOR})."; exit 1; }
echo "Sistema: Rocky ${OS_MAJOR} $(uname -m)"

# Protección: no cambiar de versión un kubelet ya instalado. Cambiar de versión
# en un nodo que ya pertenece a un clúster se hace con `kubeadm upgrade`, no así.
if rpm -q kubelet >/dev/null 2>&1; then
  INSTALLED="$(rpm -q --qf '%{VERSION}' kubelet)"
  if [[ "$INSTALLED" != "$K8S_VERSION" ]]; then
    echo "kubelet ${INSTALLED} ya está instalado y nodes.env pide ${K8S_VERSION}."
    echo "Decide primero si se reutiliza el clúster (usa ${INSTALLED}) o se reinstala (kubeadm reset + dnf remove)."
    exit 1
  fi
fi

# Protección: en un nodo ya unido al clúster el hostname es el nombre del Node.
# Cambiarlo deja al kubelet sin identidad.
if [[ -f /etc/kubernetes/kubelet.conf && "$(hostnamectl --static)" != "$THIS_HOST" ]]; then
  echo "Este nodo ya pertenece al clúster como '$(hostnamectl --static)' y pediste '${THIS_HOST}'."
  echo "Usa el nombre actual (y ajusta nodes.env) en lugar de renombrarlo."
  exit 1
fi

log "1. Hostname y /etc/hosts"
hostnamectl set-hostname "$THIS_HOST"
sed -i '/# BEGIN k8s-proyecto/,/# END k8s-proyecto/d' /etc/hosts
OLD="$(grep -nwE "${MASTER_NAME}|${WORKER1_NAME}|${WORKER2_NAME}|${NFS_NAME}" /etc/hosts | grep -v '^[0-9]*:\s*#' || true)"
if [[ -n "$OLD" ]]; then
  echo "Aviso: /etc/hosts ya tenía estas entradas (de la guía de clase). Si alguna IP no"
  echo "coincide con nodes.env, bórrala a mano: gana la primera línea que aparece."
  echo "$OLD"
fi
cat >> /etc/hosts <<EOF
# BEGIN k8s-proyecto
${MASTER_IP} ${MASTER_NAME}
${WORKER1_IP} ${WORKER1_NAME}
${WORKER2_IP} ${WORKER2_NAME}
${NFS_IP} ${NFS_NAME}
# END k8s-proyecto
EOF

log "2. Paquetes base (nfs-utils es obligatorio: el kubelet monta los PV NFS)"
dnf install -y conntrack-tools socat nfs-utils chrony
dnf install -y iproute-tc || echo "Aviso: iproute-tc no disponible (opcional)."
# Al suspender una VM de Fusion el reloj se queda horas atrás. Por defecto chrony solo
# "salta" la hora en los primeros 3 ajustes y después la corrige lentamente (horas).
# makestep 1.0 -1: si el desfase pasa de 1 s, salta siempre. Sin esto Prometheus,
# Alertmanager, Loki y Tempo registran datos con horas de diferencia.
sed -i 's/^makestep .*/makestep 1.0 -1/' /etc/chrony.conf
systemctl enable chronyd
systemctl restart chronyd
sleep 2
chronyc makestep >/dev/null || true

log "3. Desactivar swap (el kubelet no arranca con swap activa por defecto)"
swapoff -a
sed -ri '/^[^#].*\sswap\s/ s/^/#/' /etc/fstab

log "4. SELinux en modo permissive"
# Justificación: la guía oficial de kubeadm lo indica para que los contenedores
# accedan al sistema de archivos del host. Lo necesitan Calico, node-exporter y
# Fluent Bit (lee /var/log/pods). Permissive sigue registrando violaciones en
# /var/log/audit/audit.log, así que no se pierde visibilidad.
setenforce 0 2>/dev/null || true
sed -i 's/^SELINUX=enforcing/SELINUX=permissive/' /etc/selinux/config

log "5. firewalld desactivado"
# Justificación: Calico pide desactivar firewalld porque ambos reescriben
# iptables/nftables y firewalld puede borrar reglas de Calico y kube-proxy.
# El clúster vive en una red de laboratorio aislada. La alternativa (abrir
# 6443, 2379-2380, 10250, 10257, 10259, 179/tcp, 4789/udp, 30000-32767, 80, 443
# y el protocolo IP-in-IP 4) está documentada en el README.
if systemctl list-unit-files firewalld.service >/dev/null 2>&1; then
  systemctl disable --now firewalld || true
fi

log "6. Módulos del kernel overlay y br_netfilter"
cat > /etc/modules-load.d/k8s.conf <<EOF
overlay
br_netfilter
EOF
modprobe overlay
if ! modprobe br_netfilter 2>/dev/null; then
  # En algunos kernels el módulo viene en kernel-modules-extra.
  dnf install -y "kernel-modules-extra-$(uname -r)"
  modprobe br_netfilter
fi

log "7. sysctl de red (y límites de inotify para Fluent Bit)"
NIC="$(ip route show default | awk '{print $5; exit}')"
cat > /etc/sysctl.d/99-k8s.conf <<EOF
net.bridge.bridge-nf-call-iptables  = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward                 = 1
# rp_filter flexible en la interfaz de los nodos. El pool de Calico del clúster de clase
# (192.168.0.0/16) contiene la red de las VMs (192.168.14.0/24): el tráfico pod -> IP de
# un nodo sale sin NAT por ${NIC} y la respuesta regresa por tunl0. Con rp_filter
# estricto (1) el nodo descarta esos paquetes y los pods no llegan al API server.
net.ipv4.conf.${NIC}.rp_filter      = 2
# La respuesta del nodo regresa por el túnel IP-in-IP de Calico: tunl0 también debe ser
# flexible. "default" cubre el tunl0 que Calico vuelve a crear en cada arranque.
net.ipv4.conf.tunl0.rp_filter       = 2
net.ipv4.conf.default.rp_filter     = 2
# Fluent Bit vigila muchos archivos de log; el default (128) provoca "too many open files".
fs.inotify.max_user_instances       = 8192
fs.inotify.max_user_watches         = 524288
EOF
sysctl --system >/dev/null

log "8. containerd desde el repo oficial de Docker"
# Se escribe el .repo a mano con la versión mayor fija (rhel/9 o rhel/10) para no
# depender de cómo resuelva $releasever ni de la versión de dnf config-manager.
cat > /etc/yum.repos.d/docker-ce.repo <<EOF
[docker-ce-stable]
name=Docker CE Stable - \$basearch
baseurl=https://download.docker.com/linux/rhel/${OS_MAJOR}/\$basearch/stable
enabled=1
gpgcheck=1
gpgkey=https://download.docker.com/linux/rhel/gpg
EOF
if rpm -q podman >/dev/null 2>&1; then
  echo "Aviso: podman está instalado. Kubernetes no lo usa; si tiene contenedores"
  echo "corriendo (podman ps), consumen RAM y pueden ocupar puertos como 80/443."
fi
if command -v containerd >/dev/null 2>&1; then
  # Nodos del clúster de clase: ya tienen containerd (de Docker o de los repos de Rocky).
  # No se reemplaza un runtime que funciona; solo se revisa su configuración en el paso 10.
  echo "containerd ya instalado ($(containerd --version | awk '{print $3}')); no se reinstala."
else
  # --allowerasing: containerd.io reemplaza el paquete runc de Rocky.
  dnf install -y --allowerasing containerd.io
fi

log "9. kubeadm/kubelet/kubectl ${K8S_VERSION} (repo ${K8S_MINOR}, versión fijada)"
cat > /etc/yum.repos.d/kubernetes.repo <<EOF
[kubernetes]
name=Kubernetes
baseurl=https://pkgs.k8s.io/core:/stable:/${K8S_MINOR}/rpm/
enabled=1
gpgcheck=1
gpgkey=https://pkgs.k8s.io/core:/stable:/${K8S_MINOR}/rpm/repodata/repomd.xml.key
exclude=kubelet kubeadm kubectl cri-tools kubernetes-cni
EOF
# exclude= evita que un `dnf update` cambie la versión sin querer.
dnf install -y "kubelet-${K8S_VERSION}" "kubeadm-${K8S_VERSION}" "kubectl-${K8S_VERSION}" \
  --disableexcludes=kubernetes

log "10. Configurar containerd (SystemdCgroup=true y pause alineado con kubeadm)"
mkdir -p /etc/containerd
CFG=/etc/containerd/config.toml
# En nodos que ya funcionan (master y worker1 del clúster de clase) no se toca una
# config correcta. Solo se regenera si falta, si el CRI está deshabilitado (así la
# trae el paquete de Docker) o si no usa el cgroup de systemd.
if [[ -f "$CFG" ]] && grep -q 'SystemdCgroup = true' "$CFG" && ! grep -qE '^\s*disabled_plugins.*cri' "$CFG"; then
  echo "La config de containerd ya es correcta; no se modifica."
  systemctl enable --now containerd
else
  [[ -f "$CFG" && ! -f "${CFG}.orig" ]] && cp "$CFG" "${CFG}.orig"
  containerd config default > "$CFG"
  sed -i 's/SystemdCgroup = false/SystemdCgroup = true/' "$CFG"
  PAUSE_IMG="$(kubeadm config images list --kubernetes-version "v${K8S_VERSION}" 2>/dev/null | grep '/pause:' || true)"
  if [[ -n "$PAUSE_IMG" ]]; then
    sed -ri "s#registry\.k8s\.io/pause:[0-9.]+#${PAUSE_IMG}#" "$CFG"
  fi
  grep -q 'SystemdCgroup = true' "$CFG" \
    || { echo "ERROR: no se encontró SystemdCgroup en la config de containerd"; exit 1; }
  systemctl enable containerd
  systemctl restart containerd
fi

cat > /etc/crictl.yaml <<EOF
runtime-endpoint: unix:///run/containerd/containerd.sock
image-endpoint: unix:///run/containerd/containerd.sock
timeout: 10
EOF

# El kubelet quedará reiniciándose en bucle hasta el kubeadm init/join. Es normal.
systemctl enable --now kubelet

log "Verificación"
echo "sistema:    Rocky ${OS_MAJOR} $(uname -m), kernel $(uname -r)"
echo "hostname:   $(hostnamectl --static)"
echo "machine-id: $(cat /etc/machine-id) (debe ser distinto en cada nodo)"
echo "swap:       $(swapon --show | wc -l) dispositivos (esperado 0)"
echo "SELinux:    $(getenforce)"
echo "firewalld:  $(systemctl is-active firewalld 2>/dev/null || true)"
echo "cgroup:     $(stat -fc %T /sys/fs/cgroup) (esperado cgroup2fs)"
echo "módulos:    $(lsmod | grep -cE '^(overlay|br_netfilter)\s') de 2"
echo "ip_forward: $(sysctl -n net.ipv4.ip_forward)"
echo "containerd: $(containerd --version | awk '{print $3}') $(systemctl is-active containerd)"
echo "sandbox:    $(grep -oE 'registry\.k8s\.io/pause:[0-9.]+' /etc/containerd/config.toml | head -1)"
echo "kubeadm:    $(kubeadm version -o short)"
echo "kubelet:    $(kubelet --version)"
crictl info >/dev/null && echo "crictl:     OK (containerd responde por CRI)"
