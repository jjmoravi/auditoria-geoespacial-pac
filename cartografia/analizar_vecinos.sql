-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- analizar_vecinos.sql (segunda versión, 18/11/2026)
-- Relación con sus vecinos de los recintos que quedaron sin corregir y de
-- las partes de multipolígono más estrechas que la tolerancia, en todos
-- los ficheros cargados. Necesita el índice espacial IX_RECINTO_GEOM.
--
-- La relación se lee desde el vecino: «vecino RELACIÓN geometría». Según
-- la documentación de SDO_GEOM.RELATE, CONTAINS y COVERS indican que la
-- segunda geometría está entera dentro de la primera (COVERS, tocando su
-- borde); INSIDE y COVEREDBY, lo contrario.
-- 1. Vecinos de los recintos sin corregir (NO_CORREGIDA). Es la consulta 3
--    de analizar_no_corregidos.sql, para todos los ficheros a la vez. La
--    relación se calcula con la línea que devuelve RECTIFY_GEOMETRY, que
--    sí es válida: TOUCH si queda en el borde del vecino (astilla entre
--    recintos); CONTAINS o COVERS si queda dentro de él (solape);
--    OVERLAPBDYDISJOINT u OVERLAPBDYINTERSECT si entra en él en parte.
-- 2. Vecinos de cada parte de multipolígono con anchura media
--    (2 × superficie / perímetro) menor que 5 mm (decisión D7). TOUCH
--    indica una parte a lo largo del borde del vecino; CONTAINS o COVERS,
--    una parte dentro de él; OVERLAPBDYINTERSECT u OVERLAPBDYDISJOINT, que
--    se solapan en parte; EQUAL, que coinciden. Incluye la comprobación
--    del posible solape entre 1483446266 y 1483446288 (Sevilla).
--    SOLAPE_M2 es la superficie común con el vecino, en EPSG:25830.
--    Si el vecino es también un recinto sin corregir, solo se informa de
--    que los rectángulos envolventes se tocan, como en la consulta 1.
-- La primera versión de esta cabecera daba INSIDE y COVEREDBY como señal
-- de solape: era al revés.
--
-- Segunda versión: la primera tardaba mucho más de lo previsto, por una
-- causa que no se ha determinado.
--   - Se supuso que el optimizador no usaba el índice espacial, porque a
--     la consulta 1 le faltaba la indicación ORDERED, que la documentación
--     de SDO_FILTER exige cuando varias ventanas de consulta salen de una
--     tabla, con esa tabla antes en el FROM. recoger_estadisticas.sql lo
--     refutó: el plan de esa consulta usaba el índice, con las
--     estadísticas antiguas y con las nuevas.
--   - Por descarte, la lenta sería la consulta 2 (no comprobado). Tenía
--     ORDERED, pero ORDERED fija el orden de la unión, no el método, y las
--     subconsultas podían fusionarse.
-- Cambios:
--   - ORDERED, con la tabla de la ventana antes que la del índice;
--   - USE_NL e INDEX: bucle anidado y acceso por IX_RECINTO_GEOM;
--   - NO_MERGE, para que las indicaciones se apliquen en su bloque;
--   - MATERIALIZE: las 33 partes estrechas se calculan una sola vez y
--     se guardan solo con columnas escalares; la geometría de cada parte
--     se extrae después del recinto.
--
-- Ejecutar conectado como CARTO a FREEPDB1, con «Ejecutar script» (F5),
-- después de recoger_estadisticas.sql. Solo consulta; no modifica nada.
-- Ejecutada el 18/11/2026: 55 filas en 0,18 s y 80 filas en 3,45 s.
-- =====================================================================

-- 1. Vecinos de los recintos sin corregir.
SELECT id_fichero, no_corregido, vecino, uso_vecino, relacion
  FROM (SELECT /*+ NO_MERGE ORDERED USE_NL(s v) INDEX(v ix_recinto_geom) */
               s.id_fichero,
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

-- 2. Vecinos de las partes de multipolígono más estrechas que la tolerancia.
--    Los candidatos salen del índice con el recinto entero (SDO_FILTER sobre
--    la columna) y la relación se calcula con la parte.
WITH mp AS (
    SELECT r.id_fichero,
           r.campana,
           r.dn_oid,
           r.geom,
           25800 + TRUNC(((SDO_GEOM.SDO_MIN_MBR_ORDINATE(r.geom, 1)
                           + SDO_GEOM.SDO_MAX_MBR_ORDINATE(r.geom, 1)) / 2
                          + 180) / 6) + 1 AS srid
      FROM incidencia_geom i
      JOIN recinto r ON r.campana = i.campana AND r.dn_oid = i.dn_oid
     WHERE i.resultado = 'CORREGIDA'
       AND r.geom.sdo_gtype = 2007
), maximo AS (
    SELECT NVL(MAX(SDO_UTIL.GETNUMELEM(geom)), 1) AS m
      FROM mp
), n AS (
    SELECT LEVEL AS parte
      FROM maximo
   CONNECT BY LEVEL <= m
), partes AS (
    SELECT mp.id_fichero,
           mp.campana,
           mp.dn_oid,
           mp.srid,
           n.parte,
           SDO_UTIL.EXTRACT(mp.geom, n.parte) AS g
      FROM mp
      JOIN n ON n.parte <= SDO_UTIL.GETNUMELEM(mp.geom)
), medidas AS (
    SELECT p.*,
           SDO_GEOM.SDO_AREA(SDO_CS.TRANSFORM(g, srid), 0.005)   AS superficie,
           SDO_GEOM.SDO_LENGTH(SDO_CS.TRANSFORM(g, srid), 0.005) AS perimetro
      FROM partes p
), estrechas AS (
    SELECT /*+ MATERIALIZE */
           id_fichero,
           campana,
           dn_oid,
           parte,
           superficie
      FROM medidas
     WHERE 2 * superficie / NULLIF(perimetro, 0) < 0.005
), pares AS (
    SELECT /*+ NO_MERGE ORDERED USE_NL(r v) INDEX(v ix_recinto_geom) */
           e.id_fichero,
           e.dn_oid,
           e.parte,
           e.superficie,
           v.campana                         AS campana_vecino,
           v.dn_oid                          AS vecino,
           v.uso_sigpac                      AS uso_vecino,
           SDO_UTIL.EXTRACT(r.geom, e.parte) AS g,
           v.geom                            AS geom_vecino
      FROM estrechas e, recinto r, recinto v
     WHERE r.campana = e.campana AND r.dn_oid = e.dn_oid
       AND v.campana = r.campana AND v.dn_oid <> r.dn_oid
       AND SDO_FILTER(v.geom, r.geom) = 'TRUE'
), relaciones AS (
    SELECT p.*,
           CASE
               WHEN EXISTS (SELECT 1
                              FROM incidencia_geom j
                             WHERE j.campana = p.campana_vecino
                               AND j.dn_oid = p.vecino
                               AND j.resultado = 'NO_CORREGIDA')
               THEN 'NO CORREGIDO (solo envolvente)'
               ELSE SDO_GEOM.RELATE(p.geom_vecino, 'DETERMINE', p.g, 0.005)
           END AS relacion
      FROM pares p
)
SELECT id_fichero,
       dn_oid,
       parte,
       ROUND(superficie, 6) AS superficie_m2,
       vecino,
       uso_vecino,
       relacion,
       CASE
           WHEN relacion = 'NO CORREGIDO (solo envolvente)' THEN NULL
           WHEN relacion = 'TOUCH' THEN 0
           ELSE ROUND(SDO_GEOM.SDO_AREA(
                          SDO_CS.TRANSFORM(SDO_GEOM.SDO_INTERSECTION(geom_vecino, g, 0.005), 25830),
                          0.005), 6)
       END AS solape_m2
  FROM relaciones
 WHERE relacion <> 'DISJOINT'
 ORDER BY id_fichero, dn_oid, parte, vecino;
