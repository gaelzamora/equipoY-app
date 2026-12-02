"""Observabilidad común de AcaSneakers.

Este archivo es IDÉNTICO en los 4 servicios. Se copia a propósito: cada imagen se
construye solo con la carpeta de su servicio. Si lo cambias, cópialo a los demás:
    for s in frontend svc-carrito svc-inventario; do cp svc-catalogo/app/observabilidad.py $s/app/; done

Qué hace:
- Logs JSON en stdout con nivel, servicio, trace_id y span_id (Fluent Bit -> Loki).
- Métricas Prometheus: http_requests_total{method,route,code} y el histograma
  http_request_duration_seconds{method,route}, en /metrics.
- Trazas OpenTelemetry exportadas por OTLP/HTTP. El destino sale de la variable
  OTEL_EXPORTER_OTLP_ENDPOINT: pasar de Tempo a Jaeger es cambiar esa variable.
- Inyección de fallas (FALLA_PORCENTAJE entre 0 y 1) para la demo de observabilidad.
"""
from __future__ import annotations

import json
import logging
import os
import random
import sys
import time
from datetime import datetime, timezone

from fastapi import FastAPI, Request
from fastapi.responses import JSONResponse, Response
from opentelemetry import trace
from opentelemetry.instrumentation.fastapi import FastAPIInstrumentor
from opentelemetry.sdk.resources import Resource
from opentelemetry.sdk.trace import TracerProvider
from opentelemetry.sdk.trace.export import BatchSpanProcessor
from opentelemetry.trace import Status, StatusCode
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Gauge, Histogram, generate_latest
from starlette.routing import Match

SERVICIO = os.getenv("OTEL_SERVICE_NAME", "acasneakers")
VERSION = os.getenv("APP_VERSION", "dev")

HTTP_PETICIONES = Counter(
    "http_requests", "Peticiones HTTP atendidas", ["method", "route", "code"]
)
HTTP_LATENCIA = Histogram(
    "http_request_duration_seconds",
    "Latencia de las peticiones HTTP en segundos",
    ["method", "route"],
    buckets=(0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0),
)
BUILD_INFO = Gauge("acasneakers_build_info", "Versión desplegada (tag = SHA del commit)", ["version"])
BUILD_INFO.labels(VERSION).set(1)


def trace_id_actual() -> str | None:
    ctx = trace.get_current_span().get_span_context()
    return format(ctx.trace_id, "032x") if ctx.is_valid else None


class FormatoJSON(logging.Formatter):
    """Una línea JSON por evento. Grafana extrae el trace_id con: "trace_id":"(\\w+)"."""

    def format(self, record: logging.LogRecord) -> str:
        ctx = trace.get_current_span().get_span_context()
        doc = {
            "timestamp": datetime.fromtimestamp(record.created, tz=timezone.utc).isoformat(
                timespec="milliseconds"
            ),
            "level": record.levelname,
            "service": SERVICIO,
            "logger": record.name,
            "message": record.getMessage(),
            "trace_id": format(ctx.trace_id, "032x") if ctx.is_valid else None,
            "span_id": format(ctx.span_id, "016x") if ctx.is_valid else None,
        }
        datos = getattr(record, "datos", None)
        if isinstance(datos, dict):
            doc.update(datos)
        if record.exc_info:
            doc["exception"] = self.formatException(record.exc_info)
        return json.dumps(doc, ensure_ascii=False, default=str, separators=(",", ":"))


def configurar_logs() -> None:
    handler = logging.StreamHandler(sys.stdout)
    handler.setFormatter(FormatoJSON())
    raiz = logging.getLogger()
    raiz.handlers = [handler]
    raiz.setLevel(os.getenv("LOG_LEVEL", "INFO").upper())
    # uvicorn trae sus propios handlers de texto; sus mensajes se redirigen al JSON.
    for nombre in ("uvicorn", "uvicorn.error"):
        lg = logging.getLogger(nombre)
        lg.handlers = []
        lg.propagate = True
    # El log de acceso de uvicorn se apaga: el middleware ya registra cada petición
    # con ruta, código, duración y trace_id.
    acceso = logging.getLogger("uvicorn.access")
    acceso.handlers = []
    acceso.propagate = False


def _ruta(app: FastAPI, scope: dict) -> str:
    """Plantilla de la ruta (/productos/{producto_id}) para no crear una serie por id."""
    for r in app.router.routes:
        match, _ = r.matches(scope)
        if match == Match.FULL:
            return getattr(r, "path", "otra")
    return "sin_ruta"


class FallaInyectada(Exception):
    pass


def instrumentar(app: FastAPI) -> None:
    """Agrega /metrics, el middleware de métricas y logs, y las trazas de OpenTelemetry."""
    log = logging.getLogger("http")
    tasa_falla = float(os.getenv("FALLA_PORCENTAJE") or 0)

    @app.get("/metrics", include_in_schema=False)
    def metrics() -> Response:
        return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)

    # Se registra ANTES de instrumentar FastAPI para que el span de OpenTelemetry
    # envuelva a este middleware y los logs lleven trace_id.
    @app.middleware("http")
    async def metricas_y_logs(request: Request, call_next):
        path = request.url.path
        if path == "/metrics":
            return await call_next(request)
        ruta = _ruta(app, request.scope)
        inicio = time.perf_counter()
        try:
            if tasa_falla > 0 and path != "/health" and random.random() < tasa_falla:
                raise FallaInyectada(f"falla inyectada (FALLA_PORCENTAJE={tasa_falla})")
            respuesta = await call_next(request)
        except Exception as exc:  # noqa: BLE001 - se registra y se responde 500
            span = trace.get_current_span()
            span.record_exception(exc)
            span.set_status(Status(StatusCode.ERROR, str(exc)))
            log.exception(
                "error no controlado en %s %s",
                request.method,
                path,
                extra={"datos": {"method": request.method, "path": path, "error": type(exc).__name__}},
            )
            respuesta = JSONResponse(
                {"detail": "error interno", "trace_id": trace_id_actual()}, status_code=500
            )
        duracion = time.perf_counter() - inicio
        codigo = respuesta.status_code
        HTTP_PETICIONES.labels(request.method, ruta, str(codigo)).inc()
        HTTP_LATENCIA.labels(request.method, ruta).observe(duracion)
        if path != "/health":  # las probes cada 10 s solo meterían ruido
            nivel = logging.ERROR if codigo >= 500 else logging.WARNING if codigo >= 400 else logging.INFO
            log.log(
                nivel,
                "%s %s %s",
                request.method,
                path,
                codigo,
                extra={
                    "datos": {
                        "method": request.method,
                        "path": path,
                        "route": ruta,
                        "status": codigo,
                        "duration_ms": round(duracion * 1000, 1),
                    }
                },
            )
        return respuesta

    proveedor = TracerProvider(
        resource=Resource.create(
            {"service.name": SERVICIO, "service.version": VERSION, "service.namespace": "acasneakers"}
        )
    )
    if os.getenv("OTEL_EXPORTER_OTLP_ENDPOINT"):
        from opentelemetry.exporter.otlp.proto.http.trace_exporter import OTLPSpanExporter

        proveedor.add_span_processor(BatchSpanProcessor(OTLPSpanExporter()))
    trace.set_tracer_provider(proveedor)
    FastAPIInstrumentor.instrument_app(app, tracer_provider=proveedor, excluded_urls="/health,/metrics")
