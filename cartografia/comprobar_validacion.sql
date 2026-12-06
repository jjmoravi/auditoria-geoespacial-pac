-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- comprobar_validacion.sql (tercera versión)
-- Comprobaciones de un fichero tras VALIDAR_RECINTOS y
-- CALCULAR_SUPERFICIES (criterios b y c del OE1).
--
-- Tercera versión (18/11/2026): todas las consultas se limitan al fichero
-- indicado en la línea DEFINE, porque RECINTO e INCIDENCIA_GEOM ya tienen
-- varias provincias. La consulta 7, nueva, resume el criterio (c) con la
-- vista CONTROL_SUPERFICIE.
--
-- Ejecutar conectado como CARTO a FREEPDB1, con «Ejecutar script» (F5),
-- después de CALCULAR_SUPERFICIES. Solo consulta; no modifica nada.
-- Tolerancia: 0,005 m. La consulta 2 valida todas las geometrías del
-- fichero (unos 40 s en Cádiz).
-- =====================================================================

SET VERIFY OFF
DEFINE id_fichero = 21

-- 1. Incidencias del fichero por resultado, corrección aplicada y error
--    original (Tabla 16).
SELECT i.resultado,
       i.correccion,
       SUBSTR(i.error_original, 1, 5) AS error,
       COUNT(*)                       AS n
  FROM incidencia_geom i
  JOIN recinto r ON r.campana = i.campana AND r.dn_oid = i.dn_oid
 WHERE r.id_fichero = &id_fichero
 GROUP BY i.resultado, i.correccion, SUBSTR(i.error_original, 1, 5)
 ORDER BY i.resultado, i.correccion, error;

-- 2. Validez de las geometrías del fichero tras la corrección.
--    Todas TRUE, salvo las que quedaron NO_CORREGIDA (criterio b).
SELECT SUBSTR(SDO_GEOM.VALIDATE_GEOMETRY_WITH_CONTEXT(geom, 0.005), 1, 5) AS resultado,
       COUNT(*) AS n
  FROM recinto
 WHERE id_fichero = &id_fichero
 GROUP BY SUBSTR(SDO_GEOM.VALIDATE_GEOMETRY_WITH_CONTEXT(geom, 0.005), 1, 5)
 ORDER BY n DESC;

-- 3. Tipos de geometría: solo 2003 (polígono) y 2007 (multipolígono).
SELECT r.geom.sdo_gtype AS gtype, COUNT(*) AS n
  FROM recinto r
 WHERE r.id_fichero = &id_fichero
 GROUP BY r.geom.sdo_gtype
 ORDER BY gtype;

-- 4. Efecto de la corrección en los recintos corregidos del fichero (como
--    máximo 50): vértices eliminados y diferencia de la superficie con
--    DN_SURFACE.
SELECT i.dn_oid,
       i.correccion,
       SDO_UTIL.GETNUMVERTICES(i.geom_original) AS vertices_original,
       SDO_UTIL.GETNUMVERTICES(r.geom)          AS vertices_corregida,
       r.dn_surface,
       r.sup_geom,
       ROUND(r.sup_geom - r.dn_surface, 4)      AS dif_m2
  FROM incidencia_geom i
  JOIN recinto r ON r.campana = i.campana AND r.dn_oid = i.dn_oid
 WHERE r.id_fichero = &id_fichero
   AND i.resultado = 'CORREGIDA'
 ORDER BY ABS(r.sup_geom - r.dn_surface) DESC
 FETCH FIRST 50 ROWS ONLY;

-- 5. Recintos del fichero fuera del umbral del criterio (c), o sin
--    superficie (como máximo 50). Se analizan uno a uno.
SELECT dn_oid, dn_surface, sup_geom, ROUND(sup_geom - dn_surface, 4) AS dif_m2
  FROM recinto
 WHERE id_fichero = &id_fichero
   AND (sup_geom IS NULL
        OR ABS(sup_geom - dn_surface) > GREATEST(1, 0.001 * dn_surface))
 ORDER BY dn_oid
 FETCH FIRST 50 ROWS ONLY;

-- 6. Recintos del fichero que no se pudieron corregir, con su referencia
--    SIGPAC, para el análisis uno a uno.
SELECT r.dn_oid,
       r.provincia || '-' || r.municipio || '-' || r.agregado || '-' || r.zona || '-'
           || r.poligono || '-' || r.parcela || '-' || r.recinto AS referencia,
       r.uso_sigpac,
       r.dn_surface,
       SDO_UTIL.GETNUMVERTICES(r.geom)   AS vertices,
       SUBSTR(i.error_original, 1, 60)   AS error_original,
       SUBSTR(i.error_posterior, 1, 80)  AS error_posterior
  FROM incidencia_geom i
  JOIN recinto r ON r.campana = i.campana AND r.dn_oid = i.dn_oid
 WHERE r.id_fichero = &id_fichero
   AND i.resultado = 'NO_CORREGIDA'
 ORDER BY r.dn_oid;

-- 7. Criterio (c) del OE1 a través de la vista CONTROL_SUPERFICIE.
SELECT c.criterio_c, COUNT(*) AS n
  FROM control_superficie c
 WHERE (c.campana, c.provincia) IN (SELECT f.campana, f.provincia
                                      FROM fichero_carga f
                                     WHERE f.id_fichero = &id_fichero)
 GROUP BY c.criterio_c
 ORDER BY c.criterio_c;
