-- ============================================================================
--  LABORATORIO AUTONOMO SEMANA 1
--  Automatizacion dentro del motor: Procedimientos, Funciones y Triggers
--  TechStore - PostgreSQL - RIWI
--
--  Autor:   Juan David
--  Esquema: lab_juand
--
--  Contiene: 4 procedimientos, 6 funciones, 3 funciones trigger y 3 triggers.
--  Las secciones "PRUEBA" van comentadas: son los criterios de aceptacion del
--  enunciado, listos para descomentar y ejecutar uno por uno.
-- ============================================================================

SET search_path TO lab_juand;


-- ============================================================================
--  PARTE A - PROCEDIMIENTOS (15 pts)
-- ============================================================================

-- ---- A1 (8 pts) - ajustar_precios_categoria --------------------------------
-- Sube el precio de todos los productos de una categoria un X%.
-- Actualiza updated_at e informa cuantos productos afecto.

CREATE OR REPLACE PROCEDURE ajustar_precios_categoria(
    p_categoria_id INT,
    p_porcentaje   DECIMAL
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_afectados INT;
BEGIN
    UPDATE productos
       SET precio     = precio * (1 + p_porcentaje / 100),
           updated_at = CURRENT_TIMESTAMP
     WHERE categoria_id = p_categoria_id;

    GET DIAGNOSTICS v_afectados = ROW_COUNT;

    RAISE NOTICE 'Productos actualizados: %', v_afectados;
END;
$$;

-- PRUEBA A1:
-- SELECT id, nombre, precio FROM productos WHERE categoria_id = 1 LIMIT 1;
-- CALL ajustar_precios_categoria(1, 10);
-- SELECT id, nombre, precio FROM productos WHERE categoria_id = 1 LIMIT 1;


-- ---- A2 (7 pts) - registrar_cliente ----------------------------------------
-- Inserta un cliente y devuelve el id generado por parametro de salida INOUT.

CREATE OR REPLACE PROCEDURE registrar_cliente(
    p_nombre   VARCHAR,
    p_email    VARCHAR,
    p_telefono VARCHAR,
    INOUT p_nuevo_id INT
)
LANGUAGE plpgsql
AS $$
BEGIN
    INSERT INTO clientes (nombre, email, telefono)
    VALUES (p_nombre, p_email, p_telefono)
    RETURNING id INTO p_nuevo_id;
END;
$$;

-- PRUEBA A2:
-- CALL registrar_cliente('Laura Gomez', 'laura.gomez@correo.com', '3101234567', NULL);
-- SELECT * FROM clientes WHERE email = 'laura.gomez@correo.com';


-- ============================================================================
--  PARTE B - PROCEDIMIENTOS AVANZADOS (25 pts)
-- ============================================================================

-- ---- B1 (15 pts) - procesar_venta ------------------------------------------
-- Registra una venta completa de forma transaccional.
-- Valida TODO antes de escribir: si algo falla, no queda nada registrado.

CREATE OR REPLACE PROCEDURE procesar_venta(
    p_cliente_id   INT,
    p_producto_ids INT[],
    p_cantidades   INT[]
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_venta_id INT;
    v_total    DECIMAL(12,2) := 0;
    v_precio   DECIMAL(12,2);
    v_subtotal DECIMAL(12,2);
    v_stock    INT;
    v_activo   BOOLEAN;
    v_n        INT;
    i          INT;
BEGIN
    -- Validacion 1: el cliente existe
    IF NOT EXISTS (SELECT 1 FROM clientes WHERE id = p_cliente_id) THEN
        RAISE EXCEPTION 'El cliente % no existe', p_cliente_id;
    END IF;

    -- Validacion 2: los dos arrays miden lo mismo
    v_n := COALESCE(array_length(p_producto_ids, 1), 0);
    IF v_n IS DISTINCT FROM COALESCE(array_length(p_cantidades, 1), 0) THEN
        RAISE EXCEPTION 'Los arrays de productos y cantidades deben tener la misma longitud';
    END IF;
    IF v_n = 0 THEN
        RAISE EXCEPTION 'Debe enviar al menos un producto';
    END IF;

    -- Validaciones 3 y 4: cada producto existe, esta activo y tiene stock
    -- suficiente. Se revisa TODO antes de tocar la base de datos.
    FOR i IN 1..v_n LOOP
        SELECT precio, stock, activo
          INTO v_precio, v_stock, v_activo
          FROM productos
         WHERE id = p_producto_ids[i];

        IF NOT FOUND THEN
            RAISE EXCEPTION 'El producto % no existe', p_producto_ids[i];
        END IF;
        IF NOT v_activo THEN
            RAISE EXCEPTION 'El producto % esta inactivo', p_producto_ids[i];
        END IF;
        -- Validacion adicional (no exigida): cantidades positivas
        IF p_cantidades[i] <= 0 THEN
            RAISE EXCEPTION 'La cantidad del producto % debe ser mayor a 0', p_producto_ids[i];
        END IF;
        IF v_stock < p_cantidades[i] THEN
            RAISE EXCEPTION 'Stock insuficiente del producto %: hay %, se piden %',
                            p_producto_ids[i], v_stock, p_cantidades[i];
        END IF;
    END LOOP;

    -- Todo validado: cabecera de la venta
    INSERT INTO ventas (cliente_id, total, estado)
    VALUES (p_cliente_id, 0, 'COMPLETADA')
    RETURNING id INTO v_venta_id;

    -- Una linea de detalle por producto + descuento de stock
    FOR i IN 1..v_n LOOP
        SELECT precio INTO v_precio FROM productos WHERE id = p_producto_ids[i];
        v_subtotal := v_precio * p_cantidades[i];

        INSERT INTO detalle_ventas (venta_id, producto_id, cantidad, precio_unitario, subtotal)
        VALUES (v_venta_id, p_producto_ids[i], p_cantidades[i], v_precio, v_subtotal);

        UPDATE productos
           SET stock = stock - p_cantidades[i]
         WHERE id = p_producto_ids[i];

        v_total := v_total + v_subtotal;
    END LOOP;

    -- Total real de la venta
    UPDATE ventas SET total = v_total WHERE id = v_venta_id;

    RAISE NOTICE 'Venta % registrada. Total: %', v_venta_id, v_total;
    COMMIT;
END;
$$;

-- PRUEBA B1:
-- CALL procesar_venta(1, ARRAY[3, 5], ARRAY[2, 1]);   -- venta valida
-- CALL procesar_venta(1, ARRAY[3], ARRAY[999999]);    -- EXCEPTION: stock insuficiente
-- CALL procesar_venta(99999, ARRAY[3], ARRAY[1]);     -- EXCEPTION: cliente inexistente
-- SELECT * FROM ventas ORDER BY id DESC LIMIT 3;
-- SELECT * FROM detalle_ventas ORDER BY id DESC LIMIT 5;


-- ---- B2 (10 pts) - reabastecer_bajo_stock ----------------------------------
-- Sube al nivel objetivo los productos activos con stock <= stock_minimo.
-- Omite (con NOTICE) los que tengan stock_minimo mayor al nivel objetivo.

CREATE OR REPLACE PROCEDURE reabastecer_bajo_stock(p_nivel_objetivo INT)
LANGUAGE plpgsql
AS $$
DECLARE
    v_prod     RECORD;
    v_contador INT := 0;
BEGIN
    FOR v_prod IN
        SELECT id, nombre, stock, stock_minimo
          FROM productos
         WHERE activo = TRUE
           AND stock <= stock_minimo
    LOOP
        -- Si el objetivo no alcanza ni el minimo del producto, se omite
        IF p_nivel_objetivo < v_prod.stock_minimo THEN
            RAISE NOTICE 'Omitido "%": el objetivo (%) es menor que su stock minimo (%)',
                         v_prod.nombre, p_nivel_objetivo, v_prod.stock_minimo;
            CONTINUE;
        END IF;

        UPDATE productos
           SET stock = p_nivel_objetivo
         WHERE id = v_prod.id;

        v_contador := v_contador + 1;
    END LOOP;

    RAISE NOTICE 'Productos reabastecidos: %', v_contador;
END;
$$;

-- PRUEBA B2:
-- UPDATE productos SET stock = 2 WHERE id IN (1, 2, 3);
-- CALL reabastecer_bajo_stock(50);
-- SELECT id, nombre, stock, stock_minimo FROM productos WHERE id IN (1,2,3);


-- ============================================================================
--  PARTE C - FUNCIONES (25 pts)
-- ============================================================================

-- ---- C1 (9 pts) - calcular_margen ------------------------------------------
-- Porcentaje de margen. IMMUTABLE: solo hace cuentas, no lee tablas.

CREATE OR REPLACE FUNCTION calcular_margen(
    p_precio DECIMAL,
    p_costo  DECIMAL
)
RETURNS DECIMAL
LANGUAGE plpgsql
IMMUTABLE
AS $$
BEGIN
    -- Evita la division por cero
    IF p_precio IS NULL OR p_precio = 0 THEN
        RETURN 0;
    END IF;

    RETURN ROUND(((p_precio - p_costo) / p_precio) * 100, 2);
END;
$$;


-- ---- C1 (cont.) - valor_inventario_producto --------------------------------
-- precio * stock del producto, 0 si no existe. STABLE: lee la tabla productos.

CREATE OR REPLACE FUNCTION valor_inventario_producto(p_producto_id INT)
RETURNS DECIMAL
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
    v_valor DECIMAL(12,2);
BEGIN
    SELECT precio * stock
      INTO v_valor
      FROM productos
     WHERE id = p_producto_id;

    -- Si el producto no existe, v_valor queda NULL
    RETURN COALESCE(v_valor, 0);
END;
$$;

-- PRUEBA C1:
-- SELECT calcular_margen(100000, 60000);      -- 40.00
-- SELECT calcular_margen(0, 0);               -- 0, sin error de division
-- SELECT valor_inventario_producto(1);
-- SELECT valor_inventario_producto(99999);    -- 0


-- ---- C2 (10 pts) - reporte_inventario --------------------------------------
-- Funcion de tabla. Si p_categoria_id es NULL devuelve todos los productos.
-- Reutiliza las dos funciones de C1.

CREATE OR REPLACE FUNCTION reporte_inventario(p_categoria_id INT DEFAULT NULL)
RETURNS TABLE (
    producto     VARCHAR,
    categoria    VARCHAR,
    stock        INT,
    estado_stock TEXT,
    margen       DECIMAL,
    valor_bodega DECIMAL
)
LANGUAGE plpgsql
STABLE
AS $$
BEGIN
    -- Las columnas van calificadas (p., c.) porque los nombres de RETURNS TABLE
    -- son variables y chocarian con las columnas reales de la tabla.
    RETURN QUERY
    SELECT
        p.nombre,
        c.nombre,
        p.stock,
        CASE
            WHEN p.stock = 0               THEN 'SIN STOCK'
            WHEN p.stock <= p.stock_minimo THEN 'BAJO'
            ELSE 'OK'
        END::TEXT,
        calcular_margen(p.precio, p.costo),
        valor_inventario_producto(p.id)
    FROM productos p
    LEFT JOIN categorias c ON c.id = p.categoria_id
    WHERE (p_categoria_id IS NULL OR p.categoria_id = p_categoria_id)
    ORDER BY valor_inventario_producto(p.id) DESC;
END;
$$;

-- PRUEBA C2:
-- SELECT * FROM reporte_inventario();
-- SELECT * FROM reporte_inventario(2);
-- SELECT * FROM reporte_inventario() WHERE estado_stock <> 'OK';


-- ---- C3 (6 pts) - top_clientes ---------------------------------------------
-- Ranking de clientes por gasto, solo ventas COMPLETADA.

CREATE OR REPLACE FUNCTION top_clientes(p_limite INT DEFAULT 5)
RETURNS TABLE (
    cliente       VARCHAR,
    num_compras   BIGINT,   -- COUNT() devuelve siempre BIGINT
    total_gastado DECIMAL
)
LANGUAGE plpgsql
STABLE
AS $$
BEGIN
    RETURN QUERY
    SELECT
        c.nombre,
        COUNT(v.id),
        SUM(v.total)
    FROM clientes c
    JOIN ventas v ON v.cliente_id = c.id
    WHERE v.estado = 'COMPLETADA'
    GROUP BY c.id, c.nombre
    ORDER BY SUM(v.total) DESC
    LIMIT p_limite;
END;
$$;

-- PRUEBA C3:
-- SELECT * FROM top_clientes();     -- top 5
-- SELECT * FROM top_clientes(10);   -- top 10


-- ============================================================================
--  PARTE D - TRIGGERS (20 pts)
-- ============================================================================

-- ---- D1 (7 pts) - fn_validar_producto + trg_validar_producto ---------------
-- BEFORE: valida y normaliza antes de que la fila se guarde.

CREATE OR REPLACE FUNCTION fn_validar_producto()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    -- Validaciones
    IF NEW.precio IS NULL OR NEW.precio <= 0 THEN
        RAISE EXCEPTION 'El precio debe ser mayor a 0 (recibido: %)', NEW.precio;
    END IF;

    IF NEW.costo IS NULL OR NEW.costo <= 0 THEN
        RAISE EXCEPTION 'El costo debe ser mayor a 0 (recibido: %)', NEW.costo;
    END IF;

    IF NEW.stock IS NULL OR NEW.stock < 0 THEN
        RAISE EXCEPTION 'El stock no puede ser negativo (recibido: %)', NEW.stock;
    END IF;

    IF NEW.nombre IS NULL OR LENGTH(TRIM(NEW.nombre)) < 3 THEN
        RAISE EXCEPTION 'El nombre debe tener al menos 3 caracteres';
    END IF;

    -- Normalizacion
    NEW.nombre     := INITCAP(TRIM(NEW.nombre));
    NEW.updated_at := CURRENT_TIMESTAMP;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_validar_producto ON productos;
CREATE TRIGGER trg_validar_producto
BEFORE INSERT OR UPDATE ON productos
FOR EACH ROW
EXECUTE FUNCTION fn_validar_producto();

-- PRUEBA D1:
-- INSERT INTO productos (nombre, precio, costo, stock, categoria_id)
-- VALUES ('Producto Test', -100, 50, 10, 1);                -- EXCEPTION: precio
-- INSERT INTO productos (nombre, precio, costo, stock, categoria_id)
-- VALUES ('ab', 100000, 60000, 10, 1);                      -- EXCEPTION: nombre corto
-- INSERT INTO productos (nombre, precio, costo, stock, categoria_id)
-- VALUES ('   mouse gamer test   ', 100000, 60000, 10, 1);  -- pasa y normaliza
-- SELECT nombre, updated_at FROM productos WHERE nombre ILIKE '%gamer test%';


-- ---- D2 (7 pts) - fn_auditar_producto + trg_auditar_producto ---------------
-- AFTER: registra cada cambio en auditoria como JSONB, segun TG_OP.

CREATE OR REPLACE FUNCTION fn_auditar_producto()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        INSERT INTO auditoria (tabla, operacion, datos_anteriores, datos_nuevos)
        VALUES ('productos', TG_OP, NULL, to_jsonb(NEW));
        RETURN NEW;

    ELSIF TG_OP = 'UPDATE' THEN
        INSERT INTO auditoria (tabla, operacion, datos_anteriores, datos_nuevos)
        VALUES ('productos', TG_OP, to_jsonb(OLD), to_jsonb(NEW));
        RETURN NEW;

    ELSE  -- DELETE: la variable NEW no existe, se retorna OLD
        INSERT INTO auditoria (tabla, operacion, datos_anteriores, datos_nuevos)
        VALUES ('productos', TG_OP, to_jsonb(OLD), NULL);
        RETURN OLD;
    END IF;
END;
$$;

DROP TRIGGER IF EXISTS trg_auditar_producto ON productos;
CREATE TRIGGER trg_auditar_producto
AFTER INSERT OR UPDATE OR DELETE ON productos
FOR EACH ROW
EXECUTE FUNCTION fn_auditar_producto();

-- PRUEBA D2:
-- UPDATE productos SET precio = precio + 1000 WHERE id = 5;
-- SELECT operacion, datos_anteriores, datos_nuevos
--   FROM auditoria WHERE tabla = 'productos' ORDER BY id DESC LIMIT 3;


-- ---- D3 (6 pts) - fn_alerta_stock + trg_alerta_stock -----------------------
-- AFTER UPDATE con clausula WHEN: solo se dispara si el stock cambio.

CREATE OR REPLACE FUNCTION fn_alerta_stock()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    -- El orden importa: stock 0 tambien es <= stock_minimo, por eso se
    -- pregunta primero por SIN_STOCK.
    IF NEW.stock = 0 THEN
        INSERT INTO alertas (producto_id, tipo, mensaje)
        VALUES (
            NEW.id,
            'SIN_STOCK',
            FORMAT('El producto "%s" se quedo sin stock (stock actual: %s)',
                   NEW.nombre, NEW.stock)
        );

    ELSIF NEW.stock <= NEW.stock_minimo THEN
        INSERT INTO alertas (producto_id, tipo, mensaje)
        VALUES (
            NEW.id,
            'STOCK_BAJO',
            FORMAT('El producto "%s" esta bajo minimos (stock actual: %s, minimo: %s)',
                   NEW.nombre, NEW.stock, NEW.stock_minimo)
        );
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_alerta_stock ON productos;
CREATE TRIGGER trg_alerta_stock
AFTER UPDATE ON productos
FOR EACH ROW
WHEN (OLD.stock IS DISTINCT FROM NEW.stock)
EXECUTE FUNCTION fn_alerta_stock();

-- PRUEBA D3:
-- UPDATE productos SET stock = 3 WHERE id = 9;   -- STOCK_BAJO
-- UPDATE productos SET stock = 0 WHERE id = 9;   -- SIN_STOCK
-- SELECT * FROM alertas WHERE producto_id = 9 ORDER BY id DESC;
-- -- Integracion: procesar_venta descuenta stock y las alertas se generan solas
-- UPDATE productos SET stock = 20 WHERE id = 9;
-- CALL procesar_venta(1, ARRAY[9], ARRAY[18]);
-- SELECT * FROM alertas ORDER BY id DESC LIMIT 5;


-- ============================================================================
--  PARTE E - RETO INTEGRADOR (15 pts)
-- ============================================================================

-- ---- E - resumen_ventas_dia ------------------------------------------------
-- Resumen de un dia: total, numero de ventas y ticket promedio.

CREATE OR REPLACE FUNCTION resumen_ventas_dia(p_fecha DATE)
RETURNS TABLE (
    total_dia       DECIMAL,
    num_ventas      BIGINT,
    ticket_promedio DECIMAL
)
LANGUAGE plpgsql
STABLE
AS $$
BEGIN
    RETURN QUERY
    SELECT
        COALESCE(SUM(v.total), 0),
        COUNT(v.id),
        COALESCE(ROUND(AVG(v.total), 2), 0)
    FROM ventas v
    WHERE v.fecha::DATE = p_fecha      -- fecha es TIMESTAMP, se recorta a dia
      AND v.estado = 'COMPLETADA';
END;
$$;


-- ---- E (cont.) - cerrar_dia_ventas -----------------------------------------
-- Procedimiento que CONSUME la funcion de tabla anterior y persiste el
-- resultado en auditoria como JSONB.

CREATE OR REPLACE PROCEDURE cerrar_dia_ventas()
LANGUAGE plpgsql
AS $$
DECLARE
    v_resumen RECORD;
BEGIN
    SELECT * INTO v_resumen FROM resumen_ventas_dia(CURRENT_DATE);

    -- Sin ventas: aviso, no error, y no se inserta nada
    IF v_resumen.num_ventas = 0 THEN
        RAISE NOTICE 'No hubo ventas completadas hoy (%). No se registra cierre.', CURRENT_DATE;
        RETURN;
    END IF;

    INSERT INTO auditoria (tabla, operacion, datos_anteriores, datos_nuevos)
    VALUES (
        'ventas',
        'CIERRE_DIA',
        NULL,
        jsonb_build_object(
            'fecha',           CURRENT_DATE,
            'total_dia',       v_resumen.total_dia,
            'num_ventas',      v_resumen.num_ventas,
            'ticket_promedio', v_resumen.ticket_promedio
        )
    );

    RAISE NOTICE 'Cierre del dia %: % ventas, total %, ticket promedio %',
                 CURRENT_DATE, v_resumen.num_ventas, v_resumen.total_dia,
                 v_resumen.ticket_promedio;
END;
$$;

-- PRUEBA E:
-- CALL procesar_venta(1, ARRAY[3, 5], ARRAY[1, 1]);
-- SELECT * FROM resumen_ventas_dia(CURRENT_DATE);
-- CALL cerrar_dia_ventas();
-- SELECT * FROM auditoria WHERE operacion = 'CIERRE_DIA' ORDER BY id DESC LIMIT 1;
-- SELECT * FROM resumen_ventas_dia('2020-01-01');   -- dia sin ventas: ceros


-- ============================================================================
--  RESULTADO DE LA AUTOEVALUACION  (99-autoevaluacion.sql)
-- ============================================================================
--
--  parte | objeto                     | tipo       | resultado
--  ------+----------------------------+------------+-----------
--  A1    | ajustar_precios_categoria  | procedure  | OK
--  A2    | registrar_cliente          | procedure  | OK
--  B1    | procesar_venta             | procedure  | OK
--  B2    | reabastecer_bajo_stock     | procedure  | OK
--  C1    | calcular_margen            | function   | OK
--  C1    | valor_inventario_producto  | function   | OK
--  C2    | reporte_inventario         | function   | OK
--  C3    | top_clientes               | function   | OK
--  D1    | fn_validar_producto        | trigger fn | OK
--  D2    | fn_auditar_producto        | trigger fn | OK
--  D3    | fn_alerta_stock            | trigger fn | OK
--  E     | resumen_ventas_dia         | function   | OK
--  E     | cerrar_dia_ventas          | procedure  | OK
--
--  parte | trigger                    | resultado
--  ------+----------------------------+-----------
--  D1    | trg_validar_producto       | OK
--  D2    | trg_auditar_producto       | OK
--  D3    | trg_alerta_stock           | OK
--
--  objetos_de_13:  13
--  triggers_de_3:  3
-- ============================================================================
