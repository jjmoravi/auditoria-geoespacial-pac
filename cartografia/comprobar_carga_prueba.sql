-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- comprobar_carga_prueba.sql
-- Comprobaciones de la carga de prueba de Córdoba
-- (python cargar_recintos.py ... --limite 1000), con el sentido de giro
-- ya convertido por el cargador a la convención de Oracle.
--
-- Ejecutar conectado como CARTO a FREEPDB1. Tolerancia: 0,005 m.
-- =====================================================================

-- 1. Recuento: recintos + rechazos = 1000.
SELECT (SELECT COUNT(*) FROM recinto)       AS recintos,
       (SELECT COUNT(*) FROM rechazo_carga) AS rechazos
FROM dual;

SELECT tipo_motivo, COUNT(*) AS n
FROM rechazo_carga
GROUP BY tipo_motivo
ORDER BY tipo_motivo;

-- 2. Validez de las geometrías tal como se cargaron.
--    No debe quedar ningún 13367 (orientación).
SELECT SUBSTR(SDO_GEOM.VALIDATE_GEOMETRY_WITH_CONTEXT(geom, 0.005), 1, 5) AS resultado,
       COUNT(*) AS n
FROM recinto
GROUP BY SUBSTR(SDO_GEOM.VALIDATE_GEOMETRY_WITH_CONTEXT(geom, 0.005), 1, 5)
ORDER BY n DESC;

--    Detalle de las geometrías no válidas (como máximo 20).
SELECT dn_oid, resultado
FROM (SELECT dn_oid,
             SDO_GEOM.VALIDATE_GEOMETRY_WITH_CONTEXT(geom, 0.005) AS resultado
      FROM recinto)
WHERE resultado <> 'TRUE'
ORDER BY dn_oid
FETCH FIRST 20 ROWS ONLY;

-- 3. Coordenadas del primer recinto, ahora recorrido en sentido antihorario.
--    Conserva el primer vértice; el segundo es el penúltimo del fichero:
--    POLYGON ((-4.79253312193055 37.4715761633412, -4.7925153053561 37.4715687730167,
--              -4.7925006001443 37.4715590826979, ...
SELECT SDO_UTIL.GETNUMVERTICES(geom) AS vertices,
       SDO_UTIL.TO_WKTGEOMETRY(geom)  AS wkt
FROM recinto
WHERE dn_oid = 1471285255;

-- 4. Superficie del primer recinto sin corrección previa.
--    Esperado: plana UTM 30N 5101,25018 (= DN_SURFACE); geodésica 5102,17986.
SELECT dn_surface,
       SDO_GEOM.SDO_AREA(SDO_CS.TRANSFORM(geom, 25830), 0.005) AS sup_utm30n,
       SDO_GEOM.SDO_AREA(geom, 0.005)                         AS sup_geodesica
FROM recinto
WHERE dn_oid = 1471285255;

-- 5. Diferencias de superficie frente a DN_SURFACE, por resultado de la
--    validación. Solo las geometrías no válidas pasan por RECTIFY_GEOMETRY.
WITH v AS (
    SELECT dn_surface, geom,
           SDO_GEOM.VALIDATE_GEOMETRY_WITH_CONTEXT(geom, 0.005) AS val
    FROM recinto),
s AS (
    SELECT CASE WHEN val = 'TRUE' THEN 'VALIDA' ELSE SUBSTR(val, 1, 5) END AS grupo,
           dn_surface,
           SDO_GEOM.SDO_AREA(
               SDO_CS.TRANSFORM(
                   CASE WHEN val = 'TRUE' THEN geom
                        ELSE SDO_UTIL.RECTIFY_GEOMETRY(geom, 0.005) END,
                   25830),
               0.005) AS sup
    FROM v)
SELECT grupo,
       COUNT(*)                                                           AS n,
       ROUND(MAX(ABS(sup - dn_surface)), 4)                               AS dif_max_m2,
       ROUND(AVG(ABS(sup - dn_surface)), 4)                               AS dif_media_m2,
       ROUND(MAX(ABS(sup - dn_surface) / NULLIF(dn_surface, 0)) * 100, 6) AS dif_rel_max_pct
FROM s
GROUP BY grupo
ORDER BY grupo;

-- 6. Registro del fichero: sigue EN_CURSO; contadores de anillos invertidos
--    (deben coincidir con los que muestra el cargador). Horas en Madrid.
SELECT id_fichero, estado,
       anillos_ext_invertidos, anillos_int_invertidos,
       inicio AT TIME ZONE 'Europe/Madrid' AS inicio_madrid
FROM fichero_carga;
