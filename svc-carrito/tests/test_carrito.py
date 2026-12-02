import uuid

import httpx
import pytest
from fastapi import HTTPException
from fastapi.testclient import TestClient

from app import main

CID = str(uuid.uuid4())
ITEM = {"id": 1, "producto_id": 3, "nombre": "Samba OG", "talla": "26", "cantidad": 2, "precio_unitario": 2199.0}


def carrito(estado="abierto", items=(ITEM,)):
    items = list(items)
    return {
        "id": CID,
        "estado": estado,
        "items": items,
        "total": sum(i["precio_unitario"] * i["cantidad"] for i in items),
    }


@pytest.fixture
def cliente():
    # Sin "with": no arranca la tarea de carritos abandonados.
    return TestClient(main.app)


def valor(nombre):
    from prometheus_client import REGISTRY

    return REGISTRY.get_sample_value(nombre) or 0.0


def test_crear_carrito_incrementa_metrica(cliente, monkeypatch):
    monkeypatch.setattr(main, "crear_carrito_db", lambda: CID)
    antes = valor("acasneakers_carritos_creados_total")
    r = cliente.post("/carritos")
    assert r.status_code == 201
    assert valor("acasneakers_carritos_creados_total") == antes + 1


def test_agregar_producto_inexistente_404(cliente, monkeypatch):
    monkeypatch.setattr(main, "obtener_carrito_db", lambda c: carrito(items=()))
    monkeypatch.setattr(main, "producto_catalogo", lambda pid: None)
    r = cliente.post(f"/carritos/{CID}/items", json={"producto_id": 99, "talla": "26"})
    assert r.status_code == 404


def test_no_se_agrega_a_carrito_abandonado(cliente, monkeypatch):
    monkeypatch.setattr(main, "obtener_carrito_db", lambda c: carrito(estado="abandonado"))
    r = cliente.post(f"/carritos/{CID}/items", json={"producto_id": 3, "talla": "26"})
    assert r.status_code == 409


def test_pedido_exitoso_cuenta_conversion(cliente, monkeypatch):
    reservas = []
    monkeypatch.setattr(main, "obtener_carrito_db", lambda c: carrito())
    monkeypatch.setattr(main, "reservar_inventario", lambda c: reservas.append(c["id"]))
    monkeypatch.setattr(main, "guardar_pedido_db", lambda c, p: {"id": 7, "creado_en": None, "total": c["total"]})
    antes = valor("acasneakers_carritos_convertidos_total")

    r = cliente.post("/pedidos", json={"carrito_id": CID, "cliente_nombre": "Ana", "cliente_email": "ana@ejemplo.com"})

    assert r.status_code == 201
    assert r.json()["id"] == 7
    assert reservas == [CID]
    assert valor("acasneakers_carritos_convertidos_total") == antes + 1


def test_pedido_carrito_vacio_400(cliente, monkeypatch):
    monkeypatch.setattr(main, "obtener_carrito_db", lambda c: carrito(items=()))
    r = cliente.post("/pedidos", json={"carrito_id": CID, "cliente_nombre": "Ana", "cliente_email": "ana@ejemplo.com"})
    assert r.status_code == 400


def test_pedido_sin_stock_409(cliente, monkeypatch):
    def sin_stock(c):
        raise HTTPException(status_code=409, detail="sin stock")

    monkeypatch.setattr(main, "obtener_carrito_db", lambda c: carrito())
    monkeypatch.setattr(main, "reservar_inventario", sin_stock)
    r = cliente.post("/pedidos", json={"carrito_id": CID, "cliente_nombre": "Ana", "cliente_email": "ana@ejemplo.com"})
    assert r.status_code == 409


def test_falla_de_bd_libera_el_stock(cliente, monkeypatch):
    liberados = []

    def bd_rota(c, p):
        raise RuntimeError("se cayó PostgreSQL")

    monkeypatch.setattr(main, "obtener_carrito_db", lambda c: carrito())
    monkeypatch.setattr(main, "reservar_inventario", lambda c: None)
    monkeypatch.setattr(main, "guardar_pedido_db", bd_rota)
    monkeypatch.setattr(main, "liberar_inventario", lambda c: liberados.append(c["id"]))
    r = cliente.post("/pedidos", json={"carrito_id": CID, "cliente_nombre": "Ana", "cliente_email": "ana@ejemplo.com"})
    assert r.status_code == 500
    assert liberados == [CID]


def test_inventario_caido_responde_500(cliente, monkeypatch):
    def caido(c):
        raise httpx.ConnectError("connection refused")

    monkeypatch.setattr(main, "obtener_carrito_db", lambda c: carrito())
    monkeypatch.setattr(main, "reservar_inventario", caido)
    r = cliente.post("/pedidos", json={"carrito_id": CID, "cliente_nombre": "Ana", "cliente_email": "ana@ejemplo.com"})
    assert r.status_code == 500
    assert "trace_id" in r.json()


def test_email_invalido_422(cliente):
    r = cliente.post("/pedidos", json={"carrito_id": CID, "cliente_nombre": "Ana", "cliente_email": "no-es-email"})
    assert r.status_code == 422


def test_metricas_de_negocio_expuestas(cliente):
    texto = cliente.get("/metrics").text
    for m in (
        "acasneakers_carritos_creados_total",
        "acasneakers_carritos_convertidos_total",
        "acasneakers_carritos_abandonados_total",
        "acasneakers_tasa_abandono",
    ):
        assert m in texto
