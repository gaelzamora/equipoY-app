import json
import logging

from fastapi.testclient import TestClient
from opentelemetry import trace

from app import main
from app.observabilidad import FormatoJSON

PRODUCTO = {
    "id": 1,
    "sku": "AS-AF1-BLA",
    "nombre": "Air Force 1 '07",
    "marca": "Nike",
    "color": "Blanco",
    "color_hex": "#f5f5f5",
    "precio": 2299.0,
    "descripcion": "Clásico de cancha.",
}

cliente = TestClient(main.app)


def test_health_sin_dependencias():
    r = cliente.get("/health")
    assert r.status_code == 200
    assert r.json()["status"] == "ok"


def test_health_con_bd_caida_responde_503(monkeypatch):
    monkeypatch.setattr(main, "db_disponible", lambda: False)
    assert cliente.get("/health?dependencias=true").status_code == 503


def test_lista_productos(monkeypatch):
    monkeypatch.setattr(main, "listar_productos", lambda marca=None: [PRODUCTO])
    r = cliente.get("/productos")
    assert r.status_code == 200
    assert r.json()[0]["sku"] == "AS-AF1-BLA"


def test_producto_inexistente_404(monkeypatch):
    monkeypatch.setattr(main, "obtener_producto", lambda pid: None)
    assert cliente.get("/productos/999").status_code == 404


def test_metricas_por_ruta_y_codigo(monkeypatch):
    monkeypatch.setattr(main, "obtener_producto", lambda pid: PRODUCTO)
    cliente.get("/productos/1")
    texto = cliente.get("/metrics").text
    assert 'http_requests_total{code="200",method="GET",route="/productos/{producto_id}"}' in texto
    assert "http_request_duration_seconds_bucket" in texto
    assert 'acasneakers_vistas_producto_total{marca="Nike"}' in texto


def test_error_no_controlado_responde_500_con_trace_id(monkeypatch):
    def explota(marca=None):
        raise RuntimeError("bd rota")

    monkeypatch.setattr(main, "listar_productos", explota)
    r = cliente.get("/productos")
    assert r.status_code == 500
    assert len(r.json()["trace_id"]) == 32


def test_log_json_incluye_trace_id():
    tracer = trace.get_tracer("prueba")
    with tracer.start_as_current_span("span-prueba") as span:
        registro = logging.LogRecord("prueba", logging.ERROR, __file__, 1, "falló algo", None, None)
        doc = json.loads(FormatoJSON().format(registro))
        esperado = format(span.get_span_context().trace_id, "032x")
    assert doc["level"] == "ERROR"
    assert doc["trace_id"] == esperado
    assert doc["service"]
