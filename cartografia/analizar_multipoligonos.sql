-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- analizar_multipoligonos.sql (primera versión, 18/11/2026)
-- Partes de los multipolígonos que dejó la corrección, en todos los
-- ficheros cargados. Los GeoPackage del FEGA solo contienen polígonos,
-- así que todo multipolígono de RECINTO procede de VALIDAR_RECINTOS.
--
-- Para cada parte: vértices, superficie, perímetro y anchura media
-- (2 × superficie / perímetro; en una figura alargada equivale a su
-- anchura media), en la proyección UTM del huso de cada recinto
-- (EPSG:25829 al oeste de 6° O y EPSG:25830 al este; hallazgo 19).
-- Una parte con anchura media menor que la tolerancia (5 mm) es una
-- astilla que la validación admite.
--
-- Motivo: el recinto 1470944337 de Cádiz quedó como multipolígono válido
-- con una parte de 0,059 m² y 2,7 mm de anchura máxima, resto de un
-- pasillo que la corrección eliminó (bitácora, sección 4).
--
-- Ejecutar conectado como CARTO a FREEPDB1, con «Ejecutar script» (F5).
-- Solo consulta; no modifica nada; no necesita el índice espacial.
-- =====================================================================

-- 1. Resumen por fichero: multipolígonos, partes y partes más estrechas
--    que la tolerancia.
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
           mp.dn_oid,
           n.parte,
           SDO_CS.TRANSFORM(SDO_UTIL.EXTRACT(mp.geom, n.parte), mp.srid) AS g
      FROM mp
      JOIN n ON n.parte <= SDO_UTIL.GETNUMELEM(mp.geom)
), medidas AS (
    SELECT id_fichero,
           dn_oid,
           parte,
           SDO_GEOM.SDO_AREA(g, 0.005)   AS superficie,
           SDO_GEOM.SDO_LENGTH(g, 0.005) AS perimetro
      FROM partes
)
SELECT id_fichero,
       COUNT(DISTINCT dn_oid) AS multipoligonos,
       COUNT(*)               AS partes,
       MAX(parte)             AS max_partes,
       COUNT(CASE WHEN 2 * superficie / NULLIF(perimetro, 0) < 0.005 THEN 1 END)
           AS partes_estrechas,
       COUNT(DISTINCT CASE WHEN 2 * superficie / NULLIF(perimetro, 0) < 0.005 THEN dn_oid END)
           AS recintos_con_estrechas,
       ROUND(SUM(CASE WHEN 2 * superficie / NULLIF(perimetro, 0) < 0.005 THEN superficie END), 6)
           AS superficie_estrechas_m2,
       ROUND(MAX(CASE WHEN 2 * superficie / NULLIF(perimetro, 0) < 0.005 THEN superficie END), 6)
           AS mayor_estrecha_m2
  FROM medidas
 GROUP BY id_fichero
 ORDER BY id_fichero;

-- 2. Recintos con alguna parte más estrecha que la tolerancia: todas sus
--    partes, con la corrección aplicada, el error original y las dos
--    superficies del recinto.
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
           n.parte,
           SDO_CS.TRANSFORM(SDO_UTIL.EXTRACT(mp.geom, n.parte), mp.srid) AS g
      FROM mp
      JOIN n ON n.parte <= SDO_UTIL.GETNUMELEM(mp.geom)
), medidas AS (
    SELECT id_fichero,
           campana,
           dn_oid,
           parte,
           SDO_UTIL.GETNUMVERTICES(g)    AS vertices,
           SDO_GEOM.SDO_AREA(g, 0.005)   AS superficie,
           SDO_GEOM.SDO_LENGTH(g, 0.005) AS perimetro
      FROM partes
)
SELECT m.id_fichero,
       m.dn_oid,
       m.parte,
       m.vertices,
       ROUND(m.superficie, 6)                                     AS superficie_m2,
       ROUND(m.perimetro, 3)                                      AS perimetro_m,
       ROUND(2 * m.superficie / NULLIF(m.perimetro, 0) * 1000, 3) AS anchura_media_mm,
       i.correccion,
       SUBSTR(i.error_original, 1, 5)                             AS error,
       r.dn_surface,
       r.sup_geom
  FROM medidas m
  JOIN recinto r         ON r.campana = m.campana AND r.dn_oid = m.dn_oid
  JOIN incidencia_geom i ON i.campana = m.campana AND i.dn_oid = m.dn_oid
 WHERE (m.campana, m.dn_oid) IN (SELECT campana, dn_oid
                                   FROM medidas
                                  WHERE 2 * superficie / NULLIF(perimetro, 0) < 0.005)
 ORDER BY m.id_fichero, m.dn_oid, m.parte;
