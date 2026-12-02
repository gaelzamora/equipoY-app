"""svc-carrito: carritos, checkout (pedidos) y métrica de negocio de carritos abandonados.

Definición de "carrito abandonado" (documentada en el README):
  un carrito en estado 'abierto', con al menos un artículo, cuya última actividad
  (agregar o quitar artículos) es más antigua que ABANDONO_MINUTOS. Un proceso en
  segundo plano lo marca como 'abandonado' cada ABANDONO_REVISION_SEGUNDOS.

Tasa de abandono = abandonados / (abandonados + convertidos) entre los carritos que
se cerraron en los últimos TASA_VENTANA_MINUTOS.

Recorrido de un pedido (lo que muestra la traza):
  frontend -> POST /pedidos (este servicio) -> POST /inventario/reservar (svc-inventario)
           -> INSERT pedidos / pedido_items en PostgreSQL
"""
from __future__ import annotations

import asyncio
import contextlib
import logging
import os
from contextlib import asynccontextmanager
from decimal import Decimal
from uuid import UUID

import httpx
import psycopg
from fastapi import FastAPI, HTTPException
from fastapi.responses import JSONResponse
from opentelemetry.instrumentation.httpx import HTTPXClientInstrumentor
from opentelemetry.instrumentation.psycopg import PsycopgInstrumentor
from prometheus_client import Counter, Gauge
from psycopg.rows import dict_row
from pydantic import BaseModel, Field

from .observabilidad import VERSION, configurar_logs, instrumentar

configurar_logs()
log = logging.getLogger("carrito")

CATALOGO_URL = os.getenv("CATALOGO_URL", "http://svc-catalogo:8000")
INVENTARIO_URL = os.getenv("INVENTARIO_URL", "http://svc-inventario:8000")
ABANDONO_MINUTOS = float(os.getenv("ABANDONO_MINUTOS", "30"))
ABANDONO_REVISION_SEGUNDOS = float(os.getenv("ABANDONO_REVISION_SEGUNDOS", "30"))
TASA_VENTANA_MINUTOS = float(os.getenv("TASA_VENTANA_MINUTOS", "60"))
ABANDONO_ACTIVO = os.getenv("ABANDONO_ACTIVO", "true").lower() == "true"

# --- Métricas de negocio -----------------------------------------------------------
CREADOS = Counter("acasneakers_carritos_creados", "Carritos creados")
CONVERTIDOS = Counter("acasneakers_carritos_convertidos", "Carritos que terminaron en pedido")
ABANDONADOS = Counter("acasneakers_carritos_abandonados", "Carritos marcados como abandonados")
ABIERTOS = Gauge("acasneakers_carritos_abiertos", "Carritos abiertos con al menos un artículo")
TASA = Gauge(
    "acasneakers_tasa_abandono",
    "abandonados / (abandonados + convertidos) en la ventana TASA_VENTANA_MINUTOS (0 a 1)",
)
PEDIDOS = Counter("acasneakers_pedidos", "Pedidos generados")
INGRESOS = Counter("acasneakers_ingresos_pesos", "Monto vendido en pesos MXN")


class ItemNuevo(BaseModel):
    producto_id: int
    talla: str = Field(min_length=1, max_length=5)
    cantidad: int = Field(default=1, gt=0, le=10)


class PedidoNuevo(BaseModel):
    carrito_id: UUID
    cliente_nombre: str = Field(min_length=2, max_length=120)
    cliente_email: str = Field(pattern=r"^[^@\s]+@[^@\s]+\.[^@\s]+$", max_length=200)


# --- Acceso a datos ----------------------------------------------------------------
def conectar() -> psycopg.Connection:
    return psycopg.connect(connect_timeout=3, row_factory=dict_row)


def crear_carrito_db() -> str:
    with conectar() as conn:
        return str(conn.execute("INSERT INTO carritos DEFAULT VALUES RETURNING id").fetchone()["id"])


def obtener_carrito_db(carrito_id: UUID) -> dict | None:
    with conectar() as conn:
        carrito = conn.execute(
            "SELECT id::text, estado, creado_en, actualizado_en FROM carritos WHERE id = %s", (carrito_id,)
        ).fetchone()
        if carrito is None:
            return None
        carrito["items"] = conn.execute(
            "SELECT id, producto_id, nombre, talla, cantidad, precio_unitario::float AS precio_unitario "
            "FROM carrito_items WHERE carrito_id = %s ORDER BY id",
            (carrito_id,),
        ).fetchall()
    carrito["total"] = round(sum(i["precio_unitario"] * i["cantidad"] for i in carrito["items"]), 2)
    return carrito


def agregar_item_db(carrito_id: UUID, item: ItemNuevo, producto: dict) -> None:
    with conectar() as conn, conn.transaction():
        conn.execute(
            "INSERT INTO carrito_items (carrito_id, producto_id, nombre, talla, cantidad, precio_unitario) "
            "VALUES (%s, %s, %s, %s, %s, %s) "
            "ON CONFLICT (carrito_id, producto_id, talla) "
            "DO UPDATE SET cantidad = LEAST(carrito_items.cantidad + EXCLUDED.cantidad, 10)",
            (carrito_id, item.producto_id, producto["nombre"], item.talla, item.cantidad, producto["precio"]),
        )
        conn.execute("UPDATE carritos SET actualizado_en = now() WHERE id = %s", (carrito_id,))


def quitar_item_db(carrito_id: UUID, item_id: int) -> bool:
    with conectar() as conn, conn.transaction():
        cur = conn.execute("DELETE FROM carrito_items WHERE id = %s AND carrito_id = %s", (item_id, carrito_id))
        conn.execute("UPDATE carritos SET actualizado_en = now() WHERE id = %s", (carrito_id,))
        return cur.rowcount == 1


def guardar_pedido_db(carrito: dict, pedido: PedidoNuevo) -> dict | None:
    """Guarda el pedido y cierra el carrito en una sola transacción.

    Devuelve None si el carrito dejó de estar abierto (por ejemplo, se marcó como
    abandonado entre la lectura y este punto).
    """
    total = Decimal(str(carrito["total"]))
    with conectar() as conn, conn.transaction():
        cerrado = conn.execute(
            "UPDATE carritos SET estado = 'convertido', cerrado_en = now() "
            "WHERE id = %s AND estado = 'abierto' RETURNING id",
            (pedido.carrito_id,),
        ).fetchone()
        if cerrado is None:
            return None
        fila = conn.execute(
            "INSERT INTO pedidos (carrito_id, cliente_nombre, cliente_email, total) "
            "VALUES (%s, %s, %s, %s) RETURNING id, creado_en",
            (pedido.carrito_id, pedido.cliente_nombre, pedido.cliente_email, total),
        ).fetchone()
        with conn.cursor() as cur:
            cur.executemany(
                "INSERT INTO pedido_items (pedido_id, producto_id, nombre, talla, cantidad, precio_unitario) "
                "VALUES (%s, %s, %s, %s, %s, %s)",
                [
                    (fila["id"], i["producto_id"], i["nombre"], i["talla"], i["cantidad"], i["precio_unitario"])
                    for i in carrito["items"]
                ],
            )
    return {"id": fila["id"], "creado_en": fila["creado_en"], "total": float(total)}


def listar_pedidos_db(limite: int) -> list[dict]:
    with conectar() as conn:
        return conn.execute(
            "SELECT p.id, p.cliente_nombre, p.total::float AS total, p.creado_en, "
            "       COALESCE(sum(i.cantidad), 0)::int AS pares "
            "FROM pedidos p LEFT JOIN pedido_items i ON i.pedido_id = p.id "
            "GROUP BY p.id ORDER BY p.id DESC LIMIT %s",
            (limite,),
        ).fetchall()


def obtener_pedido_db(pedido_id: int) -> dict | None:
    with conectar() as conn:
        pedido = conn.execute(
            "SELECT id, carrito_id::text, cliente_nombre, cliente_email, total::float AS total, creado_en "
            "FROM pedidos WHERE id = %s",
            (pedido_id,),
        ).fetchone()
        if pedido:
            pedido["items"] = conn.execute(
                "SELECT producto_id, nombre, talla, cantidad, precio_unitario::float AS precio_unitario "
                "FROM pedido_items WHERE pedido_id = %s ORDER BY id",
                (pedido_id,),
            ).fetchall()
        return pedido


def revisar_abandonados_db() -> tuple[int, int, float]:
    """Marca abandonados y recalcula los gauges. Devuelve (nuevos, abiertos, tasa)."""
    with conectar() as conn, conn.transaction():
        nuevos = conn.execute(
            "UPDATE carritos c SET estado = 'abandonado', cerrado_en = now() "
            "WHERE c.estado = 'abierto' AND c.actualizado_en < now() - make_interval(secs => %s) "
            "AND EXISTS (SELECT 1 FROM carrito_items i WHERE i.carrito_id = c.id) RETURNING c.id",
            (ABANDONO_MINUTOS * 60,),
        ).rowcount
        abiertos = conn.execute(
            "SELECT count(*) AS n FROM carritos c WHERE c.estado = 'abierto' "
            "AND EXISTS (SELECT 1 FROM carrito_items i WHERE i.carrito_id = c.id)"
        ).fetchone()["n"]
        fila = conn.execute(
            "SELECT count(*) FILTER (WHERE estado = 'abandonado') AS ab, "
            "       count(*) FILTER (WHERE estado = 'convertido') AS conv "
            "FROM carritos WHERE cerrado_en > now() - make_interval(secs => %s)",
            (TASA_VENTANA_MINUTOS * 60,),
        ).fetchone()
    cerrados = fila["ab"] + fila["conv"]
    return nuevos, abiertos, (fila["ab"] / cerrados if cerrados else 0.0)


def db_disponible() -> bool:
    try:
        with conectar() as conn:
            conn.execute("SELECT 1")
        return True
    except psycopg.Error:
        return False


# --- Llamadas a otros servicios (propagan el trace por la cabecera traceparent) ------
HTTPXClientInstrumentor().instrument()
http = httpx.Client(timeout=httpx.Timeout(3.0))


def producto_catalogo(producto_id: int) -> dict | None:
    r = http.get(f"{CATALOGO_URL}/productos/{producto_id}")
    if r.status_code == 404:
        return None
    r.raise_for_status()
    return r.json()


def items_reserva(carrito: dict) -> dict:
    return {
        "items": [
            {"producto_id": i["producto_id"], "talla": i["talla"], "cantidad": i["cantidad"]}
            for i in carrito["items"]
        ]
    }


def reservar_inventario(carrito: dict) -> None:
    r = http.post(f"{INVENTARIO_URL}/inventario/reservar", json=items_reserva(carrito))
    if r.status_code == 409:
        raise HTTPException(status_code=409, detail=r.json().get("detail", "sin stock"))
    r.raise_for_status()


def liberar_inventario(carrito: dict) -> None:
    try:
        http.post(f"{INVENTARIO_URL}/inventario/liberar", json=items_reserva(carrito)).raise_for_status()
    except httpx.HTTPError:
        log.exception("no se pudo liberar el stock reservado", extra={"datos": {"carrito_id": carrito["id"]}})


# --- Tarea en segundo plano: carritos abandonados ----------------------------------
async def vigilar_abandonados() -> None:
    from opentelemetry.instrumentation.utils import suppress_instrumentation

    while True:
        try:
            with suppress_instrumentation():  # sin trazas sueltas cada 30 s
                nuevos, abiertos, tasa = await asyncio.to_thread(revisar_abandonados_db)
            if nuevos:
                ABANDONADOS.inc(nuevos)
                log.info(
                    "carritos marcados como abandonados",
                    extra={"datos": {"nuevos": nuevos, "tasa_abandono": round(tasa, 3)}},
                )
            ABIERTOS.set(abiertos)
            TASA.set(tasa)
        except Exception:  # noqa: BLE001 - la tarea nunca debe morir
            log.exception("falló la revisión de carritos abandonados")
        await asyncio.sleep(ABANDONO_REVISION_SEGUNDOS)


@asynccontextmanager
async def ciclo_de_vida(_: FastAPI):
    tarea = asyncio.create_task(vigilar_abandonados()) if ABANDONO_ACTIVO else None
    yield
    if tarea:
        tarea.cancel()
        with contextlib.suppress(asyncio.CancelledError):
            await tarea


app = FastAPI(title="svc-carrito", version=VERSION, lifespan=ciclo_de_vida)
instrumentar(app)
PsycopgInstrumentor().instrument()


# --- API ---------------------------------------------------------------------------
@app.get("/health")
def health(dependencias: bool = False):
    if dependencias and not db_disponible():
        return JSONResponse({"status": "degradado", "postgres": "sin conexión"}, status_code=503)
    return {"status": "ok", "version": VERSION}


@app.post("/carritos", status_code=201)
def crear_carrito() -> dict:
    carrito_id = crear_carrito_db()
    CREADOS.inc()
    log.info("carrito creado", extra={"datos": {"carrito_id": carrito_id}})
    return {"id": carrito_id, "estado": "abierto", "items": [], "total": 0}


def carrito_abierto(carrito_id: UUID) -> dict:
    carrito = obtener_carrito_db(carrito_id)
    if carrito is None:
        raise HTTPException(status_code=404, detail="carrito no encontrado")
    if carrito["estado"] != "abierto":
        raise HTTPException(status_code=409, detail=f"el carrito está {carrito['estado']}")
    return carrito


@app.get("/carritos/{carrito_id}")
def ver_carrito(carrito_id: UUID) -> dict:
    carrito = obtener_carrito_db(carrito_id)
    if carrito is None:
        raise HTTPException(status_code=404, detail="carrito no encontrado")
    return carrito


@app.post("/carritos/{carrito_id}/items")
def agregar_item(carrito_id: UUID, item: ItemNuevo) -> dict:
    carrito_abierto(carrito_id)
    producto = producto_catalogo(item.producto_id)
    if producto is None:
        raise HTTPException(status_code=404, detail="producto no encontrado")
    agregar_item_db(carrito_id, item, producto)
    return obtener_carrito_db(carrito_id)


@app.delete("/carritos/{carrito_id}/items/{item_id}")
def quitar_item(carrito_id: UUID, item_id: int) -> dict:
    carrito_abierto(carrito_id)
    if not quitar_item_db(carrito_id, item_id):
        raise HTTPException(status_code=404, detail="artículo no encontrado")
    return obtener_carrito_db(carrito_id)


@app.post("/pedidos", status_code=201)
def crear_pedido(pedido: PedidoNuevo) -> dict:
    carrito = carrito_abierto(pedido.carrito_id)
    if not carrito["items"]:
        raise HTTPException(status_code=400, detail="el carrito está vacío")

    reservar_inventario(carrito)  # 409 si no hay stock; 5xx si inventario está caído
    try:
        guardado = guardar_pedido_db(carrito, pedido)
    except Exception:
        liberar_inventario(carrito)  # compensación: devolver el stock reservado
        raise
    if guardado is None:
        liberar_inventario(carrito)
        raise HTTPException(status_code=409, detail="el carrito ya no está abierto")

    CONVERTIDOS.inc()
    PEDIDOS.inc()
    INGRESOS.inc(guardado["total"])
    log.info(
        "pedido generado",
        extra={"datos": {"pedido_id": guardado["id"], "carrito_id": carrito["id"], "total": guardado["total"]}},
    )
    return {"id": guardado["id"], "carrito_id": carrito["id"], "total": guardado["total"], "items": carrito["items"]}


@app.get("/pedidos")
def pedidos(limite: int = 20) -> list[dict]:
    return listar_pedidos_db(min(max(limite, 1), 100))


@app.get("/pedidos/{pedido_id}")
def ver_pedido(pedido_id: int) -> dict:
    pedido = obtener_pedido_db(pedido_id)
    if pedido is None:
        raise HTTPException(status_code=404, detail="pedido no encontrado")
    return pedido
