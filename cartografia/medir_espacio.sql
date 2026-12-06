-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- medir_espacio.sql
-- Espacio ocupado por el esquema CARTO, con el índice espacial ya creado,
-- y datos de las geometrías para estimar si Andalucía cabe en CARTO_DATA
-- (máximo 8 GB) y en el límite de 12 GB de la edición Free (RNF5).
--
-- Ejecutar conectado como CARTO a FREEPDB1. Solo consulta; no modifica
-- nada. La consulta 4 recorre todas las geometrías (uno o dos minutos).
-- =====================================================================

-- 1. Detalle por segmento. Cada segmento se asigna a su objeto: los LOB
--    (ordenadas de las geometrías grandes) y los índices, a su tabla; la
--    tabla del índice espacial (MDRT_...$) y su LOB, al índice espacial.
WITH segmento AS (
    SELECT s.segment_name, s.segment_type, s.bytes,
           COALESCE(
               (SELECT l.table_name FROM user_lobs l
                 WHERE s.segment_name IN (l.segment_name, l.index_name)),
               (SELECT i.table_name FROM user_indexes i
                 WHERE i.index_name = s.segment_name),
               s.segment_name) AS tabla
      FROM user_segments s
),
asignado AS (
    SELECT NVL((SELECT 'Índice espacial ' || x.index_name
                  FROM user_sdo_index_info x
                 WHERE x.sdo_index_table = g.tabla),
               'Tabla ' || g.tabla) AS objeto,
           g.segment_name, g.segment_type, g.bytes
      FROM segmento g
)
SELECT objeto, segment_name, segment_type,
       ROUND(bytes / 1024 / 1024, 1) AS mib
  FROM asignado
 ORDER BY objeto, bytes DESC;

-- 2. Total por objeto y total del esquema. La columna resultado no puede
--    llamarse OBJETO: en ORDER BY, Oracle tomaría GROUPING(objeto) por el
--    alias y daría ORA-00979.
WITH segmento AS (
    SELECT s.segment_name, s.bytes,
           COALESCE(
               (SELECT l.table_name FROM user_lobs l
                 WHERE s.segment_name IN (l.segment_name, l.index_name)),
               (SELECT i.table_name FROM user_indexes i
                 WHERE i.index_name = s.segment_name),
               s.segment_name) AS tabla
      FROM user_segments s
),
asignado AS (
    SELECT NVL((SELECT 'Índice espacial ' || x.index_name
                  FROM user_sdo_index_info x
                 WHERE x.sdo_index_table = g.tabla),
               'Tabla ' || g.tabla) AS objeto,
           g.bytes
      FROM segmento g
)
SELECT CASE WHEN GROUPING(objeto) = 1 THEN 'TOTAL' ELSE objeto END AS objeto_o_total,
       ROUND(SUM(bytes) / 1024 / 1024, 1) AS mib
  FROM asignado
 GROUP BY ROLLUP (objeto)
 ORDER BY GROUPING(objeto), SUM(bytes) DESC;

-- 3. Papelera de reciclaje: objetos borrados que siguen ocupando espacio
--    (aparecen también en la consulta 1 con nombres BIN$...).
--    Lo normal es que no devuelva filas.
SELECT original_name, type, droptime
  FROM user_recyclebin
 ORDER BY droptime;

-- 4. Vértices por recinto (GETNUMVERTICES cuenta también el vértice que
--    cierra cada anillo, que se almacena igual que los demás).
SELECT COUNT(*)              AS recintos,
       SUM(v)                AS vertices,
       ROUND(AVG(v), 2)      AS media,
       MEDIAN(v)             AS mediana,
       MAX(v)                AS maximo
  FROM (SELECT SDO_UTIL.GETNUMVERTICES(geom) AS v FROM recinto);

-- 5. Tamaño interno medio de cada coordenada (tipo NUMBER), en una
--    muestra del 1 % de los recintos con semilla fija, para que la
--    medida pueda repetirse.
SELECT COUNT(*)                               AS ordenadas,
       ROUND(AVG(VSIZE(o.column_value)), 2)   AS bytes_por_ordenada
  FROM recinto SAMPLE (1) SEED (2025) r,
       TABLE(r.geom.sdo_ordinates) o;
