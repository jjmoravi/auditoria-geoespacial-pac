-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- 04_carto_indice.sql
-- Metadatos espaciales e índice espacial de RECINTO (paso 7 de la figura 8).
--
-- Ejecutar conectado como CARTO a FREEPDB1, después de cargar los recintos
-- y de ejecutar VALIDAR_RECINTOS y CALCULAR_SUPERFICIES.
--
-- Desde Oracle AI Database 26ai, si no hay metadatos, la creación del
-- índice los genera con una tolerancia de 0,05. Por eso se registran antes,
-- con la tolerancia del proyecto: 0,005 m.
-- Solo se usa sintaxis disponible también en Oracle 19c (requisito RNF6).
-- =====================================================================

-- 1. Metadatos: datos geodésicos ETRS89 (EPSG:4258); límites en grados y
--    tolerancia en metros.
DELETE FROM user_sdo_geom_metadata
 WHERE table_name = 'RECINTO' AND column_name = 'GEOM';

INSERT INTO user_sdo_geom_metadata (table_name, column_name, diminfo, srid)
VALUES ('RECINTO', 'GEOM',
        MDSYS.SDO_DIM_ARRAY(
            MDSYS.SDO_DIM_ELEMENT('Longitud', -180, 180, 0.005),
            MDSYS.SDO_DIM_ELEMENT('Latitud',   -90,  90, 0.005)),
        4258);
COMMIT;

-- 2. Índice espacial. layer_gtype=MULTIPOLYGON admite polígonos y
--    multipolígonos; el gestor rechazará cualquier otro tipo de geometría.
--    Para repetir el script: DROP INDEX ix_recinto_geom;
CREATE INDEX ix_recinto_geom ON recinto (geom)
    INDEXTYPE IS MDSYS.SPATIAL_INDEX_V2
    PARAMETERS ('layer_gtype=MULTIPOLYGON');

-- 3. Comprobaciones.
SELECT table_name, column_name, srid,
       t.sdo_dimname, t.sdo_lb, t.sdo_ub, t.sdo_tolerance
FROM user_sdo_geom_metadata m, TABLE(m.diminfo) t
WHERE m.table_name = 'RECINTO';

-- Esperado: VALID, VALID, VALID.
SELECT index_name, status, domidx_status, domidx_opstatus
FROM user_indexes
WHERE index_name = 'IX_RECINTO_GEOM';

-- Prueba con el índice: recintos que tocan al 1471285255
-- (él mismo y sus vecinos).
SELECT r2.dn_oid, r2.uso_sigpac
FROM recinto r1, recinto r2
WHERE r1.dn_oid = 1471285255
  AND SDO_RELATE(r2.geom, r1.geom, 'mask=ANYINTERACT') = 'TRUE'
ORDER BY r2.dn_oid;
