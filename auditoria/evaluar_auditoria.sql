-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- evaluar_auditoria.sql (primera versión, 20/11/2026)
-- Evaluación de una ejecución de la auditoría frente a la verdad de
-- referencia (apartados 3.3.4 y 4.6.3; OE5): verdaderos positivos (VP),
-- falsos positivos (FP) y falsos negativos (FN) por tipo, precisión P =
-- VP / (VP + FP), exhaustividad R = VP / (VP + FN) y F1 = 2·VP / (2·VP +
-- FP + FN), que equivale a 2PR / (P + R).
--
-- Cada alerta se empareja con la anomalía sembrada del mismo tipo en la
-- misma línea o, en T3, en el mismo recinto. Una alerta sobre un caso de
-- control, como sobre una línea normal, es un falso positivo.
--
-- Ejecutar conectado como EVAL a FREEPDB1, con «Ejecutar script» (F5).
-- Solo consulta. Por defecto evalúa la última ejecución completa; para
-- otra, cambie el 0 de DEFINE por su número.
-- =====================================================================

SET VERIFY OFF
DEFINE id_ejecucion = 0


-- 1. Ejecución evaluada.
SELECT e.id_ejecucion,
       e.id_generacion,
       e.tipo_tolerancia,
       e.tolerancia,
       e.version_auditoria,
       e.estado
  FROM aud.ejecucion e
 WHERE e.id_ejecucion = CASE WHEN &id_ejecucion = 0
                             THEN (SELECT MAX(id_ejecucion)
                                     FROM aud.ejecucion
                                    WHERE estado = 'COMPLETA')
                             ELSE &id_ejecucion
                        END;


-- 2. VP, FP, FN, P, R y F1 por tipo. Esperado con la tolerancia nominal:
--    P = R = F1 = 1 en los cuatro tipos (OE5 (a) exige 0,95 o más).
WITH e AS (
    SELECT id_ejecucion, id_generacion
      FROM aud.ejecucion
     WHERE id_ejecucion = CASE WHEN &id_ejecucion = 0
                               THEN (SELECT MAX(id_ejecucion)
                                       FROM aud.ejecucion
                                      WHERE estado = 'COMPLETA')
                               ELSE &id_ejecucion
                          END
),
alertas AS (
    SELECT a.tipo,
           a.campana,
           CASE WHEN a.tipo = 'T3' THEN a.dn_oid ELSE a.id_linea END AS clave
      FROM aud.alerta a
      JOIN e
        ON e.id_ejecucion = a.id_ejecucion
),
anomalias AS (
    SELECT t.clase AS tipo,
           t.campana,
           CASE WHEN t.clase = 'T3' THEN t.dn_oid ELSE t.id_linea END AS clave
      FROM verdad.etiqueta t
      JOIN e
        ON e.id_generacion = t.id_generacion
     WHERE t.clase IN ('T1', 'T2', 'T3', 'T4')
),
cruce AS (
    SELECT NVL(a.tipo, s.tipo) AS tipo,
           CASE WHEN a.clave IS NOT NULL AND s.clave IS NOT NULL THEN 'VP'
                WHEN a.clave IS NOT NULL THEN 'FP'
                ELSE 'FN'
           END AS resultado
      FROM alertas a
      FULL OUTER JOIN anomalias s
        ON s.tipo = a.tipo AND s.campana = a.campana AND s.clave = a.clave
),
cuentas AS (
    SELECT tipo,
           COUNT(CASE WHEN resultado = 'VP' THEN 1 END) AS vp,
           COUNT(CASE WHEN resultado = 'FP' THEN 1 END) AS fp,
           COUNT(CASE WHEN resultado = 'FN' THEN 1 END) AS fn
      FROM cruce
     GROUP BY tipo
),
tipos AS (
    SELECT 'T1' AS tipo FROM dual UNION ALL
    SELECT 'T2' FROM dual UNION ALL
    SELECT 'T3' FROM dual UNION ALL
    SELECT 'T4' FROM dual
)
SELECT t.tipo,
       NVL(c.vp, 0)                                            AS vp,
       NVL(c.fp, 0)                                            AS fp,
       NVL(c.fn, 0)                                            AS fn,
       ROUND(c.vp / NULLIF(c.vp + c.fp, 0), 6)                 AS p,
       ROUND(c.vp / NULLIF(c.vp + c.fn, 0), 6)                 AS r,
       ROUND(2 * c.vp / NULLIF(2 * c.vp + c.fp + c.fn, 0), 6)  AS f1
  FROM tipos t
  LEFT JOIN cuentas c
    ON c.tipo = t.tipo
 ORDER BY t.tipo;


-- 3. Origen de los falsos positivos: la clase de la etiqueta de su línea o
--    de su recinto (controles C1 a C3, u otra anomalía) o «sin etiqueta»
--    (línea normal). Esperado con la tolerancia nominal: ninguna fila.
WITH e AS (
    SELECT id_ejecucion, id_generacion
      FROM aud.ejecucion
     WHERE id_ejecucion = CASE WHEN &id_ejecucion = 0
                               THEN (SELECT MAX(id_ejecucion)
                                       FROM aud.ejecucion
                                      WHERE estado = 'COMPLETA')
                               ELSE &id_ejecucion
                          END
),
fp AS (
    SELECT a.tipo, a.campana, a.id_linea, a.dn_oid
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
    SELECT fp.tipo,
           NVL((SELECT MIN(t.clase)
                  FROM verdad.etiqueta t
                 WHERE t.id_generacion = (SELECT id_generacion FROM e)
                   AND t.campana = fp.campana
                   AND (t.id_linea = fp.id_linea OR t.dn_oid = fp.dn_oid)),
               'sin etiqueta') AS origen
      FROM fp
)
SELECT tipo, origen, COUNT(*) AS falsos_positivos
  FROM origen
 GROUP BY tipo, origen
 ORDER BY tipo, origen;


-- 4. Lista de falsos positivos y falsos negativos para su análisis
--    individual (criterio (c) del OE5): los 200 primeros. Para los FP, el
--    exceso observado por la auditoría; para los FN, el sembrado.
--    Esperado con la tolerancia nominal: ninguna fila.
WITH e AS (
    SELECT id_ejecucion, id_generacion
      FROM aud.ejecucion
     WHERE id_ejecucion = CASE WHEN &id_ejecucion = 0
                               THEN (SELECT MAX(id_ejecucion)
                                       FROM aud.ejecucion
                                      WHERE estado = 'COMPLETA')
                               ELSE &id_ejecucion
                          END
),
alertas AS (
    SELECT a.tipo, a.campana, a.id_linea, a.dn_oid, a.exceso,
           CASE WHEN a.tipo = 'T3' THEN a.dn_oid ELSE a.id_linea END AS clave
      FROM aud.alerta a
      JOIN e
        ON e.id_ejecucion = a.id_ejecucion
),
anomalias AS (
    SELECT t.clase AS tipo, t.campana, t.id_linea, t.dn_oid, t.magnitud,
           CASE WHEN t.clase = 'T3' THEN t.dn_oid ELSE t.id_linea END AS clave
      FROM verdad.etiqueta t
      JOIN e
        ON e.id_generacion = t.id_generacion
     WHERE t.clase IN ('T1', 'T2', 'T3', 'T4')
)
SELECT *
  FROM (SELECT 'FP' AS resultado, a.tipo, a.campana, a.id_linea, a.dn_oid,
               a.exceso AS exceso_o_magnitud
          FROM alertas a
         WHERE NOT EXISTS (SELECT 1 FROM anomalias s
                            WHERE s.tipo = a.tipo AND s.campana = a.campana
                              AND s.clave = a.clave)
        UNION ALL
        SELECT 'FN', s.tipo, s.campana, s.id_linea, s.dn_oid, s.magnitud
          FROM anomalias s
         WHERE NOT EXISTS (SELECT 1 FROM alertas a
                            WHERE a.tipo = s.tipo AND a.campana = s.campana
                              AND a.clave = s.clave))
 ORDER BY resultado, tipo, campana, id_linea, dn_oid
 FETCH FIRST 200 ROWS ONLY;


-- 5. Falsos positivos procedentes de los controles, por clase. Indica
--    cuántos casos próximos al umbral alertan (apartado 4.6.3).
WITH e AS (
    SELECT id_ejecucion, id_generacion
      FROM aud.ejecucion
     WHERE id_ejecucion = CASE WHEN &id_ejecucion = 0
                               THEN (SELECT MAX(id_ejecucion)
                                       FROM aud.ejecucion
                                      WHERE estado = 'COMPLETA')
                               ELSE &id_ejecucion
                          END
)
SELECT t.clase                                       AS control,
       COUNT(DISTINCT NVL(t.id_linea, t.dn_oid))     AS casos,
       COUNT(DISTINCT CASE WHEN a.id_ejecucion IS NOT NULL
                           THEN NVL(t.id_linea, t.dn_oid) END) AS con_alerta
  FROM verdad.etiqueta t
  JOIN e
    ON e.id_generacion = t.id_generacion
  LEFT JOIN aud.alerta a
    ON a.id_ejecucion = e.id_ejecucion
   AND a.campana = t.campana
   AND ((t.id_linea IS NOT NULL AND a.id_linea = t.id_linea)
        OR (t.id_linea IS NULL AND a.dn_oid = t.dn_oid))
 WHERE t.clase IN ('C1', 'C2', 'C3')
 GROUP BY t.clase
 ORDER BY t.clase;

UNDEFINE id_ejecucion
