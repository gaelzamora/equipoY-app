#!/usr/bin/env python3
"""Clientes simulados para AcaSneakers: llenan los dashboards y disparan alertas a voluntad.

Uso (en una terminal aparte, en el Mac; Ctrl+C para detener):
    python3 equipoY-app/demo/trafico.py              # normal: la mayoría compra
    python3 equipoY-app/demo/trafico.py abandono     # la mayoría deja el carrito (alerta > 50%)
    python3 equipoY-app/demo/trafico.py normal 2     # un cliente cada 2 s (default 3 s)

Cada cliente: entra al catálogo -> abre un modelo -> (a veces) agrega al carrito ->
(a veces) compra. Un carrito sin compra se marca "abandonado" a los 2 minutos.
Solo usa la biblioteca estándar de Python.
"""
import http.cookiejar
import random
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

TIENDA = "http://equipoy.192.168.14.130.nip.io"
PERFILES = {  # probabilidad de agregar al carrito, y de comprar si agregó
    "normal": (0.7, 0.85),
    "abandono": (0.9, 0.1),
}
NOMBRES = ["Ana", "Luis", "Sofía", "Diego", "Valeria", "Mateo", "Regina", "Emiliano", "Ximena", "Santiago"]


class Cliente:
    def __init__(self):
        self.cookies = http.cookiejar.CookieJar()
        self.web = urllib.request.build_opener(
            urllib.request.HTTPCookieProcessor(self.cookies), SinRedireccion()
        )

    def pedir(self, metodo, ruta, datos=None):
        cuerpo = urllib.parse.urlencode(datos).encode() if datos else None
        req = urllib.request.Request(TIENDA + ruta, data=cuerpo, method=metodo)
        try:
            with self.web.open(req, timeout=10) as r:
                return r.status, r.read().decode("utf-8", "replace"), r.headers.get("Location", "")
        except urllib.error.HTTPError as e:
            return e.code, e.read().decode("utf-8", "replace"), e.headers.get("Location", "")


class SinRedireccion(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None  # queremos ver el 303 y su Location


def visita(perfil):
    p_agregar, p_comprar = PERFILES[perfil]
    c = Cliente()
    st, _, _ = c.pedir("GET", "/")
    if st >= 500:
        return f"✗ catálogo {st}"
    pid = random.randint(1, 22)
    st, html, _ = c.pedir("GET", f"/producto/{pid}")
    if st >= 500:
        return f"✗ ficha {st}"
    tallas = re.findall(r'name="talla" value="([^"]+)"', html)
    if not tallas and "No pudimos consultar" in html:
        tallas = ["25", "26", "27"]  # inventario caído: el cliente intenta comprar de todos modos
    if not tallas or random.random() > p_agregar:
        return "· solo miró"
    st, _, _ = c.pedir("POST", "/carrito/agregar", {"producto_id": pid, "talla": random.choice(tallas), "cantidad": 1})
    if st != 303:
        return f"✗ agregar {st}"
    if random.random() > p_comprar:
        return "○ dejó el carrito"
    nombre = random.choice(NOMBRES)
    st, html, destino = c.pedir("POST", "/checkout", {"nombre": f"{nombre} Demo", "email": f"{nombre.lower()}@ejemplo.mx"})
    if st == 303 and "/pedido/" in destino:
        return f"✓ compró (pedido {destino.rsplit('/', 1)[-1]})"
    if st >= 500:
        codigo = re.search(r"<code>([0-9a-f]{32})</code>", html)
        return f"✗ checkout {st}" + (f"  trace_id={codigo.group(1)}" if codigo else "")
    return f"! checkout rechazado ({st})"


def main():
    perfil = sys.argv[1] if len(sys.argv) > 1 else "normal"
    pausa = float(sys.argv[2]) if len(sys.argv) > 2 else 3.0
    if perfil not in PERFILES:
        sys.exit(f"perfil desconocido: {perfil} (usa: {', '.join(PERFILES)})")
    print(f"Tráfico '{perfil}' hacia {TIENDA}, un cliente cada ~{pausa:g} s. Ctrl+C para detener.")
    cuenta = {}
    try:
        while True:
            try:
                r = visita(perfil)
            except Exception as e:  # red caída, timeout, etc.
                r = f"✗ {type(e).__name__}"
            cuenta[r[0]] = cuenta.get(r[0], 0) + 1
            print(time.strftime("%H:%M:%S"), r, flush=True)
            time.sleep(random.uniform(pausa * 0.5, pausa * 1.5))
    except KeyboardInterrupt:
        print("\nResumen:", "  ".join(f"{k} {v}" for k, v in cuenta.items()))


if __name__ == "__main__":
    main()
