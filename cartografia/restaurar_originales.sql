-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- restaurar_originales.sql
-- Deshace la corrección de geometrías del fichero 1 (Córdoba): devuelve a
-- RECINTO las geometrías originales guardadas en INCIDENCIA_GEOM y borra
-- esas incidencias, para repetir VALIDAR_RECINTOS con su segunda versión.
-- Añade además la columna INCIDENCIA_GEOM.CORRECCION, que necesita esa
-- segunda versión.
--
-- Ejecutar conectado como CARTO a FREEPDB1, con el índice espacial ya
-- eliminado (DROP INDEX ix_recinto_geom FORCE).
-- =====================================================================

-- 1. Geometrías originales de vuelta a RECINTO. Esperado: 20238 filas.
UPDATE recinto r
   SET r.geom = (SELECT i.geom_original
                   FROM incidencia_geom i
                  WHERE i.campana = r.campana AND i.dn_oid = r.dn_oid),
       r.sup_geom = NULL
 WHERE r.id_fichero = 1
   AND EXISTS (SELECT 1
                 FROM incidencia_geom i
                WHERE i.campana = r.campana AND i.dn_oid = r.dn_oid);

-- 2. Incidencias del fichero. Esperado: 20238 filas.
DELETE FROM incidencia_geom i
 WHERE EXISTS (SELECT 1
                 FROM recinto r
                WHERE r.campana = i.campana AND r.dn_oid = i.dn_oid
                  AND r.id_fichero = 1);

COMMIT;

-- 3. Comprobación: todas las geometrías vuelven a ser polígonos (2003).
--    Esperado: una sola fila, 2003 con 776712.
SELECT r.geom.sdo_gtype AS gtype, COUNT(*) AS n
FROM recinto r
GROUP BY r.geom.sdo_gtype;

-- 4. Columna nueva (la tabla ya no tiene filas de Córdoba).
ALTER TABLE incidencia_geom ADD (correccion VARCHAR2(20 CHAR));

ALTER TABLE incidencia_geom ADD CONSTRAINT ck_incidencia_geom_correccion
    CHECK (
        (resultado = 'CORREGIDA'    AND NVL(correccion, '-') IN ('RECTIFY', 'RECTIFY_POLIGONOS'))
        OR
        (resultado = 'NO_CORREGIDA' AND correccion IS NULL)
    );

COMMENT ON COLUMN incidencia_geom.error_posterior IS
    'Resultado de la validación tras SDO_UTIL.RECTIFY_GEOMETRY (TRUE si es válida), motivo por el que no quedó ningún polígono o mensaje de la excepción si la corrección falló.';
COMMENT ON COLUMN incidencia_geom.correccion IS
    'Corrección aplicada: RECTIFY si bastó SDO_UTIL.RECTIFY_GEOMETRY, RECTIFY_POLIGONOS si devolvió una colección y se conservaron solo sus polígonos. Nula si no se pudo corregir.';
