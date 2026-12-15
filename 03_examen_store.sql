/* 1. DML */

-- Antes del ingreso. Un NULL indica que aún no existe el renglón en esa sede.
SELECT b.name AS sede, p.sku, bs.quantity AS antes
FROM (VALUES
    ('Kinetika Cabecera', 'SUP-WHEY-1K'),
    ('Kinetika El Poblado', 'BEB-PROT-330'),
    ('Kinetika El Poblado', 'ROP-CAMI-DRY'),
    ('Kinetika Cañaveral', 'SUP-PRE-300')
) AS v(sede, sku)
JOIN org.branches b ON b.name = v.sede
JOIN store.products p ON p.sku = v.sku
LEFT JOIN store.branch_stock bs ON bs.branch_id = b.id AND bs.product_id = p.id
ORDER BY b.name, p.sku;

-- La misma sentencia suma o crea existencias y registra solo las cantidades recibidas.
WITH recibidos AS (
    SELECT b.id AS branch_id, p.id AS product_id, v.unidades
    FROM (VALUES
        ('Kinetika Cabecera', 'SUP-WHEY-1K', 10),
        ('Kinetika El Poblado', 'BEB-PROT-330', 12),
        ('Kinetika El Poblado', 'ROP-CAMI-DRY', 6),
        ('Kinetika Cañaveral', 'SUP-PRE-300', 4)
    ) AS v(sede, sku, unidades)
    JOIN org.branches b ON b.name = v.sede
    JOIN store.products p ON p.sku = v.sku
    -- Omitir las entradas de esta entrega del proveedor que ya estén en el kárdex.
    WHERE NOT EXISTS (
        SELECT 1
        FROM store.branch_stock bs
        JOIN store.stock_movements sm ON sm.branch_stock_id = bs.id
        WHERE bs.branch_id = b.id AND bs.product_id = p.id
          AND sm.movement_type = 'REABASTECIMIENTO'
          AND sm.moved_at = TIMESTAMP '2026-11-30 07:00'
    )
), inventario AS (
    INSERT INTO store.branch_stock AS bs (branch_id, product_id, quantity)
    SELECT branch_id, product_id, unidades FROM recibidos
    ON CONFLICT (branch_id, product_id) DO UPDATE
    SET quantity = bs.quantity + EXCLUDED.quantity
    RETURNING id, branch_id, product_id
)
INSERT INTO store.stock_movements (moved_at, movement_type, quantity, reason, branch_stock_id)
SELECT TIMESTAMP '2026-11-30 07:00', 'REABASTECIMIENTO', r.unidades,
       'Recepción de mercancía del proveedor', i.id
FROM inventario i
JOIN recibidos r USING (branch_id, product_id);

SELECT b.name AS sede, p.sku, sm.quantity AS recibidas, bs.quantity AS despues
FROM store.stock_movements sm
JOIN store.branch_stock bs ON bs.id = sm.branch_stock_id
JOIN org.branches b ON b.id = bs.branch_id
JOIN store.products p ON p.id = bs.product_id
WHERE sm.movement_type = 'REABASTECIMIENTO'
  AND sm.moved_at = TIMESTAMP '2026-11-30 07:00'
ORDER BY b.name, p.sku;

-- La cancelación libera las unidades comprometidas sin modificar las existencias.
SELECT order_number AS pedido, status AS antes, delivered_at AS entrega
FROM store.orders WHERE order_number = 'KS-1058';

UPDATE store.orders SET status = 'CANCELADO'
WHERE order_number = 'KS-1058' AND status = 'PENDIENTE';

SELECT order_number AS pedido, status AS despues, delivered_at AS entrega
FROM store.orders WHERE order_number = 'KS-1058';

-- Casos rechazados en PostgreSQL 18, antes de instalar el trigger.
-- UPDATE store.orders SET delivered_at = NULL WHERE order_number = 'KS-1001';
-- ERROR:  new row for relation "orders" violates check constraint "orders_check"

-- INSERT INTO store.branch_stock (quantity, branch_id, product_id)
-- SELECT 1, branch_id, product_id FROM store.branch_stock ORDER BY id LIMIT 1;
-- ERROR:  duplicate key value violates unique constraint "branch_stock_branch_id_product_id_key"

-- INSERT INTO store.products (sku, name, category, price) VALUES ('TEST', 'Prueba', 'OTRA', 1);
-- ERROR:  invalid input value for enum store.product_category: "OTRA"

-- INSERT INTO store.products (id, sku, name, category, price) VALUES (900, 'TEST', 'Prueba', 'ROPA', 1);
-- ERROR:  cannot insert a non-DEFAULT value into column "id"

-- UPDATE store.orders SET delivered_at = ordered_at WHERE order_number = 'KS-1055';
-- ERROR:  new row for relation "orders" violates check constraint "orders_check"

-- UPDATE store.orders SET delivered_at = ordered_at - INTERVAL '1 hour' WHERE order_number = 'KS-1001';
-- ERROR:  new row for relation "orders" violates check constraint "orders_check1"

-- UPDATE store.orders SET payment_reference = NULL WHERE order_number = 'KS-1001';
-- ERROR:  new row for relation "orders" violates check constraint "orders_check2"

-- UPDATE store.orders SET payment_reference = 'PRUEBA' WHERE order_number = 'KS-1060';
-- ERROR:  new row for relation "orders" violates check constraint "orders_check2"

-- UPDATE store.stock_movements SET quantity = 0 WHERE id = 1;
-- ERROR:  new row for relation "stock_movements" violates check constraint "stock_movements_quantity_check"

-- UPDATE store.stock_movements SET movement_type = 'VENTA' WHERE id = 1;
-- ERROR:  new row for relation "stock_movements" violates check constraint "stock_movements_check"

-- INSERT INTO store.order_items (quantity, unit_price, order_id, product_id)
-- SELECT quantity, unit_price, order_id, product_id FROM store.order_items ORDER BY id LIMIT 1;
-- ERROR:  duplicate key value violates unique constraint "order_items_order_id_product_id_key"

-- Control antes de las pruebas que cambian los datos.
SELECT 'store.products' AS tabla, COUNT(*) AS filas FROM store.products
UNION ALL SELECT 'store.branch_stock', COUNT(*) FROM store.branch_stock
UNION ALL SELECT 'store.orders', COUNT(*) FROM store.orders
UNION ALL SELECT 'store.order_items', COUNT(*) FROM store.order_items
UNION ALL SELECT 'store.stock_movements', COUNT(*) FROM store.stock_movements;

SELECT status AS estado, COUNT(*) AS pedidos
FROM store.orders GROUP BY status ORDER BY status;

/* 2. DQL */

-- 1. Ventas de noviembre por sede, incluida Provenza.
-- LEFT JOIN conserva las sedes sin ventas. DISTINCT evita contar un pedido por cada renglón.
SELECT b.name AS sede,
       COUNT(DISTINCT o.id) AS pedidos_entregados,
       COALESCE(SUM(i.quantity), 0) AS unidades_vendidas,
       ROUND(COALESCE(SUM(i.quantity * i.unit_price), 0), 2) AS total_vendido
FROM org.branches b
LEFT JOIN store.orders o ON o.branch_id = b.id
                        AND o.status = 'ENTREGADO'
                        AND o.delivered_at >= TIMESTAMP '2026-11-01'
                        AND o.delivered_at <  TIMESTAMP '2026-12-01'
LEFT JOIN store.order_items i ON i.order_id = o.id
GROUP BY b.id, b.name
ORDER BY total_vendido DESC, sede;

-- 2. Líderes de cada categoría por unidades y participación en el dinero vendido.
-- Una CTE agrupa por producto. DENSE_RANK conserva empates y SUM calcula el total de la categoría.
WITH ventas AS (
    SELECT p.category AS categoria, p.sku, p.name AS producto,
           SUM(i.quantity) AS unidades, SUM(i.quantity * i.unit_price) AS importe
    FROM store.orders o
    JOIN store.order_items i ON i.order_id = o.id
    JOIN store.products p ON p.id = i.product_id
    WHERE o.status = 'ENTREGADO'
      AND o.delivered_at >= TIMESTAMP '2026-11-01'
      AND o.delivered_at <  TIMESTAMP '2026-12-01'
    GROUP BY p.id, p.category, p.sku, p.name
)
SELECT categoria,
       DENSE_RANK() OVER (PARTITION BY categoria ORDER BY unidades DESC) AS puesto,
       sku, producto, unidades,
       ROUND(importe, 2) AS total_vendido,
       ROUND(100.0 * importe / SUM(importe) OVER (PARTITION BY categoria), 2) AS participacion_pct
FROM ventas
ORDER BY categoria, puesto, sku;

-- 3. Productos activos con menos de tres unidades libres en una sede.
-- La CTE suma todos los pendientes. El LEFT JOIN permite incluir inventarios sin reservas.
WITH reservas AS (
    SELECT o.branch_id, i.product_id, SUM(i.quantity) AS unidades
    FROM store.orders o
    JOIN store.order_items i ON i.order_id = o.id
    WHERE o.status = 'PENDIENTE'
    GROUP BY o.branch_id, i.product_id
)
SELECT b.name AS sede, p.sku, p.name AS producto,
       bs.quantity AS stock_actual,
       COALESCE(r.unidades, 0) AS comprometido,
       bs.quantity - COALESCE(r.unidades, 0) AS disponible
FROM store.branch_stock bs
JOIN org.branches b ON b.id = bs.branch_id
JOIN store.products p ON p.id = bs.product_id
LEFT JOIN reservas r ON r.branch_id = bs.branch_id AND r.product_id = bs.product_id
WHERE p.is_active AND bs.quantity - COALESCE(r.unidades, 0) < 3
ORDER BY disponible, sede, p.sku;

-- 4. Pedidos de noviembre por sistema y versión, con uso de cupones y valor total.
-- Se calcula primero el valor de cada pedido para contar una sola vez el pedido y su cupón.
WITH por_pedido AS (
    SELECT o.id, o.app_os, o.app_version, o.coupon_code,
           COALESCE(SUM(i.quantity * i.unit_price), 0) AS valor
    FROM store.orders o
    LEFT JOIN store.order_items i ON i.order_id = o.id
    WHERE o.status <> 'CANCELADO'
      AND o.ordered_at >= TIMESTAMP '2026-11-01'
      AND o.ordered_at <  TIMESTAMP '2026-12-01'
    GROUP BY o.id, o.app_os, o.app_version, o.coupon_code
)
SELECT app_os AS sistema, app_version AS version_app,
       COUNT(*) AS pedidos, COUNT(coupon_code) AS con_cupon,
       ROUND(SUM(valor), 2) AS valor_pedidos
FROM por_pedido
GROUP BY app_os, app_version
ORDER BY sistema, version_app;

-- 5. Productos activos que nadie pidió en noviembre y existencias en todas las sedes.
-- NOT EXISTS descarta el producto si aparece en al menos un pedido no cancelado del mes.
SELECT p.sku, p.name AS producto, p.category AS categoria,
       COALESCE(SUM(bs.quantity), 0) AS unidades_inventario
FROM store.products p
LEFT JOIN store.branch_stock bs ON bs.product_id = p.id
WHERE p.is_active
  AND NOT EXISTS (
      SELECT 1
      FROM store.order_items i
      JOIN store.orders o ON o.id = i.order_id
      WHERE i.product_id = p.id
        AND o.status <> 'CANCELADO'
        AND o.ordered_at >= TIMESTAMP '2026-11-01'
        AND o.ordered_at <  TIMESTAMP '2026-12-01'
  )
GROUP BY p.id, p.sku, p.name, p.category
ORDER BY p.sku;

-- 6. Bonificación. Último objetivo, suplemento más reciente y gasto histórico por socio.
-- Las ventanas calculan el gasto antes de escoger un solo renglón por socio.
-- La rutina se elige aparte para que tener varias rutinas no multiplique las compras.
WITH suplementos AS (
    SELECT o.member_id, p.name AS suplemento, o.delivered_at,
           SUM(i.quantity * i.unit_price) OVER (PARTITION BY o.member_id) AS gasto,
           ROW_NUMBER() OVER (
               PARTITION BY o.member_id
               ORDER BY o.delivered_at DESC, i.quantity * i.unit_price DESC, p.sku, o.id DESC
           ) AS posicion
    FROM store.orders o
    JOIN store.order_items i ON i.order_id = o.id
    JOIN store.products p ON p.id = i.product_id
    WHERE o.status = 'ENTREGADO' AND p.category = 'SUPLEMENTO'
), ultima_rutina AS (
    SELECT DISTINCT ON (r.member_id) r.member_id, r.goal
    FROM training.routines r
    ORDER BY r.member_id, r.assigned_on DESC, r.id DESC
)
SELECT m.document_number AS documento,
       m.first_name || ' ' || m.last_name AS socio,
       r.goal AS objetivo, s.suplemento AS ultimo_suplemento,
       s.delivered_at::DATE AS fecha_ultima_compra, ROUND(s.gasto, 2) AS total_suplementos
FROM suplementos s
JOIN ultima_rutina r ON r.member_id = s.member_id
JOIN commerce.members m ON m.id = s.member_id
WHERE s.posicion = 1
ORDER BY total_suplementos DESC, documento;

/* 3. PL/pgSQL */

-- 3.1. Disponibilidad en la sede. Una combinación sin inventario parte de cero.
CREATE OR REPLACE FUNCTION store.fn_stock_disponible(
    p_branch_id BIGINT, p_product_id BIGINT
)
RETURNS INT
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
    v_stock INT;
    v_comprometido BIGINT;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM org.branches WHERE id = p_branch_id)
       OR NOT EXISTS (SELECT 1 FROM store.products WHERE id = p_product_id) THEN
        RETURN NULL;
    END IF;

    SELECT bs.quantity INTO v_stock
    FROM store.branch_stock bs
    WHERE bs.branch_id = p_branch_id AND bs.product_id = p_product_id;

    SELECT COALESCE(SUM(i.quantity), 0) INTO v_comprometido
    FROM store.orders o
    JOIN store.order_items i ON i.order_id = o.id
    WHERE o.branch_id = p_branch_id
      AND o.status = 'PENDIENTE'
      AND i.product_id = p_product_id;

    RETURN COALESCE(v_stock, 0) - v_comprometido;
END;
$$;

-- Resultados en el orden indicado: 17, -1, 12, 0 y NULL.
SELECT v.sede, v.sku, store.fn_stock_disponible(COALESCE(b.id, -1), p.id) AS disponible
FROM (VALUES
    (1, 'Kinetika Cabecera', 'SUP-WHEY-1K'),
    (2, 'Kinetika Chapinero', 'SUP-PRE-300'),
    (3, 'Kinetika Chapinero', 'ACC-SHAKER'),
    (4, 'Kinetika Provenza', 'SUP-CREA-300'),
    (5, 'Sede inexistente', 'SUP-CREA-300')
) AS v(orden, sede, sku)
LEFT JOIN org.branches b ON b.name = v.sede
JOIN store.products p ON p.sku = v.sku
ORDER BY v.orden;

-- 3.2. Entrega completa del pedido y registro de las salidas.
CREATE OR REPLACE PROCEDURE store.sp_entregar_pedido(
    p_order_number VARCHAR, p_delivered_at TIMESTAMP
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_pedido store.orders%ROWTYPE;
    v_sku VARCHAR;
    v_stock INT;
    v_cantidad INT;
BEGIN
    SELECT o.* INTO v_pedido
    FROM store.orders o
    WHERE o.order_number = p_order_number
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'El pedido % no existe', p_order_number;
    END IF;
    IF v_pedido.status <> 'PENDIENTE' THEN
        RAISE EXCEPTION 'El pedido % no está pendiente. Estado actual: %', p_order_number, v_pedido.status;
    END IF;
    IF p_delivered_at IS NULL THEN
        RAISE EXCEPTION 'La fecha de entrega del pedido % es obligatoria', p_order_number;
    END IF;
    IF p_delivered_at < v_pedido.ordered_at THEN
        RAISE EXCEPTION 'La entrega de % es anterior a la fecha del pedido', p_order_number;
    END IF;

    PERFORM i.id FROM store.order_items i
    WHERE i.order_id = v_pedido.id
    ORDER BY i.product_id FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'El pedido % no tiene productos', p_order_number;
    END IF;

    -- Bloquear en el mismo orden para las entregas que compartan productos.
    PERFORM bs.id
    FROM store.branch_stock bs
    JOIN store.order_items i ON i.product_id = bs.product_id
    WHERE bs.branch_id = v_pedido.branch_id AND i.order_id = v_pedido.id
    ORDER BY bs.product_id FOR UPDATE OF bs;

    -- Se compara con el inventario físico. El propio pedido ya está comprometido.
    SELECT p.sku, COALESCE(bs.quantity, 0), i.quantity
    INTO v_sku, v_stock, v_cantidad
    FROM store.order_items i
    JOIN store.products p ON p.id = i.product_id
    LEFT JOIN store.branch_stock bs ON bs.product_id = i.product_id
                                  AND bs.branch_id = v_pedido.branch_id
    WHERE i.order_id = v_pedido.id AND COALESCE(bs.quantity, 0) < i.quantity
    ORDER BY p.sku
    LIMIT 1;

    IF FOUND THEN
        RAISE EXCEPTION 'Stock insuficiente para %: hay %, se requieren %', v_sku, v_stock, v_cantidad;
    END IF;

    UPDATE store.branch_stock bs
    SET quantity = bs.quantity - i.quantity
    FROM store.order_items i
    WHERE i.order_id = v_pedido.id
      AND bs.branch_id = v_pedido.branch_id AND bs.product_id = i.product_id;

    INSERT INTO store.stock_movements
        (moved_at, movement_type, quantity, reason, branch_stock_id, order_id)
    SELECT p_delivered_at, 'VENTA', i.quantity, 'Entrega de ' || p_order_number, bs.id, i.order_id
    FROM store.order_items i
    JOIN store.branch_stock bs ON bs.product_id = i.product_id AND bs.branch_id = v_pedido.branch_id
    WHERE i.order_id = v_pedido.id;

    UPDATE store.orders
    SET status = 'ENTREGADO', delivered_at = p_delivered_at
    WHERE id = v_pedido.id;
END;
$$;

-- Antes de entregar KS-1055 hay 15 shakers y 18 proteínas, sin salidas del pedido.
SELECT o.order_number AS pedido, o.status AS estado, o.delivered_at AS entrega,
       p.sku, i.quantity AS pedidas, bs.quantity AS inventario,
       sm.movement_type AS movimiento, sm.quantity AS salida, sm.moved_at AS fecha_movimiento
FROM store.orders o
JOIN store.order_items i ON i.order_id = o.id
JOIN store.products p ON p.id = i.product_id
JOIN store.branch_stock bs ON bs.branch_id = o.branch_id AND bs.product_id = i.product_id
LEFT JOIN store.stock_movements sm ON sm.order_id = o.id AND sm.branch_stock_id = bs.id
WHERE o.order_number = 'KS-1055'
ORDER BY p.sku;

-- Al repetir el script, omitir la demostración si el pedido ya se entregó.
DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM store.orders
        WHERE order_number = 'KS-1055' AND status = 'PENDIENTE'
    ) THEN
        CALL store.sp_entregar_pedido('KS-1055', TIMESTAMP '2026-11-30 10:00');
    END IF;
END;
$$;

-- Después quedan 14 y 17. El pedido está ENTREGADO y tiene dos VENTA de una unidad.
SELECT o.order_number AS pedido, o.status AS estado, o.delivered_at AS entrega,
       p.sku, i.quantity AS pedidas, bs.quantity AS inventario,
       sm.movement_type AS movimiento, sm.quantity AS salida, sm.moved_at AS fecha_movimiento
FROM store.orders o
JOIN store.order_items i ON i.order_id = o.id
JOIN store.products p ON p.id = i.product_id
JOIN store.branch_stock bs ON bs.branch_id = o.branch_id AND bs.product_id = i.product_id
LEFT JOIN store.stock_movements sm ON sm.order_id = o.id AND sm.branch_stock_id = bs.id
WHERE o.order_number = 'KS-1055'
ORDER BY p.sku;

-- CALL store.sp_entregar_pedido('KS-9999', TIMESTAMP '2026-11-30 10:00');
-- ERROR:  El pedido KS-9999 no existe

-- CALL store.sp_entregar_pedido('KS-1001', TIMESTAMP '2026-11-30 10:00');
-- ERROR:  El pedido KS-1001 no está pendiente. Estado actual: ENTREGADO

-- CALL store.sp_entregar_pedido('KS-1059', TIMESTAMP '2026-11-01 12:00');
-- ERROR:  La entrega de KS-1059 es anterior a la fecha del pedido

-- KS-1056 antes del intento. Ejecutar la llamada comentada por separado con autocommit.
SELECT o.order_number AS pedido, o.status AS estado, o.delivered_at AS entrega,
       p.sku, i.quantity AS pedidas, bs.quantity AS inventario,
       sm.movement_type AS movimiento, sm.quantity AS salida, sm.moved_at AS fecha_movimiento
FROM store.orders o
JOIN store.order_items i ON i.order_id = o.id
JOIN store.products p ON p.id = i.product_id
JOIN store.branch_stock bs ON bs.branch_id = o.branch_id AND bs.product_id = i.product_id
LEFT JOIN store.stock_movements sm ON sm.order_id = o.id AND sm.branch_stock_id = bs.id
WHERE o.order_number = 'KS-1056'
ORDER BY p.sku;

-- CALL store.sp_entregar_pedido('KS-1056', TIMESTAMP '2026-11-30 10:00');
-- ERROR:  Stock insuficiente para SUP-PRE-300: hay 2, se requieren 3

-- Tras el rechazo sigue PENDIENTE, sin movimientos. Se conservan 5 creatinas y 2 pre-entrenos.
SELECT o.order_number AS pedido, o.status AS estado, o.delivered_at AS entrega,
       p.sku, i.quantity AS pedidas, bs.quantity AS inventario,
       sm.movement_type AS movimiento, sm.quantity AS salida, sm.moved_at AS fecha_movimiento
FROM store.orders o
JOIN store.order_items i ON i.order_id = o.id
JOIN store.products p ON p.id = i.product_id
JOIN store.branch_stock bs ON bs.branch_id = o.branch_id AND bs.product_id = i.product_id
LEFT JOIN store.stock_movements sm ON sm.order_id = o.id AND sm.branch_stock_id = bs.id
WHERE o.order_number = 'KS-1056'
ORDER BY p.sku;

-- 3.3. Reglas de registro de productos en pedidos.
CREATE OR REPLACE FUNCTION store.fn_validar_renglon_pedido()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_pedido store.orders%ROWTYPE;
    v_producto store.products%ROWTYPE;
    v_disponible INT;
BEGIN
    SELECT o.* INTO v_pedido
    FROM store.orders o WHERE o.id = NEW.order_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'El pedido con id % no existe', NEW.order_id;
    END IF;
    IF v_pedido.status <> 'PENDIENTE' THEN
        RAISE EXCEPTION 'El pedido % no está pendiente', v_pedido.order_number;
    END IF;

    SELECT p.* INTO v_producto
    FROM store.products p WHERE p.id = NEW.product_id
    FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'El producto con id % no existe', NEW.product_id;
    END IF;
    IF NOT v_producto.is_active THEN
        RAISE EXCEPTION 'El producto % está descontinuado', v_producto.sku;
    END IF;

    NEW.unit_price := COALESCE(NEW.unit_price, v_producto.price);

    -- Coordinar la reserva con otras inserciones o entregas de este producto en la sede.
    PERFORM bs.id FROM store.branch_stock bs
    WHERE bs.branch_id = v_pedido.branch_id AND bs.product_id = NEW.product_id
    FOR UPDATE;

    v_disponible := store.fn_stock_disponible(v_pedido.branch_id, NEW.product_id);
    IF NEW.quantity > v_disponible THEN
        RAISE EXCEPTION 'Stock insuficiente para %: disponible %, solicitado %',
                        v_producto.sku, v_disponible, NEW.quantity;
    END IF;

    RETURN NEW;
END;
$$;

CREATE OR REPLACE TRIGGER trg_order_items_before_insert
BEFORE INSERT ON store.order_items
FOR EACH ROW
EXECUTE FUNCTION store.fn_validar_renglon_pedido();

-- Pedido de mostrador con estado predeterminado y sin datos de la app.
INSERT INTO store.orders (order_number, ordered_at, payment_method, member_id, branch_id)
SELECT 'KS-CAJA-0001', TIMESTAMP '2026-11-30 09:00', 'EFECTIVO', m.id, b.id
FROM commerce.members m
CROSS JOIN org.branches b
WHERE m.document_number = '72928699' AND b.name = 'Kinetika Cabecera'
  AND NOT EXISTS (SELECT 1 FROM store.orders WHERE order_number = 'KS-CAJA-0001');

-- Seleccionar solo los productos que faltan antes de que se active el trigger.
INSERT INTO store.order_items (order_id, product_id, quantity)
SELECT o.id, p.id, 1
FROM store.orders o CROSS JOIN store.products p
WHERE o.order_number = 'KS-CAJA-0001' AND p.sku = 'SUP-CREA-300'
  AND NOT EXISTS (
      SELECT 1 FROM store.order_items i WHERE i.order_id = o.id AND i.product_id = p.id
  );

INSERT INTO store.order_items (order_id, product_id, quantity, unit_price)
SELECT o.id, p.id, 2, 6900
FROM store.orders o CROSS JOIN store.products p
WHERE o.order_number = 'KS-CAJA-0001' AND p.sku = 'BEB-ISO-600'
  AND NOT EXISTS (
      SELECT 1 FROM store.order_items i WHERE i.order_id = o.id AND i.product_id = p.id
  );

-- Creatina a 119900.00 por catálogo y dos bebidas a 6900.00 cada una.
SELECT o.order_number AS pedido, o.status AS estado, p.sku, i.quantity AS unidades,
       ROUND(p.price, 2) AS precio_catalogo, ROUND(i.unit_price, 2) AS precio_cobrado
FROM store.orders o
JOIN store.order_items i ON i.order_id = o.id
JOIN store.products p ON p.id = i.product_id
WHERE o.order_number = 'KS-CAJA-0001'
ORDER BY p.sku;

-- INSERT INTO store.order_items (order_id, product_id, quantity)
-- SELECT o.id, p.id, 1 FROM store.orders o CROSS JOIN store.products p
-- WHERE o.order_number = 'KS-1001' AND p.sku = 'ACC-TOALLA';
-- ERROR:  El pedido KS-1001 no está pendiente

-- INSERT INTO store.order_items (order_id, product_id, quantity)
-- SELECT o.id, p.id, 1 FROM store.orders o CROSS JOIN store.products p
-- WHERE o.order_number = 'KS-1059' AND p.sku = 'ACC-CINTURON';
-- ERROR:  El producto ACC-CINTURON está descontinuado

-- INSERT INTO store.order_items (order_id, product_id, quantity)
-- SELECT o.id, p.id, 5 FROM store.orders o CROSS JOIN store.products p
-- WHERE o.order_number = 'KS-1059' AND p.sku = 'SUP-WHEY-2K';
-- ERROR:  Stock insuficiente para SUP-WHEY-2K: disponible 3, solicitado 5
