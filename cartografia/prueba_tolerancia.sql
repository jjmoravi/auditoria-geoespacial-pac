-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- prueba_tolerancia.sql (primera versión, 18/11/2026)
-- Cómo aplica Oracle la tolerancia al validar. Se valida la misma
-- geometría con 15 tolerancias, de 1 a 50 mm, sin modificar nada.
--
-- Responde a dos preguntas del registro de cambios (C4-05):
--   - si Oracle respeta en datos geodésicos las tolerancias menores de
--     5 cm: si así es, algún caso debe dar un resultado distinto con
--     5 mm y con 50 mm;
--   - a partir de qué distancia deja de ser válida cada geometría.
--
-- Casos, con las distancias medidas en la bitácora (sección 4):
--   A  1470944337 original (INCIDENCIA_GEOM): la vuelta del pasillo
--      está a 2,43 mm de la ida como mínimo (vértice a arista) y la
--      pareja de vértices más próxima, a 2,58 mm.
--   B  1470944337 corregida, parte 1: vértices 2 y 21 a 6,66 mm; un
--      vértice a 2,71 mm de una arista no contigua.
--   C  1470944337 corregida, completa.
--   D  1723282903, sin corregir: triángulo de 3,82 mm de altura; sus
--      vértices distan 11,2 mm como mínimo.
--   E  1736547214, sin corregir: triángulo de 0,117 mm de altura; dos
--      vértices consecutivos a 0,12 mm.
--   F  1736847786, sin corregir: triángulo de 4,25 mm de altura; sus
--      vértices distan 99 mm como mínimo.
--   G  1472386351, parte 1 (Córdoba); H  1501623617, parte 1 (Córdoba);
--   I  1471040259, parte 1 (Cádiz): triángulos casi sin superficie, de
--      6,8, 10,2 y 10,4 cm de perímetro, que Oracle admite con 5 mm
--      dentro de un multipolígono. Aquí se validan sueltos.
--
-- Ejecutar conectado como CARTO a FREEPDB1, con «Ejecutar script» (F5).
-- Solo consulta; tarda unos segundos.
-- =====================================================================

-- 1. Resultado de validar cada caso con cada tolerancia (en mm, en la
--    cabecera de cada columna): TRUE o el código de error.
WITH casos AS (
    SELECT 'A' AS caso, '1470944337 original' AS descripcion, i.geom_original AS g
      FROM incidencia_geom i
     WHERE i.dn_oid = 1470944337
    UNION ALL
    SELECT 'B', '1470944337 corregida, parte 1', SDO_UTIL.EXTRACT(r.geom, 1)
      FROM recinto r
     WHERE r.dn_oid = 1470944337
    UNION ALL
    SELECT 'C', '1470944337 corregida', r.geom
      FROM recinto r
     WHERE r.dn_oid = 1470944337
    UNION ALL
    SELECT 'D', '1723282903 sin corregir', r.geom
      FROM recinto r
     WHERE r.dn_oid = 1723282903
    UNION ALL
    SELECT 'E', '1736547214 sin corregir', r.geom
      FROM recinto r
     WHERE r.dn_oid = 1736547214
    UNION ALL
    SELECT 'F', '1736847786 sin corregir', r.geom
      FROM recinto r
     WHERE r.dn_oid = 1736847786
    UNION ALL
    SELECT 'G', '1472386351 parte 1', SDO_UTIL.EXTRACT(r.geom, 1)
      FROM recinto r
     WHERE r.dn_oid = 1472386351
    UNION ALL
    SELECT 'H', '1501623617 parte 1', SDO_UTIL.EXTRACT(r.geom, 1)
      FROM recinto r
     WHERE r.dn_oid = 1501623617
    UNION ALL
    SELECT 'I', '1471040259 parte 1', SDO_UTIL.EXTRACT(r.geom, 1)
      FROM recinto r
     WHERE r.dn_oid = 1471040259
), tolerancias AS (
    SELECT column_value AS tol
      FROM TABLE(SYS.ODCINUMBERLIST(0.001, 0.002, 0.0024, 0.0025, 0.0026, 0.0028, 0.003,
                                    0.004, 0.005, 0.006, 0.0066, 0.0067, 0.007, 0.01, 0.05))
)
SELECT *
  FROM (SELECT c.caso,
               c.descripcion,
               t.tol,
               SUBSTR(SDO_GEOM.VALIDATE_GEOMETRY_WITH_CONTEXT(c.g, t.tol), 1, 5) AS resultado
          FROM casos c
         CROSS JOIN tolerancias t)
 PIVOT (MAX(resultado) FOR tol IN (0.001  AS "1",   0.002  AS "2",   0.0024 AS "2,4",
                                   0.0025 AS "2,5", 0.0026 AS "2,6", 0.0028 AS "2,8",
                                   0.003  AS "3",   0.004  AS "4",   0.005  AS "5",
                                   0.006  AS "6",   0.0066 AS "6,6", 0.0067 AS "6,7",
                                   0.007  AS "7",   0.01   AS "10",  0.05   AS "50"))
 ORDER BY caso;

-- 2. Coordenadas en UTM (huso de cada recinto) de las partes G, H e I,
--    para medir sus distancias entre vértices.
WITH partes AS (
    SELECT r.dn_oid,
           SDO_UTIL.EXTRACT(r.geom, 1) AS g
      FROM recinto r
     WHERE r.dn_oid IN (1472386351, 1501623617, 1471040259)
), con_huso AS (
    SELECT dn_oid,
           g,
           25800 + TRUNC(((SDO_GEOM.SDO_MIN_MBR_ORDINATE(g, 1)
                           + SDO_GEOM.SDO_MAX_MBR_ORDINATE(g, 1)) / 2
                          + 180) / 6) + 1 AS srid
      FROM partes
)
SELECT dn_oid,
       srid,
       DBMS_LOB.SUBSTR(SDO_UTIL.TO_WKTGEOMETRY(SDO_CS.TRANSFORM(g, srid)), 4000, 1) AS wkt_utm
  FROM con_huso
 ORDER BY dn_oid;
