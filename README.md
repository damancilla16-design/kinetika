# Examen · Tienda Kinetika (esquema `store`)

Nombre: David Mancilla · Rama: `examen/MancillaDavid`

## 1. Qué problema resuelve el módulo

La tienda de Kinetika vendía desde una hoja de cálculo que nadie actualizaba: se vendían productos agotados y había pedidos sin saber si se podían entregar. El esquema `store` lleva el inventario por sede, los pedidos de la app y de mostrador, y un kárdex de cada movimiento. Además impide vender lo que no hay y deja que la entrega de un pedido sea todo o nada.

## 2. Orden de ejecución

| Archivo | Contenido | Orden |
|---|---|---|
| `01_ddl_store.sql` | Esquema `store`, 3 tipos ENUM, 5 tablas y sus restricciones | 1 |
| `02_dml_examen.sql` | Datos entregados por el profesor (sin cambios) | 2 |
| `03_examen_store.sql` | DML de cambios, 6 consultas DQL, función, procedimiento y trigger | 3 |

```bash
psql -d kinetika -f 01_ddl_store.sql
psql -d kinetika -f 02_dml_examen.sql
psql -d kinetika -f 03_examen_store.sql
```

Los tres archivos corren de principio a fin sin errores. Al terminar la sección 1 de `03`, quedan 57 renglones de inventario, 60 pedidos (5 PENDIENTE, 51 ENTREGADO, 4 CANCELADO) y 57 movimientos. Al terminar todo el script, se suman el pedido de mostrador KS-CAJA-0001 y la entrega de KS-1055, que genera dos movimientos VENTA.

## 3. Diagrama E-R

```mermaid
erDiagram
    ORG_BRANCHES ||--o{ STORE_BRANCH_STOCK : "tiene inventario"
    STORE_PRODUCTS ||--o{ STORE_BRANCH_STOCK : "se guarda en"
    COMMERCE_MEMBERS ||--o{ STORE_ORDERS : "hace"
    ORG_BRANCHES ||--o{ STORE_ORDERS : "entrega en"
    STORE_ORDERS ||--|{ STORE_ORDER_ITEMS : "contiene"
    STORE_PRODUCTS ||--o{ STORE_ORDER_ITEMS : "aparece en"
    STORE_BRANCH_STOCK ||--o{ STORE_STOCK_MOVEMENTS : "registra"
    STORE_ORDERS |o--o{ STORE_STOCK_MOVEMENTS : "origina (solo VENTA)"
```

**FK hacia `org` y `commerce`:**
- Hacia `org`: `store.branch_stock.branch_id` → `org.branches(id)` y `store.orders.branch_id` → `org.branches(id)`.
- Hacia `commerce`: `store.orders.member_id` → `commerce.members(id)`.

El método de pago no es una FK: reutiliza el tipo `commerce.payment_method`.

## 4. Por qué el precio cobrado va en el renglón

`store.order_items.unit_price` guarda lo que el socio pagó, porque los cupones pueden bajar el precio. El catálogo cambia con el tiempo: si el renglón tomara siempre el precio actual, un cambio de precio alteraría los pedidos viejos y las ventas del kárdex. Por eso el trigger completa el precio de catálogo solo cuando llega vacío, y después no lo vuelve a tocar.

## 5. Reglas que protege la estructura y reglas que resuelven el código

**Protegidas por estructura (CHECK, UNIQUE, ENUM, NOT NULL, IDENTITY):**
- RT-01: `sku` UNIQUE, `category` ENUM, `price > 0`, `is_active NOT NULL`.
- RT-02: `UNIQUE (branch_id, product_id)` y `quantity >= 0`.
- RT-03: `order_number` UNIQUE, `status` ENUM con `DEFAULT 'PENDIENTE'`, `payment_method` NOT NULL, `member_id` y `branch_id` NOT NULL.
- RT-04: `CHECK ((status = 'ENTREGADO') = (delivered_at IS NOT NULL))` y `CHECK (delivered_at IS NULL OR delivered_at >= ordered_at)`.
- RT-05: `CHECK ((payment_method = 'EFECTIVO') = (payment_reference IS NULL))` y `payment_reference UNIQUE`. PostgreSQL permite varios NULL en un UNIQUE, así que el efectivo no choca.
- RT-07: `UNIQUE (order_id, product_id)`, `quantity > 0`, `unit_price > 0`.
- RT-08: `quantity > 0` y `CHECK ((movement_type = 'VENTA') = (order_id IS NOT NULL))`.
- RT-12: `GENERATED ALWAYS AS IDENTITY` en todas las tablas.

**Resueltas con código:**
- RT-09 (no vender productos descontinuados, ni más de lo disponible; no agregar a pedidos que no están pendientes): trigger `trg_order_items_before_insert`, que usa `store.fn_stock_disponible`.
- RT-10 (entrega todo o nada, con kárdex y cambio de estado): procedimiento `store.sp_entregar_pedido`. Valida todo antes de escribir.
- RT-11 (las ventas son los pedidos ENTREGADO): el procedimiento es el único camino que crea movimientos VENTA, y las consultas DQL filtran por `status = 'ENTREGADO'`.
- RT-06 (sistema, versión y cupón opcionales): se resuelve con columnas que aceptan NULL.

## 6. Volatilidad de `store.fn_stock_disponible`

Es **`STABLE`**.
- No es `IMMUTABLE`: lee tablas (`branch_stock`, `order_items`, `orders`), y su resultado cambia cuando cambian el inventario o los pedidos.
- No es `VOLATILE`: no modifica datos, así que PostgreSQL puede reutilizar el resultado dentro de una misma sentencia.

## 7. Por qué el trigger es `BEFORE` y no `AFTER`

El trigger tiene que poder rechazar el renglón o completar `NEW.unit_price` antes de que se escriba. Un trigger `AFTER` ya no puede cambiar la fila: solo podría deshacer la inserción, y no podría poner el precio de catálogo.

## Casos que el código rechaza (sección 10)

Probados sobre la base de prueba con los mensajes reales:

| Caso | Mecanismo | Mensaje de PostgreSQL |
|---|---|---|
| Segundo renglón de inventario del mismo producto y sede | UNIQUE | `duplicate key value violates unique constraint "branch_stock_branch_id_product_id_key"` |
| Categoría que no existe | ENUM | `invalid input value for enum store.product_category: "ZAPATOS"` |
| Escribir el `id` a mano | IDENTITY | `cannot insert a non-DEFAULT value into column "id"` |
| Pedido ENTREGADO sin fecha de entrega | CHECK | `violates check constraint "orders_check"` |
| Pedido PENDIENTE con fecha de entrega | CHECK | `violates check constraint "orders_check"` |
| Tarjeta sin referencia | CHECK | `violates check constraint "orders_check2"` |
| Efectivo con referencia | CHECK | `violates check constraint "orders_check2"` |
| Movimiento con 0 unidades | CHECK | `violates check constraint "stock_movements_quantity_check"` |
| VENTA sin pedido | CHECK | `violates check constraint "stock_movements_check"` |
| Mismo producto dos veces en un pedido | UNIQUE | `duplicate key value violates unique constraint "order_items_order_id_product_id_key"` |
| Entregar un pedido que no existe | Procedimiento | `El pedido KS-0000 no existe` |
| Entregar un pedido que no está pendiente | Procedimiento | `El pedido KS-1001 no esta PENDIENTE (estado actual: ENTREGADO)` |
| Entregar con fecha anterior al pedido | Procedimiento | `La fecha de entrega (...) es anterior a la fecha del pedido (...)` |
| Entregar un pedido sin productos | Procedimiento | `El pedido KS-VACIO no tiene productos` |
| Entregar cuando un producto no alcanza | Procedimiento (sin cambios a medias) | `No hay unidades suficientes de SUP-PRE-300 en la sede: hay 2, se piden 3` |
| Agregar producto a un pedido entregado | Trigger | `No se pueden agregar productos a un pedido en estado ENTREGADO` |
| Agregar producto descontinuado | Trigger | `El producto ACC-CINTURON esta descontinuado` |
| Agregar más unidades de las disponibles | Trigger | `Stock insuficiente para SUP-WHEY-2K: disponible 3, pedido 5` |

## Uso de IA

El profesor permitió el uso de IA para este examen. Este archivo y los scripts se escribieron con esa ayuda, y la lógica se revisó y se probó sobre una base de prueba.
