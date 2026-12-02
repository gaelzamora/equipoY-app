# CI con Tekton · AcaSneakers

**Tekton construye, Argo CD despliega.** El pipeline nunca toca el clúster: publica la
imagen y escribe el nuevo tag en `equipoY-gitops`. Argo CD ve ese commit y despliega.

```mermaid
flowchart LR
  P[git push a main<br/>equipoY-app] --> GH[GitHub webhook]
  GH --> T[cloudflared<br/>trycloudflare.com]
  T --> EL[EventListener el-github<br/>firma HMAC + solo main]
  EL --> PR[PipelineRun]
  PR --> C[clonar + detectar cambios]
  C --> PT[pruebas pytest]
  PT --> B[construir Buildah<br/>tag = SHA]
  B --> DH[(Docker Hub)]
  B --> G[actualizar-gitops<br/>newTag = SHA]
  G --> R[(equipoY-gitops)]
  R --> A[Argo CD sync]
```

| Archivo | Contenido |
|---|---|
| `00-namespace-rbac.yaml` | Namespace `ci` (Pod Security privileged para Buildah), ServiceAccounts `tekton-ci` y `tekton-triggers`, RBAC del EventListener |
| `10-task-clonar.yaml` | Clona en el SHA del push y decide qué servicios cambiaron (`git diff antes..después`) |
| `11-task-pruebas.yaml` | `pytest` del servicio en un venv |
| `12-task-construir.yaml` | `buildah build` + `push` a Docker Hub con tag = SHA completo del commit |
| `13-task-actualizar-gitops.yaml` | `sed` en `images[].newTag`, commit `ci: <servicios> -> <sha>` y push |
| `20-pipeline.yaml` | Pipeline `acasneakers-ci`; `when` salta los servicios sin cambios |
| `30-triggers.yaml` | TriggerBinding, TriggerTemplate y EventListener |
| `40-tunel-webhook.yaml` | Túnel cloudflared hacia el EventListener |
| `manual/pipelinerun-manual.yaml` | Corrida manual que construye los 4 servicios |

## Decisiones

- **Buildah y no Kaniko**: Kaniko se archivó en junio de 2025. Buildah necesita un
  contenedor privilegiado, por eso los PipelineRuns corren en el namespace `ci` y no en
  `tekton-pipelines` (que trae Pod Security `restricted`).
- **Solo se construye lo que cambió**: un cambio en `frontend/` construye una imagen, no
  cuatro. Con 4 GB por worker, las tareas van en cadena.
- **Túnel cloudflared** (quick tunnel): el clúster está en la red NAT de VMware y no es
  accesible desde internet. cloudflared hace una conexión saliente; no necesita cuenta.
  Se descartó smee.io porque re-serializa el JSON y rompe la firma HMAC de GitHub.
  La URL cambia si el pod se reinicia: `infra/fase3/03-webhook.sh` la vuelve a mostrar.
  Cloudflare puede cerrar un quick tunnel sin aviso (`Unauthorized: Tunnel not found`, pasó el 2 dic):
  un livenessProbe reinicia el pod a los ~3 min y obtiene URL nueva. `infra/estado.sh` prueba el túnel
  de punta a punta. Plan B: `infra/fase3/04-disparar-manual.sh` crea el PipelineRun del último commit.
  Con más presupuesto: un túnel con nombre (cuenta de Cloudflare y dominio propio) mantiene la URL fija.
- **Secretos**: `dockerhub` (dockerconfigjson), `github-token` y `github-webhook` se crean
  en el clúster con `infra/fase3/02-tekton.sh`, que los pide por teclado. No están en Git.

## Versiones

| Componente | Versión | Compatibilidad |
|---|---|---|
| Tekton Pipelines | v1.18.0 (LTS) | Kubernetes ≥ 1.28 |
| Tekton Triggers | v0.38.0 | Kubernetes ≥ 1.28 |
| Tekton Dashboard | v0.74.0 (solo lectura) | — |
| Buildah | quay.io/buildah/stable:v1.46.1 (arm64) | — |
| git | docker.io/alpine/git:v2.54.1 (arm64) | — |
| cloudflared | docker.io/cloudflare/cloudflared:2026.11.2 (arm64) | — |

## Operación

```bash
kubectl -n ci get pipelineruns                       # historial
kubectl -n ci create -f tekton/manual/pipelinerun-manual.yaml   # construir todo a mano
kubectl -n ci logs -l eventlistener=github --tail=20 # ¿llegó el webhook?
```
