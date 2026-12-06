-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- diagnostico_correcciones.sql
-- Tipos de geometría que dejó RECTIFY_GEOMETRY y diferencias relativas de
-- superficie, tras el error ORA-13375 al crear el índice espacial.
--
-- Ejecutar conectado como CARTO a FREEPDB1, después de
--   DROP INDEX ix_recinto_geom FORCE;
-- =====================================================================

-- 1. Tipos de geometría en RECINTO (2003 polígono, 2007 multipolígono,
--    2004 colección).
SELECT r.geom.sdo_gtype AS gtype, COUNT(*) AS n
FROM recinto r
GROUP BY r.geom.sdo_gtype
ORDER BY gtype;

-- 2. Tipo resultante de la corrección, por error original.
SELECT SUBSTR(i.error_original, 1, 5) AS error,
       r.geom.sdo_gtype               AS gtype_corregida,
       COUNT(*)                       AS n
FROM incidencia_geom i
JOIN recinto r ON r.campana = i.campana AND r.dn_oid = i.dn_oid
GROUP BY SUBSTR(i.error_original, 1, 5), r.geom.sdo_gtype
ORDER BY error, gtype_corregida;

-- 3. Detalle de las geometrías que no son polígono ni multipolígono:
--    elementos de cada tipo y superficie.
SELECT r.dn_oid,
       SUBSTR(i.error_original, 1, 5)                              AS error,
       r.geom.sdo_gtype                                            AS gtype,
       SDO_UTIL.GETNUMELEM(r.geom)                                 AS elementos,
       REGEXP_COUNT(SDO_UTIL.TO_WKTGEOMETRY(r.geom), 'POLYGON')    AS poligonos,
       REGEXP_COUNT(SDO_UTIL.TO_WKTGEOMETRY(r.geom), 'LINESTRING') AS lineas,
       REGEXP_COUNT(SDO_UTIL.TO_WKTGEOMETRY(r.geom), 'POINT')      AS puntos,
       r.dn_surface,
       r.sup_geom
FROM recinto r
LEFT JOIN incidencia_geom i ON i.campana = r.campana AND i.dn_oid = r.dn_oid
WHERE r.geom.sdo_gtype NOT IN (2003, 2007)
ORDER BY r.dn_oid;

-- 4. Las 20 mayores diferencias relativas de superficie (las que superan
--    el 0,1 % cumplen el criterio c solo por el umbral de 1 m²).
SELECT r.dn_oid,
       r.geom.sdo_gtype AS gtype,
       r.dn_surface,
       r.sup_geom,
       ROUND(100 * ABS(r.sup_geom - r.dn_surface) / NULLIF(r.dn_surface, 0), 4) AS dif_rel_pct,
       (SELECT SUBSTR(i.error_original, 1, 5)
          FROM incidencia_geom i
         WHERE i.campana = r.campana AND i.dn_oid = r.dn_oid) AS error
FROM recinto r
WHERE ABS(r.sup_geom - r.dn_surface) > 0.001 * r.dn_surface
ORDER BY ABS(r.sup_geom - r.dn_surface) / NULLIF(r.dn_surface, 0) DESC NULLS LAST
FETCH FIRST 20 ROWS ONLY;

-- 5. Cuántos recintos superan el 0,1 % de diferencia relativa.
SELECT COUNT(*) AS n_dif_rel_mayor_0_1_pct
FROM recinto
WHERE ABS(sup_geom - dn_surface) > 0.001 * dn_surface;

-- 6. Duración efectiva de la carga de Córdoba (sin la espera por el bloqueo).
SELECT fin - inicio AS duracion
FROM fichero_carga
WHERE id_fichero = 1;

-- 7. Espacio ocupado, sin índice espacial.
SELECT segment_name, segment_type, ROUND(bytes / 1024 / 1024) AS mb
FROM user_segments
ORDER BY bytes DESC;
