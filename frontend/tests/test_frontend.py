"""Pruebas del frontend con los backends simulados (httpx.MockTransport)."""
import uuid

import httpx
import pytest
from fastapi.testclient import TestClient

from app import main

CID = str(uuid.uuid4())
PRODUCTO = {
    "id": 1, "sku": "AS-1", "nombre": "Air Force 1 '07", "marca": "Nike", "color": "Blanco",
    "color_hex": "#f5f5f5", "precio": 2299.0, "descripcion": "Clásico.",
}
CARRITO = {
    "id": CID, "estado": "abierto", "total": 2299.0,
    "items": [{"id": 5, "producto_id": 1, "nombre": "Air Force 1 '07", "talla": "26", "cantidad": 1, "precio_unitario": 2299.0}],
}


def backends(rutas: dict):
    """rutas: {(METODO, path): (status, json)}; lo demás responde 404."""
    def manejar(request: httpx.Request) -> httpx.Response:
        status, cuerpo = rutas.get((request.method, request.url.path), (404, {"detail": "no"}))
        if isinstance(cuerpo, Exception):
            raise cuerpo
        return httpx.Response(status, json=cuerpo)
    return httpx.Client(transport=httpx.MockTransport(manejar))


@pytest.fixture
def cliente():
    return TestClient(main.app, follow_redirects=False)


def test_catalogo_muestra_productos(cliente, monkeypatch):
    monkeypatch.setattr(main, "http", backends({("GET", "/productos"): (200, [PRODUCTO])}))
    r = cliente.get("/")
    assert r.status_code == 200
    assert "Air Force 1" in r.text
    assert "AcaSneakers"[3:] in r.text


def test_ficha_con_tallas(cliente, monkeypatch):
    monkeypatch.setattr(main, "http", backends({
        ("GET", "/productos/1"): (200, PRODUCTO),
        ("GET", "/inventario/1"): (200, {"tallas": [{"talla": "26", "stock": 3}, {"talla": "27", "stock": 0}]}),
    }))
    r = cliente.get("/producto/1")
    assert r.status_code == 200
    assert 'value="26"' in r.text
    assert "agotada" in r.text


def test_ficha_funciona_aunque_inventario_este_caido(cliente, monkeypatch):
    monkeypatch.setattr(main, "http", backends({
        ("GET", "/productos/1"): (200, PRODUCTO),
        ("GET", "/inventario/1"): (0, httpx.ConnectError("refused")),
    }))
    r = cliente.get("/producto/1")
    assert r.status_code == 200
    assert "No pudimos consultar" in r.text


def test_agregar_crea_carrito_y_pone_cookie(cliente, monkeypatch):
    monkeypatch.setattr(main, "http", backends({
        ("POST", "/carritos"): (201, {"id": CID}),
        ("POST", f"/carritos/{CID}/items"): (200, CARRITO),
    }))
    r = cliente.post("/carrito/agregar", data={"producto_id": 1, "talla": "26", "cantidad": 1})
    assert r.status_code == 303
    assert r.headers["location"] == "/carrito"
    assert CID in r.headers["set-cookie"]


def test_checkout_exitoso_redirige_al_pedido(cliente, monkeypatch):
    monkeypatch.setattr(main, "http", backends({("POST", "/pedidos"): (201, {"id": 42})}))
    cliente.cookies.set(main.COOKIE, CID)
    r = cliente.post("/checkout", data={"nombre": "Ana", "email": "ana@ejemplo.com"})
    assert r.status_code == 303
    assert r.headers["location"] == "/pedido/42"


def test_checkout_con_backend_caido_da_502_con_trace_id(cliente, monkeypatch):
    monkeypatch.setattr(main, "http", backends({("POST", "/pedidos"): (500, {"detail": "error interno"})}))
    cliente.cookies.set(main.COOKIE, CID)
    r = cliente.post("/checkout", data={"nombre": "Ana", "email": "ana@ejemplo.com"})
    assert r.status_code == 502
    assert "Código de rastreo" in r.text
    texto = cliente.get("/metrics").text
    assert 'http_requests_total{code="502",method="POST",route="/checkout"}' in texto
