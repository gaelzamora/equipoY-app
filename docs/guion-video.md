# Guion del video de respaldo · AcaSneakers (máx. 5:00)

Plan B por si falla la red el día de la presentación. Muestra las 3 demos con tiempos reales;
las esperas (pipeline y alertas) se aceleran en la edición y se marcan en pantalla.

**Voces:** **G** = Jose Gael Hernandez Zamora · **R** = Roberto Carlos Carrichi de la Cruz.
Si graba una sola persona, lee todo.

## Antes de grabar (15 min)

1. `./equipoY-app/infra/estado.sh` → todo en ✅.
2. `./equipoY-app/demo/reponer-inventario.sh`.
3. En otra terminal, **5 min antes de grabar**: `python3 equipoY-app/demo/trafico.py` (para que Grafana tenga datos).
4. `caffeinate -dims` en otra terminal (que el Mac no se suspenda: un salto de reloj arruina los tiempos).
5. macOS en modo **No molestar** (Centro de control → Concentración) para que no salgan notificaciones.
6. Navegador con **una sola pestaña por herramienta** y zoom al 125 %:
   tienda · Tekton Dashboard · GitHub `equipoY-gitops` → Commits · Argo CD (sesión iniciada, app `tienda`) ·
   Grafana (sesión iniciada, dashboard *Aplicación*, "Last 15 minutes", refresco 10 s).
7. Telegram Desktop abierto en el grupo *AcaSneakers SRE*, en una ventana a la derecha.
8. Terminal con letra grande (⌘ + 3 o 4 veces), en `~/Documents/devops-proyectofinal`.
9. En la tienda, deja **un tenis en el carrito** con nombre y correo escritos (para la escena 4).
10. Revisa que `equipoY-gitops/tienda/svc-inventario.yaml` diga `replicas: 1`.

**Grabar:** ⌘ + ⇧ + 5 → "Grabar pantalla completa" → Opciones → Micrófono: el del Mac.
Graba **una escena por archivo** (es más fácil repetir solo la que salga mal) y únelas en iMovie.

---

## Escena 1 · Presentación (0:00 – 0:20)

**Pantalla:** la tienda (catálogo) y luego Argo CD con las 7 Applications en verde.

> **G:** Somos AcaSneakers, una tienda de sneakers en línea. Lo que vendemos no es solo la tienda:
> es una plataforma que se despliega sola, se repara sola y nos avisa al celular cuando algo falla.
> Corre en Kubernetes sobre tres máquinas virtuales, y todo lo que ven aquí, en verde, lo despliega
> Argo CD desde Git.

---

## Escena 2 · Despliegue automático (0:20 – 1:35)

**Pantalla:** terminal.

```bash
./equipoY-app/demo/demo1-despliegue.sh "Nueva colección de invierno"
```

| Momento | En pantalla | Narración |
|---|---|---|
| 0:20 | Título y versión actuales | **G:** Hoy la tienda dice "Sneakers", y este número en el pie de página es el commit exacto que está en producción. |
| 0:30 | Enter → diff del título → `git push` | **G:** Cambio el título y hago `git push`. Es lo único que hace el desarrollador; no entro a ningún servidor. |
| 0:40 | Tekton Dashboard: el PipelineRun nuevo. **Acelerar 4x** hasta que termine. Texto en pantalla: "⏩ 4x · el pipeline real tarda ~1 min" | **G:** GitHub avisa a Tekton. El pipeline corre las pruebas, construye solo el frontend porque fue lo único que cambió, publica la imagen en Docker Hub con el número del commit y escribe la versión nueva en el repo GitOps. |
| 1:05 | GitHub `equipoY-gitops`: commit `ci: frontend -> xxxxxxx` | **G:** Tekton no despliega: deja la versión nueva en Git. |
| 1:15 | Argo CD: pods nuevos del frontend reemplazan a los viejos | **G:** Argo CD ve el commit y actualiza sin cortar el servicio: primero arranca el pod nuevo y luego retira el viejo. |
| 1:25 | La tienda con "Nueva colección de invierno" y la versión nueva. La terminal con "Del git push a producción: X s" | **G:** Del `git push` a producción en unos dos minutos, con pruebas automáticas y sin tocar un servidor. |

---

## Escena 3 · Resiliencia (1:35 – 2:35)

**Pantalla:** terminal y, al lado, la página **Pedidos** de la tienda.

```bash
./equipoY-app/demo/demo2-resiliencia.sh
```

| Momento | En pantalla | Narración |
|---|---|---|
| 1:35 | `postgres-0`, el PVC en Bound y "N pedidos guardados" | **G:** Los pedidos no viven dentro del contenedor de la base de datos: viven en un disco persistente en el servidor NFS. |
| 1:45 | Enter → `kubectl delete pod postgres-0` → "PostgreSQL de vuelta en X s" | **G:** Borro la base de datos. Kubernetes la vuelve a crear sola, conectada al mismo disco. |
| 2:00 | El mismo número de pedidos; recargar la página Pedidos | **G:** Ningún pedido se perdió. |
| 2:10 | Enter → `kubectl scale ... --replicas=5` → réplicas 5 → 2 → "Argo CD lo regresó en ~2 s" | **G:** Ahora alguien cambia producción a mano, sin pasar por Git: de 2 a 5 copias del frontend. Argo CD lo detecta y lo regresa a lo que dice Git en dos segundos. La única forma de cambiar producción es un commit. |

---

## Escena 4 · Observabilidad (2:35 – 4:30)

**Pantalla:** Grafana a la izquierda, Telegram a la derecha; la terminal cuando haga falta.

| Momento | Haces | Narración |
|---|---|---|
| 2:35 | Grafana, dashboard *Aplicación* sano | **R:** Esta es la tienda en operación normal: clientes comprando, cero por ciento de errores, seis servicios arriba. |
| 2:45 | Terminal (en `equipoY-gitops`): <br>`git pull --rebase -q && sed -i '' 's/^  replicas: 1$/  replicas: 0/' tienda/svc-inventario.yaml && git commit -qam "demo: se cae svc-inventario" && git push -q`<br>Argo CD → `tienda` → **Refresh** | **R:** Simulamos que se cae el servicio de inventario. Lo hacemos por Git; si lo apagáramos a mano, Argo CD lo levantaría en segundos. |
| 3:00 | Tienda → **Generar pedido** → página de error con "Código de rastreo" | **R:** Un cliente intenta pagar y falla. El catálogo sigue funcionando; solo falla el checkout, y el cliente recibe un código de rastreo. |
| 3:10 | Grafana: *Errores 5xx* en rojo y *Targets UP* en 5 | **R:** En Grafana se ve de inmediato: suben los errores y baja un servicio. |
| 3:20 | Panel **Logs ERROR** → abrir `POST /checkout 502` → **Ver traza en Tempo** | **R:** Desde el log de error damos un clic en el trace_id y llegamos a la traza de ese pedido: frontend, carrito y la llamada a inventario en rojo. Sabemos exactamente dónde se rompió. |
| 3:40 | **Corte** hasta que llegue el mensaje. Texto: "⏩ 1 min después" → Telegram: 🔥 **MicroservicioCaido**, critical, tienda, svc-inventario | **R:** Y antes de que un cliente se queje, el equipo ya tiene la alerta en el celular: qué servicio, qué tan grave y en qué namespace. |
| 3:55 | Terminal: <br>`sed -i '' 's/^  replicas: 0$/  replicas: 1/' tienda/svc-inventario.yaml && git commit -qam "demo: svc-inventario de vuelta" && git push -q`<br>Argo CD → **Refresh** | **R:** La reparación también va por Git, así que queda registrado quién arregló qué y cuándo. |
| 4:10 | **Corte**. Texto: "⏩ 40 s después" → Telegram: ✅ **RESUELTA** | **R:** El servicio volvió y llega el mensaje de resuelto: incidente cerrado. |

Después de grabar: `grep replicas: equipoY-gitops/tienda/svc-inventario.yaml` debe decir `replicas: 1`.

---

## Escena 5 · Cierre (4:30 – 5:00)

**Pantalla:** dashboard *Negocio* (tasa de abandono, carritos, ventas) y al final el README en GitHub.

> **R:** Esto es lo que garantiza AcaSneakers: un cambio llega a producción en unos dos minutos con
> pruebas automáticas; si alguien cambia algo a mano se corrige en dos segundos; si la base de datos
> se cae, vuelve sola sin perder pedidos; y una falla se detecta en poco más de un minuto, con la
> traza exacta de dónde ocurrió. También vigilamos el negocio: si más de la mitad de los carritos se
> abandona, también nos llega una alerta. Todo está en nuestros dos repositorios. Gracias.

---

## Edición (20 min en iMovie)

1. Importa los 5 clips en orden.
2. Acelera la espera del pipeline (escena 2) y las esperas de Telegram (escena 4): selecciona el tramo → botón de velocidad (⏱) → 4x, o recórtalo.
3. Agrega texto en cada tramo acelerado o recortado: "⏩ 4x" o "⏩ 1 min después". Así nadie piensa que se ocultó algo.
4. Revisa que el total sea **≤ 5:00**.
5. Exporta en 1080p → súbelo a YouTube como **No listado** (o a Google Drive con acceso por enlace).
6. Pon el enlace en el README (sección 10) y en `docs/evidencias.md`.

## Tiempos reales de referencia (medidos el 2 dic)

| Qué | Tiempo |
|---|---|
| Pipeline con un cambio en el frontend | 57 – 92 s |
| Argo CD revierte un cambio manual | 1.7 s |
| PostgreSQL vuelve tras borrar el pod | ~3 – 10 s |
| De tirar el inventario a la alerta | 74 s |
| De la reparación al "resuelto" | < 40 s |
