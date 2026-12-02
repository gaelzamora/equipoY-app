"""frontend: tienda web de AcaSneakers (HTML renderizado en el servidor).

Se renderiza en el servidor a propósito: así la traza de un pedido EMPIEZA en el
frontend (span "POST /checkout") y se ve el recorrido completo
frontend -> svc-carrito -> svc-inventario / PostgreSQL.
"""
from __future__ import annotations

import logging
import os
import socket
from pathlib import Path
from uuid import UUID

import httpx
from fastapi import FastAPI, Form, Request
from fastapi.responses import HTMLResponse, RedirectResponse
from fastapi.templating import Jinja2Templates
from opentelemetry import trace
from opentelemetry.instrumentation.httpx import HTTPXClientInstrumentor
from prometheus_client import Counter

from .observabilidad import VERSION, configurar_logs, instrumentar, trace_id_actual

configurar_logs()
log = logging.getLogger("frontend")

CATALOGO_URL = os.getenv("CATALOGO_URL", "http://svc-catalogo:8000")
CARRITO_URL = os.getenv("CARRITO_URL", "http://svc-carrito:8000")
INVENTARIO_URL = os.getenv("INVENTARIO_URL", "http://svc-inventario:8000")
COOKIE = "acas_carrito"

HTTPXClientInstrumentor().instrument()
http = httpx.Client(timeout=httpx.Timeout(3.0))

plantillas = Jinja2Templates(directory=str(Path(__file__).parent / "templates"))
plantillas.env.globals.update(
    marca=os.getenv("MARCA", "AcaSneakers"),
    banner=os.getenv("BANNER_TEXTO", "Envío gratis en compras desde $1,999"),
    version=VERSION,
    pod=socket.gethostname(),
)

app = FastAPI(title="frontend", version=VERSION)
instrumentar(app)

AGREGADOS = Counter("acasneakers_frontend_agregados_al_carrito", "Pares agregados al carrito desde la tienda")
CHECKOUTS = Counter("acasneakers_frontend_checkouts", "Intentos de checkout", ["resultado"])


class BackendError(Exception):
    def __init__(self, status: int, mensaje: str):
        super().__init__(mensaje)
        self.status, self.mensaje = status, mensaje


def llamar(metodo: str, url: str, **kwargs) -> httpx.Response:
    """Llama a un backend. Caído -> 503; error 5xx del backend -> 502."""
    servicio = url.split("/")[2].split(":")[0]
    try:
        r = http.request(metodo, url, **kwargs)
    except httpx.HTTPError as exc:
        raise BackendError(503, f"{servicio} no responde ({type(exc).__name__})") from exc
    if r.status_code >= 500:
        raise BackendError(502, f"{servicio} respondió {r.status_code}")
    return r


@app.exception_handler(BackendError)
def error_de_backend(request: Request, exc: BackendError):
    trace.get_current_span().record_exception(exc)
    log.error(exc.mensaje, extra={"datos": {"path": request.url.path, "status": exc.status}})
    return pagina(request, "error.html", {"mensaje": exc.mensaje, "trace_id": trace_id_actual()}, exc.status)


def pagina(request: Request, plantilla: str, contexto: dict | None = None, status: int = 200) -> HTMLResponse:
    contexto = dict(contexto or {})
    contexto.setdefault("pares_en_carrito", pares_en_carrito(request))
    return plantillas.TemplateResponse(request, plantilla, contexto, status_code=status)


def carrito_id(request: Request) -> UUID | None:
    try:
        return UUID(request.cookies.get(COOKIE, ""))
    except ValueError:
        return None


def obtener_carrito(request: Request) -> dict | None:
    cid = carrito_id(request)
    if cid is None:
        return None
    r = llamar("GET", f"{CARRITO_URL}/carritos/{cid}")
    return r.json() if r.status_code == 200 else None


def pares_en_carrito(request: Request) -> int:
    """Contador del encabezado. Si svc-carrito falla, la página se muestra igual."""
    try:
        carrito = obtener_carrito(request)
    except BackendError:
        return 0
    if not carrito or carrito["estado"] != "abierto":
        return 0
    return sum(i["cantidad"] for i in carrito["items"])


@app.get("/health")
def health():
    return {"status": "ok", "version": VERSION}


@app.get("/", response_class=HTMLResponse)
def inicio(request: Request, marca: str | None = None):
    productos = llamar("GET", f"{CATALOGO_URL}/productos", params={"marca": marca} if marca else None).json()
    marcas = sorted({p["marca"] for p in llamar("GET", f"{CATALOGO_URL}/productos").json()})
    return pagina(request, "index.html", {"productos": productos, "marcas": marcas, "marca_activa": marca})


@app.get("/producto/{producto_id}", response_class=HTMLResponse)
def producto(request: Request, producto_id: int):
    r = llamar("GET", f"{CATALOGO_URL}/productos/{producto_id}")
    if r.status_code == 404:
        return pagina(request, "error.html", {"mensaje": "Ese modelo no existe.", "trace_id": None}, 404)
    tallas, aviso = [], None
    try:
        inv = llamar("GET", f"{INVENTARIO_URL}/inventario/{producto_id}")
        tallas = inv.json()["tallas"] if inv.status_code == 200 else []
    except BackendError as exc:
        aviso = "No pudimos consultar las tallas disponibles. Intenta en un momento."
        log.warning("inventario no disponible en la ficha", extra={"datos": {"error": exc.mensaje}})
    return pagina(request, "producto.html", {"p": r.json(), "tallas": tallas, "aviso": aviso})


@app.post("/carrito/agregar")
def agregar(request: Request, producto_id: int = Form(...), talla: str = Form(...), cantidad: int = Form(1)):
    cid = carrito_id(request)
    item = {"producto_id": producto_id, "talla": talla, "cantidad": cantidad}
    r = llamar("POST", f"{CARRITO_URL}/carritos/{cid}/items", json=item) if cid else None
    if r is None or r.status_code in (404, 409):  # sin carrito, o el anterior ya se cerró
        cid = llamar("POST", f"{CARRITO_URL}/carritos").json()["id"]
        r = llamar("POST", f"{CARRITO_URL}/carritos/{cid}/items", json=item)
    if r.status_code != 200:
        return pagina(request, "error.html", {"mensaje": r.json().get("detail", "No se pudo agregar."), "trace_id": None}, 400)
    AGREGADOS.inc(cantidad)
    destino = RedirectResponse("/carrito", status_code=303)
    destino.set_cookie(COOKIE, str(cid), max_age=7 * 24 * 3600, httponly=True, samesite="lax")
    return destino


@app.get("/carrito", response_class=HTMLResponse)
def ver_carrito(request: Request, error: str | None = None):
    carrito = obtener_carrito(request)
    expirado = bool(carrito and carrito["estado"] == "abandonado")
    if not carrito or carrito["estado"] != "abierto":
        carrito = None
    return pagina(request, "carrito.html", {"carrito": carrito, "expirado": expirado, "error": error})


@app.post("/carrito/quitar")
def quitar(request: Request, item_id: int = Form(...)):
    cid = carrito_id(request)
    if cid:
        llamar("DELETE", f"{CARRITO_URL}/carritos/{cid}/items/{item_id}")
    return RedirectResponse("/carrito", status_code=303)


@app.post("/checkout")
def checkout(request: Request, nombre: str = Form(...), email: str = Form(...)):
    cid = carrito_id(request)
    if cid is None:
        return RedirectResponse("/carrito", status_code=303)
    try:
        r = llamar(
            "POST", f"{CARRITO_URL}/pedidos",
            json={"carrito_id": str(cid), "cliente_nombre": nombre, "cliente_email": email},
        )
    except BackendError:
        CHECKOUTS.labels("error").inc()
        raise
    if r.status_code != 201:
        CHECKOUTS.labels("rechazado").inc()
        detalle = r.json().get("detail", "No se pudo completar la compra.")
        if isinstance(detalle, list):  # error de validación de FastAPI
            detalle = "Revisa tu nombre y correo."
        return ver_carrito(request, error=str(detalle))
    CHECKOUTS.labels("ok").inc()
    destino = RedirectResponse(f"/pedido/{r.json()['id']}", status_code=303)
    destino.delete_cookie(COOKIE)
    return destino


@app.get("/pedido/{pedido_id}", response_class=HTMLResponse)
def pedido(request: Request, pedido_id: int):
    r = llamar("GET", f"{CARRITO_URL}/pedidos/{pedido_id}")
    if r.status_code == 404:
        return pagina(request, "error.html", {"mensaje": "Pedido no encontrado.", "trace_id": None}, 404)
    return pagina(request, "pedido.html", {"pedido": r.json()})


@app.get("/pedidos", response_class=HTMLResponse)
def pedidos(request: Request):
    """Últimos pedidos guardados: se usa en la prueba de persistencia de la BD."""
    return pagina(request, "pedidos.html", {"pedidos": llamar("GET", f"{CARRITO_URL}/pedidos").json()})
