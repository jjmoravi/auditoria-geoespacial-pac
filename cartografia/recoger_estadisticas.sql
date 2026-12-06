-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- recoger_estadisticas.sql (primera versión, 18/11/2026)
-- Estadísticas del optimizador de las tablas de CARTO tras las cargas, y
-- plan de ejecución de la consulta lenta antes y después de recogerlas.
--
-- Desde que se cargó Córdoba se han cargado, validado y actualizado más
-- de 1,3 millones de recintos, y ningún script del proyecto ha recogido
-- estadísticas. Con estadísticas antiguas o sin ellas, el optimizador
-- estima mal cuántas filas devuelve cada paso y puede elegir planes muy
-- lentos.
--
-- 1. Estadísticas antes: filas que cree el optimizador (NUM_ROWS), fecha
--    (LAST_ANALYZED) y si Oracle las da por desfasadas (STALE_STATS).
--    Las fechas que aparezcan serán de procesos automáticos de Oracle. Si
--    una tabla sale dos veces, la fila con NOTES igual a
--    STATS_ON_CONVENTIONAL_DML son estadísticas en tiempo real. Las
--    tablas MDRT_ son las del índice espacial.
-- 2. Plan de la consulta 1 de la PRIMERA versión de analizar_vecinos.sql
--    (sin indicaciones), con las estadísticas de antes. EXPLAIN PLAN no
--    ejecuta la consulta: tarda menos de un segundo.
-- 3. Recogida de las estadísticas de todas las tablas e índices.
-- 4. Estadísticas después.
-- 5. Plan de la misma consulta con las estadísticas nuevas.
--
-- Cómo leer los planes: si aparece DOMAIN INDEX con IX_RECINTO_GEOM, el
-- optimizador usa el índice espacial; si aparecen HASH JOIN y TABLE
-- ACCESS FULL sobre RECINTO para el vecino, no lo usa. Comparar el 2 con
-- el 5 dice si la causa de la lentitud eran las estadísticas o la falta
-- de la indicación ORDERED.
--
-- Ejecutar conectado como CARTO a FREEPDB1, con «Ejecutar script» (F5),
-- sin ninguna otra consulta en marcha. No modifica los datos, solo las
-- estadísticas del diccionario. Del orden de unos minutos.
-- =====================================================================

-- 1. Estadísticas antes.
SELECT table_name, num_rows, last_analyzed, stale_stats, notes
  FROM user_tab_statistics
 WHERE object_type = 'TABLE'
   AND table_name NOT LIKE 'BIN$%'
 ORDER BY table_name, notes;

-- 2. Plan con las estadísticas de antes.
EXPLAIN PLAN SET STATEMENT_ID = 'VECINOS_ANTES' FOR
SELECT id_fichero, no_corregido, vecino, uso_vecino, relacion
  FROM (SELECT s.id_fichero,
               s.dn_oid     AS no_corregido,
               v.dn_oid     AS vecino,
               v.uso_sigpac AS uso_vecino,
               CASE
                   WHEN EXISTS (SELECT 1
                                  FROM incidencia_geom j
                                 WHERE j.campana = v.campana
                                   AND j.dn_oid = v.dn_oid
                                   AND j.resultado = 'NO_CORREGIDA')
                   THEN 'NO CORREGIDO (solo envolvente)'
                   ELSE SDO_GEOM.RELATE(v.geom, 'DETERMINE',
                                        SDO_UTIL.RECTIFY_GEOMETRY(s.geom, 0.005),
                                        0.005)
               END AS relacion
          FROM incidencia_geom i, recinto s, recinto v
         WHERE i.resultado = 'NO_CORREGIDA'
           AND s.campana = i.campana AND s.dn_oid = i.dn_oid
           AND v.campana = s.campana AND v.dn_oid <> s.dn_oid
           AND SDO_FILTER(v.geom, s.geom) = 'TRUE')
 WHERE relacion <> 'DISJOINT'
 ORDER BY id_fichero, no_corregido, vecino;

SELECT plan_table_output
  FROM TABLE(DBMS_XPLAN.DISPLAY('PLAN_TABLE', 'VECINOS_ANTES', 'TYPICAL'));

-- 3. Estadísticas de todas las tablas e índices del esquema.
EXEC DBMS_STATS.GATHER_SCHEMA_STATS(ownname => USER);

-- 4. Estadísticas después.
SELECT table_name, num_rows, last_analyzed, stale_stats, notes
  FROM user_tab_statistics
 WHERE object_type = 'TABLE'
   AND table_name NOT LIKE 'BIN$%'
 ORDER BY table_name, notes;

-- 5. Plan de la misma consulta con las estadísticas nuevas.
EXPLAIN PLAN SET STATEMENT_ID = 'VECINOS_DESPUES' FOR
SELECT id_fichero, no_corregido, vecino, uso_vecino, relacion
  FROM (SELECT s.id_fichero,
               s.dn_oid     AS no_corregido,
               v.dn_oid     AS vecino,
               v.uso_sigpac AS uso_vecino,
               CASE
                   WHEN EXISTS (SELECT 1
                                  FROM incidencia_geom j
                                 WHERE j.campana = v.campana
                                   AND j.dn_oid = v.dn_oid
                                   AND j.resultado = 'NO_CORREGIDA')
                   THEN 'NO CORREGIDO (solo envolvente)'
                   ELSE SDO_GEOM.RELATE(v.geom, 'DETERMINE',
                                        SDO_UTIL.RECTIFY_GEOMETRY(s.geom, 0.005),
                                        0.005)
               END AS relacion
          FROM incidencia_geom i, recinto s, recinto v
         WHERE i.resultado = 'NO_CORREGIDA'
           AND s.campana = i.campana AND s.dn_oid = i.dn_oid
           AND v.campana = s.campana AND v.dn_oid <> s.dn_oid
           AND SDO_FILTER(v.geom, s.geom) = 'TRUE')
 WHERE relacion <> 'DISJOINT'
 ORDER BY id_fichero, no_corregido, vecino;

SELECT plan_table_output
  FROM TABLE(DBMS_XPLAN.DISPLAY('PLAN_TABLE', 'VECINOS_DESPUES', 'TYPICAL'));
