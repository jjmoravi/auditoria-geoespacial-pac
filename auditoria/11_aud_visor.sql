-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- 11_aud_visor.sql (tercera versión, 05/12/2026)
-- Esquema AUD: vistas materializadas del visor (apartado 4.6.4).
-- Segunda versión: MV_OCUPACION toma la generación de la vista
-- GENERACION_CARGADA (10_aud_vistas.sql, segunda versión), porque la
-- primera, con una subconsulta escalar en la lista de selección, falló
-- con ORA-22818. Tercera versión: restricción de clave primaria en cada
-- vista materializada, sobre su índice único, porque QGIS solo reconoce
-- como clave una restricción de clave primaria y, sin ella, identifica
-- los objetos por su ROWID, que cambia en cada actualización completa.
-- El script puede volver a ejecutarse entero: borra antes lo que
-- hubiera creado.
--
-- Ejecutar conectado como AUD a FREEPDB1, con «Ejecutar script» (F5),
-- después de 10_aud_vistas.sql y antes de 12_aud_auditoria.sql (el
-- paquete consulta MV_OCUPACION). Guardar con codificación UTF-8.
--
-- Tres vistas materializadas, que se actualizan de forma completa y bajo
-- demanda (REFRESH COMPLETE ON DEMAND) cuando lo pide el paquete de
-- auditoría:
--   MV_ALERTA     alertas T2, T3 y T4 de la última ejecución, con la
--                 geometría de su recinto;
--   MV_ALERTA_T1  alertas T1 de la última ejecución, sin geometría (citan
--                 un recinto que no existe), para consultarlas como tabla;
--   MV_OCUPACION  ocupación de cada recinto auditable con líneas, con su
--                 geometría.
-- Cada una tiene una columna de identificador único con su índice y su
-- restricción de clave primaria; las
-- dos con geometría, además, metadatos espaciales e índice espacial
-- (SPATIAL_INDEX_V2), como RECINTO.
--
-- Se crean vacías si aún no hay ninguna ejecución. El paquete las
-- actualiza al final de cada ejecución: las de alertas, siempre;
-- MV_OCUPACION, solo cuando cambia la generación cargada, porque no
-- depende de la tolerancia.
--
-- Solo sintaxis disponible también en Oracle 19c (requisito RNF6).
-- =====================================================================


-- =====================================================================
-- 0. Si se vuelve a ejecutar el script: borrar lo creado antes. Los
--    errores de «no existe» (ORA-12003 y ORA-01418) se ignoran.
-- =====================================================================

BEGIN
    FOR v IN (SELECT mview_name FROM user_mviews
               WHERE mview_name IN ('MV_ALERTA', 'MV_ALERTA_T1', 'MV_OCUPACION')) LOOP
        EXECUTE IMMEDIATE 'DROP MATERIALIZED VIEW aud.' || v.mview_name;
    END LOOP;
END;
/

DELETE FROM user_sdo_geom_metadata
 WHERE table_name IN ('MV_ALERTA', 'MV_OCUPACION');
COMMIT;


-- =====================================================================
-- 1. MV_ALERTA: alertas T2, T3 y T4 de la última ejecución completa
--    sobre la generación cargada, con la geometría del recinto.
--    En T3 (por recinto), la superficie declarada es la suma de las
--    líneas del recinto, y GRUPO_DECLARADO queda vacío.
-- =====================================================================

CREATE MATERIALIZED VIEW aud.mv_alerta
    BUILD IMMEDIATE
    REFRESH COMPLETE ON DEMAND
AS
SELECT a.n_alerta                                       AS id_alerta,
       a.id_ejecucion,
       e.tipo_tolerancia,
       e.tolerancia,
       a.tipo,
       a.campana,
       a.id_linea,
       a.dn_oid,
       r.provincia,
       r.municipio,
       r.agregado,
       r.zona,
       r.poligono,
       r.parcela,
       r.recinto,
       r.uso_sigpac,
       l.grupo_declarado,
       CASE WHEN a.tipo = 'T3' THEN o.suma_declarada_m2
            ELSE l.sup_declarada_ha * 10000
       END / 10000                                      AS sup_declarada_ha,
       o.lineas                                         AS lineas_recinto,
       ra.sup_referencia / 10000                        AS sup_referencia_ha,
       a.exceso,
       a.importe,
       r.geom
  FROM aud.alerta a
  JOIN aud.ultima_ejecucion e
    ON e.id_ejecucion = a.id_ejecucion
  JOIN carto.recinto r
    ON r.campana = a.campana AND r.dn_oid = a.dn_oid
  LEFT JOIN carto.recinto_auditable ra
    ON ra.campana = a.campana AND ra.dn_oid = a.dn_oid
  LEFT JOIN decl.linea l
    ON l.campana = a.campana AND l.id_linea = a.id_linea
  LEFT JOIN aud.ocupacion_recinto o
    ON o.campana = a.campana AND o.dn_oid = a.dn_oid
 WHERE a.tipo <> 'T1';

COMMENT ON MATERIALIZED VIEW aud.mv_alerta IS
    'Visor: alertas T2, T3 y T4 de la última ejecución, con la geometría del recinto (apartado 4.6.4).';


-- =====================================================================
-- 2. MV_ALERTA_T1: alertas T1 de la última ejecución, con la referencia
--    declarada.
-- =====================================================================

CREATE MATERIALIZED VIEW aud.mv_alerta_t1
    BUILD IMMEDIATE
    REFRESH COMPLETE ON DEMAND
AS
SELECT a.n_alerta            AS id_alerta,
       a.id_ejecucion,
       e.tipo_tolerancia,
       e.tolerancia,
       a.campana,
       a.id_linea,
       l.id_solicitud,
       l.provincia,
       l.municipio,
       l.agregado,
       l.zona,
       l.poligono,
       l.parcela,
       l.recinto,
       l.grupo_declarado,
       l.sup_declarada_ha,
       a.importe
  FROM aud.alerta a
  JOIN aud.ultima_ejecucion e
    ON e.id_ejecucion = a.id_ejecucion
  LEFT JOIN decl.linea l
    ON l.campana = a.campana AND l.id_linea = a.id_linea
 WHERE a.tipo = 'T1';

COMMENT ON MATERIALIZED VIEW aud.mv_alerta_t1 IS
    'Visor: alertas T1 de la última ejecución, sin geometría (apartado 4.6.4).';


-- =====================================================================
-- 3. MV_OCUPACION: ocupación de cada recinto auditable con líneas, con
--    su geometría y la generación de la que procede. La consulta de una
--    vista materializada no admite subconsultas escalares (ORA-22818): la
--    generación sale de GENERACION_CARGADA, que tiene siempre una fila.
-- =====================================================================

CREATE MATERIALIZED VIEW aud.mv_ocupacion
    BUILD IMMEDIATE
    REFRESH COMPLETE ON DEMAND
AS
SELECT o.dn_oid,
       g.id_generacion,
       o.campana,
       r.provincia,
       r.municipio,
       r.agregado,
       r.zona,
       r.poligono,
       r.parcela,
       r.recinto,
       r.uso_sigpac,
       o.lineas,
       o.suma_declarada_m2 / 10000       AS sup_declarada_ha,
       o.maxima_declarada_m2 / 10000     AS maxima_declarada_ha,
       o.sup_referencia_m2 / 10000       AS sup_referencia_ha,
       o.ocupacion,
       o.importe,
       r.geom
  FROM aud.ocupacion_recinto o
  JOIN carto.recinto r
    ON r.campana = o.campana AND r.dn_oid = o.dn_oid
 CROSS JOIN aud.generacion_cargada g;

COMMENT ON MATERIALIZED VIEW aud.mv_ocupacion IS
    'Visor: ocupación de cada recinto auditable con líneas, con su geometría (apartado 4.6.4).';


-- =====================================================================
-- 4. Identificadores únicos y claves primarias. DECL contiene una sola
--    generación y, por tanto, una sola campaña, así que DN_OID es único en
--    MV_OCUPACION; en las de alertas, el número de alerta es único dentro
--    de la ejecución. La restricción de clave primaria usa el índice
--    único: QGIS la reconoce como clave (sin ella usaría el ROWID). El
--    paquete solo borra y vuelve a crear el índice espacial al actualizar,
--    así que el índice único y la restricción se mantienen. Comprobado en
--    la base el 05/12/2026: la actualización completa no atómica funciona
--    con la restricción.
-- =====================================================================

CREATE UNIQUE INDEX aud.ux_mv_alerta    ON aud.mv_alerta (id_alerta);
CREATE UNIQUE INDEX aud.ux_mv_alerta_t1 ON aud.mv_alerta_t1 (id_alerta);
CREATE UNIQUE INDEX aud.ux_mv_ocupacion ON aud.mv_ocupacion (dn_oid);

ALTER TABLE aud.mv_alerta    ADD CONSTRAINT pk_mv_alerta    PRIMARY KEY (id_alerta) USING INDEX aud.ux_mv_alerta;
ALTER TABLE aud.mv_alerta_t1 ADD CONSTRAINT pk_mv_alerta_t1 PRIMARY KEY (id_alerta) USING INDEX aud.ux_mv_alerta_t1;
ALTER TABLE aud.mv_ocupacion ADD CONSTRAINT pk_mv_ocupacion PRIMARY KEY (dn_oid)    USING INDEX aud.ux_mv_ocupacion;


-- =====================================================================
-- 5. Metadatos espaciales e índices espaciales, con los mismos valores
--    que RECINTO (04_carto_indice.sql): EPSG:4258 y tolerancia de
--    0,005 m. El paquete borra y vuelve a crear estos índices en cada
--    actualización (véase 12_aud_auditoria.sql); los nombres deben
--    coincidir.
-- =====================================================================

INSERT INTO user_sdo_geom_metadata (table_name, column_name, diminfo, srid)
VALUES ('MV_ALERTA', 'GEOM',
        MDSYS.SDO_DIM_ARRAY(
            MDSYS.SDO_DIM_ELEMENT('Longitud', -180, 180, 0.005),
            MDSYS.SDO_DIM_ELEMENT('Latitud',   -90,  90, 0.005)),
        4258);

INSERT INTO user_sdo_geom_metadata (table_name, column_name, diminfo, srid)
VALUES ('MV_OCUPACION', 'GEOM',
        MDSYS.SDO_DIM_ARRAY(
            MDSYS.SDO_DIM_ELEMENT('Longitud', -180, 180, 0.005),
            MDSYS.SDO_DIM_ELEMENT('Latitud',   -90,  90, 0.005)),
        4258);

COMMIT;

CREATE INDEX aud.ix_mv_alerta_geom ON aud.mv_alerta (geom)
    INDEXTYPE IS MDSYS.SPATIAL_INDEX_V2
    PARAMETERS ('layer_gtype=MULTIPOLYGON');

CREATE INDEX aud.ix_mv_ocupacion_geom ON aud.mv_ocupacion (geom)
    INDEXTYPE IS MDSYS.SPATIAL_INDEX_V2
    PARAMETERS ('layer_gtype=MULTIPOLYGON');


-- =====================================================================
-- 6. Privilegios de VISOR (Tabla 9): solo lectura de las vistas
--    materializadas del visor. Comprobado en la base (04/12/2026): AUD
--    puede concederlo sin tener WITH GRANT OPTION sobre las tablas de
--    base, que la documentación de GRANT sí exige para una vista
--    ordinaria.
-- =====================================================================

GRANT SELECT ON aud.mv_alerta    TO visor;
GRANT SELECT ON aud.mv_alerta_t1 TO visor;
GRANT SELECT ON aud.mv_ocupacion TO visor;


-- =====================================================================
-- 7. Comprobaciones
-- =====================================================================

-- 7.1. Vistas materializadas. Esperado: las tres, con REFRESH_METHOD
--      COMPLETE y REFRESH_MODE DEMAND; filas, 0 si aún no hay ejecuciones.
SELECT mview_name, refresh_method, refresh_mode, staleness, last_refresh_type
  FROM user_mviews
 ORDER BY mview_name;

SELECT 'MV_ALERTA' AS vista, COUNT(*) AS filas FROM aud.mv_alerta
UNION ALL
SELECT 'MV_ALERTA_T1', COUNT(*) FROM aud.mv_alerta_t1
UNION ALL
SELECT 'MV_OCUPACION', COUNT(*) FROM aud.mv_ocupacion;

-- 7.2. Índices. Esperado: los espaciales VALID / VALID / VALID; los
--      únicos, VALID.
SELECT table_name, index_name, index_type, status, domidx_status, domidx_opstatus
  FROM user_indexes
 WHERE table_name IN ('MV_ALERTA', 'MV_ALERTA_T1', 'MV_OCUPACION')
 ORDER BY table_name, index_name;

-- 7.3. Metadatos espaciales. Esperado: dos filas, SRID 4258 y tolerancia
--      0,005 en las dos dimensiones.
SELECT m.table_name, m.column_name, m.srid,
       t.sdo_dimname, t.sdo_lb, t.sdo_ub, t.sdo_tolerance
  FROM user_sdo_geom_metadata m,
       TABLE(m.diminfo) t
 WHERE m.table_name IN ('MV_ALERTA', 'MV_OCUPACION')
 ORDER BY m.table_name, t.sdo_dimname;

-- 7.4. Claves primarias. Esperado: tres, ENABLED, cada una sobre su
--      índice único.
SELECT table_name, constraint_name, status, index_name
  FROM user_constraints
 WHERE constraint_type = 'P'
   AND table_name IN ('MV_ALERTA', 'MV_ALERTA_T1', 'MV_OCUPACION')
 ORDER BY table_name;

-- 7.5. Concesiones. Esperado: VISOR con SELECT sobre las tres.
SELECT grantee, table_name, privilege
  FROM user_tab_privs_made
 WHERE grantee = 'VISOR'
 ORDER BY table_name;
