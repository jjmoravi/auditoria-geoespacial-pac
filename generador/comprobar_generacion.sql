-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- comprobar_generacion.sql (tercera versión, 10/12/2026)
-- Cambios frente a la segunda: el resultado esperado de la consulta 5
-- distingue si ya existen las vistas materializadas del visor
-- (11_aud_visor.sql), que suman 32 restricciones en AUD. Solo cambian
-- comentarios.
-- Segunda versión (20/11/2026): la consulta 1 da columnas estrechas (la
-- primera, en SQL Developer, mostraba cada valor JSON en una columna de
-- 4.000 caracteres) y las horas en hora de Madrid; consulta 6 nueva,
-- informativa.
--
-- Comprobaciones en la base de datos de la generación que cargó
-- cargar_generacion.py, frente a los criterios del OE3 (Tabla 4):
--   1. Carga más reciente y su generación.
--   2. Filas cargadas.
--   3. Recuentos por clase: criterio (b).
--   4. Reglas de construcción del apartado 4.5.2, identificadores
--      (criterio (d)) y pagos.
--   5. Restricciones de los cuatro esquemas tras la carga: criterio (a)
--      del OE2, que debe seguir cumpliéndose.
--   6. Número de líneas de los casos T3 y C2 (información).
--
-- Todo se recalcula a partir de CARTO, DECL y VERDAD y de los parámetros
-- guardados en VERDAD.GENERACION, sin usar resumen.json ni el código del
-- generador: es una comprobación independiente de él. Los criterios (a)
-- y (c) del OE3 se comprueban fuera de la base (mismo resumen SHA-256 con
-- la misma semilla; Tabla 18).
--
-- Ejecutar conectado como SYSTEM a FREEPDB1, con «Ejecutar script» (F5),
-- después de cada carga. Solo consulta: no modifica nada. Puede tardar
-- unos minutos, porque cruza todas las líneas con CARTO.RECINTO.
-- Sentencias disponibles también en Oracle 19c (requisito RNF6).
-- =====================================================================


-- 1. Carga más reciente y su generación, con las horas en hora de Madrid.
--    Esperado: estado COMPLETA y los parámetros con los que se ejecutó el
--    generador.
SELECT c.id_generacion,
       c.estado,
       TO_CHAR(c.inicio AT TIME ZONE 'Europe/Madrid', 'DD/MM/YYYY HH24:MI:SS') AS inicio,
       TO_CHAR(c.fin AT TIME ZONE 'Europe/Madrid', 'DD/MM/YYYY HH24:MI:SS')    AS fin,
       g.semilla,
       JSON_VALUE(g.parametros, '$.frecuencia' RETURNING VARCHAR2(10)) AS frecuencia,
       JSON_VALUE(g.parametros, '$.magnitud'   RETURNING VARCHAR2(10)) AS magnitud,
       JSON_VALUE(g.parametros, '$.tolerancia' RETURNING VARCHAR2(10)) AS tolerancia,
       JSON_QUERY(g.parametros, '$.provincias' RETURNING VARCHAR2(30)) AS provincias,
       g.version_generador,
       g.sha256
  FROM decl.carga c
  LEFT JOIN verdad.generacion g
         ON g.id_generacion = c.id_generacion
 WHERE c.inicio = (SELECT MAX(inicio) FROM decl.carga);


-- 2. Filas cargadas. Esperado: las de DECL y las etiquetas, iguales a las
--    que informó cargar_generacion.py; AUD.VINCULO, 0 hasta que se ejecute
--    la auditoría (los vínculos de la carga anterior se borran en cascada).
SELECT 'DECL.IMPORTE_UNITARIO' AS tabla, COUNT(*) AS filas FROM decl.importe_unitario
UNION ALL
SELECT 'DECL.SOLICITANTE', COUNT(*) FROM decl.solicitante
UNION ALL
SELECT 'DECL.SOLICITUD', COUNT(*) FROM decl.solicitud
UNION ALL
SELECT 'DECL.LINEA', COUNT(*) FROM decl.linea
UNION ALL
SELECT 'DECL.PAGO', COUNT(*) FROM decl.pago
UNION ALL
SELECT 'VERDAD.ETIQUETA (generación cargada)', COUNT(*)
  FROM verdad.etiqueta e
 WHERE e.id_generacion = (SELECT c.id_generacion
                            FROM decl.carga c
                           WHERE c.inicio = (SELECT MAX(inicio) FROM decl.carga))
UNION ALL
SELECT 'AUD.VINCULO', COUNT(*) FROM aud.vinculo;


-- 3. Recuentos por clase (criterio (b) del OE3). Los esperados se
--    recalculan con las reglas del apartado 4.5.2: líneas normales =
--    cobertura × declarables; anomalías = frecuencia × líneas normales,
--    repartidas a partes iguales entre T1 a T4 (el resto, a los primeros
--    tipos); T2 en pastos = fracción × T2; controles = proporción × casos.
--    Los redondeos se hacen en BINARY_DOUBLE, como en el generador
--    (redondeo de x: FLOOR(x + 0,5)). Esperado: «correcto» en todas las
--    filas, salvo la primera, que es informativa.
WITH
gen AS (
    SELECT g.id_generacion,
           g.parametros,
           JSON_VALUE(g.parametros, '$.campana'              RETURNING NUMBER) AS campana,
           JSON_VALUE(g.parametros, '$.cobertura'            RETURNING NUMBER) AS cobertura,
           JSON_VALUE(g.parametros, '$.frecuencia'           RETURNING NUMBER) AS frecuencia,
           JSON_VALUE(g.parametros, '$.fraccion_t2_pastos'   RETURNING NUMBER) AS fraccion_pastos,
           JSON_VALUE(g.parametros, '$.proporcion_controles' RETURNING NUMBER) AS proporcion
      FROM decl.carga c
      JOIN verdad.generacion g
        ON g.id_generacion = c.id_generacion
     WHERE c.inicio = (SELECT MAX(inicio) FROM decl.carga)
),
prov AS (
    SELECT jt.provincia
      FROM gen,
           JSON_TABLE(gen.parametros, '$.provincias[*]'
                      COLUMNS (provincia NUMBER PATH '$')) jt
),
eti AS (
    SELECT e.clase, e.campana, e.dn_oid
      FROM verdad.etiqueta e
      JOIN gen
        ON gen.id_generacion = e.id_generacion
),
-- Declarables: recintos auditables de uso agrícola con superficie de
-- referencia de al menos 1 m², en las provincias de la generación.
declarables AS (
    SELECT COUNT(*) AS n
      FROM carto.recinto_auditable a
      JOIN carto.uso_sigpac u
        ON u.uso = a.uso_sigpac
      JOIN gen
        ON gen.campana = a.campana
      JOIN prov
        ON prov.provincia = a.provincia
     WHERE u.clase = 'AGRICOLA'
       AND a.sup_referencia >= 1
),
-- Líneas normales: las que citan un recinto sin etiqueta.
normales AS (
    SELECT COUNT(*) AS n
      FROM decl.linea l
      JOIN carto.recinto r
        ON r.campana   = l.campana   AND r.provincia = l.provincia
       AND r.municipio = l.municipio AND r.agregado  = l.agregado
       AND r.zona      = l.zona      AND r.poligono  = l.poligono
       AND r.parcela   = l.parcela   AND r.recinto   = l.recinto
     WHERE NOT EXISTS (SELECT 1
                         FROM eti
                        WHERE eti.campana = r.campana
                          AND eti.dn_oid  = r.dn_oid)
),
obtenidos AS (
    SELECT COUNT(CASE WHEN clase = 'T1' THEN 1 END) AS t1,
           COUNT(CASE WHEN clase = 'T2' THEN 1 END) AS t2,
           COUNT(CASE WHEN clase = 'T3' THEN 1 END) AS t3,
           COUNT(CASE WHEN clase = 'T4' THEN 1 END) AS t4,
           COUNT(CASE WHEN clase = 'C1' THEN 1 END) AS c1,
           COUNT(CASE WHEN clase = 'C2' THEN 1 END) AS c2,
           COUNT(CASE WHEN clase = 'C3' THEN 1 END) AS c3
      FROM eti
),
t2_pastos AS (
    SELECT COUNT(*) AS n
      FROM eti
      JOIN carto.recinto r
        ON r.campana = eti.campana AND r.dn_oid = eti.dn_oid
      JOIN carto.uso_sigpac u
        ON u.uso = r.uso_sigpac
     WHERE eti.clase = 'T2'
       AND u.grupo   = 'PT'
       AND r.csp     < 100
),
paso1 AS (
    SELECT gen.fraccion_pastos,
           gen.proporcion,
           d.n AS declarables,
           n.n AS normales,
           CAST(FLOOR(TO_BINARY_DOUBLE(gen.cobertura) * d.n + 0.5) AS NUMBER)  AS normales_esp,
           CAST(FLOOR(TO_BINARY_DOUBLE(gen.frecuencia) * n.n + 0.5) AS NUMBER) AS a
      FROM gen
     CROSS JOIN declarables d
     CROSS JOIN normales n
),
paso2 AS (
    SELECT p.*,
           FLOOR(p.a / 4) + CASE WHEN MOD(p.a, 4) > 0 THEN 1 ELSE 0 END AS t1,
           FLOOR(p.a / 4) + CASE WHEN MOD(p.a, 4) > 1 THEN 1 ELSE 0 END AS t2,
           FLOOR(p.a / 4) + CASE WHEN MOD(p.a, 4) > 2 THEN 1 ELSE 0 END AS t3,
           FLOOR(p.a / 4)                                              AS t4
      FROM paso1 p
),
paso3 AS (
    SELECT p.*,
           CAST(FLOOR(TO_BINARY_DOUBLE(p.fraccion_pastos) * p.t2 + 0.5) AS NUMBER) AS t2p
      FROM paso2 p
),
esp AS (
    SELECT p.*,
           CAST(FLOOR(TO_BINARY_DOUBLE(p.proporcion) * (p.t2 - p.t2p) + 0.5) AS NUMBER) AS c1,
           CAST(FLOOR(TO_BINARY_DOUBLE(p.proporcion) * p.t3 + 0.5) AS NUMBER)           AS c2,
           CAST(FLOOR(TO_BINARY_DOUBLE(p.proporcion) * p.t2p + 0.5) AS NUMBER)          AS c3
      FROM paso3 p
)
SELECT concepto,
       esperado,
       obtenido,
       CASE WHEN esperado IS NULL     THEN 'información'
            WHEN esperado = obtenido  THEN 'correcto'
            ELSE 'DISTINTO'
       END AS resultado
  FROM (SELECT 1 AS orden, 'Recintos declarables' AS concepto,
               CAST(NULL AS NUMBER) AS esperado, e.declarables AS obtenido
          FROM esp e
        UNION ALL
        SELECT 2, 'Líneas normales (cobertura × declarables)', e.normales_esp, e.normales
          FROM esp e
        UNION ALL
        SELECT 3, 'Anomalías (frecuencia × líneas normales)', e.a, o.t1 + o.t2 + o.t3 + o.t4
          FROM esp e CROSS JOIN obtenidos o
        UNION ALL
        SELECT 4, 'T1', e.t1, o.t1 FROM esp e CROSS JOIN obtenidos o
        UNION ALL
        SELECT 5, 'T2', e.t2, o.t2 FROM esp e CROSS JOIN obtenidos o
        UNION ALL
        SELECT 6, 'T2 en pastos con CSP < 100', e.t2p, t.n FROM esp e CROSS JOIN t2_pastos t
        UNION ALL
        SELECT 7, 'T3', e.t3, o.t3 FROM esp e CROSS JOIN obtenidos o
        UNION ALL
        SELECT 8, 'T4', e.t4, o.t4 FROM esp e CROSS JOIN obtenidos o
        UNION ALL
        SELECT 9, 'C1 (controles de las T2 fuera de pastos)', e.c1, o.c1
          FROM esp e CROSS JOIN obtenidos o
        UNION ALL
        SELECT 10, 'C2 (controles de las T3)', e.c2, o.c2 FROM esp e CROSS JOIN obtenidos o
        UNION ALL
        SELECT 11, 'C3 (controles de las T2 en pastos)', e.c3, o.c3
          FROM esp e CROSS JOIN obtenidos o)
 ORDER BY orden;


-- 4. Reglas de construcción (apartado 4.5.2), identificadores (criterio
--    (d) del OE3) y pagos. Cada fila da el número de casos que incumplen
--    la regla. Esperado: 0 en todas las filas.
--    Exceso = superficie declarada / superficie de referencia − 1. Las
--    bandas se comparan con un margen de 1E-12, porque el generador las
--    evalúa en coma flotante; la magnitud de la etiqueta, con 1E-9, porque
--    se escribe con diez decimales.
WITH
gen AS (
    SELECT g.id_generacion,
           c.estado,
           g.parametros,
           JSON_VALUE(g.parametros, '$.campana'          RETURNING NUMBER) AS campana,
           JSON_VALUE(g.parametros, '$.concurrentes[0]'  RETURNING NUMBER) AS k_min,
           JSON_VALUE(g.parametros, '$.concurrentes[1]'  RETURNING NUMBER) AS k_max,
           JSON_VALUE(g.parametros, '$.tolerancia'       RETURNING NUMBER)
             * JSON_VALUE(g.parametros, '$.bandas.control[0]' RETURNING NUMBER) AS c_bajo,
           JSON_VALUE(g.parametros, '$.tolerancia'       RETURNING NUMBER)
             * JSON_VALUE(g.parametros, '$.bandas.control[1]' RETURNING NUMBER) AS c_alto,
           JSON_VALUE(g.parametros, '$.tolerancia'       RETURNING NUMBER)
             * CASE JSON_VALUE(g.parametros, '$.magnitud')
                   WHEN 'proxima' THEN JSON_VALUE(g.parametros, '$.bandas.proxima[0]' RETURNING NUMBER)
                   ELSE JSON_VALUE(g.parametros, '$.bandas.alejada[0]' RETURNING NUMBER)
               END AS a_bajo,
           JSON_VALUE(g.parametros, '$.tolerancia'       RETURNING NUMBER)
             * CASE JSON_VALUE(g.parametros, '$.magnitud')
                   WHEN 'proxima' THEN JSON_VALUE(g.parametros, '$.bandas.proxima[1]' RETURNING NUMBER)
                   ELSE JSON_VALUE(g.parametros, '$.bandas.alejada[1]' RETURNING NUMBER)
               END AS a_alto
      FROM decl.carga c
      JOIN verdad.generacion g
        ON g.id_generacion = c.id_generacion
     WHERE c.inicio = (SELECT MAX(inicio) FROM decl.carga)
),
prov AS (
    SELECT jt.provincia
      FROM gen,
           JSON_TABLE(gen.parametros, '$.provincias[*]'
                      COLUMNS (provincia NUMBER PATH '$')) jt
),
eti AS (
    SELECT e.clase, e.campana, e.id_linea, e.dn_oid, e.magnitud
      FROM verdad.etiqueta e
      JOIN gen
        ON gen.id_generacion = e.id_generacion
),
-- Cada línea con su recinto (por la referencia declarada), su solicitante,
-- su etiqueta por línea (EL), la etiqueta de su recinto (ER), su pago y su
-- importe unitario. Cada recinto y cada línea tienen como mucho una
-- etiqueta (índices únicos de ETIQUETA), así que no se repiten líneas.
lin AS (
    SELECT l.campana,
           l.id_linea,
           l.recinto                                        AS numero,
           l.grupo_declarado,
           l.sup_declarada_ha,
           l.sup_declarada_ha * 10000                       AS m2,
           r.dn_oid,
           u.clase                                          AS clase_uso,
           u.grupo                                          AS grupo_uso,
           r.sup_geom,
           a.sup_referencia                                 AS s_ref,
           l.sup_declarada_ha * 10000 / NULLIF(a.sup_referencia, 0) - 1 AS exceso,
           CASE WHEN a.dn_oid IS NULL THEN 0 ELSE 1 END     AS auditable,
           CASE WHEN u.grupo = 'PT' AND r.csp < 100
                THEN 1 ELSE 0 END                           AS pastos,
           CASE WHEN co.uso IS NULL THEN 0 ELSE 1 END       AS compatible,
           CASE WHEN l.campana <> gen.campana OR pv.provincia IS NULL
                THEN 1 ELSE 0 END                           AS ajena,
           so.id_solicitante,
           CASE WHEN so.provincia = l.provincia AND so.municipio = l.municipio
                THEN 0 ELSE 1 END                           AS otro_municipio,
           el.clase                                         AS clase_linea,
           el.dn_oid                                        AS dn_etiqueta,
           el.magnitud                                      AS magnitud_linea,
           er.clase                                         AS clase_recinto,
           er.magnitud                                      AS magnitud_recinto,
           CASE WHEN r.dn_oid IS NOT NULL AND el.clase IS NULL AND er.clase IS NULL
                THEN 1 ELSE 0 END                           AS normal,
           p.id_pago,
           p.importe,
           iu.importe_ha,
           gen.c_bajo, gen.c_alto, gen.a_bajo, gen.a_alto,
           CASE WHEN el.clase = 'T1' THEN
               (SELECT MAX(r2.recinto)
                  FROM carto.recinto r2
                 WHERE r2.campana   = l.campana   AND r2.provincia = l.provincia
                   AND r2.municipio = l.municipio AND r2.agregado  = l.agregado
                   AND r2.zona      = l.zona      AND r2.poligono  = l.poligono
                   AND r2.parcela   = l.parcela)
           END                                              AS maximo_parcela
      FROM decl.linea l
     CROSS JOIN gen
      LEFT JOIN prov pv
        ON pv.provincia = l.provincia
      JOIN decl.solicitud s
        ON s.campana = l.campana AND s.id_solicitud = l.id_solicitud
      JOIN decl.solicitante so
        ON so.id_solicitante = s.id_solicitante
      LEFT JOIN carto.recinto r
        ON r.campana   = l.campana   AND r.provincia = l.provincia
       AND r.municipio = l.municipio AND r.agregado  = l.agregado
       AND r.zona      = l.zona      AND r.poligono  = l.poligono
       AND r.parcela   = l.parcela   AND r.recinto   = l.recinto
      LEFT JOIN carto.uso_sigpac u
        ON u.uso = r.uso_sigpac
      LEFT JOIN carto.recinto_auditable a
        ON a.campana = r.campana AND a.dn_oid = r.dn_oid
      LEFT JOIN aud.compatibilidad co
        ON co.uso = r.uso_sigpac AND co.grupo_declarado = l.grupo_declarado
      LEFT JOIN eti el
        ON el.campana = l.campana AND el.id_linea = l.id_linea
      LEFT JOIN eti er
        ON er.campana = r.campana AND er.dn_oid = r.dn_oid
      LEFT JOIN decl.pago p
        ON p.campana = l.campana AND p.id_linea = l.id_linea
      LEFT JOIN decl.importe_unitario iu
        ON iu.campana = l.campana AND iu.region = NVL(r.region, 0)
),
-- Cada recinto con líneas, con la etiqueta de su recinto y la suma de sus
-- líneas.
rec AS (
    SELECT campana,
           dn_oid,
           MAX(clase_recinto)                                   AS clase,
           MAX(magnitud_recinto)                                AS magnitud,
           COUNT(*)                                             AS lineas,
           COUNT(DISTINCT id_solicitante)                       AS solicitantes,
           MAX(m2)                                              AS m2_max,
           MAX(s_ref)                                           AS s_ref,
           SUM(m2) / NULLIF(MAX(s_ref), 0) - 1                  AS exceso,
           MAX(clase_uso)                                       AS clase_uso,
           MAX(pastos)                                          AS pastos,
           SUM(CASE WHEN grupo_declarado = grupo_uso THEN 0 ELSE 1 END) AS otro_grupo
      FROM lin
     WHERE dn_oid IS NOT NULL
     GROUP BY campana, dn_oid
),
c_otros AS (
    SELECT
        (SELECT CASE WHEN COUNT(*) = 1 THEN 0 ELSE 1 END
           FROM gen
          WHERE gen.estado = 'COMPLETA')                                        AS c01,
        (SELECT COUNT(*)
           FROM eti CROSS JOIN gen
          WHERE eti.campana <> gen.campana)                                     AS c03,
        (SELECT COUNT(*)
           FROM decl.solicitante
          WHERE NOT REGEXP_LIKE(id_solicitante, '^SOL[0-9]{7}$'))               AS c04,
        (SELECT COUNT(*)
           FROM decl.solicitante
          WHERE REGEXP_LIKE(id_solicitante, '^[0-9]{8}[A-Z]$')
             OR REGEXP_LIKE(id_solicitante, '^[XYZ][0-9]{7}[A-Z]$')
             OR REGEXP_LIKE(id_solicitante, '^[A-HJNP-SUVW][0-9]{7}[0-9A-J]$')) AS c05,
        (SELECT COUNT(*)
           FROM decl.solicitante so
          WHERE NOT EXISTS (SELECT 1
                              FROM decl.solicitud s
                             WHERE s.id_solicitante = so.id_solicitante))
        + (SELECT COUNT(*)
             FROM decl.solicitud s
            WHERE NOT EXISTS (SELECT 1
                                FROM decl.linea l
                               WHERE l.campana      = s.campana
                                 AND l.id_solicitud = s.id_solicitud))          AS c06,
        (SELECT COUNT(*)
           FROM eti e
          WHERE e.clase IN ('T1', 'T2', 'T4', 'C1', 'C3')
            AND NOT EXISTS (SELECT 1
                              FROM decl.linea l
                             WHERE l.campana  = e.campana
                               AND l.id_linea = e.id_linea))                    AS c14,
        (SELECT COUNT(*)
           FROM eti e
          WHERE e.clase IN ('T3', 'C2')
            AND NOT EXISTS (SELECT 1
                              FROM rec
                             WHERE rec.campana = e.campana
                               AND rec.dn_oid  = e.dn_oid))                     AS c27
      FROM dual
),
c_lin AS (
    SELECT
        SUM(ajena)                                                              AS c02,
        SUM(otro_municipio)                                                     AS c07,
        SUM(CASE WHEN NVL(clase_linea, '-') <> 'T1' AND auditable = 0
                 THEN 1 ELSE 0 END)                                             AS c08,
        SUM(CASE WHEN normal = 1
                  AND (NVL(clase_uso, '-') <> 'AGRICOLA' OR NVL(s_ref, 0) < 1
                       OR grupo_declarado <> NVL(grupo_uso, '-'))
                 THEN 1 ELSE 0 END)                                             AS c10,
        SUM(CASE WHEN normal = 1 AND m2 > s_ref THEN 1 ELSE 0 END)              AS c11,
        SUM(CASE WHEN clase_linea = 'T1' AND dn_oid IS NOT NULL
                 THEN 1 ELSE 0 END)                                             AS c12,
        SUM(CASE WHEN clase_linea = 'T1'
                  AND (maximo_parcela IS NULL OR numero <= maximo_parcela)
                 THEN 1 ELSE 0 END)                                             AS c13,
        SUM(CASE WHEN clase_linea IN ('T2', 'T4', 'C1', 'C3')
                  AND (dn_oid IS NULL OR dn_etiqueta IS NULL OR dn_etiqueta <> dn_oid)
                 THEN 1 ELSE 0 END)                                             AS c15,
        SUM(CASE WHEN clase_linea IN ('T2', 'C1', 'C3')
                  AND (NVL(clase_uso, '-') <> 'AGRICOLA'
                       OR grupo_declarado <> NVL(grupo_uso, '-'))
                 THEN 1 ELSE 0 END)                                             AS c17,
        SUM(CASE WHEN clase_linea = 'T2'
                  AND (exceso < a_bajo - 1E-12 OR exceso > a_alto + 1E-12)
                 THEN 1 ELSE 0 END)                                             AS c18,
        SUM(CASE WHEN clase_linea = 'C1'
                  AND (exceso < c_bajo - 1E-12 OR exceso > c_alto + 1E-12)
                 THEN 1 ELSE 0 END)                                             AS c19,
        SUM(CASE WHEN clase_linea IN ('T2', 'C1', 'C3')
                  AND (magnitud_linea IS NULL OR exceso IS NULL
                       OR ABS(magnitud_linea - exceso) > 1E-9)
                 THEN 1 ELSE 0 END)                                             AS c20,
        SUM(CASE WHEN clase_linea = 'T2' AND pastos = 1 AND m2 > FLOOR(sup_geom)
                 THEN 1 ELSE 0 END)                                             AS c21,
        SUM(CASE WHEN clase_linea = 'C1' AND pastos = 1 THEN 1 ELSE 0 END)      AS c22,
        SUM(CASE WHEN clase_linea = 'C3' AND pastos = 0 THEN 1 ELSE 0 END)      AS c23,
        SUM(CASE WHEN clase_linea = 'C3' AND m2 <> FLOOR(s_ref)
                 THEN 1 ELSE 0 END)                                             AS c24,
        SUM(CASE WHEN clase_linea = 'T4'
                  AND (NVL(clase_uso, '-') <> 'NO_AGRICOLA' OR compatible = 1)
                 THEN 1 ELSE 0 END)                                             AS c25,
        SUM(CASE WHEN clase_linea = 'T4' AND m2 > s_ref THEN 1 ELSE 0 END)      AS c26,
        SUM(CASE WHEN NVL(clase_linea, '-') <> 'T1' AND id_pago IS NULL
                 THEN 1 ELSE 0 END)                                             AS c35,
        SUM(CASE WHEN clase_linea = 'T1' AND id_pago IS NOT NULL
                 THEN 1 ELSE 0 END)                                             AS c36,
        SUM(CASE WHEN id_pago IS NOT NULL
                  AND (importe_ha IS NULL
                       OR importe <> ROUND(sup_declarada_ha * importe_ha, 2))
                 THEN 1 ELSE 0 END)                                             AS c37
      FROM lin
),
c_rec AS (
    SELECT
        SUM(CASE WHEN r.clase IS NULL AND r.lineas > 1 THEN 1 ELSE 0 END)       AS c09,
        SUM(CASE WHEN r.clase IN ('T2', 'T4', 'C1', 'C3') AND r.lineas <> 1
                 THEN 1 ELSE 0 END)                                             AS c16,
        SUM(CASE WHEN r.clase IN ('T3', 'C2')
                  AND r.lineas NOT BETWEEN gen.k_min AND gen.k_max
                 THEN 1 ELSE 0 END)                                             AS c28,
        SUM(CASE WHEN r.clase IN ('T3', 'C2') AND r.solicitantes <> r.lineas
                 THEN 1 ELSE 0 END)                                             AS c29,
        SUM(CASE WHEN r.clase IN ('T3', 'C2') AND r.m2_max > r.s_ref
                 THEN 1 ELSE 0 END)                                             AS c30,
        SUM(CASE WHEN r.clase IN ('T3', 'C2')
                  AND (NVL(r.clase_uso, '-') <> 'AGRICOLA' OR r.pastos = 1
                       OR r.otro_grupo > 0)
                 THEN 1 ELSE 0 END)                                             AS c31,
        SUM(CASE WHEN r.clase = 'T3'
                  AND (r.exceso < gen.a_bajo - 1E-12 OR r.exceso > gen.a_alto + 1E-12)
                 THEN 1 ELSE 0 END)                                             AS c32,
        SUM(CASE WHEN r.clase = 'C2'
                  AND (r.exceso < gen.c_bajo - 1E-12 OR r.exceso > gen.c_alto + 1E-12)
                 THEN 1 ELSE 0 END)                                             AS c33,
        SUM(CASE WHEN r.clase IN ('T3', 'C2')
                  AND (r.magnitud IS NULL OR r.exceso IS NULL
                       OR ABS(r.magnitud - r.exceso) > 1E-9)
                 THEN 1 ELSE 0 END)                                             AS c34
      FROM rec r
     CROSS JOIN gen
)
SELECT comprobacion,
       NVL(fallos, 0) AS fallos
  FROM (SELECT * FROM c_otros CROSS JOIN c_lin CROSS JOIN c_rec)
UNPIVOT INCLUDE NULLS (fallos FOR comprobacion IN (
    c01 AS '01 Carga más reciente no COMPLETA o sin generación en VERDAD',
    c02 AS '02 Línea de otra campaña o de una provincia ajena a la generación',
    c03 AS '03 Etiqueta de otra campaña',
    c04 AS '04 Identificador de solicitante sin el formato SOL y siete cifras',
    c05 AS '05 Identificador con formato de DNI, NIE o NIF de persona jurídica',
    c06 AS '06 Solicitante sin solicitud o solicitud sin líneas',
    c07 AS '07 Línea de un solicitante de otro municipio',
    c08 AS '08 Línea (salvo T1) que no cita un recinto auditable',
    c09 AS '09 Recinto sin etiqueta con más de una línea',
    c10 AS '10 Línea normal en recinto no declarable o con otro grupo',
    c11 AS '11 Línea normal que excede la superficie de referencia',
    c12 AS '12 T1 que cita un recinto existente',
    c13 AS '13 T1 con número no mayor que el máximo de su parcela',
    c14 AS '14 Etiqueta por línea sin su línea en DECL.LINEA',
    c15 AS '15 Etiqueta por línea con un recinto distinto del de la línea',
    c16 AS '16 Recinto con etiqueta por línea y más de una línea',
    c17 AS '17 T2, C1 o C3 en recinto no agrícola o con otro grupo',
    c18 AS '18 T2 con exceso fuera de la banda de anomalía',
    c19 AS '19 C1 con exceso fuera de la banda de control',
    c20 AS '20 T2, C1 o C3 con magnitud distinta del exceso',
    c21 AS '21 T2 en pastos por encima de la superficie geométrica',
    c22 AS '22 C1 en recinto de pastos con CSP < 100',
    c23 AS '23 C3 en recinto que no es de pastos con CSP < 100',
    c24 AS '24 C3 con superficie distinta de la de referencia sin decimales',
    c25 AS '25 T4 en recinto agrícola o con par uso-grupo admitido',
    c26 AS '26 T4 con superficie mayor que la de referencia',
    c27 AS '27 T3 o C2 en recinto sin líneas',
    c28 AS '28 T3 o C2 con un número de líneas fuera del intervalo',
    c29 AS '29 T3 o C2 con solicitantes repetidos',
    c30 AS '30 T3 o C2 con una línea que excede por sí sola la referencia',
    c31 AS '31 T3 o C2 en recinto no agrícola, de pastos o con otro grupo',
    c32 AS '32 T3 con exceso de la suma fuera de la banda de anomalía',
    c33 AS '33 C2 con exceso de la suma fuera de la banda de control',
    c34 AS '34 T3 o C2 con magnitud distinta del exceso de la suma',
    c35 AS '35 Línea (salvo T1) sin pago',
    c36 AS '36 Línea T1 con pago',
    c37 AS '37 Pago distinto de superficie × importe de la región'))
 ORDER BY comprobacion;


-- 5. Restricciones tras la carga (criterio (a) del OE2). Esperado: 0 en
--    SIN_VALIDAR y, si aún no se han creado las vistas materializadas del
--    visor, los mismos totales que en prueba_oe2.sql (AUD 36, CARTO 70,
--    DECL 49 y VERDAD 19). Con ellas, AUD tiene 68: 11_aud_visor.sql
--    añade las claves primarias de las tres vistas, y el gestor define en
--    sus columnas 29 restricciones NOT NULL (comprobado el 10/12/2026).
SELECT CAST(owner AS VARCHAR2(8)) AS owner,
       COUNT(*) AS restricciones,
       SUM(CASE WHEN status = 'ENABLED' AND validated = 'VALIDATED'
                THEN 0 ELSE 1 END) AS sin_validar
  FROM dba_constraints
 WHERE owner IN ('AUD', 'CARTO', 'DECL', 'VERDAD')
   AND table_name NOT LIKE 'BIN$%'
 GROUP BY owner
 ORDER BY owner;


-- 6. Número de líneas de los casos T3 y C2 (información). El generador
--    sortea dos o tres solicitantes en cada intento y descarta el intento
--    si, al redondear cada parte por defecto al metro cuadrado, el exceso
--    sale de su banda; con tres partes se pierde más superficie, así que
--    cabe esperar algo menos de tres líneas que de dos.
SELECT e.clase,
       x.lineas,
       COUNT(*) AS recintos
  FROM verdad.etiqueta e
  JOIN (SELECT r.campana, r.dn_oid, COUNT(*) AS lineas
          FROM decl.linea l
          JOIN carto.recinto r
            ON r.campana   = l.campana   AND r.provincia = l.provincia
           AND r.municipio = l.municipio AND r.agregado  = l.agregado
           AND r.zona      = l.zona      AND r.poligono  = l.poligono
           AND r.parcela   = l.parcela   AND r.recinto   = l.recinto
         GROUP BY r.campana, r.dn_oid) x
    ON x.campana = e.campana AND x.dn_oid = e.dn_oid
 WHERE e.id_generacion = (SELECT c.id_generacion
                            FROM decl.carga c
                           WHERE c.inicio = (SELECT MAX(inicio) FROM decl.carga))
   AND e.clase IN ('T3', 'C2')
 GROUP BY e.clase, x.lineas
 ORDER BY e.clase, x.lineas;
