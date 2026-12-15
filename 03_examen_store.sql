-- =====================================================================
-- EXAMEN STORE - PARTE 2, 3 y 4 (ejecutar despues de 01 y 02)
-- Seccion 1: DML   · cambios del 30 de noviembre
-- Seccion 2: DQL   · consultas de negocio (5 obligatorias + 1 bonificacion)
-- Seccion 3: PL/pgSQL · funcion, procedimiento y trigger
-- =====================================================================


-- #####################################################################
-- SECCION 1 · DML: cambios del 30 de noviembre
-- #####################################################################

-- 1.1 Reabastecimiento (entrevista 1): llego mercancia del proveedor a las 7:00 a. m.
DROP TABLE IF EXISTS entrada_proveedor;
CREATE TEMP TABLE entrada_proveedor (sede VARCHAR(80), sku VARCHAR(30), unidades INT);

INSERT INTO entrada_proveedor (sede, sku, unidades) VALUES
    ('Kinetika Cabecera',  'SUP-WHEY-1K',  10),
    ('Kinetika El Poblado', 'BEB-PROT-330', 12),
    ('Kinetika El Poblado', 'ROP-CAMI-DRY',  6),
    ('Kinetika Cañaveral', 'SUP-PRE-300',   4);

-- SELECT antes del reabastecimiento
SELECT b.name AS sede, p.sku, COALESCE(bs.quantity, 0) AS unidades_antes
FROM entrada_proveedor e
JOIN org.branches b ON b.name = e.sede
JOIN store.products p ON p.sku = e.sku
LEFT JOIN store.branch_stock bs ON bs.branch_id = b.id AND bs.product_id = p.id
ORDER BY b.name, p.sku;

-- Si la sede ya tenia el producto suma las unidades; si no, crea el renglon.
-- ON CONFLICT usa el UNIQUE (branch_id, product_id) de branch_stock.
INSERT INTO store.branch_stock (quantity, branch_id, product_id)
SELECT e.unidades, b.id, p.id
FROM entrada_proveedor e
JOIN org.branches b ON b.name = e.sede
JOIN store.products p ON p.sku = e.sku
ON CONFLICT (branch_id, product_id)
DO UPDATE SET quantity = store.branch_stock.quantity + EXCLUDED.quantity;

-- Kardex: una entrada REABASTECIMIENTO por cada llegada (sin pedido)
INSERT INTO store.stock_movements (moved_at, movement_type, quantity, reason, branch_stock_id)
SELECT TIMESTAMP '2026-11-30 07:00', 'REABASTECIMIENTO', e.unidades,
       'Llegada del proveedor el 30 de noviembre', bs.id
FROM entrada_proveedor e
JOIN org.branches b ON b.name = e.sede
JOIN store.products p ON p.sku = e.sku
JOIN store.branch_stock bs ON bs.branch_id = b.id AND bs.product_id = p.id;

-- SELECT despues del reabastecimiento
SELECT b.name AS sede, p.sku, COALESCE(bs.quantity, 0) AS unidades_despues
FROM entrada_proveedor e
JOIN org.branches b ON b.name = e.sede
JOIN store.products p ON p.sku = e.sku
LEFT JOIN store.branch_stock bs ON bs.branch_id = b.id AND bs.product_id = p.id
ORDER BY b.name, p.sku;

-- 1.2 El socio del pedido KS-1058 llamo a cancelarlo.
SELECT order_number, status, delivered_at FROM store.orders WHERE order_number = 'KS-1058';

UPDATE store.orders
SET status = 'CANCELADO'
WHERE order_number = 'KS-1058';

SELECT order_number, status, delivered_at FROM store.orders WHERE order_number = 'KS-1058';

-- 1.3 Errores provocados a proposito (cada uno con su mensaje real de PostgreSQL)

-- Error 1 · CHECK "si y solo si": un pedido ENTREGADO necesita fecha de entrega
-- UPDATE store.orders SET status = 'ENTREGADO' WHERE order_number = 'KS-1060';
-- ERROR:  new row for relation "orders" violates check constraint "orders_check"
-- DETAIL:  Failing row contains (60, KS-1060, 2026-11-29 16:45:00, ENTREGADO, null, EFECTIVO, null, ios, 3.3.1, null, 41, 3).

-- Error 2 · UNIQUE: la referencia TRX-771007 ya es del pedido KS-1001; no puede repetirse
-- UPDATE store.orders SET payment_reference = 'TRX-771007' WHERE order_number = 'KS-1002';
-- ERROR:  duplicate key value violates unique constraint "orders_payment_reference_key"
-- DETAIL:  Key (payment_reference)=(TRX-771007) already exists.

-- 1.4 Conteo final por tabla
SELECT 'store.products' AS tabla, COUNT(*) AS filas FROM store.products
UNION ALL SELECT 'store.branch_stock', COUNT(*) FROM store.branch_stock
UNION ALL SELECT 'store.orders', COUNT(*) FROM store.orders
UNION ALL SELECT 'store.order_items', COUNT(*) FROM store.order_items
UNION ALL SELECT 'store.stock_movements', COUNT(*) FROM store.stock_movements;


-- #####################################################################
-- SECCION 2 · DQL: consultas de negocio
-- Reglas: noviembre = fecha >= '2026-11-01' AND < '2026-12-01';
-- "vendido" = pedido ENTREGADO con fecha de entrega en noviembre.
-- #####################################################################

-- 1. Cuanto vendio cada sede en noviembre (incluida Provenza).
--    Negocio: comparar sedes. Tecnica: LEFT JOIN para no perder sedes sin ventas
--    y COUNT(DISTINCT) para no contar el pedido una vez por cada renglon.
SELECT b.name AS sede,
       COUNT(DISTINCT o.id) AS pedidos_entregados,
       COALESCE(SUM(oi.quantity), 0) AS unidades_vendidas,
       ROUND(COALESCE(SUM(oi.quantity * oi.unit_price), 0), 2) AS total_vendido
FROM org.branches b
LEFT JOIN store.orders o
       ON o.branch_id = b.id
      AND o.status = 'ENTREGADO'
      AND o.delivered_at >= '2026-11-01' AND o.delivered_at < '2026-12-01'
LEFT JOIN store.order_items oi ON oi.order_id = o.id
GROUP BY b.id, b.name
ORDER BY total_vendido DESC, b.name;

-- 2. Que productos lideran cada categoria.
--    Negocio: puesto por unidades dentro de cada categoria y su participacion.
--    Tecnica: CTE + DENSE_RANK (empates comparten puesto, sin saltos)
--    + SUM OVER para el total de la categoria.
WITH ventas AS (
    SELECT p.id, p.category, p.sku, p.name,
           SUM(oi.quantity) AS unidades,
           SUM(oi.quantity * oi.unit_price) AS total
    FROM store.order_items oi
    INNER JOIN store.orders o ON o.id = oi.order_id
    INNER JOIN store.products p ON p.id = oi.product_id
    WHERE o.status = 'ENTREGADO'
      AND o.delivered_at >= '2026-11-01' AND o.delivered_at < '2026-12-01'
    GROUP BY p.id, p.category, p.sku, p.name
)
SELECT v.category::TEXT AS categoria,
       DENSE_RANK() OVER (PARTITION BY v.category ORDER BY v.unidades DESC) AS puesto,
       v.sku,
       v.name AS producto,
       v.unidades,
       ROUND(v.total, 2) AS total_vendido,
       ROUND(100.0 * v.total / SUM(v.total) OVER (PARTITION BY v.category), 2) AS participacion_pct
FROM ventas v
ORDER BY v.category, puesto, v.sku;

-- 3. Que se nos va a acabar.
--    Negocio: disponible = inventario menos lo comprometido en pedidos PENDIENTE de la sede.
--    Tecnica: CTE para lo comprometido + LEFT JOIN (sin pendientes = 0).
WITH comprometido AS (
    SELECT o.branch_id, oi.product_id, SUM(oi.quantity) AS unidades
    FROM store.order_items oi
    INNER JOIN store.orders o ON o.id = oi.order_id
    WHERE o.status = 'PENDIENTE'
    GROUP BY o.branch_id, oi.product_id
)
SELECT b.name AS sede,
       p.sku,
       p.name AS producto,
       bs.quantity AS stock_actual,
       COALESCE(c.unidades, 0) AS comprometido,
       bs.quantity - COALESCE(c.unidades, 0) AS disponible
FROM store.branch_stock bs
INNER JOIN org.branches b ON b.id = bs.branch_id
INNER JOIN store.products p ON p.id = bs.product_id
LEFT JOIN comprometido c ON c.branch_id = bs.branch_id AND c.product_id = bs.product_id
WHERE p.is_active
  AND bs.quantity - COALESCE(c.unidades, 0) < 3
ORDER BY disponible, b.name, p.sku;

-- 4. Desde donde compran los socios.
--    Negocio: pedidos de noviembre no cancelados por sistema y version de la app.
--    Tecnica: subconsulta para el valor de cada pedido, FILTER para los cupones,
--    COALESCE para que la version web salga vacia.
SELECT o.app_os AS sistema,
       COALESCE(o.app_version, '') AS version_app,
       COUNT(*) AS pedidos,
       COUNT(*) FILTER (WHERE o.coupon_code IS NOT NULL) AS con_cupon,
       ROUND(SUM(COALESCE(v.valor, 0)), 2) AS valor_pedidos
FROM store.orders o
LEFT JOIN (
    SELECT order_id, SUM(quantity * unit_price) AS valor
    FROM store.order_items
    GROUP BY order_id
) v ON v.order_id = o.id
WHERE o.status <> 'CANCELADO'
  AND o.ordered_at >= '2026-11-01' AND o.ordered_at < '2026-12-01'
GROUP BY o.app_os, COALESCE(o.app_version, '')
ORDER BY sistema, version_app;

-- 5. Que productos nadie pidio en noviembre.
--    Negocio: productos activos sin pedidos no cancelados en noviembre.
--    Tecnica: NOT EXISTS (subconsulta correlacionada) y suma de inventario de todas las sedes.
SELECT p.sku,
       p.name AS producto,
       p.category::TEXT AS categoria,
       COALESCE(SUM(bs.quantity), 0) AS unidades_inventario
FROM store.products p
LEFT JOIN store.branch_stock bs ON bs.product_id = p.id
WHERE p.is_active
  AND NOT EXISTS (
      SELECT 1
      FROM store.order_items oi
      INNER JOIN store.orders o ON o.id = oi.order_id
      WHERE oi.product_id = p.id
        AND o.status <> 'CANCELADO'
        AND o.ordered_at >= '2026-11-01' AND o.ordered_at < '2026-12-01'
  )
GROUP BY p.id, p.sku, p.name, p.category
ORDER BY p.sku;

-- 6. (BONIFICACION +5) Los que entrenan compran suplementos?
--    Negocio: por socio con rutina, su objetivo, su ultimo suplemento y cuanto ha gastado.
--    Tecnica: DISTINCT ON para la rutina mas reciente y para la ultima entrega;
--    CTEs para separar compras, totales y ultima compra.
WITH rutina AS (
    SELECT DISTINCT ON (r.member_id) r.member_id, r.goal
    FROM training.routines r
    ORDER BY r.member_id, r.assigned_on DESC, r.id DESC
),
compras AS (
    SELECT o.member_id, o.delivered_at, p.sku,
           oi.quantity * oi.unit_price AS valor
    FROM store.order_items oi
    INNER JOIN store.orders o ON o.id = oi.order_id
    INNER JOIN store.products p ON p.id = oi.product_id
    WHERE o.status = 'ENTREGADO'
      AND p.category = 'SUPLEMENTO'
),
totales AS (
    SELECT member_id, SUM(valor) AS total
    FROM compras
    GROUP BY member_id
),
ultima AS (
    -- entrega mas reciente; dentro de ella, el renglon de mayor valor; empate: menor SKU
    SELECT DISTINCT ON (c.member_id) c.member_id, c.delivered_at, c.sku
    FROM compras c
    ORDER BY c.member_id, c.delivered_at DESC, c.valor DESC, c.sku ASC
)
SELECT m.document_number AS documento,
       CONCAT(m.first_name, ' ', m.last_name) AS socio,
       rt.goal::TEXT AS objetivo,
       u.sku AS ultimo_suplemento,
       DATE(u.delivered_at) AS fecha_ultima_compra,
       ROUND(t.total, 2) AS total_suplementos
FROM rutina rt
INNER JOIN commerce.members m ON m.id = rt.member_id
INNER JOIN totales t ON t.member_id = m.id
INNER JOIN ultima u ON u.member_id = m.id
ORDER BY t.total DESC, m.document_number;


-- #####################################################################
-- SECCION 3 · PL/pgSQL: funcion, procedimiento y trigger
-- #####################################################################

-- 3.1 Funcion: unidades disponibles de un producto en una sede.
--     Volatilidad STABLE: lee tablas, pero dentro de una misma sentencia
--     devuelve siempre lo mismo. No es IMMUTABLE porque depende del inventario y de los pedidos.
CREATE OR REPLACE FUNCTION store.fn_stock_disponible(p_branch_id BIGINT, p_product_id BIGINT)
RETURNS INT
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
    v_stock INT;
    v_comprometido INT;
BEGIN
    -- Si la sede o el producto no existen, devuelve NULL
    IF NOT EXISTS (SELECT 1 FROM org.branches WHERE id = p_branch_id)
       OR NOT EXISTS (SELECT 1 FROM store.products WHERE id = p_product_id) THEN
        RETURN NULL;
    END IF;

    -- Si la sede no maneja el producto, su inventario es 0
    SELECT COALESCE(SUM(quantity), 0) INTO v_stock
    FROM store.branch_stock
    WHERE branch_id = p_branch_id AND product_id = p_product_id;

    SELECT COALESCE(SUM(oi.quantity), 0) INTO v_comprometido
    FROM store.order_items oi
    INNER JOIN store.orders o ON o.id = oi.order_id
    WHERE o.branch_id = p_branch_id
      AND oi.product_id = p_product_id
      AND o.status = 'PENDIENTE';

    RETURN v_stock - v_comprometido;
END;
$$;

-- Pruebas de la funcion
SELECT store.fn_stock_disponible(
           (SELECT id FROM org.branches WHERE name = 'Kinetika Cabecera'),
           (SELECT id FROM store.products WHERE sku = 'SUP-WHEY-1K')) AS cabecera_whey_1k;
SELECT store.fn_stock_disponible(
           (SELECT id FROM org.branches WHERE name = 'Kinetika Chapinero'),
           (SELECT id FROM store.products WHERE sku = 'SUP-PRE-300')) AS chapinero_pre_300;
SELECT store.fn_stock_disponible(
           (SELECT id FROM org.branches WHERE name = 'Kinetika Chapinero'),
           (SELECT id FROM store.products WHERE sku = 'ACC-SHAKER')) AS chapinero_shaker;
SELECT store.fn_stock_disponible(
           (SELECT id FROM org.branches WHERE name = 'Kinetika Provenza'),
           (SELECT id FROM store.products WHERE sku = 'SUP-WHEY-1K')) AS provenza_sin_inventario;
SELECT store.fn_stock_disponible(999999, 1) AS sede_inexistente;

-- 3.2 Procedimiento: entregar un pedido (todo o nada).
CREATE OR REPLACE PROCEDURE store.sp_entregar_pedido(p_order_number VARCHAR, p_delivered_at TIMESTAMP)
LANGUAGE plpgsql
AS $$
DECLARE
    v_order store.orders%ROWTYPE;
    v_sku VARCHAR;
    v_en_stock INT;
    v_pedido INT;
BEGIN
    SELECT * INTO v_order FROM store.orders WHERE order_number = p_order_number;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'El pedido % no existe', p_order_number;
    END IF;

    IF v_order.status <> 'PENDIENTE' THEN
        RAISE EXCEPTION 'El pedido % no esta PENDIENTE (estado actual: %)', p_order_number, v_order.status;
    END IF;

    IF p_delivered_at IS NULL THEN
        RAISE EXCEPTION 'La fecha de entrega no puede ser nula';
    END IF;

    IF p_delivered_at < v_order.ordered_at THEN
        RAISE EXCEPTION 'La fecha de entrega (%) es anterior a la fecha del pedido (%)',
            p_delivered_at, v_order.ordered_at;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM store.order_items WHERE order_id = v_order.id) THEN
        RAISE EXCEPTION 'El pedido % no tiene productos', p_order_number;
    END IF;

    -- Stock fisico de la sede del pedido, renglon por renglon
    SELECT p.sku, COALESCE(bs.quantity, 0), oi.quantity
      INTO v_sku, v_en_stock, v_pedido
    FROM store.order_items oi
    INNER JOIN store.products p ON p.id = oi.product_id
    LEFT JOIN store.branch_stock bs
           ON bs.branch_id = v_order.branch_id AND bs.product_id = oi.product_id
    WHERE oi.order_id = v_order.id
      AND COALESCE(bs.quantity, 0) < oi.quantity
    ORDER BY p.sku
    LIMIT 1;

    IF FOUND THEN
        RAISE EXCEPTION 'No hay unidades suficientes de % en la sede: hay %, se piden %',
            v_sku, v_en_stock, v_pedido;
    END IF;

    -- Descuenta cada producto del inventario de la sede
    UPDATE store.branch_stock bs
    SET quantity = bs.quantity - oi.quantity
    FROM store.order_items oi
    WHERE oi.order_id = v_order.id
      AND bs.branch_id = v_order.branch_id
      AND bs.product_id = oi.product_id;

    -- Kardex: una VENTA por producto, con el pedido y la fecha de entrega
    INSERT INTO store.stock_movements (moved_at, movement_type, quantity, reason, branch_stock_id, order_id)
    SELECT p_delivered_at, 'VENTA', oi.quantity,
           CONCAT('Venta del pedido ', v_order.order_number), bs.id, v_order.id
    FROM store.order_items oi
    INNER JOIN store.branch_stock bs
            ON bs.branch_id = v_order.branch_id AND bs.product_id = oi.product_id
    WHERE oi.order_id = v_order.id;

    UPDATE store.orders
    SET status = 'ENTREGADO', delivered_at = p_delivered_at
    WHERE id = v_order.id;
END;
$$;

-- Pruebas del procedimiento
-- 1) Debe entregarse: KS-1055 (Cabecera, 30 nov 10:00)
SELECT bs.quantity AS whey_1k_antes FROM store.branch_stock bs
JOIN store.products p ON p.id = bs.product_id
WHERE p.sku = 'SUP-WHEY-1K' AND bs.branch_id = (SELECT id FROM org.branches WHERE name = 'Kinetika Cabecera');
SELECT order_number, status, delivered_at FROM store.orders WHERE order_number = 'KS-1055';

CALL store.sp_entregar_pedido('KS-1055', TIMESTAMP '2026-11-30 10:00');

SELECT bs.quantity AS whey_1k_despues FROM store.branch_stock bs
JOIN store.products p ON p.id = bs.product_id
WHERE p.sku = 'SUP-WHEY-1K' AND bs.branch_id = (SELECT id FROM org.branches WHERE name = 'Kinetika Cabecera');
SELECT order_number, status, delivered_at FROM store.orders WHERE order_number = 'KS-1055';
SELECT movement_type, quantity, reason, moved_at, order_id FROM store.stock_movements
WHERE order_id = (SELECT id FROM store.orders WHERE order_number = 'KS-1055');

-- 2) Rechazos (cada uno con su mensaje real):
-- CALL store.sp_entregar_pedido('KS-9999', TIMESTAMP '2026-11-30 10:00');
-- ERROR:  El pedido KS-9999 no existe
-- CALL store.sp_entregar_pedido('KS-1001', TIMESTAMP '2026-11-30 10:00');
-- ERROR:  El pedido KS-1001 no esta PENDIENTE (estado actual: ENTREGADO)
-- CALL store.sp_entregar_pedido('KS-1059', TIMESTAMP '2026-11-01 12:00');
-- ERROR:  La fecha de entrega (2026-11-01 12:00:00) es anterior a la fecha del pedido (2026-11-29 10:00:00)

-- 3) KS-1056 debe fallar y dejar el inventario intacto (SUP-PRE-300 en Chapinero: hay 2, se piden 3)
SELECT p.sku, bs.quantity AS antes
FROM store.order_items oi
JOIN store.products p ON p.id = oi.product_id
JOIN store.branch_stock bs ON bs.product_id = p.id
JOIN store.orders o ON o.id = oi.order_id AND bs.branch_id = o.branch_id
WHERE o.order_number = 'KS-1056' ORDER BY p.sku;

DO $$
BEGIN
    CALL store.sp_entregar_pedido('KS-1056', TIMESTAMP '2026-11-30 10:00');
EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'Rechazado: %', SQLERRM;
END;
$$;

SELECT p.sku, bs.quantity AS despues
FROM store.order_items oi
JOIN store.products p ON p.id = oi.product_id
JOIN store.branch_stock bs ON bs.product_id = p.id
JOIN store.orders o ON o.id = oi.order_id AND bs.branch_id = o.branch_id
WHERE o.order_number = 'KS-1056' ORDER BY p.sku;

-- 3.3 Trigger: validar cada renglon antes de insertarlo.
CREATE OR REPLACE FUNCTION store.trg_fn_order_items_before_insert()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_status store.order_status;
    v_branch_id BIGINT;
    v_is_active BOOLEAN;
    v_price NUMERIC(12,2);
    v_sku VARCHAR;
    v_disponible INT;
BEGIN
    SELECT o.status, o.branch_id INTO v_status, v_branch_id
    FROM store.orders o WHERE o.id = NEW.order_id;

    IF v_status <> 'PENDIENTE' THEN
        RAISE EXCEPTION 'No se pueden agregar productos a un pedido en estado %', v_status;
    END IF;

    SELECT p.is_active, p.price, p.sku INTO v_is_active, v_price, v_sku
    FROM store.products p WHERE p.id = NEW.product_id;

    IF NOT v_is_active THEN
        RAISE EXCEPTION 'El producto % esta descontinuado', v_sku;
    END IF;

    -- Sin precio: el de catalogo
    IF NEW.unit_price IS NULL THEN
        NEW.unit_price := v_price;
    END IF;

    v_disponible := COALESCE(store.fn_stock_disponible(v_branch_id, NEW.product_id), 0);
    IF NEW.quantity > v_disponible THEN
        RAISE EXCEPTION 'Stock insuficiente para %: disponible %, pedido %', v_sku, v_disponible, NEW.quantity;
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_order_items_before_insert ON store.order_items;
CREATE TRIGGER trg_order_items_before_insert
BEFORE INSERT ON store.order_items
FOR EACH ROW
EXECUTE FUNCTION store.trg_fn_order_items_before_insert();

-- Pruebas del trigger
-- 1) Pedido de mostrador en Cabecera: un SUP-CREA-300 sin precio y 2 BEB-ISO-600 a 6.900
INSERT INTO store.orders (order_number, ordered_at, payment_method, member_id, branch_id)
VALUES ('KS-CAJA-0001', TIMESTAMP '2026-11-30 09:00', 'EFECTIVO',
        (SELECT id FROM commerce.members WHERE document_number = '72928699'),
        (SELECT id FROM org.branches WHERE name = 'Kinetika Cabecera'));

INSERT INTO store.order_items (quantity, unit_price, order_id, product_id)
VALUES (1, NULL,
        (SELECT id FROM store.orders WHERE order_number = 'KS-CAJA-0001'),
        (SELECT id FROM store.products WHERE sku = 'SUP-CREA-300'));

INSERT INTO store.order_items (quantity, unit_price, order_id, product_id)
VALUES (2, 6900,
        (SELECT id FROM store.orders WHERE order_number = 'KS-CAJA-0001'),
        (SELECT id FROM store.products WHERE sku = 'BEB-ISO-600'));

SELECT p.sku, oi.quantity, oi.unit_price
FROM store.order_items oi
JOIN store.products p ON p.id = oi.product_id
WHERE oi.order_id = (SELECT id FROM store.orders WHERE order_number = 'KS-CAJA-0001');

-- 2) Rechazos (cada uno con su mensaje real):
-- INSERT INTO store.order_items (quantity, unit_price, order_id, product_id)
-- VALUES (1, NULL, (SELECT id FROM store.orders WHERE order_number = 'KS-1001'),
--         (SELECT id FROM store.products WHERE sku = 'ACC-TOALLA'));
-- ERROR:  No se pueden agregar productos a un pedido en estado ENTREGADO
-- INSERT INTO store.order_items (quantity, unit_price, order_id, product_id)
-- VALUES (1, NULL, (SELECT id FROM store.orders WHERE order_number = 'KS-1059'),
--         (SELECT id FROM store.products WHERE sku = 'ACC-CINTURON'));
-- ERROR:  El producto ACC-CINTURON esta descontinuado
-- INSERT INTO store.order_items (quantity, unit_price, order_id, product_id)
-- VALUES (5, NULL, (SELECT id FROM store.orders WHERE order_number = 'KS-1059'),
--         (SELECT id FROM store.products WHERE sku = 'SUP-WHEY-2K'));
-- ERROR:  Stock insuficiente para SUP-WHEY-2K: disponible 3, pedido 5
