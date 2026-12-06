-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- analizar_no_corregidos.sql (segunda versión)
-- Análisis uno a uno de los recintos de un fichero que no cumplen los
-- criterios (b) o (c) del OE1:
--   - los que VALIDAR_RECINTOS no pudo corregir (criterio b): forma y
--     coordenadas (consultas 1 y 2) y recintos con los que se tocan
--     (consulta 3, que necesita el índice espacial);
--   - los corregidos cuya superficie queda fuera del umbral del criterio
--     (c): datos de la corrección y geometría original y corregida
--     (consultas 4 y 5).
--
-- Segunda versión (18/11/2026): se limita al fichero de la línea DEFINE;
-- perímetro y coordenadas en la proyección UTM del huso de cada recinto
-- (EPSG:25829 al oeste del meridiano 6° O y EPSG:25830 al este, hallazgo
-- 19 de la bitácora); consultas 4 y 5 nuevas. La consulta 3 queda en un
-- comentario hasta que se vuelva a crear el índice espacial, al terminar
-- las cuatro provincias: sin él, SDO_FILTER recorrería toda la tabla.
--
-- Ejecutar conectado como CARTO a FREEPDB1, con «Ejecutar script» (F5).
-- Solo consulta; no modifica nada. Tarda unos segundos.
-- =====================================================================

SET VERIFY OFF
DEFINE id_fichero = 21

-- 1. Forma de los no corregidos: perímetro en el huso de cada recinto y
--    anchura media, calculada como 2 × DN_SURFACE / perímetro (en una
--    figura alargada equivale a su anchura media; en un triángulo muy
--    estrecho, a la mitad de su altura).
WITH casos AS (
    SELECT r.dn_oid,
           r.uso_sigpac,
           r.dn_surface,
           r.geom,
           25800 + TRUNC(((SDO_GEOM.SDO_MIN_MBR_ORDINATE(r.geom, 1)
                           + SDO_GEOM.SDO_MAX_MBR_ORDINATE(r.geom, 1)) / 2
                          + 180) / 6) + 1 AS srid
      FROM incidencia_geom i
      JOIN recinto r ON r.campana = i.campana AND r.dn_oid = i.dn_oid
     WHERE r.id_fichero = &id_fichero
       AND i.resultado = 'NO_CORREGIDA'
), forma AS (
    SELECT dn_oid,
           uso_sigpac,
           srid,
           dn_surface,
           SDO_UTIL.GETNUMVERTICES(geom)                           AS vertices,
           SDO_GEOM.SDO_LENGTH(SDO_CS.TRANSFORM(geom, srid), 0.005) AS perimetro
      FROM casos
)
SELECT dn_oid,
       uso_sigpac,
       srid,
       vertices,
       dn_surface,
       ROUND(perimetro, 3)                                    AS perimetro_m,
       ROUND(2 * dn_surface / NULLIF(perimetro, 0) * 1000, 4) AS anchura_media_mm
  FROM forma
 ORDER BY dn_oid;

-- 2. Coordenadas de los no corregidos en el huso de cada recinto (metros),
--    para ver la figura: vértices repetidos o casi alineados.
WITH casos AS (
    SELECT r.dn_oid,
           r.geom,
           25800 + TRUNC(((SDO_GEOM.SDO_MIN_MBR_ORDINATE(r.geom, 1)
                           + SDO_GEOM.SDO_MAX_MBR_ORDINATE(r.geom, 1)) / 2
                          + 180) / 6) + 1 AS srid
      FROM incidencia_geom i
      JOIN recinto r ON r.campana = i.campana AND r.dn_oid = i.dn_oid
     WHERE r.id_fichero = &id_fichero
       AND i.resultado = 'NO_CORREGIDA'
)
SELECT dn_oid,
       srid,
       DBMS_LOB.SUBSTR(SDO_UTIL.TO_WKTGEOMETRY(SDO_CS.TRANSFORM(geom, srid)), 4000, 1) AS wkt_utm
  FROM casos
 ORDER BY dn_oid;

-- 3. Recintos con los que se toca cada no corregido. Necesita el índice
--    espacial: quite las marcas de comentario cuando se haya vuelto a
--    crear. La relación exacta se calcula con la línea que devuelve
--    RECTIFY_GEOMETRY, que sí es válida: TOUCH si queda en el borde del
--    vecino (astilla entre dos recintos), CONTAINS si queda dentro (solape).
/*
SELECT no_corregido, vecino, uso_vecino, relacion
  FROM (SELECT s.dn_oid     AS no_corregido,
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
           AND s.id_fichero = &id_fichero
           AND v.campana = s.campana AND v.dn_oid <> s.dn_oid
           AND SDO_FILTER(v.geom, s.geom) = 'TRUE')
 WHERE relacion <> 'DISJOINT'
 ORDER BY no_corregido, vecino;
*/

-- 4. Corregidos fuera del umbral del criterio (c): datos de la corrección.
SELECT r.dn_oid,
       r.provincia || '-' || r.municipio || '-' || r.agregado || '-' || r.zona || '-'
           || r.poligono || '-' || r.parcela || '-' || r.recinto AS referencia,
       r.uso_sigpac,
       i.correccion,
       SUBSTR(i.error_original, 1, 60)          AS error_original,
       SDO_UTIL.GETNUMVERTICES(i.geom_original) AS vertices_original,
       SDO_UTIL.GETNUMVERTICES(r.geom)          AS vertices_corregida,
       r.dn_surface,
       r.sup_geom,
       ROUND(r.sup_geom - r.dn_surface, 4)      AS dif_m2
  FROM incidencia_geom i
  JOIN recinto r ON r.campana = i.campana AND r.dn_oid = i.dn_oid
 WHERE r.id_fichero = &id_fichero
   AND i.resultado = 'CORREGIDA'
   AND ABS(r.sup_geom - r.dn_surface) > GREATEST(1, 0.001 * r.dn_surface)
 ORDER BY r.dn_oid;

-- 5. Geometría original y corregida de esos recintos, en el huso de cada
--    uno (metros), para reconstruir la corrección y calcular la superficie
--    de la original.
WITH casos AS (
    SELECT r.dn_oid,
           i.geom_original,
           r.geom,
           25800 + TRUNC(((SDO_GEOM.SDO_MIN_MBR_ORDINATE(r.geom, 1)
                           + SDO_GEOM.SDO_MAX_MBR_ORDINATE(r.geom, 1)) / 2
                          + 180) / 6) + 1 AS srid
      FROM incidencia_geom i
      JOIN recinto r ON r.campana = i.campana AND r.dn_oid = i.dn_oid
     WHERE r.id_fichero = &id_fichero
       AND i.resultado = 'CORREGIDA'
       AND ABS(r.sup_geom - r.dn_surface) > GREATEST(1, 0.001 * r.dn_surface)
)
SELECT dn_oid,
       srid,
       'original' AS geometria,
       DBMS_LOB.SUBSTR(SDO_UTIL.TO_WKTGEOMETRY(SDO_CS.TRANSFORM(geom_original, srid)), 4000, 1) AS wkt_utm
  FROM casos
UNION ALL
SELECT dn_oid,
       srid,
       'corregida',
       DBMS_LOB.SUBSTR(SDO_UTIL.TO_WKTGEOMETRY(SDO_CS.TRANSFORM(geom, srid)), 4000, 1)
  FROM casos
 ORDER BY 1, 3 DESC;
