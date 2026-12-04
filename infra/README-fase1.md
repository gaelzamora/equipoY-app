# Fase 1 · Clúster (opción B: clúster de clase + cambios)

Se reutiliza el clúster construido en clase (kubeadm, Kubernetes **v1.30.14**, siguiendo la
guía "Kubernetes on RHEL 9" de weeklycloud en Medium con el repo v1.30, Calico como CNI) y se documenta todo lo que se
agregó o cambió para el proyecto.

## Por qué la opción B

| Criterio | Opción A (clúster nuevo) | Opción B (clúster de clase) — elegida |
|---|---|---|
| Tiempo | Reinstalar 3 nodos, CNI y validar: medio día | Agregar un worker: ~1 h |
| Riesgo | Errores nuevos a 4 días de la entrega | Base ya probada en clase |
| Costo | Mismo hardware | Mismo hardware |
| Control | Versión actual (1.35) | Queda en 1.30, sin soporte desde el 15/07/2025 |

Lo que cuesta: Kubernetes 1.30 ya no recibe parches, así que hubo que fijar versiones
anteriores de ingress-nginx y Argo CD. La migración a 1.35 es el primer punto de
"qué haríamos con más presupuesto".

## Infraestructura

Host: MacBook Apple M5, 16 GB RAM, VMware Fusion 26.0.1, red NAT `vmnet8`
(`192.168.14.0/24`, gateway y DNS `192.168.14.2`, DHCP `.128`-`.254`).
Todas las VMs son Rocky Linux 10.2 aarch64.

| Nodo | Rol | IP | vCPU | RAM | Disco |
|---|---|---|---|---|---|
| k8s-master01 | control plane + servidor NFS | 192.168.14.128 | 2 | 3.5 GB | 30 GB + 20 GB (NFS) |
| k8s-worker01 | worker | 192.168.14.130 | 3 | 4 GB | 30 GB |
| k8s-worker02 | worker (nuevo, clon de worker01) | 192.168.14.12 | 3 | 4 GB | 30 GB |

## Cambios sobre el clúster de clase

1. **RAM y CPU**: worker01 sube de 2 a 4 GB y de 2 a 3 vCPU; master baja de 4 a 3.5 GB
   para que las 3 VMs quepan en 16 GB y le queden ~4.5 GB a macOS.
2. **worker02**: clon completo de worker01, limpiado sin red (`03-limpiar-clon.sh`:
   `kubeadm reset`, machine-id, llaves SSH, `/var/lib/calico`) y unido con `kubeadm join`.
3. **IPs fijas** (`01-ip-fija.sh`): master (.128) y worker01 (.130) conservan su IP actual
   (los certificados del API server dependen de ella); worker02 usa .12, fuera del rango DHCP.
   **Por qué worker01 estaba NotReady**: tenía swap activa (el kubelet no arranca con swap),
   sin `br_netfilter`, con firewalld activo y SELinux en enforcing. `02-preparar-nodo.sh` lo corrige.
4. **DNS públicos (1.1.1.1, 8.8.8.8)** en los 3 nodos. El proxy DNS del NAT de Fusion
   (192.168.14.2) devuelve paquetes malformados a consultas con EDNS: `dnf` funcionaba,
   pero containerd (Go) no podía descargar imágenes y worker02 quedaba `NotReady` con
   `lookup registry.k8s.io on 192.168.14.2:53: no such host`. Comprobado con
   `dig +noedns @192.168.14.2` (responde) contra `dig @192.168.14.2` (malformado).
5. **`rp_filter` flexible (2) en `enp2s0`, `tunl0` y `default`** de los 3 nodos. El pool de Calico de clase
   (`192.168.0.0/16`, IP-in-IP) contiene la red de las VMs: el tráfico pod → IP de un nodo
   (por ejemplo, al API server en 10.96.0.1 → 192.168.14.128:6443) sale sin NAT por `enp2s0`
   y la respuesta vuelve por `tunl0` (y al revés en el otro nodo). Con `rp_filter=1` se descartaban y
   CoreDNS fuera del master quedaba en `0/1` con `dial tcp 10.96.0.1:443: i/o timeout`.
   La corrección de fondo (migrar el pool a `10.244.0.0/16`) queda como mejora futura.
6. **firewalld desactivado** en los 3 nodos: Calico pide desactivarlo porque ambos
   reescriben las reglas de iptables/nftables, y la guía de clase no abría el
   protocolo IP-in-IP de Calico ni los puertos 80/443 del Ingress ni el 9100 de
   node-exporter. La red NAT de Fusion solo es accesible desde el Mac.
7. **SELinux en permissive** (igual que la guía de clase): Fluent Bit y node-exporter
   leen archivos del host.
8. **sysctl de inotify** (`fs.inotify.max_user_instances=8192`): Fluent Bit vigila un
   archivo por contenedor y el límite por defecto (128) provoca "too many open files".
9. **NFS**: segundo disco de 20 GB en el master, XFS en `/srv/nfs`, exportado a
   `192.168.14.0/24` con `no_root_squash` (PostgreSQL hace `chown` de su directorio).
10. **StorageClass `nfs-client` por defecto** con nfs-subdir-external-provisioner.
11. **ingress-nginx** como DaemonSet con `hostNetwork` en los workers (no hay
   LoadBalancer en VMware): la tienda responde en el puerto 80 de cualquier worker.
12. **Namespaces**: `tienda`, `monitoring`, `tekton-pipelines`, `argocd`.

## Versiones fijadas

| Componente | Versión | Compatibilidad con 1.30 | Fuente |
|---|---|---|---|
| Kubernetes | v1.30.14 | — | `kubectl version` en el master |
| Helm | v3.22.1 | cliente, independiente del clúster | github.com/helm/helm/releases |
| nfs-subdir-external-provisioner | chart 4.0.18 / imagen v4.0.2 | usa APIs estables; sin matriz oficial | releases del proyecto |
| ingress-nginx | chart 4.14.5 / controller v1.14.5 | probado en 1.30-1.34 | tabla "Supported Versions" del README |
| Argo CD (Fase 3) | v3.0.23 | 3.0 probado en 1.29-1.32 | tested-kubernetes-versions (release-3.0) |
| Tekton Pipelines (Fase 3) | v1.18.0 (LTS) | requiere ≥ 1.28 desde v0.61 (1.30 cumple) | README "Required Kubernetes Version" |
| Tekton Triggers (Fase 3) | v0.38.0 | requiere ≥ 1.28 desde v0.29 (1.30 cumple) | README "Required Kubernetes Version" |
| kube-prometheus-stack (Fase 4) | 94.3.0 | `kubeVersion: >=1.25.0-0` en Chart.yaml | Chart.yaml del chart |

ingress-nginx se retiró en marzo de 2026 (sin parches nuevos). Se mantiene porque es el
controlador que pide el proyecto; la alternativa a futuro es Gateway API.

## Cómo reproducir

```bash
# En cada nodo (scripts en infra/fase1, con nodes.env relleno)
sudo bash 00-diagnostico.sh          # solo lectura
sudo ./01-ip-fija.sh [IP]            # sin IP: fija la actual
sudo ./02-preparar-nodo.sh <hostname>

# Solo en el clon, sin red, antes de lo anterior
sudo ./03-limpiar-clon.sh k8s-worker02

# Unir worker02: en el master
kubeadm token create --print-join-command   # copiar y ejecutar con sudo en worker02

# En el master
sudo ./04-nfs-servidor.sh /dev/nvme0n2      # el disco nuevo (ver lsblk)
sudo ./05-addons.sh
sudo ./06-verificar.sh
```

## Problemas comunes

| Síntoma | Causa probable | Cómo verificar / arreglar |
|---|---|---|
| Nodo `NotReady` tras unirlo | CNI no arrancó en ese nodo | `kubectl -n kube-system get pods -o wide \| grep calico`; logs del pod `calico-node` |
| Pods de un worker no alcanzan a los de otro | firewalld bloquea IP-in-IP/VXLAN | `systemctl is-active firewalld` en los 3 nodos |
| PVC en `Pending` | NFS no exportado o falta `nfs-utils` en el nodo | `showmount -e <MASTER_IP>` desde el worker; logs del provisioner |
| PostgreSQL `chown: Operation not permitted` | export sin `no_root_squash` | `exportfs -v` en el master |
| Pods en `Pending` por `Insufficient memory` | requests mayores a la RAM libre | `kubectl describe node <nodo> \| grep -A8 Allocated` |
| `x509: certificate is valid for ..., not ...` | cambió la IP del master | regresar a la IP original; no cambiarla |
| Pods en `ContainerCreating`, kubelet con `no such host` | DNS del NAT de Fusion falla con EDNS | `01-ip-fija.sh` pone 1.1.1.1 y 8.8.8.8; si la red de la escuela bloquea DNS externo, usar el hotspot del celular |
| nip.io no resuelve en la escuela | DNS de la red bloquea respuestas con IP privada | entradas en `/etc/hosts` del Mac |
| Pods fuera del master con `dial tcp 10.96.0.1:443: i/o timeout` | `rp_filter=1` en `enp2s0` + pool de Calico traslapado con la red de las VMs | `sysctl net.ipv4.conf.enp2s0.rp_filter net.ipv4.conf.tunl0.rp_filter` debe dar 2 y 2 |
| Pods o nodos pierden conexión de forma rara | Calico tomó un bloque dentro de 192.168.14.0/24: el `podSubnet` de clase (192.168.0.0/16) contiene la red de las VMs | `06-verificar.sh` lo revisa (paso 2b); si pasa, crear un `IPReservation` de Calico para 192.168.14.0/24 |
| Dashboards vacíos, alertas que no resuelven, `NodeClockNotSynchronising` | Reloj de los workers horas atrás tras suspender la VM (se midió 10.6 h); chrony por defecto solo salta la hora al arrancar | `makestep 1.0 -1` en `/etc/chrony.conf` (lo pone `02-preparar-nodo.sh`) y `chronyc makestep`; no suspender durante la demo (`caffeinate -dims`) |
| Pods nuevos en `ContainerCreating`/`Init` con `connection is unauthorized: Unauthorized` (Calico) | Venció el token del plugin CNI de Calico tras saltos de reloj | `kubectl -n kube-system rollout restart ds/calico-node` |
| Master con < 200 MiB libres | El master tenía escritorio GNOME y httpd de clase | `systemctl set-default multi-user.target` y `systemctl disable --now httpd` |
