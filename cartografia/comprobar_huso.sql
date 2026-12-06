-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- comprobar_huso.sql
-- Huso UTM en el que el FEGA calcula DN_SURFACE en un fichero de las
-- provincias occidentales. En Córdoba, DN_SURFACE es la superficie plana en
-- ETRS89 / UTM 30N (EPSG:25830; hallazgo 1 de la bitácora); en Cádiz,
-- Huelva y Sevilla, parte de los recintos queda al oeste del meridiano
-- 6° O, que separa los husos 29 y 30.
--
-- Compara DN_SURFACE con la superficie calculada en los dos husos
-- (EPSG:25829 y EPSG:25830) en una muestra del 5 % de los recintos, con
-- semilla fija para que pueda repetirse, y cuenta cuál se acerca más:
--   - si el FEGA usa un solo huso para toda la provincia, ganará el mismo
--     a los dos lados de 6° O;
--   - si usa el del lugar de cada recinto, ganará el 29 al oeste y el 30
--     al este;
--   - si lo asigna por municipio, se verá en la consulta 2.
-- A 6° O los dos husos deforman igual, porque el meridiano está a 3° del
-- central de cada uno; cerca de él las dos superficies casi coinciden y la
-- comparación apenas distingue en los recintos pequeños. Por eso la
-- consulta 1 separa una franja de 0,05° a cada lado.
-- Excluye los recintos con incidencia geométrica, cuya geometría pudo
-- cambiar al corregirla. La longitud de cada recinto es la del centro de
-- su rectángulo envolvente.
--
-- Ejecutar conectado como CARTO a FREEPDB1, con «Ejecutar script» (F5),
-- después de VALIDAR_RECINTOS y antes de CALCULAR_SUPERFICIES. Solo
-- consulta; no modifica nada. Para otro fichero, cambie el número de la
-- línea DEFINE. Cada consulta tarda del orden de medio minuto.
-- =====================================================================

SET VERIFY OFF
DEFINE id_fichero = 21

-- 1. Huso que mejor reproduce DN_SURFACE, por franja de longitud.
--    Diferencias con DN_SURFACE en m² y en valor absoluto.
WITH muestra AS (
    SELECT r.dn_surface,
           (SDO_GEOM.SDO_MIN_MBR_ORDINATE(r.geom, 1)
            + SDO_GEOM.SDO_MAX_MBR_ORDINATE(r.geom, 1)) / 2           AS lon,
           SDO_GEOM.SDO_AREA(SDO_CS.TRANSFORM(r.geom, 25829), 0.005) AS a29,
           SDO_GEOM.SDO_AREA(SDO_CS.TRANSFORM(r.geom, 25830), 0.005) AS a30
      FROM recinto SAMPLE (5) SEED (2025) r
     WHERE r.id_fichero = &id_fichero
       AND NOT EXISTS (SELECT 1
                         FROM incidencia_geom i
                        WHERE i.campana = r.campana
                          AND i.dn_oid  = r.dn_oid)
), clasificada AS (
    SELECT CASE
               WHEN lon < -6.05  THEN '1. Oeste de 6,05° O'
               WHEN lon <= -5.95 THEN '2. Entre 6,05° y 5,95° O'
               ELSE '3. Este de 5,95° O'
           END                    AS franja,
           lon,
           ABS(a29 - dn_surface)  AS d29,
           ABS(a30 - dn_surface)  AS d30
      FROM muestra
)
SELECT franja,
       COUNT(*)                                      AS recintos,
       SUM(CASE WHEN d29 < d30 THEN 1 ELSE 0 END)    AS gana_29,
       SUM(CASE WHEN d30 < d29 THEN 1 ELSE 0 END)    AS gana_30,
       ROUND(MEDIAN(d29), 4)                         AS mediana_dif_29,
       ROUND(MEDIAN(d30), 4)                         AS mediana_dif_30,
       ROUND(PERCENTILE_CONT(0.99) WITHIN GROUP (ORDER BY LEAST(d29, d30)), 4)
                                                     AS p99_dif_ganador,
       ROUND(MAX(LEAST(d29, d30)), 4)                AS max_dif_ganador,
       ROUND(MIN(lon), 3)                            AS lon_min,
       ROUND(MAX(lon), 3)                            AS lon_max
  FROM clasificada
 GROUP BY franja
 ORDER BY franja;

-- 2. Lo mismo por municipio, de oeste a este, para ver si el huso se
--    asigna por municipio: en ese caso, todos los recintos de un municipio
--    tendrían el mismo ganador aunque quedaran a los dos lados de 6° O.
WITH muestra AS (
    SELECT r.municipio,
           r.dn_surface,
           (SDO_GEOM.SDO_MIN_MBR_ORDINATE(r.geom, 1)
            + SDO_GEOM.SDO_MAX_MBR_ORDINATE(r.geom, 1)) / 2           AS lon,
           SDO_GEOM.SDO_AREA(SDO_CS.TRANSFORM(r.geom, 25829), 0.005) AS a29,
           SDO_GEOM.SDO_AREA(SDO_CS.TRANSFORM(r.geom, 25830), 0.005) AS a30
      FROM recinto SAMPLE (5) SEED (2025) r
     WHERE r.id_fichero = &id_fichero
       AND NOT EXISTS (SELECT 1
                         FROM incidencia_geom i
                        WHERE i.campana = r.campana
                          AND i.dn_oid  = r.dn_oid)
)
SELECT municipio,
       COUNT(*)                                                                    AS recintos,
       SUM(CASE WHEN lon < -6 THEN 1 ELSE 0 END)                                   AS al_oeste_de_6,
       SUM(CASE WHEN ABS(a29 - dn_surface) < ABS(a30 - dn_surface) THEN 1 ELSE 0 END) AS gana_29,
       SUM(CASE WHEN ABS(a30 - dn_surface) < ABS(a29 - dn_surface) THEN 1 ELSE 0 END) AS gana_30,
       ROUND(MIN(lon), 3)                                                          AS lon_min,
       ROUND(MAX(lon), 3)                                                          AS lon_max
  FROM muestra
 GROUP BY municipio
 ORDER BY AVG(lon);
