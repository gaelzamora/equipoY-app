# Evidencias · AcaSneakers

Capturas y salidas reales del clúster. Las imágenes viven en [`evidencias/`](evidencias/);
la evidencia en texto (salidas de `kubectl` y de la API de Prometheus) está en
[`evidencias/salidas-clúster.txt`](evidencias/salidas-clúster.txt).

## Las que pide el documento del proyecto

| # | Evidencia | Archivo | Qué se ve |
|---|---|---|---|
| 1 | **Argo CD Synced/Healthy** | [`01-argocd-synced-healthy.png`](evidencias/01-argocd-synced-healthy.png) | Las 7 Applications (`raiz`, `tienda`, `kube-prometheus-stack`, `loki`, `tempo`, `fluent-bit`, `monitoring`) en Healthy y Synced, con sus charts y versiones fijadas |
| 2 | **PipelineRun exitoso** (lista) | [`02-tekton-pipelinerun-lista.png`](evidencias/02-tekton-pipelinerun-lista.png) | `acasneakers-ci-hnqfv` en Completed, disparado por `github \| push-a-main` (el webhook) |
| 3 | **PipelineRun exitoso** (detalle) | [`03-tekton-pipelinerun-detalle.png`](evidencias/03-tekton-pipelinerun-detalle.png) | Etiquetas `acasneakers/origen: webhook` y `acasneakers/commit`; tareas `clonar`, `pruebas-frontend`, `construir-frontend` y `actualizar-gitops` en verde; los otros servicios como *skipped* porque solo cambió `frontend` |
| 4 | **Targets UP** | [`04-grafana-aplicacion.png`](evidencias/04-grafana-aplicacion.png) + texto | *Targets UP = 6*, 3.22 peticiones/s, 0% de errores 5xx, latencia p95 de 46.2 ms. La lista de los 6 targets en `UP` está en `salidas-clúster.txt` |
| 5 | **Mensaje de Telegram** (alerta y resuelto) | [`07-telegram-alerta-y-resuelta.png`](evidencias/07-telegram-alerta-y-resuelta.png) | 🔥 `Errores5xxAltos` (severidad critical, namespace tienda, servicio frontend, 8.745% de 5xx) a las 6:30 p.m. y ✅ `MicroservicioCaido` resuelta (svc-inventario) a las 6:33 p.m., durante el ensayo de la Demo 3 |

## Adicionales

| # | Evidencia | Archivo | Qué se ve |
|---|---|---|---|
| 6 | Dashboard de infraestructura | [`05-grafana-infraestructura.png`](evidencias/05-grafana-infraestructura.png) | 3 nodos Ready, 49 pods Running, 0 con problemas, 14 PVC Bound, disco NFS al 5.23%, CPU, memoria, disco y red por nodo |
| 7 | Dashboard de negocio | [`06-grafana-negocio.png`](evidencias/06-grafana-negocio.png) | Tasa de abandono 20.8% (umbral 50%), 145 carritos creados, 116 convertidos y 27 abandonados en 1 h, 518 pedidos en 24 h |
| 8 | Nodos, PVC, deployments, Applications, PipelineRuns, targets, reglas y Secrets | [`salidas-clúster.txt`](evidencias/salidas-clúster.txt) | Salidas reales de `kubectl` y de la API de Prometheus |

## Video de respaldo

Guion: [`guion-video.md`](guion-video.md) · enlace: _pendiente de subir_.
