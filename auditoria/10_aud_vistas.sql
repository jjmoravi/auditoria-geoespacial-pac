-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- 10_aud_vistas.sql (segunda versión, 04/12/2026)
-- Esquema AUD: vistas de análisis (apartado 4.6.1).
-- Segunda versión: vista nueva GENERACION_CARGADA, que usan MV_OCUPACION
-- (11_aud_visor.sql) y el paquete de auditoría. Las demás no cambian; el
-- script puede volver a ejecutarse entero (CREATE OR REPLACE).
--
-- Ejecutar conectado como AUD a FREEPDB1, con «Ejecutar script» (F5),
-- después de 09_aud_tablas.sql. Guardar con codificación UTF-8.
--
-- Son vistas ordinarias: se calculan al consultarlas. Las que QGIS
-- representa se materializan en 11_aud_visor.sql.
--
-- Trabajan con los datos que hay en DECL, es decir, con la última
-- generación cargada, y con los vínculos de la última ejecución de la
-- auditoría (VINCULO se vuelve a calcular en cada ejecución). Las que
-- muestran alertas se limitan a la última ejecución completa sobre esa
-- generación (ULTIMA_EJECUCION): las alertas de ejecuciones anteriores
-- pueden ser de otra generación, cuyas líneas ya no están en DECL.
--
-- Recintos no auditables (decisión D6, propuesta aplicada): el vínculo se
-- resuelve contra RECINTO, porque el recinto existe y la línea no es un
-- T1; las reglas T2 a T4 solo se aplican a los recintos de
-- RECINTO_AUDITABLE, y las líneas de los demás se informan como no
-- auditadas.
--
-- Los nombres llevan delante el esquema. Solo se usa sintaxis disponible
-- también en Oracle 19c (requisito RNF6).
-- =====================================================================


-- =====================================================================
-- 1. LINEA_RESUELTA: cada línea vinculada con los atributos de su
--    recinto. La superficie de referencia y la condición de auditable
--    salen de CARTO.RECINTO_AUDITABLE, la misma vista que lee el
--    generador (apartado 4.4.3).
-- =====================================================================

CREATE OR REPLACE VIEW aud.linea_resuelta AS
SELECT v.campana,
       v.id_linea,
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
       l.sup_declarada_ha * 10000                           AS sup_declarada_m2,
       v.dn_oid,
       r.uso_sigpac,
       u.clase                                              AS clase_uso,
       u.grupo                                              AS grupo_uso,
       r.region,
       a.sup_referencia                                     AS sup_referencia_m2,
       l.sup_declarada_ha * 10000
         / NULLIF(a.sup_referencia, 0) - 1                  AS exceso,
       CASE WHEN a.dn_oid IS NULL THEN 'NO' ELSE 'SI' END   AS auditable,
       p.importe
  FROM aud.vinculo v
  JOIN decl.linea l
    ON l.campana = v.campana AND l.id_linea = v.id_linea
  JOIN carto.recinto r
    ON r.campana = v.campana AND r.dn_oid = v.dn_oid
  JOIN carto.uso_sigpac u
    ON u.uso = r.uso_sigpac
  LEFT JOIN carto.recinto_auditable a
    ON a.campana = v.campana AND a.dn_oid = v.dn_oid
  LEFT JOIN decl.pago p
    ON p.campana = l.campana AND p.id_linea = l.id_linea;

COMMENT ON TABLE aud.linea_resuelta IS
    'Líneas vinculadas con los atributos de su recinto (apartado 4.6.1). Superficies en m²; exceso = declarada / referencia - 1.';


-- =====================================================================
-- 2. OCUPACION_RECINTO: por recinto auditable con líneas, número de
--    líneas, suma y máximo de las superficies declaradas, superficie de
--    referencia y ocupación (suma / referencia).
-- =====================================================================

CREATE OR REPLACE VIEW aud.ocupacion_recinto AS
SELECT campana,
       dn_oid,
       COUNT(*)                                             AS lineas,
       SUM(sup_declarada_m2)                                AS suma_declarada_m2,
       MAX(sup_declarada_m2)                                AS maxima_declarada_m2,
       MAX(sup_referencia_m2)                               AS sup_referencia_m2,
       SUM(sup_declarada_m2) / NULLIF(MAX(sup_referencia_m2), 0) AS ocupacion,
       SUM(importe)                                         AS importe
  FROM aud.linea_resuelta
 WHERE auditable = 'SI'
 GROUP BY campana, dn_oid;

COMMENT ON TABLE aud.ocupacion_recinto IS
    'Ocupación de cada recinto auditable con líneas (apartado 4.6.1). Superficies en m²; ocupación = suma declarada / referencia.';


-- =====================================================================
-- 3. RECINTO_NO_AUDITABLE: recintos de la cartografía que
--    RECINTO_AUDITABLE excluye (apartado 4.4.3), con el número de líneas
--    que los citan. Es el informe de recintos no auditables de cada
--    ejecución (registro de cambios, C4-17 y D6).
-- =====================================================================

CREATE OR REPLACE VIEW aud.recinto_no_auditable AS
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
       (SELECT COUNT(*)
          FROM aud.vinculo v
         WHERE v.campana = r.campana
           AND v.dn_oid  = r.dn_oid)                        AS lineas
  FROM carto.recinto r
 WHERE NOT EXISTS (SELECT 1
                     FROM carto.recinto_auditable a
                    WHERE a.campana = r.campana
                      AND a.dn_oid  = r.dn_oid);

COMMENT ON TABLE aud.recinto_no_auditable IS
    'Recintos excluidos de RECINTO_AUDITABLE y líneas que los citan; esas líneas no se auditan (decisión D6).';


-- =====================================================================
-- 4. GENERACION_CARGADA: la generación de la carga más reciente de DECL,
--    si está completa. Devuelve siempre una fila, con NULL si no hay
--    ninguna carga completa. La consulta de una vista materializada no
--    admite subconsultas escalares (ORA-22818), así que MV_OCUPACION toma
--    la generación de esta vista mediante una unión.
-- =====================================================================

CREATE OR REPLACE VIEW aud.generacion_cargada AS
SELECT MAX(c.id_generacion) AS id_generacion
  FROM decl.carga c
 WHERE c.estado = 'COMPLETA'
   AND c.inicio = (SELECT MAX(c2.inicio) FROM decl.carga c2);

COMMENT ON TABLE aud.generacion_cargada IS
    'Generación de la carga más reciente de DECL si está completa; NULL si no (una sola fila).';


-- =====================================================================
-- 5. ULTIMA_EJECUCION: la última ejecución completa sobre la generación
--    cargada en DECL. Sin filas si la carga más reciente no está
--    completa o si esa generación aún no se ha auditado.
-- =====================================================================

CREATE OR REPLACE VIEW aud.ultima_ejecucion AS
SELECT e.id_ejecucion,
       e.id_generacion,
       e.tipo_tolerancia,
       e.tolerancia,
       e.version_auditoria,
       e.estado,
       e.inicio,
       e.fin,
       e.mensaje
  FROM aud.ejecucion e
 WHERE e.id_ejecucion =
       (SELECT MAX(e2.id_ejecucion)
          FROM aud.ejecucion e2
          JOIN decl.carga c
            ON c.id_generacion = e2.id_generacion
         WHERE e2.estado = 'COMPLETA'
           AND c.estado  = 'COMPLETA'
           AND c.inicio  = (SELECT MAX(c2.inicio) FROM decl.carga c2));

COMMENT ON TABLE aud.ultima_ejecucion IS
    'Última ejecución completa de la auditoría sobre la generación cargada en DECL.';


-- =====================================================================
-- 6. RESUMEN_MUNICIPIO y RESUMEN_PROVINCIA: líneas, superficie declarada
--    e importe pagado de la generación cargada, y alertas de la última
--    ejecución. LINEAS_CON_ALERTA e IMPORTE_CON_ALERTA cuentan cada línea
--    una sola vez aunque tenga alertas de varios tipos; las de un recinto
--    con alerta T3 cuentan todas.
-- =====================================================================

CREATE OR REPLACE VIEW aud.resumen_municipio AS
WITH lineas AS (
    SELECT l.campana,
           l.provincia,
           l.municipio,
           COUNT(*)                AS lineas,
           SUM(l.sup_declarada_ha) AS sup_declarada_ha,
           SUM(p.importe)          AS importe_pagado
      FROM decl.linea l
      LEFT JOIN decl.pago p
        ON p.campana = l.campana AND p.id_linea = l.id_linea
     GROUP BY l.campana, l.provincia, l.municipio
),
alertas AS (
    SELECT a.campana,
           NVL(l.provincia, r.provincia)               AS provincia,
           NVL(l.municipio, r.municipio)               AS municipio,
           COUNT(CASE WHEN a.tipo = 'T1' THEN 1 END)   AS alertas_t1,
           COUNT(CASE WHEN a.tipo = 'T2' THEN 1 END)   AS alertas_t2,
           COUNT(CASE WHEN a.tipo = 'T3' THEN 1 END)   AS alertas_t3,
           COUNT(CASE WHEN a.tipo = 'T4' THEN 1 END)   AS alertas_t4
      FROM aud.alerta a
      JOIN aud.ultima_ejecucion e
        ON e.id_ejecucion = a.id_ejecucion
      LEFT JOIN decl.linea l
        ON l.campana = a.campana AND l.id_linea = a.id_linea
      LEFT JOIN carto.recinto r
        ON a.id_linea IS NULL AND r.campana = a.campana AND r.dn_oid = a.dn_oid
     GROUP BY a.campana, NVL(l.provincia, r.provincia), NVL(l.municipio, r.municipio)
),
afectadas AS (
    -- Líneas con alguna alerta: las de las alertas por línea y todas las
    -- de los recintos con alerta T3.
    SELECT a.campana, a.id_linea
      FROM aud.alerta a
      JOIN aud.ultima_ejecucion e
        ON e.id_ejecucion = a.id_ejecucion
     WHERE a.id_linea IS NOT NULL
    UNION
    SELECT v.campana, v.id_linea
      FROM aud.alerta a
      JOIN aud.ultima_ejecucion e
        ON e.id_ejecucion = a.id_ejecucion
      JOIN aud.vinculo v
        ON v.campana = a.campana AND v.dn_oid = a.dn_oid
     WHERE a.tipo = 'T3'
),
importe_afectado AS (
    SELECT l.campana,
           l.provincia,
           l.municipio,
           COUNT(*)       AS lineas_con_alerta,
           SUM(p.importe) AS importe_con_alerta
      FROM afectadas f
      JOIN decl.linea l
        ON l.campana = f.campana AND l.id_linea = f.id_linea
      LEFT JOIN decl.pago p
        ON p.campana = l.campana AND p.id_linea = l.id_linea
     GROUP BY l.campana, l.provincia, l.municipio
)
SELECT ln.campana,
       ln.provincia,
       ln.municipio,
       ln.lineas,
       ln.sup_declarada_ha,
       ln.importe_pagado,
       (SELECT e.id_ejecucion FROM aud.ultima_ejecucion e) AS id_ejecucion,
       NVL(al.alertas_t1, 0)          AS alertas_t1,
       NVL(al.alertas_t2, 0)          AS alertas_t2,
       NVL(al.alertas_t3, 0)          AS alertas_t3,
       NVL(al.alertas_t4, 0)          AS alertas_t4,
       NVL(ia.lineas_con_alerta, 0)   AS lineas_con_alerta,
       NVL(ia.importe_con_alerta, 0)  AS importe_con_alerta
  FROM lineas ln
  LEFT JOIN alertas al
    ON al.campana = ln.campana AND al.provincia = ln.provincia AND al.municipio = ln.municipio
  LEFT JOIN importe_afectado ia
    ON ia.campana = ln.campana AND ia.provincia = ln.provincia AND ia.municipio = ln.municipio;

COMMENT ON TABLE aud.resumen_municipio IS
    'Por municipio: líneas, superficie (ha) e importe de la generación cargada, y alertas de la última ejecución.';


CREATE OR REPLACE VIEW aud.resumen_provincia AS
SELECT campana,
       provincia,
       COUNT(*)                AS municipios,
       SUM(lineas)             AS lineas,
       SUM(sup_declarada_ha)   AS sup_declarada_ha,
       SUM(importe_pagado)     AS importe_pagado,
       MAX(id_ejecucion)       AS id_ejecucion,
       SUM(alertas_t1)         AS alertas_t1,
       SUM(alertas_t2)         AS alertas_t2,
       SUM(alertas_t3)         AS alertas_t3,
       SUM(alertas_t4)         AS alertas_t4,
       SUM(lineas_con_alerta)  AS lineas_con_alerta,
       SUM(importe_con_alerta) AS importe_con_alerta
  FROM aud.resumen_municipio
 GROUP BY campana, provincia;

COMMENT ON TABLE aud.resumen_provincia IS
    'Por provincia: suma de RESUMEN_MUNICIPIO.';


-- =====================================================================
-- 7. Comprobaciones
-- =====================================================================

-- 7.1. Vistas. Esperado: las siete, VALID.
SELECT object_name, status
  FROM user_objects
 WHERE object_type = 'VIEW'
 ORDER BY object_name;

-- 7.2. Errores de compilación. Esperado: ninguna fila.
SELECT name, line, position, text
  FROM user_errors
 WHERE type = 'VIEW'
 ORDER BY name, sequence;
