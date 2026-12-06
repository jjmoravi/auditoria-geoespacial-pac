-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- 12_aud_auditoria.sql (segunda versión, 04/12/2026)
-- Esquema AUD: paquete de auditoría (apartados 4.6.2 y 4.6.3).
-- Segunda versión: el texto que se añade al mensaje tras actualizar el
-- visor se prepara fuera de la sentencia UPDATE, porque una función
-- privada del paquete no puede usarse dentro de una sentencia SQL
-- (PLS-00231), y la generación cargada se lee de la vista
-- GENERACION_CARGADA. Las reglas no cambian: la versión del código sigue
-- siendo la 1.0, porque la primera versión no llegó a compilar.
--
-- Ejecutar conectado como AUD a FREEPDB1, con «Ejecutar script» (F5),
-- después de 10_aud_vistas.sql y 11_aud_visor.sql. Guardar con
-- codificación UTF-8.
--
-- AUD.AUDITORIA.EJECUTAR(tipo, tolerancia) audita la generación cargada en
-- DECL con una sola orden:
--   1. vacía VINCULO (TRUNCATE, que confirma cualquier cambio pendiente
--      de la sesión);
--   2. bloquea DECL.CARGA en modo compartido, con espera limitada, de
--      modo que ninguna carga pueda empezar mientras dura la ejecución
--      (cargar_generacion.py la pide en modo exclusivo y se detendría con
--      su aviso), y comprueba que la carga más reciente está COMPLETA;
--   3. registra la ejecución en EJECUCION con la versión del código y la
--      generación cargada;
--   4. resuelve los vínculos por la referencia declarada;
--   5. aplica las reglas T1 a T4 de la Tabla 12, cada una con una única
--      sentencia INSERT ... SELECT sobre las vistas de análisis;
--   6. marca la ejecución COMPLETA y confirma: los vínculos, las alertas y
--      el registro se confirman juntos o no se confirma nada;
--   7. actualiza las vistas materializadas del visor (si p_visor es TRUE).
-- Si algo falla en los pasos 3 a 6, deshace todo y registra una ejecución
-- FALLIDA con el mensaje de error.
--
-- Tolerancia: RELATIVA, fracción de la superficie de referencia (0,02 =
-- 2 %); ABSOLUTA, metros cuadrados (0,1 ha = 1000). La comparación es
-- estricta: un exceso igual a la tolerancia no genera alerta.
--
-- Numeración de las alertas: dentro de cada ejecución, por tipo (T1 a T4)
-- y, dentro de cada tipo, por campaña y línea o recinto. Así, dos
-- ejecuciones con los mismos datos y la misma tolerancia dan alertas
-- idénticas (criterio (c) del OE6).
--
-- Solo sintaxis disponible también en Oracle 19c (requisito RNF6).
-- =====================================================================


CREATE OR REPLACE PACKAGE aud.auditoria AUTHID DEFINER AS

    -- Versión del código, que cada ejecución anota en EJECUCION.
    c_version CONSTANT VARCHAR2(40) := '1.0';

    -- Ejecuta la auditoría sobre la generación cargada en DECL.
    --   p_tipo_tolerancia  'RELATIVA' o 'ABSOLUTA'.
    --   p_tolerancia       relativa: fracción (0,02 = 2 %), de 0 a menos
    --                      de 1; absoluta: metros cuadrados, 0 o más.
    --   p_visor            TRUE: actualiza al final las vistas
    --                      materializadas del visor. FALSE: no las toca
    --                      (series de ejecuciones del experimento).
    --   p_espera           segundos de espera máxima para los bloqueos.
    PROCEDURE ejecutar (
        p_tipo_tolerancia IN VARCHAR2,
        p_tolerancia      IN NUMBER,
        p_visor           IN BOOLEAN     DEFAULT TRUE,
        p_espera          IN PLS_INTEGER DEFAULT 10
    );

    -- Actualiza las vistas materializadas del visor: las de alertas,
    -- siempre; MV_OCUPACION, solo si es de otra generación o si
    -- p_ocupacion es TRUE.
    PROCEDURE actualizar_visor (
        p_ocupacion IN BOOLEAN DEFAULT FALSE
    );

END auditoria;
/


CREATE OR REPLACE PACKAGE BODY aud.auditoria AS

    -- ORA-01418: el índice no existe.
    e_sin_indice EXCEPTION;
    PRAGMA EXCEPTION_INIT(e_sin_indice, -1418);


    -- -----------------------------------------------------------------
    -- Formatos en español: miles con punto y decimales con coma. Son
    -- privadas: solo pueden usarse en PL/SQL, no dentro de una sentencia
    -- SQL (PLS-00231).
    -- -----------------------------------------------------------------

    FUNCTION cifra (p_n IN NUMBER) RETURN VARCHAR2 IS
    BEGIN
        RETURN TO_CHAR(p_n, 'FM999G999G999G990', 'NLS_NUMERIC_CHARACTERS='',.''');
    END cifra;

    FUNCTION numero (p_n IN NUMBER) RETURN VARCHAR2 IS
    BEGIN
        RETURN RTRIM(RTRIM(TO_CHAR(p_n, 'FM999G999G999G990D9999999',
                                   'NLS_NUMERIC_CHARACTERS='',.'''), '0'), ',');
    END numero;

    FUNCTION segundos (p_desde IN TIMESTAMP WITH TIME ZONE) RETURN VARCHAR2 IS
        v_d INTERVAL DAY(9) TO SECOND(6);
        v_s NUMBER;
    BEGIN
        v_d := SYSTIMESTAMP - p_desde;
        v_s := EXTRACT(DAY FROM v_d) * 86400 + EXTRACT(HOUR FROM v_d) * 3600
             + EXTRACT(MINUTE FROM v_d) * 60 + EXTRACT(SECOND FROM v_d);
        RETURN TO_CHAR(v_s, 'FM999G999G990D0', 'NLS_NUMERIC_CHARACTERS='',.''') || ' s';
    END segundos;


    -- -----------------------------------------------------------------
    -- Actualización completa y no atómica de una vista materializada:
    -- TRUNCATE e inserción directa, sin generar deshacer por las filas
    -- borradas ni versiones antiguas de las geometrías. El índice espacial
    -- se borra antes y se vuelve a crear después, con los parámetros de
    -- 11_aud_visor.sql.
    -- -----------------------------------------------------------------

    PROCEDURE refrescar (p_vista IN VARCHAR2, p_indice IN VARCHAR2) IS
    BEGIN
        IF p_indice IS NOT NULL THEN
            BEGIN
                EXECUTE IMMEDIATE 'DROP INDEX aud.' || p_indice || ' FORCE';
            EXCEPTION
                WHEN e_sin_indice THEN
                    NULL;
            END;
        END IF;

        DBMS_MVIEW.REFRESH(list           => 'AUD.' || p_vista,
                           method         => 'C',
                           atomic_refresh => FALSE);

        IF p_indice IS NOT NULL THEN
            EXECUTE IMMEDIATE 'CREATE INDEX aud.' || p_indice
                || ' ON aud.' || p_vista || ' (geom)'
                || ' INDEXTYPE IS MDSYS.SPATIAL_INDEX_V2'
                || ' PARAMETERS (''layer_gtype=MULTIPOLYGON'')';
        END IF;
    END refrescar;


    PROCEDURE actualizar_visor (
        p_ocupacion IN BOOLEAN DEFAULT FALSE
    ) IS
        v_t       TIMESTAMP WITH TIME ZONE := SYSTIMESTAMP;
        v_gen_mv  NUMBER;
        v_gen     NUMBER;
    BEGIN
        refrescar('MV_ALERTA', 'IX_MV_ALERTA_GEOM');
        refrescar('MV_ALERTA_T1', NULL);
        DBMS_OUTPUT.PUT_LINE('Visor: alertas actualizadas en ' || segundos(v_t) || '.');

        -- La ocupación no depende de la tolerancia: solo se actualiza si
        -- la vista es de otra generación (o está vacía).
        SELECT MAX(id_generacion) INTO v_gen_mv FROM aud.mv_ocupacion;
        SELECT id_generacion INTO v_gen FROM aud.generacion_cargada;

        IF p_ocupacion OR v_gen_mv IS NULL OR v_gen IS NULL OR v_gen_mv <> v_gen THEN
            v_t := SYSTIMESTAMP;
            refrescar('MV_OCUPACION', 'IX_MV_OCUPACION_GEOM');
            DBMS_OUTPUT.PUT_LINE('Visor: ocupación actualizada en ' || segundos(v_t) || '.');
        ELSE
            DBMS_OUTPUT.PUT_LINE('Visor: ocupación sin cambios (ya es de la generación '
                                 || v_gen || ').');
        END IF;
    END actualizar_visor;


    PROCEDURE ejecutar (
        p_tipo_tolerancia IN VARCHAR2,
        p_tolerancia      IN NUMBER,
        p_visor           IN BOOLEAN     DEFAULT TRUE,
        p_espera          IN PLS_INTEGER DEFAULT 10
    ) IS
        v_inicio        TIMESTAMP WITH TIME ZONE := SYSTIMESTAMP;
        v_t             TIMESTAMP WITH TIME ZONE;
        v_tipo          VARCHAR2(100);
        v_tol           NUMBER := p_tolerancia;
        v_id_generacion NUMBER;
        v_estado_carga  VARCHAR2(30);
        v_id            NUMBER;
        v_n             NUMBER := 0;
        v_vinculos      NUMBER := 0;
        v_no_auditadas  NUMBER := 0;
        v_t1            NUMBER := 0;
        v_t2            NUMBER := 0;
        v_t3            NUMBER := 0;
        v_t4            NUMBER := 0;
        v_paso          VARCHAR2(100) := 'comprobar los parámetros';
        v_tiempos       VARCHAR2(1000);
        v_mensaje       VARCHAR2(4000);
        v_error         VARCHAR2(4000);
        v_visor         VARCHAR2(200);
        v_codigo        NUMBER;
        v_confirmada    BOOLEAN := FALSE;
    BEGIN
        -- 0. Parámetros
        v_tipo := UPPER(TRIM(p_tipo_tolerancia));
        IF v_tipo IS NULL OR v_tipo NOT IN ('RELATIVA', 'ABSOLUTA') THEN
            RAISE_APPLICATION_ERROR(-20001,
                'El tipo de tolerancia debe ser RELATIVA o ABSOLUTA.');
        END IF;
        IF v_tol IS NULL OR v_tol < 0 OR (v_tipo = 'RELATIVA' AND v_tol >= 1) THEN
            RAISE_APPLICATION_ERROR(-20002,
                'Tolerancia no válida. Relativa: fracción de 0 a menos de 1 (0,02 = 2 %).'
                || ' Absoluta: metros cuadrados, 0 o más (0,1 ha = 1000).');
        END IF;
        IF p_espera IS NULL OR p_espera < 1 OR p_espera > 3600 THEN
            RAISE_APPLICATION_ERROR(-20003, 'La espera debe estar entre 1 y 3.600 segundos.');
        END IF;

        -- 1. Vínculos de la ejecución anterior. TRUNCATE confirma la
        --    transacción, por eso va antes del bloqueo.
        v_paso := 'vaciar AUD.VINCULO';
        EXECUTE IMMEDIATE 'TRUNCATE TABLE aud.vinculo';

        -- 2. Bloqueo de DECL.CARGA y carga más reciente. El bloqueo dura
        --    hasta el COMMIT del paso 6.
        v_paso := 'bloquear DECL.CARGA';
        EXECUTE IMMEDIATE 'LOCK TABLE decl.carga IN SHARE MODE WAIT ' || TO_CHAR(p_espera);

        v_paso := 'leer la carga más reciente';
        BEGIN
            SELECT c.id_generacion, c.estado
              INTO v_id_generacion, v_estado_carga
              FROM decl.carga c
             WHERE c.inicio = (SELECT MAX(c2.inicio) FROM decl.carga c2);
        EXCEPTION
            WHEN NO_DATA_FOUND THEN
                RAISE_APPLICATION_ERROR(-20004,
                    'DECL no tiene ninguna carga registrada: cargue antes una generación.');
        END;
        IF v_estado_carga <> 'COMPLETA' THEN
            RAISE_APPLICATION_ERROR(-20005,
                'La carga más reciente de DECL (generación ' || v_id_generacion
                || ') no está COMPLETA: termínela antes de auditar.');
        END IF;

        -- 3. Registro de la ejecución
        v_paso := 'registrar la ejecución';
        INSERT INTO aud.ejecucion (id_generacion, tipo_tolerancia, tolerancia,
                                   version_auditoria, inicio)
        VALUES (v_id_generacion, v_tipo, v_tol, c_version, v_inicio)
        RETURNING id_ejecucion INTO v_id;

        -- 4. Resolución de vínculos (apartado 4.6.1): las líneas cuya
        --    referencia declarada coincide con un recinto de la misma
        --    campaña.
        v_paso := 'resolver los vínculos';
        v_t := SYSTIMESTAMP;
        INSERT INTO aud.vinculo (campana, id_linea, dn_oid)
        SELECT l.campana, l.id_linea, r.dn_oid
          FROM decl.linea l
          JOIN carto.recinto r
            ON r.campana   = l.campana   AND r.provincia = l.provincia
           AND r.municipio = l.municipio AND r.agregado  = l.agregado
           AND r.zona      = l.zona      AND r.poligono  = l.poligono
           AND r.parcela   = l.parcela   AND r.recinto   = l.recinto;
        v_vinculos := SQL%ROWCOUNT;
        v_tiempos := 'vínculos ' || segundos(v_t);

        -- 5. Reglas (Tabla 12). Cada alerta lleva su número dentro de la
        --    ejecución; v_n es el número de alertas ya insertadas.

        -- T1: la línea no tiene vínculo.
        v_paso := 'aplicar la regla T1';
        v_t := SYSTIMESTAMP;
        INSERT INTO aud.alerta (id_ejecucion, n_alerta, tipo, campana, id_linea, dn_oid,
                                exceso, importe)
        SELECT v_id,
               v_n + ROW_NUMBER() OVER (ORDER BY l.campana, l.id_linea),
               'T1',
               l.campana,
               l.id_linea,
               NULL,
               NULL,
               p.importe
          FROM decl.linea l
          LEFT JOIN decl.pago p
            ON p.campana = l.campana AND p.id_linea = l.id_linea
         WHERE NOT EXISTS (SELECT 1
                             FROM aud.vinculo v
                            WHERE v.campana  = l.campana
                              AND v.id_linea = l.id_linea);
        v_t1 := SQL%ROWCOUNT;
        v_n := v_n + v_t1;
        v_tiempos := v_tiempos || '; T1 ' || segundos(v_t);

        -- T2: la línea está vinculada a un recinto auditable y su
        --     superficie supera la referencia más la tolerancia.
        v_paso := 'aplicar la regla T2';
        v_t := SYSTIMESTAMP;
        INSERT INTO aud.alerta (id_ejecucion, n_alerta, tipo, campana, id_linea, dn_oid,
                                exceso, importe)
        SELECT v_id,
               v_n + ROW_NUMBER() OVER (ORDER BY lr.campana, lr.id_linea),
               'T2',
               lr.campana,
               lr.id_linea,
               lr.dn_oid,
               lr.exceso,
               lr.importe
          FROM aud.linea_resuelta lr
         WHERE lr.auditable = 'SI'
           AND lr.sup_declarada_m2 >
               CASE v_tipo
                   WHEN 'RELATIVA' THEN lr.sup_referencia_m2 * (1 + v_tol)
                   ELSE lr.sup_referencia_m2 + v_tol
               END;
        v_t2 := SQL%ROWCOUNT;
        v_n := v_n + v_t2;
        v_tiempos := v_tiempos || '; T2 ' || segundos(v_t);

        -- T3: el recinto auditable tiene al menos dos líneas, su suma
        --     supera la referencia más la tolerancia y ninguna la supera
        --     por sí sola (no es T2).
        v_paso := 'aplicar la regla T3';
        v_t := SYSTIMESTAMP;
        INSERT INTO aud.alerta (id_ejecucion, n_alerta, tipo, campana, id_linea, dn_oid,
                                exceso, importe)
        SELECT v_id,
               v_n + ROW_NUMBER() OVER (ORDER BY o.campana, o.dn_oid),
               'T3',
               o.campana,
               NULL,
               o.dn_oid,
               o.ocupacion - 1,
               o.importe
          FROM aud.ocupacion_recinto o
         WHERE o.lineas >= 2
           AND o.suma_declarada_m2 >
               CASE v_tipo
                   WHEN 'RELATIVA' THEN o.sup_referencia_m2 * (1 + v_tol)
                   ELSE o.sup_referencia_m2 + v_tol
               END
           AND o.maxima_declarada_m2 <=
               CASE v_tipo
                   WHEN 'RELATIVA' THEN o.sup_referencia_m2 * (1 + v_tol)
                   ELSE o.sup_referencia_m2 + v_tol
               END;
        v_t3 := SQL%ROWCOUNT;
        v_n := v_n + v_t3;
        v_tiempos := v_tiempos || '; T3 ' || segundos(v_t);

        -- T4: la línea está vinculada a un recinto auditable y el par
        --     formado por su uso y el grupo declarado no figura en
        --     COMPATIBILIDAD.
        v_paso := 'aplicar la regla T4';
        v_t := SYSTIMESTAMP;
        INSERT INTO aud.alerta (id_ejecucion, n_alerta, tipo, campana, id_linea, dn_oid,
                                exceso, importe)
        SELECT v_id,
               v_n + ROW_NUMBER() OVER (ORDER BY lr.campana, lr.id_linea),
               'T4',
               lr.campana,
               lr.id_linea,
               lr.dn_oid,
               NULL,
               lr.importe
          FROM aud.linea_resuelta lr
         WHERE lr.auditable = 'SI'
           AND NOT EXISTS (SELECT 1
                             FROM aud.compatibilidad c
                            WHERE c.uso             = lr.uso_sigpac
                              AND c.grupo_declarado = lr.grupo_declarado);
        v_t4 := SQL%ROWCOUNT;
        v_n := v_n + v_t4;
        v_tiempos := v_tiempos || '; T4 ' || segundos(v_t);

        -- Líneas vinculadas a recintos no auditables: no se auditan y se
        -- informan (decisión D6; vista RECINTO_NO_AUDITABLE).
        v_paso := 'contar las líneas no auditadas';
        SELECT COUNT(*) INTO v_no_auditadas
          FROM aud.linea_resuelta lr
         WHERE lr.auditable = 'NO';

        -- 6. Cierre
        v_paso := 'cerrar la ejecución';
        v_mensaje := 'Vínculos: ' || cifra(v_vinculos)
            || '. Líneas sobre recintos no auditables, sin auditar: ' || cifra(v_no_auditadas)
            || '. Alertas: T1 ' || cifra(v_t1) || '; T2 ' || cifra(v_t2)
            || '; T3 ' || cifra(v_t3) || '; T4 ' || cifra(v_t4)
            || '. Tiempos: ' || v_tiempos || '; total ' || segundos(v_inicio) || '.';
        UPDATE aud.ejecucion
           SET estado  = 'COMPLETA',
               fin     = SYSTIMESTAMP,
               mensaje = v_mensaje
         WHERE id_ejecucion = v_id;
        COMMIT;
        v_confirmada := TRUE;

        DBMS_OUTPUT.PUT_LINE('Ejecución ' || v_id || ' (generación ' || v_id_generacion
            || '; tolerancia ' || LOWER(v_tipo) || ' de ' || numero(v_tol)
            || CASE v_tipo WHEN 'ABSOLUTA' THEN ' m²' END || '): COMPLETA.');
        DBMS_OUTPUT.PUT_LINE(v_mensaje);

        -- 7. Visor. Un fallo aquí no deshace la ejecución, que ya está
        --    confirmada: se anota en su mensaje y se avisa.
        IF p_visor THEN
            v_t := SYSTIMESTAMP;
            BEGIN
                actualizar_visor;
                -- El texto se prepara fuera del UPDATE: SEGUNDOS es privada
                -- y no puede usarse en SQL (PLS-00231).
                v_visor := ' Visor actualizado en ' || segundos(v_t) || '.';
                UPDATE aud.ejecucion
                   SET mensaje = SUBSTR(mensaje || v_visor, 1, 4000)
                 WHERE id_ejecucion = v_id;
                COMMIT;
            EXCEPTION
                WHEN OTHERS THEN
                    v_error := SUBSTR(SQLERRM, 1, 1000);
                    ROLLBACK;
                    UPDATE aud.ejecucion
                       SET mensaje = SUBSTR(mensaje || ' Visor sin actualizar: ' || v_error,
                                            1, 4000)
                     WHERE id_ejecucion = v_id;
                    COMMIT;
                    DBMS_OUTPUT.PUT_LINE('Aviso: la ejecución está completa, pero el visor no'
                        || ' se ha actualizado: ' || v_error);
                    DBMS_OUTPUT.PUT_LINE('Puede repetirse con: EXEC aud.auditoria.actualizar_visor(TRUE)');
            END;
        ELSE
            DBMS_OUTPUT.PUT_LINE('Visor sin actualizar (p_visor => FALSE).');
        END IF;

    EXCEPTION
        WHEN OTHERS THEN
            v_codigo := SQLCODE;
            v_error := SUBSTR('Error al ' || v_paso || ': ' || SQLERRM, 1, 4000);
            ROLLBACK;
            -- Si la ejecución llegó a registrarse sin confirmarse, el
            -- ROLLBACK ha deshecho su fila: se registra de nuevo como
            -- FALLIDA. Si ya estaba confirmada, queda como está.
            IF v_id IS NOT NULL AND NOT v_confirmada THEN
                INSERT INTO aud.ejecucion (id_generacion, tipo_tolerancia, tolerancia,
                                           version_auditoria, estado, inicio, fin, mensaje)
                VALUES (v_id_generacion, v_tipo, v_tol, c_version, 'FALLIDA',
                        v_inicio, SYSTIMESTAMP, v_error);
                COMMIT;
            END IF;
            IF v_codigo IN (-54, -30006) THEN
                RAISE_APPLICATION_ERROR(-20010,
                    'No se pudo ' || v_paso || ': otra sesión tiene cambios sin confirmar en'
                    || ' DECL.CARGA o en AUD.VINCULO (por ejemplo, una carga en curso o una'
                    || ' sentencia de SQL Developer sin COMMIT ni ROLLBACK). Confírmelos o'
                    || ' deshágalos y repita la ejecución.', TRUE);
            END IF;
            RAISE;
    END ejecutar;

END auditoria;
/


-- =====================================================================
-- Comprobaciones
-- =====================================================================

-- 1. Estado del paquete. Esperado: PACKAGE y PACKAGE BODY, VALID.
SELECT object_name, object_type, status
  FROM user_objects
 WHERE object_name = 'AUDITORIA'
 ORDER BY object_type;

-- 2. Errores de compilación. Esperado: ninguna fila.
SELECT name, type, line, position, text
  FROM user_errors
 WHERE name = 'AUDITORIA'
 ORDER BY type, sequence;
