-- =====================================================================
-- KINETIKA STORE - EXAMEN - PARTES 2, 3 Y 4
-- Requiere: 01_ddl_store.sql y 02_dml_examen.sql ya ejecutados.
-- =====================================================================
SET client_encoding = 'UTF8';

/*
 * 1. DML (Parte 2: cambios del 30 de noviembre)
 */

-- ---------------------------------------------------------------------
-- 1.1 Reabastecimiento del 30-nov 07:00 (entrevista 1)
--     Si la sede ya tenia el producto se suman las unidades; si no, se
--     crea el renglon. Cada entrada queda en el kardex como
--     REABASTECIMIENTO.
-- ---------------------------------------------------------------------

-- ANTES: renglones de inventario afectados (solo existen 2 de los 4)
SELECT b.name AS sede, p.sku, bs.quantity AS unidades
FROM store.branch_stock bs
JOIN org.branches b ON b.id = bs.branch_id
JOIN store.products p ON p.id = bs.product_id
WHERE (b.name, p.sku) IN (
    ('Kinetika Cabecera',                 'SUP-WHEY-1K'),
    ('Kinetika El Poblado',               'BEB-PROT-330'),
    ('Kinetika El Poblado',               'ROP-CAMI-DRY'),
    (U&'Kinetika Ca\00F1averal',          'SUP-PRE-300')
)
ORDER BY b.name, p.sku;

-- Cambio: un solo enunciado. UPSERT en el inventario + 4 movimientos.
WITH entrada (sede, sku, unidades) AS (
    VALUES
        ('Kinetika Cabecera',        'SUP-WHEY-1K',  10),
        ('Kinetika El Poblado',      'BEB-PROT-330', 12),
        ('Kinetika El Poblado',      'ROP-CAMI-DRY',  6),
        (U&'Kinetika Ca\00F1averal', 'SUP-PRE-300',   4)
),
resuelto AS (
    SELECT b.id AS branch_id, p.id AS product_id, e.unidades
    FROM entrada e
    JOIN org.branches b ON b.name = e.sede
    JOIN store.products p ON p.sku = e.sku
),
inventario AS (
    INSERT INTO store.branch_stock (quantity, branch_id, product_id)
    SELECT r.unidades, r.branch_id, r.product_id
    FROM resuelto r
    ON CONFLICT (branch_id, product_id)
    DO UPDATE SET quantity = store.branch_stock.quantity + EXCLUDED.quantity
    RETURNING id, branch_id, product_id
)
INSERT INTO store.stock_movements (moved_at, movement_type, quantity, reason, branch_stock_id)
SELECT TIMESTAMP '2026-11-30 07:00',
       'REABASTECIMIENTO'::store.movement_type,
       r.unidades,
       U&'Llegada de mercanc\00EDa del proveedor',
       i.id
FROM inventario i
JOIN resuelto r ON r.branch_id = i.branch_id AND r.product_id = i.product_id;

-- DESPUES: ahora deben salir los 4 renglones
SELECT b.name AS sede, p.sku, bs.quantity AS unidades
FROM store.branch_stock bs
JOIN org.branches b ON b.id = bs.branch_id
JOIN store.products p ON p.id = bs.product_id
WHERE (b.name, p.sku) IN (
    ('Kinetika Cabecera',                 'SUP-WHEY-1K'),
    ('Kinetika El Poblado',               'BEB-PROT-330'),
    ('Kinetika El Poblado',               'ROP-CAMI-DRY'),
    (U&'Kinetika Ca\00F1averal',          'SUP-PRE-300')
)
ORDER BY b.name, p.sku;

-- Kardex: las 4 entradas nuevas
SELECT sm.moved_at AS fecha, b.name AS sede, p.sku, sm.movement_type AS tipo, sm.quantity AS unidades
FROM store.stock_movements sm
JOIN store.branch_stock bs ON bs.id = sm.branch_stock_id
JOIN org.branches b ON b.id = bs.branch_id
JOIN store.products p ON p.id = bs.product_id
WHERE sm.movement_type = 'REABASTECIMIENTO'
ORDER BY sm.id;

-- ---------------------------------------------------------------------
-- 1.2 El socio del pedido KS-1058 llamo a cancelarlo
--     Pasa de PENDIENTE a CANCELADO. No lleva fecha de entrega (RT-04).
-- ---------------------------------------------------------------------

-- ANTES
SELECT order_number, status, delivered_at
FROM store.orders
WHERE order_number = 'KS-1058';

UPDATE store.orders
SET status = 'CANCELADO'
WHERE order_number = 'KS-1058';

-- DESPUES
SELECT order_number, status, delivered_at
FROM store.orders
WHERE order_number = 'KS-1058';

-- ---------------------------------------------------------------------
-- 1.3 Errores provocados (comentados, con el mensaje real de PostgreSQL)
-- ---------------------------------------------------------------------

-- Error 1 · CHECK "si y solo si" (RT-04): un pedido ENTREGADO sin fecha de entrega
-- UPDATE store.orders SET status = 'ENTREGADO' WHERE order_number = 'KS-1057';
-- ERROR:  el nuevo registro para la relación «orders» viola la restricción «check» «orders_check»
-- DETALLE:  La fila que falla contiene (57, KS-1057, 2026-11-28 09:05:00, ENTREGADO, null, TARJETA, TRX-771399, web, null, null, 79, 2).

-- Error 2 · UNIQUE (RT-02): segundo renglon de inventario para la misma sede y producto
-- INSERT INTO store.branch_stock (quantity, branch_id, product_id)
-- SELECT 1, branch_id, product_id FROM store.branch_stock ORDER BY id LIMIT 1;
-- ERROR:  llave duplicada viola restricción de unicidad «branch_stock_branch_id_product_id_key»
-- DETALLE:  Ya existe la llave (branch_id, product_id)=(1, 1).

-- ---------------------------------------------------------------------
-- 1.4 Conteo final por tabla
--     Esperado: 16 / 57 / 60 / 105 / 57
-- ---------------------------------------------------------------------
SELECT 'store.products' AS tabla, COUNT(*) AS filas FROM store.products
UNION ALL SELECT 'store.branch_stock',    COUNT(*) FROM store.branch_stock
UNION ALL SELECT 'store.orders',          COUNT(*) FROM store.orders
UNION ALL SELECT 'store.order_items',     COUNT(*) FROM store.order_items
UNION ALL SELECT 'store.stock_movements', COUNT(*) FROM store.stock_movements;

-- Pedidos por estado. Esperado: 5 PENDIENTE, 51 ENTREGADO, 4 CANCELADO
SELECT status AS estado, COUNT(*) AS pedidos
FROM store.orders
GROUP BY status
ORDER BY status;


/*
 * 2. DQL (Parte 3: consultas 1 a 5 y bonificacion)
 */
-- Reglas: alias en espanol, dinero y porcentajes con ROUND(..., 2).
-- Noviembre de 2026 = >= '2026-11-01' AND < '2026-12-01'.
-- "Vendido" = pedido ENTREGADO con fecha de entrega en ese mes (RT-11).

-- ---------------------------------------------------------------------
-- Consulta 1. ¿Cuanto vendio cada sede en noviembre?
-- Negocio: la gerencia compara sedes, incluida la que aun no vende
--          (Provenza), de mayor a menor total.
-- Tecnica: LEFT JOIN desde sedes + condiciones en el ON (para no perder
--          las sedes sin ventas) y COALESCE para mostrar 0.
-- ---------------------------------------------------------------------
SELECT b.name                                                   AS sede,
       COUNT(DISTINCT o.id)                                     AS pedidos_entregados,
       COALESCE(SUM(oi.quantity), 0)                            AS unidades_vendidas,
       ROUND(COALESCE(SUM(oi.quantity * oi.unit_price), 0), 2)  AS total_vendido
FROM org.branches b
LEFT JOIN store.orders o
       ON o.branch_id = b.id
      AND o.status = 'ENTREGADO'
      AND o.delivered_at >= '2026-11-01'
      AND o.delivered_at <  '2026-12-01'
LEFT JOIN store.order_items oi ON oi.order_id = o.id
GROUP BY b.id, b.name
ORDER BY total_vendido DESC, b.name;

-- ---------------------------------------------------------------------
-- Consulta 2. ¿Que productos lideran cada categoria?
-- Negocio: puesto de cada producto vendido en noviembre dentro de su
--          categoria (por unidades; empates comparten puesto y el
--          siguiente no se salta) y su % del total de la categoria.
-- Tecnica: CTE con las ventas por producto + funciones de ventana
--          DENSE_RANK() y SUM() OVER (PARTITION BY categoria).
-- ---------------------------------------------------------------------
WITH ventas AS (
    SELECT p.category,
           p.sku,
           p.name,
           SUM(oi.quantity)                 AS unidades,
           SUM(oi.quantity * oi.unit_price) AS total
    FROM store.order_items oi
    JOIN store.orders o
      ON o.id = oi.order_id
     AND o.status = 'ENTREGADO'
     AND o.delivered_at >= '2026-11-01'
     AND o.delivered_at <  '2026-12-01'
    JOIN store.products p ON p.id = oi.product_id
    GROUP BY p.category, p.sku, p.name
)
SELECT v.category                                                               AS categoria,
       DENSE_RANK() OVER (PARTITION BY v.category ORDER BY v.unidades DESC)     AS puesto,
       v.sku                                                                    AS sku,
       v.name                                                                   AS producto,
       v.unidades                                                               AS unidades,
       ROUND(v.total, 2)                                                        AS total_vendido,
       ROUND(100.0 * v.total / SUM(v.total) OVER (PARTITION BY v.category), 2)  AS participacion_pct
FROM ventas v
ORDER BY v.category, puesto, v.sku;

-- ---------------------------------------------------------------------
-- Consulta 3. ¿Que se nos va a acabar?
-- Negocio: renglones de inventario de productos activos con menos de 3
--          unidades disponibles (incluidos negativos), para pedir al
--          proveedor. Disponible = actual - comprometido en PENDIENTE
--          de esa sede (de cualquier fecha).
-- Tecnica: subconsulta agregada (tabla derivada) con LEFT JOIN y COALESCE
--          para los renglones sin pedidos pendientes.
-- ---------------------------------------------------------------------
SELECT b.name                                    AS sede,
       p.sku                                     AS sku,
       p.name                                    AS producto,
       bs.quantity                               AS stock_actual,
       COALESCE(c.comprometido, 0)               AS comprometido,
       bs.quantity - COALESCE(c.comprometido, 0) AS disponible
FROM store.branch_stock bs
JOIN org.branches b   ON b.id = bs.branch_id
JOIN store.products p ON p.id = bs.product_id AND p.is_active
LEFT JOIN (
    SELECT o.branch_id, oi.product_id, SUM(oi.quantity) AS comprometido
    FROM store.order_items oi
    JOIN store.orders o ON o.id = oi.order_id
    WHERE o.status = 'PENDIENTE'
    GROUP BY o.branch_id, oi.product_id
) c ON c.branch_id = bs.branch_id AND c.product_id = bs.product_id
WHERE bs.quantity - COALESCE(c.comprometido, 0) < 3
ORDER BY disponible, b.name, p.sku;

-- ---------------------------------------------------------------------
-- Consulta 4. ¿Desde donde compran los socios?
-- Negocio: pedidos HECHOS en noviembre (fecha del pedido), no
--          cancelados, por sistema y version de la app: cuantos, cuantos
--          con cupon y su valor. Web (sin version) sale en su grupo.
-- Tecnica: CTE que totaliza cada pedido ANTES de agrupar (para no
--          contar un pedido varias veces por sus renglones) + GROUP BY.
-- ---------------------------------------------------------------------
WITH valor_pedido AS (
    SELECT order_id, SUM(quantity * unit_price) AS valor
    FROM store.order_items
    GROUP BY order_id
)
SELECT o.app_os                             AS sistema,
       o.app_version                        AS version_app,
       COUNT(*)                             AS pedidos,
       COUNT(o.coupon_code)                 AS con_cupon,
       ROUND(COALESCE(SUM(v.valor), 0), 2)  AS valor_pedidos
FROM store.orders o
LEFT JOIN valor_pedido v ON v.order_id = o.id
WHERE o.ordered_at >= '2026-11-01'
  AND o.ordered_at <  '2026-12-01'
  AND o.status <> 'CANCELADO'
GROUP BY o.app_os, o.app_version
ORDER BY o.app_os, o.app_version;

-- ---------------------------------------------------------------------
-- Consulta 5. ¿Que productos nadie pidio en noviembre?
-- Negocio: productos ACTIVOS que no aparecen en ningun pedido no
--          cancelado hecho en noviembre, con sus unidades en todas las
--          sedes.
-- Tecnica: NOT EXISTS (anti-join) y subconsulta correlacionada escalar
--          para sumar el inventario de todas las sedes.
-- ---------------------------------------------------------------------
SELECT p.sku       AS sku,
       p.name      AS producto,
       p.category  AS categoria,
       COALESCE((SELECT SUM(bs.quantity)
                 FROM store.branch_stock bs
                 WHERE bs.product_id = p.id), 0) AS unidades_inventario
FROM store.products p
WHERE p.is_active
  AND NOT EXISTS (
        SELECT 1
        FROM store.order_items oi
        JOIN store.orders o ON o.id = oi.order_id
        WHERE oi.product_id = p.id
          AND o.status <> 'CANCELADO'
          AND o.ordered_at >= '2026-11-01'
          AND o.ordered_at <  '2026-12-01'
  )
ORDER BY p.sku;

-- ---------------------------------------------------------------------
-- Consulta 6 (BONIFICACION). ¿Los que entrenan compran suplementos?
-- Negocio: por cada socio con rutina que haya comprado suplementos en
--          pedidos ENTREGADO (de cualquier fecha): objetivo de su rutina
--          mas reciente, ultimo suplemento recibido (entrega mas
--          reciente; si hubo varios en esa entrega, el de mayor valor
--          del renglon y, si empatan, el de menor SKU), fecha de esa
--          entrega y gasto total en suplementos.
-- Tecnica: 3 CTE + ROW_NUMBER() OVER (PARTITION BY socio) para escoger
--          "el ultimo" y SUM() OVER para el total.
-- ---------------------------------------------------------------------
WITH compras AS (
    SELECT o.member_id,
           o.delivered_at,
           p.sku,
           p.name,
           oi.quantity * oi.unit_price AS valor
    FROM store.orders o
    JOIN store.order_items oi ON oi.order_id = o.id
    JOIN store.products p     ON p.id = oi.product_id
    WHERE o.status = 'ENTREGADO'
      AND p.category = 'SUPLEMENTO'
),
ultima AS (
    SELECT c.member_id,
           c.delivered_at,
           c.name,
           ROW_NUMBER() OVER (PARTITION BY c.member_id
                              ORDER BY c.delivered_at DESC, c.valor DESC, c.sku) AS rn,
           SUM(c.valor) OVER (PARTITION BY c.member_id)                          AS total
    FROM compras c
),
rutina AS (
    SELECT r.member_id,
           r.goal,
           ROW_NUMBER() OVER (PARTITION BY r.member_id
                              ORDER BY r.assigned_on DESC, r.id DESC) AS rn
    FROM training.routines r
)
SELECT m.document_number                   AS documento,
       m.first_name || ' ' || m.last_name  AS socio,
       ru.goal                             AS objetivo,
       u.name                              AS ultimo_suplemento,
       u.delivered_at::DATE                AS fecha_ultima_compra,
       ROUND(u.total, 2)                   AS total_suplementos
FROM ultima u
JOIN rutina ru ON ru.member_id = u.member_id AND ru.rn = 1
JOIN commerce.members m ON m.id = u.member_id
WHERE u.rn = 1
ORDER BY u.total DESC, m.document_number;


/*
 * 3. PL/pgSQL (Parte 4: funcion, procedimiento y trigger)
 */

-- ---------------------------------------------------------------------
-- 3.1 Funcion · store.fn_stock_disponible
--     Declarada STABLE: no modifica datos y dentro de una misma
--     sentencia devuelve siempre el mismo resultado para los mismos
--     argumentos, pero depende del estado actual de las tablas.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION store.fn_stock_disponible(
    p_branch_id  BIGINT,
    p_product_id BIGINT
)
RETURNS INT
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
    v_stock        INT;
    v_comprometido INT;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM org.branches WHERE id = p_branch_id)
       OR NOT EXISTS (SELECT 1 FROM store.products WHERE id = p_product_id) THEN
        RETURN NULL;
    END IF;

    SELECT COALESCE(bs.quantity, 0)
      INTO v_stock
      FROM store.branch_stock bs
     WHERE bs.branch_id = p_branch_id
       AND bs.product_id = p_product_id;

    v_stock := COALESCE(v_stock, 0);

    SELECT COALESCE(SUM(oi.quantity), 0)
      INTO v_comprometido
      FROM store.order_items oi
      JOIN store.orders o ON o.id = oi.order_id
     WHERE o.branch_id = p_branch_id
       AND oi.product_id = p_product_id
       AND o.status = 'PENDIENTE';

    RETURN v_stock - v_comprometido;
END;
$$;

-- Pruebas de store.fn_stock_disponible
SELECT 'SUP-WHEY-1K en Cabecera' AS caso,
       store.fn_stock_disponible(
           (SELECT id FROM org.branches WHERE name = 'Kinetika Cabecera'),
           (SELECT id FROM store.products WHERE sku = 'SUP-WHEY-1K')
       ) AS disponible
UNION ALL
SELECT 'SUP-PRE-300 en Chapinero',
       store.fn_stock_disponible(
           (SELECT id FROM org.branches WHERE name = 'Kinetika Chapinero'),
           (SELECT id FROM store.products WHERE sku = 'SUP-PRE-300')
       )
UNION ALL
SELECT 'ACC-SHAKER en Chapinero',
       store.fn_stock_disponible(
           (SELECT id FROM org.branches WHERE name = 'Kinetika Chapinero'),
           (SELECT id FROM store.products WHERE sku = 'ACC-SHAKER')
       )
UNION ALL
SELECT 'SUP-WHEY-1K en Provenza',
       store.fn_stock_disponible(
           (SELECT id FROM org.branches WHERE name = 'Kinetika Provenza'),
           (SELECT id FROM store.products WHERE sku = 'SUP-WHEY-1K')
       )
UNION ALL
SELECT 'Sede inexistente (9999)',
       store.fn_stock_disponible(
           9999,
           (SELECT id FROM store.products WHERE sku = 'SUP-WHEY-1K')
       );
-- Resultado obtenido:
-- SUP-WHEY-1K en Cabecera   | 17    (18 en stock tras reabastecimiento - 1 en KS-1055)
-- SUP-PRE-300 en Chapinero  | -1    (2 en stock - 3 en KS-1056)
-- ACC-SHAKER en Chapinero   | 12    (12 en stock - 0 comprometidos)
-- SUP-WHEY-1K en Provenza   | 0     (sede sin renglon en branch_stock)
-- Sede inexistente (9999)   | NULL

-- ---------------------------------------------------------------------
-- 3.2 Procedimiento · store.sp_entregar_pedido
--     Entrega atomica (todo o nada): valida las 5 condiciones antes de
--     modificar datos y aplica UPDATE / INSERT ... SELECT por conjuntos.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE store.sp_entregar_pedido(
    p_order_number VARCHAR,
    p_delivered_at TIMESTAMP
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_order_id   BIGINT;
    v_status     store.order_status;
    v_ordered_at TIMESTAMP;
    v_branch_id  BIGINT;
    v_item_count INT;
    v_short_sku  VARCHAR(30);
    v_short_qty  INT;
    v_short_req  INT;
BEGIN
    -- 1. El pedido debe existir
    SELECT o.id, o.status, o.ordered_at, o.branch_id
      INTO v_order_id, v_status, v_ordered_at, v_branch_id
      FROM store.orders o
     WHERE o.order_number = p_order_number
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'El pedido % no existe.', p_order_number;
    END IF;

    -- 2. El pedido debe estar PENDIENTE
    IF v_status <> 'PENDIENTE' THEN
        RAISE EXCEPTION 'El pedido % no está PENDIENTE (estado actual: %).', p_order_number, v_status;
    END IF;

    -- 3. La fecha de entrega no puede ser nula ni anterior al pedido
    IF p_delivered_at IS NULL OR p_delivered_at < v_ordered_at THEN
        RAISE EXCEPTION 'La fecha de entrega (%) del pedido % no puede ser nula ni anterior a la fecha del pedido (%).',
            p_delivered_at, p_order_number, v_ordered_at;
    END IF;

    -- 4. El pedido debe tener al menos un producto
    SELECT COUNT(*)
      INTO v_item_count
      FROM store.order_items oi
     WHERE oi.order_id = v_order_id;

    IF v_item_count = 0 THEN
        RAISE EXCEPTION 'El pedido % no tiene productos registrados.', p_order_number;
    END IF;

    -- 5. Cada producto debe tener stock fisico suficiente en la sede del pedido
    SELECT p.sku, COALESCE(bs.quantity, 0), oi.quantity
      INTO v_short_sku, v_short_qty, v_short_req
      FROM store.order_items oi
      JOIN store.products p ON p.id = oi.product_id
      LEFT JOIN store.branch_stock bs
             ON bs.branch_id = v_branch_id
            AND bs.product_id = oi.product_id
     WHERE oi.order_id = v_order_id
       AND COALESCE(bs.quantity, 0) < oi.quantity
     ORDER BY p.sku
     LIMIT 1;

    IF FOUND THEN
        RAISE EXCEPTION 'Stock insuficiente en la sede para el SKU % (disponible en sede: %, requerido: %).',
            v_short_sku, v_short_qty, v_short_req;
    END IF;

    -- Descuento conjunto del inventario
    UPDATE store.branch_stock bs
       SET quantity = bs.quantity - oi.quantity
      FROM store.order_items oi
     WHERE oi.order_id = v_order_id
       AND bs.branch_id = v_branch_id
       AND bs.product_id = oi.product_id;

    -- Registro conjunto en el kardex (una VENTA por producto)
    INSERT INTO store.stock_movements (
        moved_at, movement_type, quantity, reason, branch_stock_id, order_id
    )
    SELECT p_delivered_at,
           'VENTA'::store.movement_type,
           oi.quantity,
           'Entrega de pedido ' || p_order_number,
           bs.id,
           v_order_id
      FROM store.order_items oi
      JOIN store.branch_stock bs
        ON bs.branch_id = v_branch_id
       AND bs.product_id = oi.product_id
     WHERE oi.order_id = v_order_id
     ORDER BY oi.id;

    -- Cierre del pedido como ENTREGADO
    UPDATE store.orders
       SET status = 'ENTREGADO',
           delivered_at = p_delivered_at
     WHERE id = v_order_id;
END;
$$;

-- Prueba exitosa: KS-1055 (ANTES)
SELECT o.order_number, o.status, o.delivered_at, p.sku, bs.quantity AS stock_antes
  FROM store.orders o
  JOIN store.order_items oi ON oi.order_id = o.id
  JOIN store.products p ON p.id = oi.product_id
  JOIN store.branch_stock bs ON bs.branch_id = o.branch_id AND bs.product_id = p.id
 WHERE o.order_number = 'KS-1055'
 ORDER BY p.sku;

CALL store.sp_entregar_pedido('KS-1055', TIMESTAMP '2026-11-30 10:00');

-- Prueba exitosa: KS-1055 (DESPUES: SUP-WHEY-1K pasa de 18 a 17 y ACC-SHAKER de 15 a 14)
SELECT o.order_number, o.status, o.delivered_at, p.sku, bs.quantity AS stock_despues
  FROM store.orders o
  JOIN store.order_items oi ON oi.order_id = o.id
  JOIN store.products p ON p.id = oi.product_id
  JOIN store.branch_stock bs ON bs.branch_id = o.branch_id AND bs.product_id = p.id
 WHERE o.order_number = 'KS-1055'
 ORDER BY p.sku;

SELECT sm.moved_at, sm.movement_type, sm.quantity, sm.reason, o.order_number
  FROM store.stock_movements sm
  JOIN store.orders o ON o.id = sm.order_id
 WHERE o.order_number = 'KS-1055'
 ORDER BY sm.id;

-- Pruebas de error (comentadas, con el mensaje de PostgreSQL)
-- CALL store.sp_entregar_pedido('KS-9999', TIMESTAMP '2026-11-30 10:00');
-- ERROR:  El pedido KS-9999 no existe.

-- CALL store.sp_entregar_pedido('KS-1001', TIMESTAMP '2026-11-30 10:00');
-- ERROR:  El pedido KS-1001 no está PENDIENTE (estado actual: ENTREGADO).

-- CALL store.sp_entregar_pedido('KS-1059', TIMESTAMP '2026-11-01 12:00');
-- ERROR:  La fecha de entrega (2026-11-01 12:00:00) del pedido KS-1059 no puede ser nula ni anterior a la fecha del pedido (2026-11-29 10:00:00).

-- CALL store.sp_entregar_pedido('KS-1056', TIMESTAMP '2026-11-30 10:00');
-- ERROR:  Stock insuficiente en la sede para el SKU SUP-PRE-300 (disponible en sede: 2, requerido: 3).

-- Verificacion todo-o-nada de KS-1056: SUP-CREA-300 sigue en 5 y SUP-PRE-300 sigue en 2
SELECT o.order_number, o.status, p.sku, oi.quantity AS pedido, bs.quantity AS stock_actual
  FROM store.orders o
  JOIN store.order_items oi ON oi.order_id = o.id
  JOIN store.products p ON p.id = oi.product_id
  JOIN store.branch_stock bs ON bs.branch_id = o.branch_id AND bs.product_id = p.id
 WHERE o.order_number = 'KS-1056'
 ORDER BY p.sku;

-- ---------------------------------------------------------------------
-- 3.3 Trigger · trg_order_items_before_insert
--     Valida estado del pedido, vigencia del producto y disponibilidad
--     real usando store.fn_stock_disponible; completa unit_price con
--     el precio de catalogo si llega NULL.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION store.fn_order_items_before_insert()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_order_number  VARCHAR(20);
    v_order_status  store.order_status;
    v_branch_id     BIGINT;
    v_sku           VARCHAR(30);
    v_catalog_price NUMERIC(12,2);
    v_is_active     BOOLEAN;
    v_disponible    INT;
BEGIN
    SELECT o.order_number, o.status, o.branch_id
      INTO v_order_number, v_order_status, v_branch_id
      FROM store.orders o
     WHERE o.id = NEW.order_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'El pedido con id % no existe.', NEW.order_id;
    END IF;

    IF v_order_status <> 'PENDIENTE' THEN
        RAISE EXCEPTION 'No se pueden agregar productos al pedido % porque su estado es %.',
            v_order_number, v_order_status;
    END IF;

    SELECT p.sku, p.price, p.is_active
      INTO v_sku, v_catalog_price, v_is_active
      FROM store.products p
     WHERE p.id = NEW.product_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'El producto con id % no existe.', NEW.product_id;
    END IF;

    IF NOT v_is_active THEN
        RAISE EXCEPTION 'El producto % está descontinuado y no se puede vender.', v_sku;
    END IF;

    IF NEW.unit_price IS NULL THEN
        NEW.unit_price := v_catalog_price;
    END IF;

    v_disponible := store.fn_stock_disponible(v_branch_id, NEW.product_id);

    IF NEW.quantity > v_disponible THEN
        RAISE EXCEPTION 'Stock insuficiente para %: disponible %, pedido %.',
            v_sku, v_disponible, NEW.quantity;
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_order_items_before_insert ON store.order_items;

CREATE TRIGGER trg_order_items_before_insert
    BEFORE INSERT ON store.order_items
    FOR EACH ROW
    EXECUTE FUNCTION store.fn_order_items_before_insert();

-- Prueba exitosa: pedido de mostrador KS-CAJA-0001 en Kinetika Cabecera
INSERT INTO store.orders (
    order_number, ordered_at, status, delivered_at,
    payment_method, payment_reference, app_os, app_version, coupon_code,
    member_id, branch_id
)
VALUES (
    'KS-CAJA-0001', TIMESTAMP '2026-11-30 09:00', 'PENDIENTE', NULL,
    'EFECTIVO', NULL, NULL, NULL, NULL,
    (SELECT id FROM commerce.members WHERE document_number = '72928699'),
    (SELECT id FROM org.branches WHERE name = 'Kinetika Cabecera')
);

-- SUP-CREA-300 sin precio (toma 119900.00 de catalogo) y BEB-ISO-600 a 6900.00
INSERT INTO store.order_items (quantity, unit_price, order_id, product_id)
VALUES
    (
        1,
        NULL,
        (SELECT id FROM store.orders WHERE order_number = 'KS-CAJA-0001'),
        (SELECT id FROM store.products WHERE sku = 'SUP-CREA-300')
    ),
    (
        2,
        6900,
        (SELECT id FROM store.orders WHERE order_number = 'KS-CAJA-0001'),
        (SELECT id FROM store.products WHERE sku = 'BEB-ISO-600')
    );

SELECT o.order_number, p.sku, oi.quantity, oi.unit_price AS precio_cobrado, p.price AS precio_catalogo
  FROM store.order_items oi
  JOIN store.orders o ON o.id = oi.order_id
  JOIN store.products p ON p.id = oi.product_id
 WHERE o.order_number = 'KS-CAJA-0001'
 ORDER BY p.sku;
-- Resultado obtenido:
-- KS-CAJA-0001 | BEB-ISO-600  | 2 |   6900.00 |   6900.00
-- KS-CAJA-0001 | SUP-CREA-300 | 1 | 119900.00 | 119900.00

-- Rechazo 1: producto en pedido ya ENTREGADO (KS-1001)
-- INSERT INTO store.order_items (quantity, unit_price, order_id, product_id)
-- VALUES (1, NULL, (SELECT id FROM store.orders WHERE order_number = 'KS-1001'),
--         (SELECT id FROM store.products WHERE sku = 'ACC-TOALLA'));
-- ERROR:  No se pueden agregar productos al pedido KS-1001 porque su estado es ENTREGADO.

-- Rechazo 2: producto descontinuado (ACC-CINTURON) en KS-1059
-- INSERT INTO store.order_items (quantity, unit_price, order_id, product_id)
-- VALUES (1, NULL, (SELECT id FROM store.orders WHERE order_number = 'KS-1059'),
--         (SELECT id FROM store.products WHERE sku = 'ACC-CINTURON'));
-- ERROR:  El producto ACC-CINTURON está descontinuado y no se puede vender.

-- Rechazo 3: 5 SUP-WHEY-2K en KS-1059 (en Cabecera hay 3 disponibles)
-- INSERT INTO store.order_items (quantity, unit_price, order_id, product_id)
-- VALUES (5, NULL, (SELECT id FROM store.orders WHERE order_number = 'KS-1059'),
--         (SELECT id FROM store.products WHERE sku = 'SUP-WHEY-2K'));
-- ERROR:  Stock insuficiente para SUP-WHEY-2K: disponible 3, pedido 5.