# Cómo funciona AcaSneakers (explicado sin tecnicismos)

Guía para el equipo. Qué es cada pieza, cómo se enciende todo y qué pasa en cada
uno de los flujos que vamos a demostrar.

## La idea en una frase

Vendemos una **tienda de sneakers que se cuida sola**: se actualiza sin que nadie
toque los servidores, se repara si algo se descompone y avisa al celular cuando algo falla.

## La analogía: un restaurante

| En el proyecto | En el restaurante | Qué hace |
|---|---|---|
| **3 máquinas virtuales** (master, worker01, worker02) | 3 locales | Donde todo corre. El master es la oficina del gerente y la bodega |
| **Kubernetes** | El gerente | Se asegura de que cada estación tenga gente. Si alguien falta, pone a otro |
| **frontend** | El salón y la carta | Lo que ve el cliente en el navegador |
| **svc-catalogo** | El menú | Los 22 modelos con precio |
| **svc-carrito** | El mesero y la caja | Arma el carrito y cobra (genera el pedido) |
| **svc-inventario** | El almacén | Cuántos pares hay de cada talla |
| **Redis** | El refri junto a la cocina | Copia rápida del inventario para no ir a la bodega cada vez |
| **PostgreSQL + NFS** | La bodega y el libro de ventas | Donde se guardan productos y pedidos. Si se cae, el libro sigue ahí |
| **GitHub (equipoY-app)** | El recetario del chef | El código de la tienda |
| **Tekton** | La cocina de preparación | Prueba la receta nueva, la empaca y le pone número de versión |
| **Docker Hub** | La bodega de platillos empacados | Las versiones empacadas (imágenes) |
| **GitHub (equipoY-gitops)** | La libreta oficial del restaurante | Cómo debe estar todo: qué versión, cuántos meseros |
| **Argo CD** | El supervisor | Compara el restaurante con la libreta cada minuto y corrige diferencias |
| **Prometheus** | Los sensores | Cada 15 s mide: visitas, errores, rapidez, carritos |
| **Grafana** | Las pantallas de la oficina | Gráficas de todo lo anterior |
| **Alertmanager + Telegram** | La alarma al celular | Manda mensaje cuando algo pasa y otro cuando se resolvió |
| **Fluent Bit + Loki** | La bitácora | Lo que dijo cada empleado, minuto a minuto |
| **Tempo** | El rastreo de cada pedido | El recorrido de un pedido por todas las estaciones y cuánto tardó en cada una |
| **trace_id** | El número de guía | Con él, de una nota de la bitácora saltas al recorrido del pedido |

```mermaid
flowchart LR
  subgraph Mac["MacBook (VMware Fusion)"]
    subgraph K8s["Clúster Kubernetes: 3 VMs"]
      T[Tienda: frontend, catálogo, carrito, inventario]
      BD[(PostgreSQL + Redis)]
      CI[Tekton]
      CD[Argo CD]
      OBS[Prometheus, Grafana, Loki, Tempo]
    end
  end
  Dev[git push] --> GH1[GitHub app]
  GH1 -- webhook --> CI
  CI -- imagen --> DH[Docker Hub]
  CI -- nueva versión --> GH2[GitHub gitops]
  GH2 --> CD
  CD --> T
  T --> BD
  T --> OBS
  OBS -- alerta --> TG[Telegram]
```

## Flujo 0: encender todo (unos 5 min)

1. Abre **VMware Fusion**. Deja apagadas Examen01 y Examen1 (quitan RAM).
2. Enciende primero el **master** ("Rocky Linux (ARM de 64 bits)") y espera unos 30 s.
   Va primero porque tiene la bodega (NFS): sin ella la base de datos no arranca.
3. Enciende **Worker1** y **Worker2**.
4. Espera de 3 a 5 minutos. **No hay que levantar nada a mano**: Kubernetes arranca
   solos los ~50 contenedores y Argo CD revisa que todo esté como dice Git.
5. En la terminal del Mac, en `~/Documents/devops-proyectofinal`:
   ```bash
   ./equipoY-app/infra/estado.sh
   ```
   Si todo sale en ✅, está listo. Si hay ⏳, espera un minuto y vuelve a correrlo.
6. Revisa el punto 7 del script (el túnel del webhook). Si la URL cambió, actualízala
   en GitHub → equipoY-app → Settings → Webhooks.
7. Durante el ensayo o la demo: `caffeinate -dims` en otra terminal para que el Mac no se duerma.

**Apagar:** en cada VM `sudo poweroff`, primero los workers y al final el master.
Suspender también funciona; al reanudar, los relojes se corrigen solos en ~1 minuto.

## Flujo 1: un cliente compra

1. Entra a **http://equipoy.192.168.14.130.nip.io** y ve los 22 modelos (catálogo).
2. Abre un tenis: las tallas salen del inventario (primero del "refri" Redis).
3. "Agregar al carrito": el carrito se guarda en la base de datos.
4. "Generar pedido": se aparta el stock (todo o nada) y se guarda el pedido.
5. En **Pedidos** aparece la compra. Si borramos la base de datos (su pod), vuelve
   sola y el pedido sigue ahí, porque los datos viven en el disco NFS.

## Flujo 2: sacamos una versión nueva (sin tocar los servidores)

1. Alguien cambia algo visible (por ejemplo, el título) y hace `git push`.
2. GitHub avisa a **Tekton** por el túnel. Tekton:
   prueba el código → empaca la versión → la sube a Docker Hub con el número del
   commit → anota la nueva versión en la libreta (repo gitops).
   Solo empaca el servicio que cambió. Tarda ~1.5 minutos.
3. **Argo CD** ve que la libreta cambió y actualiza la tienda sin cortar el servicio:
   primero arranca la versión nueva y después retira la vieja.
4. Se ve en **Tekton Dashboard** (el pipeline en verde), en **Argo CD** (sincronizado)
   y en la tienda (el cambio, y abajo el número de versión).

**Regla del proyecto:** Tekton construye, Argo CD despliega. Nadie aplica cambios a mano.

## Flujo 3: alguien mueve algo a mano

Si alguien sube los meseros (réplicas) de 2 a 5 directamente en el clúster, Argo CD
lo detecta en segundos y lo regresa a 2, porque la libreta dice 2. La única forma de
cambiar algo es cambiando la libreta (Git).

## Flujo 4: algo falla y nos enteramos

1. Provocamos una falla: el inventario empieza a contestar con error.
2. Las compras fallan; la tienda muestra "Código de rastreo" (el trace_id).
3. **Grafana** muestra subir los errores (dashboard *Aplicación*).
4. En **Loki** filtramos los logs de error, damos clic en el trace_id y **Tempo** muestra
   el recorrido del pedido fallido: frontend → carrito → inventario, y dónde se rompió.
5. En ~2 minutos llega a **Telegram**: 🔥 ALERTA, con severidad, namespace y servicio.
6. Quitamos la falla (por Git) y llega ✅ RESUELTA.

La alerta de negocio funciona igual: si más de la mitad de los carritos se abandonan
(sin comprar en 2 minutos, en la demo), llega el aviso.

## Lo que medimos (para el cierre de venta)

| Métrica | Valor medido |
|---|---|
| Del `git push` a la versión en la tienda | ~1.5 min de pipeline + < 1 min de Argo CD |
| De la falla al mensaje en Telegram | por medir en el ensayo |
| Pedidos perdidos al reiniciar la base de datos | 0 |

## Las direcciones

| Qué | URL |
|---|---|
| Tienda | http://equipoy.192.168.14.130.nip.io |
| Argo CD | http://argocd.equipoy.192.168.14.130.nip.io |
| Tekton | http://tekton.equipoy.192.168.14.130.nip.io |
| Grafana | http://grafana.equipoy.192.168.14.130.nip.io |
| Prometheus | http://prometheus.equipoy.192.168.14.130.nip.io |
| Alertmanager | http://alertmanager.equipoy.192.168.14.130.nip.io |

Solo abren desde el Mac donde corren las VMs (red privada de VMware).
