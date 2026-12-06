-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- 05_carto_vistas.sql
-- Vistas del esquema CARTO previstas en el apartado 4.4.3 del capítulo 4:
--   CONTROL_SUPERFICIE  diferencia entre la superficie calculada y
--                       DN_SURFACE de cada recinto (control de integridad
--                       de la carga, criterio (c) del OE1).
--   RECINTO_AUDITABLE   recintos sobre los que trabajan el generador de
--                       declaraciones sintéticas, la auditoría y las vistas
--                       del visor, con la superficie de referencia.
--                       Excluye los recintos cuya geometría no pudo
--                       corregirse (decisión del autor, 18/11/2026).
--
-- Ejecutar conectado como CARTO a FREEPDB1, después de VALIDAR_RECINTOS y
-- CALCULAR_SUPERFICIES. Se puede repetir (CREATE OR REPLACE).
-- Solo usa sintaxis disponible también en Oracle 19c (requisito RNF6).
-- =====================================================================

-- 1. Control de superficies. Umbral de la Tabla 4: la diferencia no debe
--    superar el mayor de dos valores, 1 m² o el 0,1 % de DN_SURFACE.
CREATE OR REPLACE VIEW control_superficie AS
SELECT r.campana,
       r.provincia,
       r.dn_oid,
       r.dn_surface,
       r.sup_geom,
       r.sup_geom - r.dn_surface                                    AS dif_abs_m2,
       100 * (r.sup_geom - r.dn_surface) / NULLIF(r.dn_surface, 0)  AS dif_rel_pct,
       CASE
           WHEN r.sup_geom IS NULL THEN 'SIN_SUPERFICIE'
           WHEN ABS(r.sup_geom - r.dn_surface)
                <= GREATEST(1, 0.001 * r.dn_surface) THEN 'CUMPLE'
           ELSE 'NO_CUMPLE'
       END                                                          AS criterio_c
  FROM recinto r;

COMMENT ON TABLE control_superficie IS
    'Control de integridad de la carga: diferencia entre la superficie calculada por el gestor (SUP_GEOM) y DN_SURFACE en cada recinto, frente al umbral del criterio (c) del OE1.';
COMMENT ON COLUMN control_superficie.dif_abs_m2 IS
    'SUP_GEOM menos DN_SURFACE, en metros cuadrados. Nula si el recinto no tiene superficie calculada.';
COMMENT ON COLUMN control_superficie.dif_rel_pct IS
    'Diferencia relativa respecto de DN_SURFACE, en tanto por ciento.';
COMMENT ON COLUMN control_superficie.criterio_c IS
    'CUMPLE si la diferencia no supera el mayor de 1 m² o el 0,1 % de DN_SURFACE, NO_CUMPLE en otro caso y SIN_SUPERFICIE si el recinto no tiene superficie calculada (geometría no corregida).';

-- 2. Recintos auditables, con la superficie de referencia del apartado 4.4.3:
--    SUP_GEOM × CSP / 100 si el recinto tiene coeficiente asignado, o
--    SUP_GEOM si no lo tiene. Quedan fuera los recintos registrados como
--    NO_CORREGIDA en INCIDENCIA_GEOM y, por seguridad, los que aún no
--    tienen superficie calculada.
CREATE OR REPLACE VIEW recinto_auditable AS
SELECT r.campana,
       r.dn_oid,
       r.provincia,
       r.municipio,
       r.agregado,
       r.zona,
       r.poligono,
       r.parcela,
       r.recinto,
       r.uso_sigpac,
       r.region,
       r.incidencias,
       r.pendiente_media,
       r.altitud,
       r.csp,
       r.coef_regadio,
       r.dn_surface,
       r.sup_geom,
       CASE
           WHEN r.csp IS NULL THEN r.sup_geom
           ELSE r.sup_geom * r.csp / 100
       END                    AS sup_referencia,
       r.geom,
       r.id_fichero
  FROM recinto r
 WHERE r.sup_geom IS NOT NULL
   AND NOT EXISTS (SELECT 1
                     FROM incidencia_geom i
                    WHERE i.campana   = r.campana
                      AND i.dn_oid    = r.dn_oid
                      AND i.resultado = 'NO_CORREGIDA');

COMMENT ON TABLE recinto_auditable IS
    'Recintos con geometría válida y superficie calculada, sobre los que trabajan el generador de declaraciones sintéticas, la auditoría y las vistas del visor. Excluye los recintos cuya geometría no pudo corregirse (INCIDENCIA_GEOM.RESULTADO = NO_CORREGIDA), que la auditoría informa como no auditables.';
COMMENT ON COLUMN recinto_auditable.sup_referencia IS
    'Superficie de referencia en metros cuadrados: SUP_GEOM × CSP / 100 si el recinto tiene coeficiente asignado, o SUP_GEOM si no lo tiene.';

-- 3. Comprobaciones.

-- 3.1. Criterio (c) a través de la vista.
--      Esperado en Córdoba: CUMPLE 776705; SIN_SUPERFICIE 7.
SELECT criterio_c, COUNT(*) AS n
  FROM control_superficie
 GROUP BY criterio_c
 ORDER BY criterio_c;

-- 3.2. Recintos auditables. Esperado en Córdoba: 776705 auditables y
--      ninguno sin superficie de referencia.
SELECT COUNT(*)                                                AS auditables,
       COUNT(csp)                                              AS con_csp,
       SUM(CASE WHEN sup_referencia IS NULL THEN 1 ELSE 0 END) AS sin_referencia
  FROM recinto_auditable;

-- 3.3. Recintos excluidos. Esperado: los 7 no corregidos.
SELECT r.dn_oid
  FROM recinto r
 WHERE NOT EXISTS (SELECT 1
                     FROM recinto_auditable a
                    WHERE a.campana = r.campana
                      AND a.dn_oid  = r.dn_oid)
 ORDER BY r.dn_oid;

-- 3.4. Consulta espacial a través de la vista. Esperado: los mismos 8
--      recintos que en 04_carto_indice.sql, en menos de un segundo. Si
--      tardara minutos, la vista no estaría usando el índice espacial.
SELECT a2.dn_oid, a2.uso_sigpac
  FROM recinto_auditable a1, recinto_auditable a2
 WHERE a1.dn_oid = 1471285255
   AND SDO_RELATE(a2.geom, a1.geom, 'mask=ANYINTERACT') = 'TRUE'
 ORDER BY a2.dn_oid;
