-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- 03_carto_procesos.sql (tercera versión)
-- Procedimientos del servidor para tratar la cartografía ya cargada
-- (pasos 5 y 6 de la figura 8):
--   VALIDAR_RECINTOS      validación y corrección de las geometrías
--   CALCULAR_SUPERFICIES  superficie de cada recinto y contraste con
--                         DN_SURFACE (criterio c del OE1)
--
-- Cambio respecto de la primera versión: una corrección solo se acepta si
-- el resultado es un polígono o multipolígono válido. Si RECTIFY_GEOMETRY
-- devuelve una colección, se conservan solo sus polígonos; si no queda
-- ninguno, el recinto queda como NO_CORREGIDA con su geometría original.
-- Requiere la columna INCIDENCIA_GEOM.CORRECCION.
--
-- Cambio de la tercera versión (18/11/2026), solo en CALCULAR_SUPERFICIES:
-- por defecto, la superficie se calcula en la proyección UTM del huso en
-- que está cada recinto (EPSG:25829 al oeste del meridiano 6° O y
-- EPSG:25830 al este), que es como el FEGA calcula DN_SURFACE según
-- comprobar_huso.sql en Cádiz. En Córdoba, entera en el huso 30, el
-- resultado es el mismo que con la segunda versión. VALIDAR_RECINTOS no
-- cambia.
--
-- Ejecutar conectado como CARTO a FREEPDB1. Guardar como UTF-8.
-- Solo se usa sintaxis disponible también en Oracle 19c (requisito RNF6).
--
-- Uso, en SQL Developer (F5), por este orden, con el id_fichero de
-- FICHERO_CARGA (1, Córdoba; 21, Cádiz):
--   SET SERVEROUTPUT ON
--   EXEC validar_recintos(21)
--   EXEC calcular_superficies(21)
-- =====================================================================


CREATE OR REPLACE PROCEDURE validar_recintos (
    p_id_fichero IN NUMBER,
    p_tolerancia IN NUMBER DEFAULT 0.005
) AS
    -- Valida las geometrías de los recintos de un fichero con la tolerancia
    -- indicada, en metros por ser datos geodésicos. Cada geometría no válida
    -- se registra en INCIDENCIA_GEOM con su error y la geometría original, y
    -- se intenta corregir con SDO_UTIL.RECTIFY_GEOMETRY. La corregida
    -- sustituye a la original en RECINTO solo si es un polígono o un
    -- multipolígono y supera una nueva validación.
    -- Se puede repetir: omite los recintos que ya tienen incidencia.
    TYPE t_numeros IS TABLE OF NUMBER;
    TYPE t_textos  IS TABLE OF VARCHAR2(4000);
    TYPE t_cuentas IS TABLE OF PLS_INTEGER INDEX BY VARCHAR2(5);

    v_campanas     t_numeros;
    v_dn_oids      t_numeros;
    v_resultados   t_textos;
    v_por_codigo   t_cuentas;
    v_codigo       VARCHAR2(5);

    v_sin_corregir t_numeros := t_numeros();   -- dn_oid de las no corregidas
    v_motivos      t_textos  := t_textos();    -- y su error posterior

    v_original     MDSYS.SDO_GEOMETRY;
    v_corregida    MDSYS.SDO_GEOMETRY;
    v_posterior    VARCHAR2(4000);
    v_correccion   VARCHAR2(20 CHAR);
    v_gtype        NUMBER;

    v_total        PLS_INTEGER;
    v_rectify      PLS_INTEGER := 0;
    v_poligonos    PLS_INTEGER := 0;
    v_no_validos   PLS_INTEGER;

    -- Polígonos de una geometría compuesta, reunidos en un polígono o un
    -- multipolígono; nulo si no tiene ninguno. Las líneas y los puntos se
    -- descartan porque no delimitan superficie.
    FUNCTION poligonos_de (p_geom IN MDSYS.SDO_GEOMETRY) RETURN MDSYS.SDO_GEOMETRY IS
        v_resultado MDSYS.SDO_GEOMETRY;
        v_elemento  MDSYS.SDO_GEOMETRY;
    BEGIN
        FOR k IN 1 .. SDO_UTIL.GETNUMELEM(p_geom) LOOP
            v_elemento := SDO_UTIL.EXTRACT(p_geom, k);
            IF v_elemento.sdo_gtype IN (2003, 2007) THEN
                IF v_resultado IS NULL THEN
                    v_resultado := v_elemento;
                ELSE
                    -- APPEND no une: si los polígonos se tocaran, la nueva
                    -- validación lo detectaría.
                    v_resultado := SDO_UTIL.APPEND(v_resultado, v_elemento);
                END IF;
            END IF;
        END LOOP;
        RETURN v_resultado;
    END poligonos_de;
BEGIN
    SELECT COUNT(*) INTO v_total FROM recinto WHERE id_fichero = p_id_fichero;

    -- Una sola pasada de validación; se guardan solo las claves y el error
    -- de las geometrías no válidas.
    SELECT campana, dn_oid, resultado
      BULK COLLECT INTO v_campanas, v_dn_oids, v_resultados
      FROM (SELECT r.campana, r.dn_oid,
                   SDO_GEOM.VALIDATE_GEOMETRY_WITH_CONTEXT(r.geom, p_tolerancia) AS resultado
              FROM recinto r
             WHERE r.id_fichero = p_id_fichero
               AND NOT EXISTS (SELECT 1
                                 FROM incidencia_geom i
                                WHERE i.campana = r.campana
                                  AND i.dn_oid = r.dn_oid))
     WHERE resultado <> 'TRUE';

    FOR i IN 1 .. v_dn_oids.COUNT LOOP
        v_codigo := SUBSTR(v_resultados(i), 1, 5);
        IF v_por_codigo.EXISTS(v_codigo) THEN
            v_por_codigo(v_codigo) := v_por_codigo(v_codigo) + 1;
        ELSE
            v_por_codigo(v_codigo) := 1;
        END IF;

        SELECT geom INTO v_original
          FROM recinto
         WHERE campana = v_campanas(i) AND dn_oid = v_dn_oids(i);

        BEGIN
            v_corregida  := SDO_UTIL.RECTIFY_GEOMETRY(v_original, p_tolerancia);
            v_correccion := 'RECTIFY';
            v_gtype      := v_corregida.sdo_gtype;
            IF v_gtype NOT IN (2003, 2007) THEN
                v_corregida  := poligonos_de(v_corregida);
                v_correccion := 'RECTIFY_POLIGONOS';
            END IF;
            IF v_corregida IS NULL THEN
                v_posterior := 'Sin polígonos: RECTIFY_GEOMETRY devolvió una geometría de tipo '
                               || v_gtype || '.';
            ELSE
                v_posterior := SDO_GEOM.VALIDATE_GEOMETRY_WITH_CONTEXT(v_corregida, p_tolerancia);
            END IF;
        EXCEPTION
            WHEN OTHERS THEN
                -- RECTIFY_GEOMETRY lanza una excepción ante los errores que
                -- no sabe corregir; el mensaje queda como error posterior.
                v_corregida := NULL;
                v_posterior := SUBSTR(SQLERRM, 1, 4000);
        END;

        INSERT INTO incidencia_geom
            (campana, dn_oid, tolerancia, error_original, geom_original,
             resultado, error_posterior, correccion)
        VALUES
            (v_campanas(i), v_dn_oids(i), p_tolerancia, v_resultados(i), v_original,
             CASE WHEN v_posterior = 'TRUE' THEN 'CORREGIDA' ELSE 'NO_CORREGIDA' END,
             v_posterior,
             CASE WHEN v_posterior = 'TRUE' THEN v_correccion END);

        IF v_posterior = 'TRUE' THEN
            UPDATE recinto
               SET geom = v_corregida
             WHERE campana = v_campanas(i) AND dn_oid = v_dn_oids(i);
            IF v_correccion = 'RECTIFY' THEN
                v_rectify := v_rectify + 1;
            ELSE
                v_poligonos := v_poligonos + 1;
            END IF;
        ELSE
            v_sin_corregir.EXTEND;
            v_sin_corregir(v_sin_corregir.LAST) := v_dn_oids(i);
            v_motivos.EXTEND;
            v_motivos(v_motivos.LAST) := v_posterior;
        END IF;

        IF MOD(i, 1000) = 0 THEN
            COMMIT;
        END IF;
    END LOOP;
    COMMIT;

    -- Criterio (b) del OE1: recintos del fichero que siguen sin ser válidos.
    SELECT COUNT(*) INTO v_no_validos
      FROM incidencia_geom i
      JOIN recinto r ON r.campana = i.campana AND r.dn_oid = i.dn_oid
     WHERE r.id_fichero = p_id_fichero
       AND i.resultado = 'NO_CORREGIDA';

    DBMS_OUTPUT.PUT_LINE('Fichero ' || p_id_fichero || ': ' || v_total
        || ' recintos; tolerancia ' || TO_CHAR(p_tolerancia, 'FM0D099999') || ' m.');
    DBMS_OUTPUT.PUT_LINE('No válidos en esta ejecución: ' || v_dn_oids.COUNT || '.');
    v_codigo := v_por_codigo.FIRST;
    WHILE v_codigo IS NOT NULL LOOP
        DBMS_OUTPUT.PUT_LINE('  Error ' || v_codigo || ': ' || v_por_codigo(v_codigo));
        v_codigo := v_por_codigo.NEXT(v_codigo);
    END LOOP;
    DBMS_OUTPUT.PUT_LINE('Corregidos con RECTIFY_GEOMETRY: ' || v_rectify
        || '; reduciendo una colección a sus polígonos: ' || v_poligonos
        || '; sin corregir: ' || v_sin_corregir.COUNT || '.');
    FOR k IN 1 .. LEAST(v_sin_corregir.COUNT, 50) LOOP
        DBMS_OUTPUT.PUT_LINE('  Sin corregir ' || v_sin_corregir(k) || ': '
            || SUBSTR(v_motivos(k), 1, 200));
    END LOOP;
    DBMS_OUTPUT.PUT_LINE('Criterio (b) del OE1: ' || (v_total - v_no_validos) || ' de '
        || v_total || ' recintos válidos tras la corrección.');
END validar_recintos;
/


CREATE OR REPLACE PROCEDURE calcular_superficies (
    p_id_fichero IN NUMBER,
    p_srid_plano IN NUMBER DEFAULT NULL,
    p_tolerancia IN NUMBER DEFAULT 0.005
) AS
    -- Calcula SUP_GEOM con SDO_AREA sobre la geometría transformada a una
    -- proyección ETRS89 / UTM y contrasta el resultado con DN_SURFACE según
    -- el criterio (c) del OE1: diferencia no mayor que 1 m² o el 0,1 % de
    -- DN_SURFACE, el mayor de los dos.
    -- Proyección: si p_srid_plano es nulo (por defecto), la del huso en que
    -- está cada recinto, según la longitud del centro de su rectángulo
    -- envolvente: huso = TRUNC((longitud + 180) / 6) + 1 y sistema
    -- EPSG:25800 + huso (ETRS89 / UTM), es decir, EPSG:25829 al oeste del
    -- meridiano 6° O y EPSG:25830 desde él hacia el este. Es el criterio
    -- que reproduce DN_SURFACE en Córdoba y en Cádiz. Para un recinto que
    -- cruza el meridiano 6° O, los dos husos dan casi la misma superficie,
    -- porque ese meridiano está a 3° del central de ambos. Con un valor,
    -- p_srid_plano fuerza ese sistema para todos los recintos del fichero.
    -- Se ejecuta después de VALIDAR_RECINTOS; las geometrías que no se
    -- pudieron corregir se quedan sin superficie.
    v_total       PLS_INTEGER;
    v_calculadas  PLS_INTEGER;
    v_dif_max     NUMBER;
    v_dif_media   NUMBER;
    v_dif_p99     NUMBER;
    v_rel_max     NUMBER;
    v_cumplen     PLS_INTEGER;
    v_sistemas    VARCHAR2(400);
BEGIN
    UPDATE recinto r
       SET r.sup_geom = SDO_GEOM.SDO_AREA(
               SDO_CS.TRANSFORM(
                   r.geom,
                   NVL(p_srid_plano,
                       25800 + TRUNC(((SDO_GEOM.SDO_MIN_MBR_ORDINATE(r.geom, 1)
                                       + SDO_GEOM.SDO_MAX_MBR_ORDINATE(r.geom, 1)) / 2
                                      + 180) / 6) + 1)),
               p_tolerancia)
     WHERE r.id_fichero = p_id_fichero
       AND NOT EXISTS (SELECT 1
                         FROM incidencia_geom i
                        WHERE i.campana = r.campana
                          AND i.dn_oid = r.dn_oid
                          AND i.resultado = 'NO_CORREGIDA');

    UPDATE recinto r
       SET r.sup_geom = NULL
     WHERE r.id_fichero = p_id_fichero
       AND EXISTS (SELECT 1
                     FROM incidencia_geom i
                    WHERE i.campana = r.campana
                      AND i.dn_oid = r.dn_oid
                      AND i.resultado = 'NO_CORREGIDA');
    COMMIT;

    SELECT COUNT(*),
           COUNT(sup_geom),
           MAX(ABS(sup_geom - dn_surface)),
           AVG(ABS(sup_geom - dn_surface)),
           PERCENTILE_CONT(0.99) WITHIN GROUP (ORDER BY ABS(sup_geom - dn_surface)),
           MAX(ABS(sup_geom - dn_surface) / NULLIF(dn_surface, 0)) * 100,
           COUNT(CASE WHEN ABS(sup_geom - dn_surface)
                           <= GREATEST(1, 0.001 * dn_surface) THEN 1 END)
      INTO v_total, v_calculadas, v_dif_max, v_dif_media, v_dif_p99, v_rel_max, v_cumplen
      FROM recinto
     WHERE id_fichero = p_id_fichero;

    -- Recintos con superficie por sistema proyectado empleado.
    IF p_srid_plano IS NULL THEN
        FOR s IN (SELECT srid, COUNT(*) AS n
                    FROM (SELECT 25800 + TRUNC(((SDO_GEOM.SDO_MIN_MBR_ORDINATE(geom, 1)
                                                 + SDO_GEOM.SDO_MAX_MBR_ORDINATE(geom, 1)) / 2
                                                + 180) / 6) + 1 AS srid
                            FROM recinto
                           WHERE id_fichero = p_id_fichero
                             AND sup_geom IS NOT NULL)
                   GROUP BY srid
                   ORDER BY srid)
        LOOP
            v_sistemas := v_sistemas || CASE WHEN v_sistemas IS NOT NULL THEN '; ' END
                || 'EPSG:' || s.srid || ', ' || s.n;
        END LOOP;
    ELSE
        v_sistemas := 'EPSG:' || p_srid_plano || ', ' || v_calculadas;
    END IF;

    DBMS_OUTPUT.PUT_LINE('Fichero ' || p_id_fichero || ': superficie calculada para '
        || v_calculadas || ' de ' || v_total || ' recintos (' || v_sistemas || ').');
    DBMS_OUTPUT.PUT_LINE('Diferencia con DN_SURFACE: máxima '
        || TO_CHAR(v_dif_max, 'FM999990D0000') || ' m²; media '
        || TO_CHAR(v_dif_media, 'FM999990D0000') || ' m²; percentil 99 '
        || TO_CHAR(v_dif_p99, 'FM999990D0000') || ' m²; relativa máxima '
        || TO_CHAR(v_rel_max, 'FM990D000000') || ' %.');
    DBMS_OUTPUT.PUT_LINE('Criterio (c) del OE1, diferencia <= máx(1 m², 0,1 %): '
        || v_cumplen || ' de ' || v_total || ' recintos ('
        || TO_CHAR(100 * v_cumplen / NULLIF(v_total, 0), 'FM990D0999') || ' %).');
END calcular_superficies;
/
