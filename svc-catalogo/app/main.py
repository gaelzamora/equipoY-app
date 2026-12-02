"""svc-catalogo: productos de AcaSneakers, leídos de PostgreSQL."""
from __future__ import annotations

import logging

import psycopg
from fastapi import FastAPI, HTTPException
from fastapi.responses import JSONResponse
from opentelemetry.instrumentation.psycopg import PsycopgInstrumentor
from prometheus_client import Counter
from psycopg.rows import dict_row

from .observabilidad import VERSION, configurar_logs, instrumentar

configurar_logs()
log = logging.getLogger("catalogo")

app = FastAPI(title="svc-catalogo", version=VERSION)
instrumentar(app)
PsycopgInstrumentor().instrument()

VISTAS = Counter("acasneakers_vistas_producto", "Consultas al detalle de un producto", ["marca"])

COLUMNAS = "id, sku, nombre, marca, color, color_hex, precio::float AS precio, descripcion"


def conectar() -> psycopg.Connection:
    # Sin DSN: psycopg toma PGHOST, PGPORT, PGDATABASE, PGUSER y PGPASSWORD del entorno.
    return psycopg.connect(connect_timeout=3, row_factory=dict_row)


def listar_productos(marca: str | None = None) -> list[dict]:
    sql, params = f"SELECT {COLUMNAS} FROM productos", []
    if marca:
        sql += " WHERE lower(marca) = lower(%s)"
        params.append(marca)
    with conectar() as conn:
        return conn.execute(sql + " ORDER BY id", params).fetchall()


def obtener_producto(producto_id: int) -> dict | None:
    with conectar() as conn:
        return conn.execute(f"SELECT {COLUMNAS} FROM productos WHERE id = %s", (producto_id,)).fetchone()


def db_disponible() -> bool:
    try:
        with conectar() as conn:
            conn.execute("SELECT 1")
        return True
    except psycopg.Error as exc:
        log.warning("PostgreSQL no responde", extra={"datos": {"error": str(exc)}})
        return False


@app.get("/health")
def health(dependencias: bool = False):
    """Liveness usa /health; readiness usa /health?dependencias=true (revisa PostgreSQL)."""
    if dependencias and not db_disponible():
        return JSONResponse({"status": "degradado", "postgres": "sin conexión"}, status_code=503)
    return {"status": "ok", "version": VERSION}


@app.get("/productos")
def productos(marca: str | None = None) -> list[dict]:
    return listar_productos(marca)


@app.get("/productos/{producto_id}")
def producto(producto_id: int) -> dict:
    encontrado = obtener_producto(producto_id)
    if encontrado is None:
        raise HTTPException(status_code=404, detail="producto no encontrado")
    VISTAS.labels(encontrado["marca"]).inc()
    return encontrado
