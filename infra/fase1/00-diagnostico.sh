#!/usr/bin/env bash
# Diagnóstico de SOLO LECTURA de un nodo Rocky Linux 9 para Kubernetes.
# No modifica nada. Ejecútalo como root en el master y en el worker existentes
# (y en el worker nuevo antes de prepararlo) y pega la salida.
#   sudo bash 00-diagnostico.sh 2>&1 | tee diag-$(hostname).txt
set -u

sec() { printf '\n===== %s =====\n' "$1"; }

sec "Sistema operativo, arquitectura y kernel"
cat /etc/rocky-release 2>/dev/null || grep PRETTY_NAME /etc/os-release
uname -m
uname -r
hostnamectl --static

sec "Recursos"
echo "CPUs: $(nproc)"
free -h
df -h / /var 2>/dev/null
lsblk -o NAME,SIZE,TYPE,MOUNTPOINTS

sec "Podman (no lo usa Kubernetes; contenedores activos consumen RAM)"
if command -v podman >/dev/null 2>&1; then podman ps -a 2>&1; else echo "podman no instalado"; fi

sec "Identidad (product_uuid, machine-id y MAC deben ser distintos en cada nodo)"
cat /sys/class/dmi/id/product_uuid 2>/dev/null || echo "sin acceso a product_uuid"
cat /etc/machine-id
ip -br link

sec "Red"
ip -br -4 addr
ip route | head -5
echo "--- /etc/hosts"
cat /etc/hosts

sec "Swap (debe estar vacío)"
swapon --show
grep -E '^[^#].*\sswap\s' /etc/fstab || echo "sin swap activa en fstab"

sec "SELinux"
getenforce
grep '^SELINUX=' /etc/selinux/config

sec "firewalld"
echo "activo: $(systemctl is-active firewalld 2>/dev/null)  habilitado: $(systemctl is-enabled firewalld 2>/dev/null)"

sec "cgroup (esperado: cgroup2fs)"
stat -fc %T /sys/fs/cgroup

sec "Módulos del kernel"
lsmod | grep -E '^(overlay|br_netfilter)\s' || echo "FALTAN overlay y/o br_netfilter"

sec "sysctl de red"
sysctl net.bridge.bridge-nf-call-iptables net.bridge.bridge-nf-call-ip6tables net.ipv4.ip_forward 2>&1
sysctl fs.inotify.max_user_instances fs.inotify.max_user_watches

sec "containerd"
containerd --version 2>&1
echo "servicio: $(systemctl is-active containerd 2>/dev/null)"
grep -n 'SystemdCgroup' /etc/containerd/config.toml 2>&1
grep -nE 'pause:|disabled_plugins' /etc/containerd/config.toml 2>&1

sec "Paquetes de Kubernetes"
rpm -q kubelet kubeadm kubectl cri-tools kubernetes-cni 2>&1
echo "kubelet: $(systemctl is-active kubelet 2>/dev/null)"
cat /etc/yum.repos.d/kubernetes.repo 2>/dev/null
ls /etc/kubernetes 2>&1

sec "Cliente NFS"
rpm -q nfs-utils

if [ -f /etc/kubernetes/admin.conf ]; then
  export KUBECONFIG=/etc/kubernetes/admin.conf
  sec "Clúster"
  kubectl version 2>&1
  kubectl get nodes -o wide
  sec "Pods del sistema"
  kubectl get pods -A -o wide
  sec "kubeadm-config (versión, podSubnet, serviceSubnet)"
  kubectl -n kube-system get cm kubeadm-config \
    -o jsonpath='{.data.ClusterConfiguration}' | grep -E 'kubernetesVersion|Subnet'
  sec "StorageClass e IngressClass"
  kubectl get sc
  kubectl get ingressclass
  sec "Namespaces"
  kubectl get ns
fi
