"""svc-inventario: stock por modelo y talla en PostgreSQL, con caché en Redis.

Patrón cache-aside: se lee de Redis; si no está (miss), se lee de PostgreSQL y se
guarda en Redis con TTL. Al reservar stock se invalida la clave del producto.
Si Redis falla, el servicio sigue funcionando contra PostgreSQL (solo más lento).
"""
from __future__ import annotations

import json
import logging
import os

import psycopg
import redis
from fastapi import FastAPI, HTTPException
from fastapi.responses import JSONResponse
from opentelemetry.instrumentation.psycopg import PsycopgInstrumentor
from opentelemetry.instrumentation.redis import RedisInstrumentor
from prometheus_client import Counter
from psycopg.rows import dict_row
from pydantic import BaseModel, Field

from .observabilidad import VERSION, configurar_logs, instrumentar

configurar_logs()
log = logging.getLogger("inventario")

app = FastAPI(title="svc-inventario", version=VERSION)
instrumentar(app)
PsycopgInstrumentor().instrument()
RedisInstrumentor().instrument()

CACHE_TTL = int(os.getenv("CACHE_TTL_SEGUNDOS", "30"))
cache = redis.Redis.from_url(
    os.getenv("REDIS_URL", "redis://redis:6379/0"),
    socket_timeout=0.5,
    socket_connect_timeout=0.5,
    decode_responses=True,
)

CACHE_CONSULTAS = Counter("acasneakers_cache_consultas", "Consultas a la caché de inventario", ["resultado"])
RESERVAS = Counter("acasneakers_reservas", "Reservas de stock", ["resultado"])
UNIDADES_RESERVADAS = Counter("acasneakers_unidades_reservadas", "Pares reservados para pedidos")


class StockInsuficiente(Exception):
    def __init__(self, producto_id: int, talla: str):
        super().__init__(f"sin stock suficiente: producto {producto_id}, talla {talla}")
        self.producto_id, self.talla = producto_id, talla


class Item(BaseModel):
    producto_id: int
    talla: str
    cantidad: int = Field(gt=0, le=10)


class Reserva(BaseModel):
    items: list[Item] = Field(min_length=1)


def clave(producto_id: int) -> str:
    return f"inventario:{producto_id}"


def conectar() -> psycopg.Connection:
    return psycopg.connect(connect_timeout=3, row_factory=dict_row)


def leer_cache(producto_id: int) -> list[dict] | None:
    try:
        valor = cache.get(clave(producto_id))
    except redis.RedisError as exc:
        log.warning("Redis no disponible; se lee de PostgreSQL", extra={"datos": {"error": str(exc)}})
        CACHE_CONSULTAS.labels("error").inc()
        return None
    return json.loads(valor) if valor else None


def guardar_cache(producto_id: int, tallas: list[dict]) -> None:
    try:
        cache.setex(clave(producto_id), CACHE_TTL, json.dumps(tallas))
    except redis.RedisError as exc:
        log.warning("no se pudo escribir en Redis", extra={"datos": {"error": str(exc)}})


def invalidar_cache(producto_ids: set[int]) -> None:
    try:
        cache.delete(*[clave(p) for p in producto_ids])
    except redis.RedisError as exc:
        log.warning("no se pudo invalidar Redis", extra={"datos": {"error": str(exc)}})


def stock_db(producto_id: int) -> list[dict]:
    with conectar() as conn:
        return conn.execute(
            "SELECT talla, stock FROM inventario WHERE producto_id = %s ORDER BY talla::numeric",
            (producto_id,),
        ).fetchall()


def reservar_db(items: list[Item]) -> None:
    """Todo o nada: si una talla no alcanza, se revierte la transacción completa."""
    with conectar() as conn, conn.transaction():
        for it in items:
            cur = conn.execute(
                "UPDATE inventario SET stock = stock - %s "
                "WHERE producto_id = %s AND talla = %s AND stock >= %s",
                (it.cantidad, it.producto_id, it.talla, it.cantidad),
            )
            if cur.rowcount != 1:
                raise StockInsuficiente(it.producto_id, it.talla)


def liberar_db(items: list[Item]) -> None:
    with conectar() as conn, conn.transaction():
        for it in items:
            conn.execute(
                "UPDATE inventario SET stock = stock + %s WHERE producto_id = %s AND talla = %s",
                (it.cantidad, it.producto_id, it.talla),
            )


def dependencias_ok() -> dict[str, bool]:
    estado = {"postgres": True, "redis": True}
    try:
        with conectar() as conn:
            conn.execute("SELECT 1")
    except psycopg.Error:
        estado["postgres"] = False
    try:
        cache.ping()
    except redis.RedisError:
        estado["redis"] = False
    return estado


@app.get("/health")
def health(dependencias: bool = False):
    """Readiness solo exige PostgreSQL: sin Redis el servicio funciona, más lento."""
    if dependencias:
        estado = dependencias_ok()
        if not estado["postgres"]:
            return JSONResponse({"status": "degradado", **estado}, status_code=503)
        return {"status": "ok", **estado}
    return {"status": "ok", "version": VERSION}


@app.get("/inventario/{producto_id}")
def inventario(producto_id: int) -> dict:
    tallas = leer_cache(producto_id)
    if tallas is not None:
        CACHE_CONSULTAS.labels("hit").inc()
        return {"producto_id": producto_id, "tallas": tallas, "fuente": "cache"}
    CACHE_CONSULTAS.labels("miss").inc()
    tallas = stock_db(producto_id)
    if not tallas:
        raise HTTPException(status_code=404, detail="producto sin inventario")
    guardar_cache(producto_id, tallas)
    return {"producto_id": producto_id, "tallas": tallas, "fuente": "postgres"}


@app.post("/inventario/reservar")
def reservar(reserva: Reserva) -> dict:
    try:
        reservar_db(reserva.items)
    except StockInsuficiente as exc:
        RESERVAS.labels("sin_stock").inc()
        log.warning(str(exc), extra={"datos": {"producto_id": exc.producto_id, "talla": exc.talla}})
        raise HTTPException(status_code=409, detail=str(exc)) from exc
    invalidar_cache({it.producto_id for it in reserva.items})
    RESERVAS.labels("ok").inc()
    UNIDADES_RESERVADAS.inc(sum(it.cantidad for it in reserva.items))
    return {"reservado": True}


@app.post("/inventario/liberar")
def liberar(reserva: Reserva) -> dict:
    """Compensación: svc-carrito la llama si no pudo guardar el pedido tras reservar."""
    liberar_db(reserva.items)
    invalidar_cache({it.producto_id for it in reserva.items})
    log.warning("stock liberado por compensación", extra={"datos": {"items": len(reserva.items)}})
    return {"liberado": True}
