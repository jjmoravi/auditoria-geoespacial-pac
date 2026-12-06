-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- evaluar_tolerancias.sql (primera versión, 05/12/2026)
-- Evaluación de todas las ejecuciones completas de una generación frente
-- a la verdad de referencia (OE5; criterio (b) del OE4; Tabla 7). Calcula
-- lo mismo que evaluar_auditoria.sql para cada ejecución: VP, FP y FN por
-- tipo, P, R y F1. Añade un total por ejecución con los cuatro tipos
-- juntos, el origen de los falsos positivos y la magnitud sembrada de los
-- falsos negativos.
--
-- Ejecutar conectado como EVAL a FREEPDB1, con «Ejecutar script» (F5),
-- después de ejecutar_tolerancias.sql. Solo consulta. Por defecto evalúa
-- la generación de la última ejecución completa; para otra, cambie el 0
-- de DEFINE por su número.
-- =====================================================================

SET VERIFY OFF
DEFINE id_generacion = 0


-- 1. Ejecuciones evaluadas.
SELECT x.id_ejecucion,
       x.id_generacion,
       x.tipo_tolerancia,
       x.tolerancia,
       x.version_auditoria
  FROM aud.ejecucion x
 WHERE x.estado = 'COMPLETA'
   AND x.id_generacion = CASE WHEN &id_generacion = 0
                              THEN (SELECT y.id_generacion
                                      FROM aud.ejecucion y
                                     WHERE y.id_ejecucion = (SELECT MAX(z.id_ejecucion)
                                                               FROM aud.ejecucion z
                                                              WHERE z.estado = 'COMPLETA'))
                              ELSE &id_generacion
                         END
 ORDER BY x.id_ejecucion;


-- 2. VP, FP, FN, P, R y F1 por ejecución y tipo, y una fila «Total» por
--    ejecución con los cuatro tipos juntos. Esperado con la nominal: P = R
--    = F1 = 1 en los cuatro tipos (OE5 (a) exige 0,95 o más).
WITH e AS (
    SELECT x.id_ejecucion, x.id_generacion, x.tipo_tolerancia, x.tolerancia
      FROM aud.ejecucion x
     WHERE x.estado = 'COMPLETA'
       AND x.id_generacion = CASE WHEN &id_generacion = 0
                                  THEN (SELECT y.id_generacion
                                          FROM aud.ejecucion y
                                         WHERE y.id_ejecucion = (SELECT MAX(z.id_ejecucion)
                                                                   FROM aud.ejecucion z
                                                                  WHERE z.estado = 'COMPLETA'))
                                  ELSE &id_generacion
                             END
),
alertas AS (
    SELECT a.id_ejecucion,
           a.tipo,
           a.campana,
           CASE WHEN a.tipo = 'T3' THEN a.dn_oid ELSE a.id_linea END AS clave
      FROM aud.alerta a
      JOIN e
        ON e.id_ejecucion = a.id_ejecucion
),
anomalias AS (
    SELECT e.id_ejecucion,
           t.clase AS tipo,
           t.campana,
           CASE WHEN t.clase = 'T3' THEN t.dn_oid ELSE t.id_linea END AS clave
      FROM verdad.etiqueta t
      JOIN e
        ON e.id_generacion = t.id_generacion
     WHERE t.clase IN ('T1', 'T2', 'T3', 'T4')
),
cruce AS (
    SELECT NVL(a.id_ejecucion, s.id_ejecucion) AS id_ejecucion,
           NVL(a.tipo, s.tipo)                 AS tipo,
           CASE WHEN a.clave IS NOT NULL AND s.clave IS NOT NULL THEN 'VP'
                WHEN a.clave IS NOT NULL THEN 'FP'
                ELSE 'FN'
           END AS resultado
      FROM alertas a
      FULL OUTER JOIN anomalias s
        ON s.id_ejecucion = a.id_ejecucion
       AND s.tipo = a.tipo AND s.campana = a.campana AND s.clave = a.clave
),
cuentas AS (
    SELECT id_ejecucion,
           tipo,
           COUNT(CASE WHEN resultado = 'VP' THEN 1 END) AS vp,
           COUNT(CASE WHEN resultado = 'FP' THEN 1 END) AS fp,
           COUNT(CASE WHEN resultado = 'FN' THEN 1 END) AS fn
      FROM cruce
     GROUP BY id_ejecucion, tipo
),
tipos AS (
    SELECT 'T1' AS tipo FROM dual UNION ALL
    SELECT 'T2' FROM dual UNION ALL
    SELECT 'T3' FROM dual UNION ALL
    SELECT 'T4' FROM dual
)
SELECT e.id_ejecucion,
       e.tipo_tolerancia,
       e.tolerancia,
       CASE WHEN GROUPING(t.tipo) = 1 THEN 'Total' ELSE t.tipo END          AS tipo,
       NVL(SUM(c.vp), 0)                                                     AS vp,
       NVL(SUM(c.fp), 0)                                                     AS fp,
       NVL(SUM(c.fn), 0)                                                     AS fn,
       ROUND(SUM(c.vp) / NULLIF(SUM(c.vp) + SUM(c.fp), 0), 6)                AS p,
       ROUND(SUM(c.vp) / NULLIF(SUM(c.vp) + SUM(c.fn), 0), 6)                AS r,
       ROUND(2 * SUM(c.vp) / NULLIF(2 * SUM(c.vp) + SUM(c.fp) + SUM(c.fn), 0), 6) AS f1
  FROM e
 CROSS JOIN tipos t
  LEFT JOIN cuentas c
    ON c.id_ejecucion = e.id_ejecucion AND c.tipo = t.tipo
 GROUP BY GROUPING SETS ((e.id_ejecucion, e.tipo_tolerancia, e.tolerancia, t.tipo),
                         (e.id_ejecucion, e.tipo_tolerancia, e.tolerancia))
 ORDER BY e.id_ejecucion, GROUPING(t.tipo), t.tipo;


-- 3. Origen de los falsos positivos por ejecución: la clase de la etiqueta
--    de su línea o de su recinto (controles C1 a C3, u otra anomalía) o
--    «sin etiqueta» (línea normal). Con la nominal, ninguna fila; con una
--    tolerancia menor, los controles próximos al umbral (apartado 4.6.3).
WITH e AS (
    SELECT x.id_ejecucion, x.id_generacion, x.tipo_tolerancia, x.tolerancia
      FROM aud.ejecucion x
     WHERE x.estado = 'COMPLETA'
       AND x.id_generacion = CASE WHEN &id_generacion = 0
                                  THEN (SELECT y.id_generacion
                                          FROM aud.ejecucion y
                                         WHERE y.id_ejecucion = (SELECT MAX(z.id_ejecucion)
                                                                   FROM aud.ejecucion z
                                                                  WHERE z.estado = 'COMPLETA'))
                                  ELSE &id_generacion
                             END
),
fp AS (
    SELECT e.id_ejecucion, e.id_generacion, a.tipo, a.campana, a.id_linea, a.dn_oid
      FROM aud.alerta a
      JOIN e
        ON e.id_ejecucion = a.id_ejecucion
     WHERE NOT EXISTS (SELECT 1
                         FROM verdad.etiqueta t
                        WHERE t.id_generacion = e.id_generacion
                          AND t.clase   = a.tipo
                          AND t.campana = a.campana
                          AND ((a.tipo = 'T3' AND t.dn_oid = a.dn_oid)
                               OR (a.tipo <> 'T3' AND t.id_linea = a.id_linea)))
),
origen AS (
    SELECT fp.id_ejecucion,
           fp.tipo,
           NVL((SELECT MIN(t.clase)
                  FROM verdad.etiqueta t
                 WHERE t.id_generacion = fp.id_generacion
                   AND t.campana = fp.campana
                   AND (t.id_linea = fp.id_linea OR t.dn_oid = fp.dn_oid)),
               'sin etiqueta') AS origen
      FROM fp
)
SELECT o.id_ejecucion,
       e.tipo_tolerancia,
       e.tolerancia,
       o.tipo,
       o.origen,
       COUNT(*) AS falsos_positivos
  FROM origen o
  JOIN e
    ON e.id_ejecucion = o.id_ejecucion
 GROUP BY o.id_ejecucion, e.tipo_tolerancia, e.tolerancia, o.tipo, o.origen
 ORDER BY o.id_ejecucion, o.tipo, o.origen;


-- 4. Falsos negativos por ejecución y tipo, con la magnitud sembrada
--    mínima y máxima de las anomalías que no alertaron. Con la nominal,
--    ninguna fila.
WITH e AS (
    SELECT x.id_ejecucion, x.id_generacion, x.tipo_tolerancia, x.tolerancia
      FROM aud.ejecucion x
     WHERE x.estado = 'COMPLETA'
       AND x.id_generacion = CASE WHEN &id_generacion = 0
                                  THEN (SELECT y.id_generacion
                                          FROM aud.ejecucion y
                                         WHERE y.id_ejecucion = (SELECT MAX(z.id_ejecucion)
                                                                   FROM aud.ejecucion z
                                                                  WHERE z.estado = 'COMPLETA'))
                                  ELSE &id_generacion
                             END
),
alertas AS (
    SELECT a.id_ejecucion,
           a.tipo,
           a.campana,
           CASE WHEN a.tipo = 'T3' THEN a.dn_oid ELSE a.id_linea END AS clave
      FROM aud.alerta a
      JOIN e
        ON e.id_ejecucion = a.id_ejecucion
),
anomalias AS (
    SELECT e.id_ejecucion,
           t.clase AS tipo,
           t.campana,
           t.magnitud,
           CASE WHEN t.clase = 'T3' THEN t.dn_oid ELSE t.id_linea END AS clave
      FROM verdad.etiqueta t
      JOIN e
        ON e.id_generacion = t.id_generacion
     WHERE t.clase IN ('T1', 'T2', 'T3', 'T4')
)
SELECT s.id_ejecucion,
       e.tipo_tolerancia,
       e.tolerancia,
       s.tipo,
       COUNT(*)         AS falsos_negativos,
       MIN(s.magnitud)  AS magnitud_minima,
       MAX(s.magnitud)  AS magnitud_maxima
  FROM anomalias s
  JOIN e
    ON e.id_ejecucion = s.id_ejecucion
 WHERE NOT EXISTS (SELECT 1
                     FROM alertas a
                    WHERE a.id_ejecucion = s.id_ejecucion
                      AND a.tipo = s.tipo AND a.campana = s.campana
                      AND a.clave = s.clave)
 GROUP BY s.id_ejecucion, e.tipo_tolerancia, e.tolerancia, s.tipo
 ORDER BY s.id_ejecucion, s.tipo;
