# AcaSneakers · equipoY-app

**Una tienda de sneakers que se despliega sola, se repara sola y avisa al celular cuando algo falla.**

Proyecto final de DevOps 2026, Facultad de Ingeniería, UNAM · Proyecto: Tienda de sneakers · Equipo Y.

| Integrante | Rol | Es dueño de |
|---|---|---|
| **Jose Gael Hernandez Zamora** | Plataforma/CD + Desarrollo/CI | Clúster, NFS, Ingress, microservicios, Containerfiles, pruebas, Tekton, Argo CD, repo GitOps |
| **Roberto Carlos Carrichi de la Cruz** | SRE/Observabilidad | Prometheus, dashboards, alertas, Telegram, Loki, Tempo, pruebas de alertas, presentación |

Repositorios: [`equipoY-app`](https://github.com/gaelzamora/equipoY-app) (código) ·
[`equipoY-gitops`](https://github.com/gaelzamora/equipoY-gitops) (lo único que Argo CD lee).

**Regla central: Tekton construye, Argo CD despliega.** Nadie aplica manifiestos con
`kubectl apply`: todo cambio entra por Git. `kubectl` solo se usó para el bootstrap
(instalar Argo CD, Tekton y los addons del clúster) y para crear los Secrets, que nunca van a Git.

---

## Contenido

1. [La plataforma en una imagen](#1-la-plataforma-en-una-imagen)
2. [Qué se verifica en vivo (rúbrica)](#2-qué-se-verifica-en-vivo-rúbrica)
3. [Direcciones](#3-direcciones)
4. [Infraestructura](#4-infraestructura)
5. [La tienda: microservicios y datos](#5-la-tienda-microservicios-y-datos)
6. [CI/CD: Tekton → GitOps → Argo CD](#6-cicd-tekton--gitops--argo-cd)
7. [Observabilidad y alertas](#7-observabilidad-y-alertas)
8. [Versiones instaladas](#8-versiones-instaladas)
9. [Cómo reproducir la instalación](#9-cómo-reproducir-la-instalación)
10. [Operación diaria y demos](#10-operación-diaria-y-demos)
11. [Secretos](#11-secretos)
12. [Nuestro stack de observabilidad contra OpenSearch + Jaeger](#12-nuestro-stack-de-observabilidad-contra-opensearch--jaeger)
13. [Problemas que encontramos](#13-problemas-que-encontramos)
14. [Limitaciones y qué haríamos con más presupuesto](#14-limitaciones-y-qué-haríamos-con-más-presupuesto)
15. [Estructura y pruebas](#15-estructura-y-pruebas)

Explicación sin tecnicismos (analogía del restaurante): [`docs/como-funciona.md`](docs/como-funciona.md) ·
Evidencias: [`docs/evidencias.md`](docs/evidencias.md).

---

## 1. La plataforma en una imagen

```mermaid
flowchart LR
  DEV([git push]) --> APP[(GitHub<br/>equipoY-app)]
  APP -- webhook --> NG[ngrok<br/>dominio fijo]

  subgraph MAC["MacBook Apple M5 · VMware Fusion · red NAT 192.168.14.0/24"]
    subgraph K8S["Kubernetes v1.30.14 · 3 VMs Rocky Linux 10.2 ARM64"]
      subgraph CI["ns ci · Tekton"]
        EL[EventListener] --> PL[Pipeline<br/>clonar → pruebas → Buildah → actualizar-gitops]
      end
      subgraph CD["ns argocd"]
        ARGO[Argo CD<br/>app-of-apps]
      end
      subgraph TI["ns tienda"]
        ING[ingress-nginx] --> FE[frontend x2]
        FE --> CAT[svc-catalogo x2]
        FE --> CAR[svc-carrito]
        FE --> INV[svc-inventario]
        CAR --> INV
        CAT & CAR & INV --> PG[(PostgreSQL<br/>StatefulSet)]
        INV <--> RD[(Redis)]
      end
      subgraph MON["ns monitoring"]
        PROM[Prometheus] --> AM[Alertmanager]
        FB[Fluent Bit] --> LOKI[Loki]
        TEMPO[Tempo]
        GRAF[Grafana<br/>3 dashboards]
      end
      NFS[(NFS en el master<br/>StorageClass nfs-client)]
    end
  end

  NG --> EL
  PL -- imagen tag = SHA --> DH[(Docker Hub)]
  PL -- newTag = SHA --> GO[(GitHub<br/>equipoY-gitops)]
  GO --> ARGO
  ARGO -- sincroniza --> TI & MON
  DH -. pull .-> TI
  TI -- /metrics --> PROM
  TI -- logs JSON --> FB
  TI -- trazas OTLP --> TEMPO
  PROM & LOKI & TEMPO --> GRAF
  AM -- alerta y resuelta --> TG([Telegram<br/>AcaSneakers SRE])
  PG & PROM & LOKI & TEMPO & GRAF -. PVC .-> NFS
```

## 2. Qué se verifica en vivo (rúbrica)

| Rubro | Cómo se verifica | Dónde está |
|---|---|---|
| Clúster (10) | `kubectl get nodes -o wide`: 3 nodos Ready; IngressClass `nginx`; StorageClass `nfs-client (default)` | [§4](#4-infraestructura), [`infra/README-fase1.md`](infra/README-fase1.md) |
| Tienda (10) | Catálogo → carrito → pedido en `http://equipoy.192.168.14.130.nip.io`; `kubectl get deploy,svc -n tienda` muestra 4 microservicios + PostgreSQL + Redis | [§5](#5-la-tienda-microservicios-y-datos) |
| BD y persistencia (10) | `kubectl get pvc -A` en Bound; `kubectl -n tienda delete pod postgres-0` → los pedidos siguen | [`demo/demo2-resiliencia.sh`](demo/demo2-resiliencia.sh) |
| CI Tekton (10) | Un push crea un PipelineRun (origen `webhook`) y una imagen en Docker Hub con tag = SHA | [§6](#6-cicd-tekton--gitops--argo-cd), [`tekton/`](tekton/README.md) |
| CD Argo CD (10) | 7 Applications Synced/Healthy; `kubectl -n tienda scale deploy frontend --replicas=5` se revierte solo | [§6](#6-cicd-tekton--gitops--argo-cd) |
| Monitoreo (10) | 4 ServiceMonitors con 6 targets UP; dashboards Infraestructura, Aplicación y Negocio con datos | [§7](#7-observabilidad-y-alertas) |
| Alertamiento (10) | Se tira `svc-inventario` por Git → 🔥 en Telegram → se repara → ✅ RESUELTA | [`demo/demo3-observabilidad.sh`](demo/demo3-observabilidad.sh) |
| Logs y trazas (10) | `{namespace="tienda", level="ERROR"}` en Loki → clic en `trace_id` → traza en Tempo frontend → carrito → inventario → BD | [§7](#7-observabilidad-y-alertas) |
| Documentación (5) | Este README; versiones fijadas ([§8](#8-versiones-instaladas)); ningún secreto en Git ([§11](#11-secretos)) | — |

## 3. Direcciones

Solo abren desde el Mac donde corren las VMs (red privada de VMware).

| Servicio | URL |
|---|---|
| Tienda | http://equipoy.192.168.14.130.nip.io |
| Argo CD | http://argocd.equipoy.192.168.14.130.nip.io |
| Tekton Dashboard (solo lectura) | http://tekton.equipoy.192.168.14.130.nip.io |
| Grafana | http://grafana.equipoy.192.168.14.130.nip.io |
| Prometheus | http://prometheus.equipoy.192.168.14.130.nip.io |
| Alertmanager | http://alertmanager.equipoy.192.168.14.130.nip.io |
| Webhook de GitHub (público) | `https://<dominio>.ngrok-free.dev` → EventListener |

## 4. Infraestructura

**Opción B: se reutilizó el clúster de clase** (kubeadm v1.30.14 + Calico, montado con la guía
"Kubernetes on RHEL 9" vista en clase) y se le agregó un tercer nodo.

| Nodo | Rol | IP | vCPU | RAM | Disco |
|---|---|---|---|---|---|
| k8s-master01 | control plane + servidor NFS | 192.168.14.128 | 2 | 3.5 GB | 30 GB + 20 GB para NFS |
| k8s-worker01 | worker | 192.168.14.130 | 3 | 4 GB | 30 GB |
| k8s-worker02 | worker (clon de worker01) | 192.168.14.12 | 3 | 4 GB | 30 GB |

Host: MacBook Apple M5 de 16 GB con VMware Fusion 26.0.1. Las 3 VMs suman 11.5 GB y le dejan ~4.5 GB a macOS.

- **Red**: NAT de Fusion. Las IPs no cambian aunque el Mac cambie de wifi (con red bridge cambiarían).
- **Almacenamiento**: NFS en un disco dedicado del master (`/srv/nfs`), aprovisionamiento dinámico con
  nfs-subdir-external-provisioner y StorageClass `nfs-client` por defecto. 14 PVC en uso.
- **Ingress**: ingress-nginx como DaemonSet con `hostNetwork` en los workers (no hay LoadBalancer en
  VMware). Hosts con nip.io.
- **Namespaces**: `tienda`, `monitoring`, `argocd`, `tekton-pipelines` (controladores), `ci` (PipelineRuns), `ingress-nginx`, `nfs-provisioner`.

## 5. La tienda: microservicios y datos

```mermaid
flowchart LR
  U[Cliente] -->|equipoy.IP.nip.io| ING[ingress-nginx]
  ING --> FE[frontend x2]
  FE --> CAT[svc-catalogo x2]
  FE --> CAR[svc-carrito]
  FE --> INV[svc-inventario]
  CAR -->|precio| CAT
  CAR -->|reservar stock| INV
  CAT --> PG[(PostgreSQL<br/>StatefulSet + PVC NFS)]
  CAR --> PG
  INV --> PG
  INV <-->|caché TTL 30 s| RD[(Redis)]
```

| Servicio | Responsabilidad | Réplicas | Datos |
|---|---|---|---|
| `frontend` | Tienda web renderizada en el servidor (FastAPI + Jinja2) | 2 | — |
| `svc-catalogo` | 22 modelos de sneakers | 2 | `productos` |
| `svc-carrito` | Carrito, checkout (`POST /pedidos`) y métrica de abandono | 1 | `carritos`, `carrito_items`, `pedidos`, `pedido_items` |
| `svc-inventario` | Stock por modelo y talla (MX 24 a 29), caché en Redis | 1 | `inventario` + Redis |

El documento del proyecto pide un servicio de pedidos; aquí lo cubre `svc-carrito`, que hace el
checkout. La traza de un pedido recorre:
`frontend POST /checkout → svc-carrito POST /pedidos → svc-inventario POST /inventario/reservar → PostgreSQL`
(23 spans medidos, incluidos los `SELECT`, `UPDATE` e `INSERT` de PostgreSQL y el `DEL` de Redis).

**Flujo de compra**

1. `GET /`: catálogo desde `svc-catalogo`.
2. `GET /producto/{id}`: ficha y tallas con stock desde `svc-inventario` (Redis primero).
3. `POST /carrito/agregar`: crea el carrito si no existe (cookie) y agrega el par.
4. `POST /checkout`: `svc-carrito` reserva el stock (todo o nada) y guarda el pedido en una
   transacción. Si guardar falla, devuelve el stock reservado (compensación).
5. `GET /pedidos`: últimos pedidos leídos de PostgreSQL (prueba de persistencia).

**Requisitos cumplidos en cada servicio**: `/health` en liveness y readiness (readiness con
`?dependencias=true` revisa PostgreSQL), `/metrics` con `prometheus_client`, `requests` y `limits` en
todos los contenedores, configuración en ConfigMaps generados con hash (un cambio reinicia los pods),
credenciales en Secret, contenedores sin root y con sistema de archivos de solo lectura.

**PostgreSQL**: StatefulSet con `volumeClaimTemplates` (2 Gi en `nfs-client`). El esquema y los 22
productos con stock por talla los carga [`equipoY-gitops/tienda/postgres/init.sql`](https://github.com/gaelzamora/equipoY-gitops/blob/main/tienda/postgres/init.sql),
que solo corre cuando el volumen está vacío. Prueba de persistencia: el pedido #1 se guardó a las
05:10:43 UTC, el pod `postgres-0` se borró y se recreó a las 05:11:02 y el pedido siguió ahí.

### Métrica de negocio: carritos abandonados

- **Abandonado**: carrito en estado `abierto`, con al menos un artículo y sin actividad durante
  `ABANDONO_MINUTOS` (2 en la demo; 30 sería lo normal en producción). `svc-carrito` lo revisa cada
  30 s y lo marca como `abandonado`.
- **Tasa de abandono** = abandonados / (abandonados + convertidos) entre los carritos cerrados en los
  últimos `TASA_VENTANA_MINUTOS` (15).

| Métrica | Tipo |
|---|---|
| `acasneakers_carritos_creados_total` | counter |
| `acasneakers_carritos_convertidos_total` | counter |
| `acasneakers_carritos_abandonados_total` | counter |
| `acasneakers_carritos_abiertos` | gauge |
| `acasneakers_tasa_abandono` | gauge (0 a 1) |
| `acasneakers_pedidos_total`, `acasneakers_ingresos_pesos_total` | counter |

Cada servicio expone además `http_requests_total{method,route,code}`, el histograma
`http_request_duration_seconds{method,route}` y una métrica de su dominio
(`acasneakers_vistas_producto_total`, `acasneakers_cache_consultas_total{resultado}`,
`acasneakers_frontend_checkouts_total{resultado}`, `acasneakers_build_info{version}`).

## 6. CI/CD: Tekton → GitOps → Argo CD

```mermaid
sequenceDiagram
  participant D as Desarrollador
  participant GA as GitHub equipoY-app
  participant T as Tekton (ns ci)
  participant H as Docker Hub
  participant GG as GitHub equipoY-gitops
  participant A as Argo CD
  participant K as Clúster
  D->>GA: git push
  GA->>T: webhook (ngrok → EventListener, firma HMAC)
  T->>T: clonar + detectar qué servicios cambiaron
  T->>T: pytest del servicio
  T->>H: Buildah build + push (tag = SHA completo)
  T->>GG: commit "ci: frontend -> sha" (newTag = SHA)
  A->>GG: revisa cada 60 s
  A->>K: sincroniza (rolling update sin caída)
```

- **Pipeline** `acasneakers-ci` ([`tekton/`](tekton/README.md)): `clonar → pruebas-<servicio> →
  construir-<servicio> → actualizar-gitops`. Solo prueba y construye los servicios cuya carpeta
  cambió (los demás aparecen como *skipped*). Corridas medidas con un cambio en el frontend: **57 a 92 s**.
- **Disparo**: webhook de GitHub → ngrok (el clúster no es accesible desde internet) →
  EventListener `el-github`, que valida la firma HMAC y acepta solo pushes a `main`. Plan B si el
  webhook no llega: [`infra/fase3/04-disparar-manual.sh`](infra/fase3/04-disparar-manual.sh).
- **Buildah** en lugar de Kaniko: Kaniko se archivó en junio de 2025.
- **Argo CD** con patrón **app-of-apps**: la Application `raiz` lee `equipoY-gitops/apps/` y crea
  `tienda`, `kube-prometheus-stack`, `loki`, `tempo`, `fluent-bit` y `monitoring`. Todas con
  `automated: {prune: true, selfHeal: true}`. Medido: escalar el frontend de 2 a 5 réplicas a mano se
  revierte en **1.7 s**.

## 7. Observabilidad y alertas

| Pieza | Cómo |
|---|---|
| Métricas | kube-prometheus-stack; un ServiceMonitor por microservicio; 6 targets de la tienda UP |
| Dashboards | Carpeta *AcaSneakers* en Grafana, cargados por el sidecar desde JSON en Git: [Infraestructura](https://github.com/gaelzamora/equipoY-gitops/blob/main/monitoring/dashboards/infraestructura.json) (nodos, pods, disco y NFS), [Aplicación](https://github.com/gaelzamora/equipoY-gitops/blob/main/monitoring/dashboards/aplicacion.json) (peticiones/s, 5xx, p95 por servicio, logs ERROR) y [Negocio](https://github.com/gaelzamora/equipoY-gitops/blob/main/monitoring/dashboards/negocio.json) (carritos creados, convertidos, abandonados y tasa) |
| Logs | Logs JSON en stdout (`level`, `service`, `trace_id`, `span_id`) → Fluent Bit (DaemonSet) → Loki. Etiquetas: `namespace`, `app`, `container`, `level` |
| Trazas | OpenTelemetry (FastAPI, httpx, psycopg y Redis) → OTLP/HTTP → Tempo. El destino es `OTEL_EXPORTER_OTLP_ENDPOINT` en un ConfigMap: pasar a Jaeger es cambiar esa línea |
| Correlación | En Grafana, Loki tiene un campo derivado `trace_id` (regex `"trace_id":"(\w+)"`) que abre la traza en Tempo; desde Tempo, "Logs for this span" busca ese `trace_id` en Loki. La página de error de la tienda muestra el `trace_id` como "Código de rastreo" |
| Alertas | Alertmanager → grupo de Telegram *AcaSneakers SRE* con `sendResolved: true`. Mensaje: alerta, estado, severidad, namespace, servicio y resumen. El token del bot vive en el Secret `monitoring/telegram-bot` |

**Las 6 alertas** ([`prometheusrule.yaml`](https://github.com/gaelzamora/equipoY-gitops/blob/main/monitoring/prometheusrule.yaml)):

| Alerta | Condición | `for` | Severidad |
|---|---|---|---|
| MicroservicioCaido | `up == 0` o el Deployment sin réplicas disponibles | 30 s | critical |
| PodReiniciandoRepetidamente | ≥ 3 reinicios en 10 min | 1 min | warning |
| NodoNoListo | condición `Ready` en falso | 1 min | critical |
| DiscoCasiLleno | `/` o `/srv/nfs` arriba de 80% | 5 min | warning |
| Errores5xxAltos | 5xx > 5% de las peticiones en una ventana de 5 min | 1 min | critical |
| TasaAbandonoAlta | tasa de abandono > 50% con al menos 3 carritos cerrados en 15 min | 2 min | warning |

**Medido en el ensayo de la Demo 3** (2 dic): `svc-inventario` se tiró por Git a las 18:27:22 y
`MicroservicioCaido` se disparó a las 18:28:36 (**74 s**). `Errores5xxAltos` (el síntoma visto por el
cliente) llegó a Telegram a las 18:30. La reparación se subió a las 18:32:26 y la alerta se resolvió
antes de las 18:33 (**menos de 40 s**); el ✅ RESUELTA llegó a Telegram a las 18:33.

## 8. Versiones instaladas

Todas fijadas en scripts o manifiestos. La compatibilidad se revisó contra Kubernetes 1.30 en la
documentación de cada proyecto ([detalle](infra/README-fase1.md#versiones-fijadas)).

| Capa | Componente | Versión | Compatibilidad |
|---|---|---|---|
| Clúster | Kubernetes (kubeadm, kubelet, kubectl) | v1.30.14 | — |
| | Sistema operativo | Rocky Linux 10.2 aarch64, kernel 6.12 | — |
| | containerd | 2.4.2 (master), 2.2.7 (workers) | — |
| | Calico | v3.26.1 (instalado en clase) | — |
| | ingress-nginx | chart 4.14.5 / controller v1.14.5 | probado en 1.30-1.34 |
| | nfs-subdir-external-provisioner | chart 4.0.18 / v4.0.2 | APIs estables |
| | Helm | v3.22.1 | cliente |
| CD | Argo CD | v3.0.23 | probado en 1.29-1.32 |
| CI | Tekton Pipelines | v1.18.0 (LTS) | requiere ≥ 1.28 |
| | Tekton Triggers | v0.38.0 | requiere ≥ 1.28 |
| | Tekton Dashboard | v0.74.0 (solo lectura) | — |
| | Buildah / git / ngrok | quay.io/buildah/stable:v1.46.1 · alpine/git:v2.54.1 · ngrok/ngrok:3.39.13-alpine | arm64 |
| Observabilidad | kube-prometheus-stack | chart 94.3.0 (operator v0.95.2, Prometheus v3.16.0, Alertmanager v0.35.1, Grafana 13.3.2) | `kubeVersion >=1.25` |
| | Loki (SingleBinary, filesystem) | chart 7.7.0 / Loki 3.6.20 | — |
| | Tempo (monolítico) | chart 3.2.1 (grafana-community) / Tempo 3.1.1 | — |
| | Fluent Bit | chart 0.59.0 / Fluent Bit 5.2.1 | — |
| Tienda | PostgreSQL / Redis | postgres:17.12-alpine3.24 · redis:7.4.12-alpine3.22 | — |
| | Python | python:3.13.18-slim-trixie | — |
| | Bibliotecas | FastAPI 0.165.0 · uvicorn 0.55.0 · psycopg 3.3.9 · redis 8.2.0 · httpx 0.29.0 · prometheus-client 0.26.0 · OpenTelemetry SDK 1.45.2 / instrumentaciones 0.66b2 | — |

## 9. Cómo reproducir la instalación

Requisitos: Mac con Apple Silicon y VMware Fusion; 3 VMs Rocky Linux 10.2 aarch64 en la red NAT; el
clúster de clase (kubeadm 1.30 + Calico) en master y worker01; cuentas de GitHub (2 repos públicos y un
token *fine-grained* con Contents RW), Docker Hub (token Read & Write), Telegram (bot de @BotFather y
`chat_id` del grupo) y ngrok (authtoken y dominio gratuito). Los scripts están en [`infra/`](infra/) y
cada uno se puede repetir sin romper nada.

**Fase 1 · Clúster** (detalle en [`infra/README-fase1.md`](infra/README-fase1.md))

```bash
# En cada nodo (copiar infra/fase1 a ~/fase1 y rellenar nodes.env a partir de nodes.env.example)
sudo bash ~/fase1/00-diagnostico.sh             # solo lectura
sudo ~/fase1/01-ip-fija.sh [IP]                 # IP fija + DNS 1.1.1.1/8.8.8.8
sudo ~/fase1/02-preparar-nodo.sh <hostname>     # swap, SELinux, firewalld, sysctl, rp_filter, chrony, containerd, kubelet
# worker02: clon completo de worker01, primero SIN red
sudo ~/fase1/03-limpiar-clon.sh k8s-worker02
# unirlo: en el master `sudo kubeadm token create --print-join-command` y ejecutar la salida en worker02
# En el master
sudo ~/fase1/04-nfs-servidor.sh /dev/nvme0n2    # disco dedicado de 20 GB
sudo ~/fase1/05-addons.sh                       # Helm, NFS + StorageClass, ingress-nginx, namespaces
sudo ~/fase1/06-verificar.sh                    # → FASE 1 COMPLETA
```

**Fase 2 · Repos, imágenes iniciales y Secret de la BD**

```bash
# En el Mac, en la carpeta que contiene equipoY-app/ y equipoY-gitops/
./equipoY-app/infra/configurar-placeholders.sh <usuario-dockerhub> <usuario-github> 192.168.14.130
# git init + push de los dos repos
./equipoY-app/infra/fase2/publicar-imagenes-iniciales.sh <usuario-dockerhub>   # tag = SHA; luego push de gitops
# En el master
sudo ~/fase1/crear-secretos.sh                  # postgres-credenciales (contraseña aleatoria)
```

**Fase 3 · Argo CD y Tekton**

```bash
# En el master: 01-argocd.sh se copia a ~/fase1 (usa nodes.env)
sudo ~/fase1/01-argocd.sh <usuario-github>      # Argo CD + Ingress + Application raiz (app-of-apps)
git clone https://github.com/<usuario-github>/equipoY-app.git ~/equipoY-app
~/equipoY-app/infra/fase3/02-tekton.sh          # Tekton + Secrets de Docker Hub/GitHub + Pipeline + Triggers
~/equipoY-app/infra/fase3/05-tunel-ngrok.sh     # túnel con dominio fijo
~/equipoY-app/infra/fase3/03-webhook.sh         # URL y secreto → GitHub → Settings → Webhooks
```

**Fase 4 · Observabilidad**

```bash
# En el Mac: chatID del grupo en equipoY-gitops/monitoring/alertmanagerconfig-telegram.yaml
# En el master
~/equipoY-app/infra/fase4/01-secretos-monitoreo.sh   # grafana-admin y telegram-bot
# En el Mac: push de equipoY-gitops (apps/ y monitoring/); Argo CD instala todo
./equipoY-app/infra/fase4/02-probar-telegram.sh      # alerta de prueba → 🔥 y luego ✅
```

**Verificación final**: `./equipoY-app/infra/estado.sh` debe mostrar todo en ✅ (VMs, nodos, 7
Applications, pods, 6 sitios web, relojes y túnel).

## 10. Operación diaria y demos

1. Enciende el **master primero** (tiene el NFS) y luego los dos workers. En 3 a 5 min Kubernetes
   y Argo CD levantan solos los ~50 contenedores.
2. `./equipoY-app/infra/estado.sh` hasta ver todo en ✅.
3. Durante la demo: `caffeinate -dims` para que el Mac no se duerma.
4. Apagar: `sudo poweroff` en los workers y al final en el master.

| Demo | Script | Qué muestra |
|---|---|---|
| 1 · Despliegue automático | [`demo/demo1-despliegue.sh "texto"`](demo/demo1-despliegue.sh) | push → PipelineRun → Docker Hub → GitOps → Argo CD → el cambio en la tienda, con el tiempo total |
| 2 · Resiliencia | [`demo/demo2-resiliencia.sh`](demo/demo2-resiliencia.sh) | borrar `postgres-0` (los pedidos siguen); escalar a mano (Argo CD lo revierte) |
| 3 · Observabilidad | [`demo/demo3-observabilidad.sh`](demo/demo3-observabilidad.sh) | tirar inventario por Git → 5xx en Grafana → log ERROR → traza → Telegram → reparar → RESUELTA |
| Apoyo | [`demo/trafico.py`](demo/trafico.py), [`demo/reponer-inventario.sh`](demo/reponer-inventario.sh) | clientes simulados (`normal` o `abandono`); reponer 8 pares por talla |

**Video de respaldo** (máx. 5 min): guion en [`docs/guion-video.md`](docs/guion-video.md) · enlace: _pendiente de subir_.

## 11. Secretos

Ningún secreto está en Git: los Secrets se crean en el clúster con scripts que los piden por
teclado sin mostrarlos. Se revisó el historial de los dos repos en busca de tokens de GitHub, Docker
Hub y Telegram, sin resultados.

| Secret | Namespace | Contenido | Lo crea |
|---|---|---|---|
| `postgres-credenciales` | tienda | contraseña de PostgreSQL (aleatoria) | `infra/fase2/crear-secretos.sh` |
| `dockerhub` | ci | token de Docker Hub (dockerconfigjson) | `infra/fase3/02-tekton.sh` |
| `github-token` | ci | token de GitHub para hacer push al repo GitOps | `infra/fase3/02-tekton.sh` |
| `github-webhook` | ci | secreto HMAC del webhook (aleatorio) | `infra/fase3/02-tekton.sh` |
| `ngrok` | ci | authtoken y dominio del túnel | `infra/fase3/05-tunel-ngrok.sh` |
| `grafana-admin` | monitoring | usuario y contraseña de Grafana | `infra/fase4/01-secretos-monitoreo.sh` |
| `telegram-bot` | monitoring | token del bot | `infra/fase4/01-secretos-monitoreo.sh` |

## 12. Nuestro stack de observabilidad contra OpenSearch + Jaeger

Comparamos nuestro stack asignado (proyecto 5) con el del proyecto 3 (Fluent Bit → OpenSearch y
Jaeger con almacenamiento en OpenSearch). Los números de nuestro lado son memoria real medida en el
clúster el 2 de diciembre.

| Criterio | Fluent Bit → Loki + Tempo (nosotros) | Fluent Bit → OpenSearch + Jaeger |
|---|---|---|
| Memoria medida | Loki + Fluent Bit: **254 MiB**; Tempo: **318 MiB** | OpenSearch es una JVM; el documento del proyecto advierte que consume "varios GiB de RAM". En nuestros workers de 4 GB no habría cabido junto con la tienda |
| Cómo guarda los logs | Indexa solo las etiquetas (`namespace`, `app`, `level`) y comprime el texto en bloques en disco | Índice invertido de cada palabra: búsquedas de texto libre muy rápidas, a cambio de más disco y RAM |
| Lenguaje de consulta | LogQL (`{app="svc-carrito", level="ERROR"} \|= "pedido"`), parecido a PromQL | DQL/Lucene o PPL; más potente para análisis de texto |
| Interfaces | **Una sola**: Grafana para métricas, logs y trazas | Dos o tres: OpenSearch Dashboards para logs, Jaeger UI para trazas y Grafana para métricas |
| Log → traza | Campo derivado nativo en Grafana: un clic en `trace_id` | Hay que configurar enlaces entre OpenSearch Dashboards y Jaeger UI |
| Operación | Loki y Tempo en un pod cada uno, sin réplicas, sobre un PVC | Clúster de OpenSearch (heap, shards, índices por día, políticas de retención) |
| Dónde gana el otro | — | Búsqueda de texto completo y análisis ad hoc sobre muchos logs; agregaciones complejas |

**Qué ganamos**: cupo en 16 GB, una sola pantalla para todo y correlación log ↔ traza sin trabajo
extra. **Qué nos costó**: las búsquedas de texto libre en Loki son más lentas que en OpenSearch si no
se filtra antes por etiquetas, y hubo que diseñar bien las etiquetas para no crear miles de streams.

## 13. Problemas que encontramos

| Síntoma | Causa | Solución |
|---|---|---|
| worker01 NotReady desde hacía 11 días | Swap activa, sin `br_netfilter`, firewalld activo, SELinux enforcing | `02-preparar-nodo.sh` |
| worker02 NotReady: `lookup registry.k8s.io on 192.168.14.2:53: no such host` | El proxy DNS del NAT de Fusion devuelve paquetes malformados a consultas con EDNS (las de los programas en Go) | DNS 1.1.1.1 y 8.8.8.8 en los nodos |
| CoreDNS fuera del master: `dial tcp 10.96.0.1:443: i/o timeout` | El pool de Calico de clase (192.168.0.0/16) contiene la red de las VMs; con `rp_filter` estricto se descartaban las respuestas | `rp_filter=2` en `enp2s0`, `tunl0` y `default` |
| Reloj de los workers 10.6 h atrasado | Suspender la VM; chrony solo saltaba la hora al arrancar | `makestep 1.0 -1` en chrony |
| Master con < 200 MiB libres | Escritorio GNOME y `httpd` de una práctica | `multi-user.target` y `httpd` apagado |
| Grafana se reiniciaba (`OOMKilled`) | Límite de 384 MiB para Grafana 13 | 768 MiB, motor de alertas propio apagado y actualización sin pods simultáneos |
| El webhook dejó de llegar | Cloudflare eliminó el quick tunnel (DNS en `NXDOMAIN`) mientras el agente seguía "listo" | ngrok con dominio fijo + plan B manual |
| Pod de Tekton atorado en `Init:0/2`: `plugin type="calico" failed (add): ... connection is unauthorized: Unauthorized` | El token con el que el plugin CNI de Calico (v3.26) habla con la API venció sin renovarse; coincidió con los saltos de reloj por suspender las VMs | `kubectl -n kube-system rollout restart ds/calico-node` (genera token nuevo); no suspender las VMs |
| `helm: orden no encontrada` dentro de `sudo` | `secure_path` de sudo no incluye `/usr/local/bin` | `PATH` explícito en el script |

## 14. Limitaciones y qué haríamos con más presupuesto

- **Kubernetes 1.30 sin parches** y **ingress-nginx retirado** (marzo 2026): migrar a 1.35 y a Gateway API.
- **El NFS es un punto único de falla y no hay respaldos**: `pg_dump` nocturno fuera del clúster y
  almacenamiento replicado, o una base de datos administrada.
- **Una sola réplica de PostgreSQL**: réplica de lectura o un operador como CloudNativePG.
- **El pool de Calico se traslapa con la red de las VMs**: migrar a `10.244.0.0/16`.
- **Túnel en plan gratuito**: dominio propio con un túnel con nombre.
- **Secretos creados a mano**: Sealed Secrets o External Secrets para versionarlos cifrados.
- **Escalamiento manual**: HPA con prueba de carga.
- **Un solo ambiente**: staging + producción como dos carpetas del repo GitOps.

## 15. Estructura y pruebas

```
equipoY-app/
├── frontend/  svc-catalogo/  svc-carrito/  svc-inventario/   # app/, tests/, Containerfile, requirements
├── tekton/                                                   # Tasks, Pipeline, Triggers, túnel
├── infra/      fase1/ fase2/ fase3/ fase4/  estado.sh        # instalación y operación
├── demo/                                                     # guiones de las 3 demos y tráfico simulado
└── docs/                                                     # explicación, evidencias, presentación

equipoY-gitops/
├── apps/         # Applications de Argo CD (app-of-apps)
├── tienda/       # Kustomize: Deployments, Services, StatefulSet, Ingress, ConfigMaps
└── monitoring/   # ServiceMonitors, PrometheusRule, AlertmanagerConfig, dashboards JSON
```

**Pruebas**: 29 pruebas con pytest (frontend 6, catálogo 7, carrito 10, inventario 6). Usan dobles de
PostgreSQL, Redis y de los otros servicios, así que no necesitan nada corriendo. Corren en el pipeline
antes de construir la imagen; si fallan, no se publica nada.

```bash
cd svc-carrito    # o cualquier servicio
python3 -m venv .venv && . .venv/bin/activate
pip install -r requirements-dev.txt
pytest -q
```

Los cuatro servicios comparten `app/observabilidad.py` (logs JSON, métricas y trazas), copiado en
cada uno porque cada imagen se construye solo con su carpeta.
