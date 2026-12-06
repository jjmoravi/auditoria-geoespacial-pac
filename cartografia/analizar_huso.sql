-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- analizar_huso.sql (primera versión, 18/11/2026)
-- Excepciones a la regla con la que CALCULAR_SUPERFICIES elige el huso:
-- el del centro del rectángulo envolvente de cada recinto (hallazgo 19).
--
-- Motivo, en Sevilla:
--   - en la muestra de comprobar_huso.sql, los municipios 5 y 21 tienen
--     cada uno un recinto en el que gana el huso del otro lado de 6° O;
--   - CALCULAR_SUPERFICIES da una diferencia máxima de 9,55 m² en un
--     recinto que no se corrigió (las mayores de los corregidos no pasan
--     de 2,31 m²).
--
-- 1. Todos los recintos sin incidencia de la franja de 6,05° a 5,95° O
--    (no una muestra) en los que el huso contrario al de la regla
--    reproduce mejor DN_SURFACE, con la longitud del centro del
--    rectángulo, sus extremos y la del centroide. EN_FRANJA es el número
--    de recintos examinados y EXCEPCIONES, el de filas. Si no devuelve
--    filas, no hay ninguna excepción en la franja.
-- 2. Los 10 recintos sin incidencia del fichero con mayor diferencia con
--    DN_SURFACE, con la superficie en los dos husos.
--
-- El centroide se calcula en EPSG:25830 y se pasa a EPSG:4258.
--
-- Ejecutar conectado como CARTO a FREEPDB1, con «Ejecutar script» (F5),
-- después de CALCULAR_SUPERFICIES. Solo consulta. La consulta 1 recorre
-- toda la franja: del orden de 2 o 3 minutos en Sevilla. Para Cádiz,
-- DEFINE 21 (Córdoba y Huelva no tienen recintos en la franja).
-- =====================================================================

SET VERIFY OFF
DEFINE id_fichero = 61

-- 1. Excepciones en toda la franja de 6,05° a 5,95° O.
WITH franja AS (
    SELECT r.dn_oid,
           r.municipio,
           r.uso_sigpac,
           r.dn_surface,
           r.geom,
           SDO_GEOM.SDO_MIN_MBR_ORDINATE(r.geom, 1)                  AS lon_min,
           SDO_GEOM.SDO_MAX_MBR_ORDINATE(r.geom, 1)                  AS lon_max,
           SDO_GEOM.SDO_AREA(SDO_CS.TRANSFORM(r.geom, 25829), 0.005) AS a29,
           SDO_GEOM.SDO_AREA(SDO_CS.TRANSFORM(r.geom, 25830), 0.005) AS a30
      FROM recinto r
     WHERE r.id_fichero = &id_fichero
       AND (SDO_GEOM.SDO_MIN_MBR_ORDINATE(r.geom, 1)
            + SDO_GEOM.SDO_MAX_MBR_ORDINATE(r.geom, 1)) / 2 BETWEEN -6.05 AND -5.95
       AND NOT EXISTS (SELECT 1
                         FROM incidencia_geom i
                        WHERE i.campana = r.campana
                          AND i.dn_oid  = r.dn_oid)
), clasificada AS (
    SELECT f.*,
           (lon_min + lon_max) / 2                                     AS lon,
           CASE WHEN (lon_min + lon_max) / 2 < -6 THEN 29 ELSE 30 END   AS huso_regla,
           CASE WHEN ABS(a29 - dn_surface) < ABS(a30 - dn_surface) THEN 29
                WHEN ABS(a30 - dn_surface) < ABS(a29 - dn_surface) THEN 30
           END                                                         AS huso_ganador,
           COUNT(*) OVER ()                                            AS en_franja
      FROM franja f
)
SELECT dn_oid,
       municipio,
       uso_sigpac,
       ROUND(dn_surface, 2)                                  AS dn_surface,
       huso_regla,
       huso_ganador,
       ROUND(lon, 6)                                         AS lon_centro,
       ROUND(lon_min, 6)                                     AS lon_min,
       ROUND(lon_max, 6)                                     AS lon_max,
       ROUND(SDO_CS.TRANSFORM(SDO_GEOM.SDO_CENTROID(SDO_CS.TRANSFORM(geom, 25830), 0.005),
                              4258).sdo_point.x, 6)          AS lon_centroide,
       ROUND(a29 - dn_surface, 4)                            AS dif_29,
       ROUND(a30 - dn_surface, 4)                            AS dif_30,
       en_franja,
       COUNT(*) OVER ()                                      AS excepciones
  FROM clasificada
 WHERE huso_ganador <> huso_regla
 ORDER BY lon;

-- 2. Los 10 recintos sin incidencia con mayor diferencia con DN_SURFACE.
WITH mayores AS (
    SELECT r.dn_oid,
           r.municipio,
           r.uso_sigpac,
           r.dn_surface,
           r.sup_geom,
           r.geom
      FROM recinto r
     WHERE r.id_fichero = &id_fichero
       AND r.sup_geom IS NOT NULL
       AND NOT EXISTS (SELECT 1
                         FROM incidencia_geom i
                        WHERE i.campana = r.campana
                          AND i.dn_oid  = r.dn_oid)
     ORDER BY ABS(r.sup_geom - r.dn_surface) DESC
     FETCH FIRST 10 ROWS ONLY
)
SELECT dn_oid,
       municipio,
       uso_sigpac,
       SDO_UTIL.GETNUMVERTICES(geom)                                   AS vertices,
       ROUND(dn_surface, 2)                                            AS dn_surface,
       ROUND(sup_geom - dn_surface, 4)                                 AS dif_m2,
       ROUND(100 * (sup_geom - dn_surface) / dn_surface, 5)            AS dif_pct,
       ROUND((SDO_GEOM.SDO_MIN_MBR_ORDINATE(geom, 1)
              + SDO_GEOM.SDO_MAX_MBR_ORDINATE(geom, 1)) / 2, 6)        AS lon_centro,
       ROUND(SDO_GEOM.SDO_MIN_MBR_ORDINATE(geom, 1), 6)                AS lon_min,
       ROUND(SDO_GEOM.SDO_MAX_MBR_ORDINATE(geom, 1), 6)                AS lon_max,
       ROUND(SDO_CS.TRANSFORM(SDO_GEOM.SDO_CENTROID(SDO_CS.TRANSFORM(geom, 25830), 0.005),
                              4258).sdo_point.x, 6)                    AS lon_centroide,
       ROUND(SDO_GEOM.SDO_AREA(SDO_CS.TRANSFORM(geom, 25829), 0.005) - dn_surface, 4) AS dif_29,
       ROUND(SDO_GEOM.SDO_AREA(SDO_CS.TRANSFORM(geom, 25830), 0.005) - dn_surface, 4) AS dif_30
  FROM mayores
 ORDER BY ABS(sup_geom - dn_surface) DESC;
