# AcaSneakers · equipoY-app

Tienda de sneakers sobre Kubernetes. Proyecto final DevOps 2026, FI UNAM, proyecto 5.
Equipo Y (un integrante: Gael Zamora).

> Este README crece con cada fase. La versión final incluye CI/CD, observabilidad,
> evidencias y la reproducción completa.

## Arquitectura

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
| `svc-inventario` | Stock por modelo y talla, caché en Redis | 1 | `inventario` + Redis |

El documento del proyecto pide un servicio de pedidos; aquí lo cubre `svc-carrito`,
que hace el checkout. La traza de un pedido recorre:
`frontend POST /checkout → svc-carrito POST /pedidos → svc-inventario POST /inventario/reservar → PostgreSQL`.

## Flujo de compra

1. `GET /`: catálogo desde `svc-catalogo`.
2. `GET /producto/{id}`: ficha y tallas con stock desde `svc-inventario` (Redis primero).
3. `POST /carrito/agregar`: crea el carrito si no existe (cookie) y agrega el par.
4. `POST /checkout`: `svc-carrito` reserva el stock (todo o nada) y guarda el pedido en
   una transacción. Si guardar falla, devuelve el stock reservado (compensación).
5. `GET /pedidos`: últimos pedidos leídos de PostgreSQL (prueba de persistencia).

## Métrica de negocio: carritos abandonados

- **Abandonado**: carrito en estado `abierto`, con al menos un artículo y sin actividad
  durante `ABANDONO_MINUTOS` (30 en producción; 2 en la demo, en el ConfigMap).
  `svc-carrito` lo revisa cada 30 s y lo marca como `abandonado`.
- **Tasa de abandono** = abandonados / (abandonados + convertidos) entre los carritos
  cerrados en los últimos `TASA_VENTANA_MINUTOS`.

| Métrica | Tipo |
|---|---|
| `acasneakers_carritos_creados_total` | counter |
| `acasneakers_carritos_convertidos_total` | counter |
| `acasneakers_carritos_abandonados_total` | counter |
| `acasneakers_carritos_abiertos` | gauge |
| `acasneakers_tasa_abandono` | gauge (0 a 1) |
| `acasneakers_pedidos_total`, `acasneakers_ingresos_pesos_total` | counter |

Cada servicio expone además `http_requests_total{method,route,code}`,
el histograma `http_request_duration_seconds{method,route}` y una métrica de su
dominio (`acasneakers_vistas_producto_total`, `acasneakers_cache_consultas_total{resultado}`,
`acasneakers_frontend_checkouts_total{resultado}`).

## Observabilidad en el código

- Logs JSON en stdout: `timestamp`, `level`, `service`, `message`, `trace_id`, `span_id`.
- OpenTelemetry: instrumentación de FastAPI, httpx, psycopg y Redis; exporta OTLP/HTTP
  a `OTEL_EXPORTER_OTLP_ENDPOINT`. Cambiar Tempo por Jaeger es cambiar esa variable.
- La página de error del frontend muestra el `trace_id` como "código de rastreo".
- `FALLA_PORCENTAJE` (0 a 1) hace que un servicio responda 500 a esa fracción de peticiones,
  para la demo de alertas.

Los cuatro servicios comparten `app/observabilidad.py`, copiado en cada uno porque
cada imagen se construye solo con su carpeta.

## Pruebas

```bash
cd svc-carrito    # o cualquier servicio
python3 -m venv .venv && . .venv/bin/activate
pip install -r requirements-dev.txt
pytest -q
```

Las pruebas usan dobles de PostgreSQL, Redis y de los otros servicios, así que no
necesitan nada corriendo. Corren en el pipeline de Tekton antes de construir la imagen.

## Estructura

```
frontend/  svc-catalogo/  svc-carrito/  svc-inventario/   # app/, tests/, Containerfile
infra/     # Fase 1 (clúster) y scripts de bootstrap; ver infra/README-fase1.md
tekton/    # Fase 3
```
