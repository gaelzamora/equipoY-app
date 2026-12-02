import json

from fastapi.testclient import TestClient

from app import main

TALLAS = [{"talla": "26", "stock": 4}, {"talla": "27", "stock": 0}]

cliente = TestClient(main.app)


class RedisFalso:
    def __init__(self):
        self.datos = {}

    def get(self, k):
        return self.datos.get(k)

    def setex(self, k, ttl, v):
        self.datos[k] = v

    def delete(self, *ks):
        for k in ks:
            self.datos.pop(k, None)

    def ping(self):
        return True


def test_cache_miss_y_luego_hit(monkeypatch):
    falso = RedisFalso()
    llamadas = []
    monkeypatch.setattr(main, "cache", falso)
    monkeypatch.setattr(main, "stock_db", lambda pid: llamadas.append(pid) or TALLAS)

    primera = cliente.get("/inventario/1").json()
    segunda = cliente.get("/inventario/1").json()

    assert primera["fuente"] == "postgres"
    assert segunda["fuente"] == "cache"
    assert llamadas == [1]  # PostgreSQL solo se consultó una vez
    assert json.loads(falso.datos["inventario:1"]) == TALLAS


def test_sin_redis_sigue_funcionando(monkeypatch):
    import redis

    class RedisCaido(RedisFalso):
        def get(self, k):
            raise redis.ConnectionError("sin redis")

        def setex(self, k, ttl, v):
            raise redis.ConnectionError("sin redis")

    monkeypatch.setattr(main, "cache", RedisCaido())
    monkeypatch.setattr(main, "stock_db", lambda pid: TALLAS)
    r = cliente.get("/inventario/1")
    assert r.status_code == 200
    assert r.json()["fuente"] == "postgres"


def test_reserva_sin_stock_409(monkeypatch):
    def sin_stock(items):
        raise main.StockInsuficiente(1, "27")

    monkeypatch.setattr(main, "reservar_db", sin_stock)
    r = cliente.post("/inventario/reservar", json={"items": [{"producto_id": 1, "talla": "27", "cantidad": 1}]})
    assert r.status_code == 409


def test_reserva_ok_invalida_cache(monkeypatch):
    falso = RedisFalso()
    falso.datos["inventario:1"] = json.dumps(TALLAS)
    monkeypatch.setattr(main, "cache", falso)
    monkeypatch.setattr(main, "reservar_db", lambda items: None)
    r = cliente.post("/inventario/reservar", json={"items": [{"producto_id": 1, "talla": "26", "cantidad": 2}]})
    assert r.status_code == 200
    assert "inventario:1" not in falso.datos


def test_reserva_vacia_es_invalida():
    assert cliente.post("/inventario/reservar", json={"items": []}).status_code == 422


def test_metricas_de_cache(monkeypatch):
    monkeypatch.setattr(main, "cache", RedisFalso())
    monkeypatch.setattr(main, "stock_db", lambda pid: TALLAS)
    cliente.get("/inventario/2")
    texto = cliente.get("/metrics").text
    assert 'acasneakers_cache_consultas_total{resultado="miss"}' in texto
