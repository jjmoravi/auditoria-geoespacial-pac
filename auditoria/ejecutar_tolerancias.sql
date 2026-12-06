-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- ejecutar_tolerancias.sql (primera versión, 05/12/2026)
-- Criterio (b) del OE4: la auditoría con las otras cinco tolerancias de la
-- Tabla 7 (relativas de 0, 0,5 %, 1 % y 5 %, y absoluta de 0,1 ha), sin
-- cambiar el código, sobre la generación cargada en DECL. Ninguna de las
-- cinco actualiza el visor (p_visor => FALSE).
--
-- Termina con otra ejecución con la tolerancia nominal (relativa, 2 %),
-- que sí actualiza el visor, por tres razones:
--   - el visor y la última ejecución quedan con la nominal, que es la que
--     se mostrará en QGIS;
--   - evaluar_auditoria.sql, que por defecto evalúa la última ejecución,
--     sigue evaluando la nominal;
--   - es una tercera repetición de la nominal (criterio (c) del OE6).
--
-- Ejecutar conectado como AUD a FREEPDB1, con «Ejecutar script» (F5),
-- después de ejecutar_auditoria.sql. Después, evaluar_tolerancias.sql
-- como EVAL.
-- =====================================================================

SET SERVEROUTPUT ON SIZE UNLIMITED


-- 1. Las cinco tolerancias de la Tabla 7 distintas de la nominal, sin
--    actualizar el visor.
BEGIN
    aud.auditoria.ejecutar('RELATIVA', 0, FALSE);
END;
/

BEGIN
    aud.auditoria.ejecutar('RELATIVA', 0.005, FALSE);
END;
/

BEGIN
    aud.auditoria.ejecutar('RELATIVA', 0.01, FALSE);
END;
/

BEGIN
    aud.auditoria.ejecutar('RELATIVA', 0.05, FALSE);
END;
/

BEGIN
    aud.auditoria.ejecutar('ABSOLUTA', 1000, FALSE);       -- 0,1 ha, en m²
END;
/


-- 2. De nuevo la nominal, que actualiza el visor: solo las vistas de
--    alertas, porque la ocupación es de la misma generación.
BEGIN
    aud.auditoria.ejecutar('RELATIVA', 0.02);
END;
/


-- 3. Ejecuciones de la generación cargada, con la hora de Madrid y la
--    duración en segundos (de INICIO a FIN, sin el visor, cuyo tiempo
--    figura en el mensaje).
SELECT e.id_ejecucion,
       e.tipo_tolerancia,
       e.tolerancia,
       e.estado,
       TO_CHAR(e.inicio AT TIME ZONE 'Europe/Madrid', 'DD/MM/YYYY HH24:MI:SS') AS inicio,
       ROUND(EXTRACT(DAY    FROM (e.fin - e.inicio)) * 86400
           + EXTRACT(HOUR   FROM (e.fin - e.inicio)) * 3600
           + EXTRACT(MINUTE FROM (e.fin - e.inicio)) * 60
           + EXTRACT(SECOND FROM (e.fin - e.inicio)), 1)                     AS segundos
  FROM aud.ejecucion e
 WHERE e.id_generacion = (SELECT id_generacion FROM aud.generacion_cargada)
 ORDER BY e.id_ejecucion;

SELECT e.id_ejecucion, e.mensaje
  FROM aud.ejecucion e
 WHERE e.id_generacion = (SELECT id_generacion FROM aud.generacion_cargada)
 ORDER BY e.id_ejecucion;


-- 4. Alertas por ejecución y tipo. Esperado con la nominal y la
--    generación 1 de Córdoba: T1 3.742, T2 3.742, T3 3.741 y T4 3.741,
--    como en las dos primeras. Con las demás tolerancias, las diferencias
--    las explica evaluar_tolerancias.sql.
SELECT e.id_ejecucion,
       e.tipo_tolerancia,
       e.tolerancia,
       COUNT(CASE WHEN a.tipo = 'T1' THEN 1 END) AS t1,
       COUNT(CASE WHEN a.tipo = 'T2' THEN 1 END) AS t2,
       COUNT(CASE WHEN a.tipo = 'T3' THEN 1 END) AS t3,
       COUNT(CASE WHEN a.tipo = 'T4' THEN 1 END) AS t4,
       COUNT(a.tipo)                             AS total
  FROM aud.ejecucion e
  LEFT JOIN aud.alerta a
    ON a.id_ejecucion = e.id_ejecucion
 WHERE e.estado = 'COMPLETA'
   AND e.id_generacion = (SELECT id_generacion FROM aud.generacion_cargada)
 GROUP BY e.id_ejecucion, e.tipo_tolerancia, e.tolerancia
 ORDER BY e.id_ejecucion;


-- 5. Reproducibilidad (criterio (c) del OE6): alertas de la primera
--    ejecución nominal de la generación cargada que no están, idénticas,
--    en la última, y al revés. Esperado: 0 y 0.
WITH nominales AS (
    SELECT MIN(id_ejecucion) AS primera,
           MAX(id_ejecucion) AS ultima
      FROM aud.ejecucion
     WHERE estado = 'COMPLETA'
       AND tipo_tolerancia = 'RELATIVA'
       AND tolerancia = 0.02
       AND id_generacion = (SELECT id_generacion FROM aud.generacion_cargada)
),
a1 AS (
    SELECT n_alerta, tipo, campana, id_linea, dn_oid, exceso, importe
      FROM aud.alerta
     WHERE id_ejecucion = (SELECT primera FROM nominales)
),
a2 AS (
    SELECT n_alerta, tipo, campana, id_linea, dn_oid, exceso, importe
      FROM aud.alerta
     WHERE id_ejecucion = (SELECT ultima FROM nominales)
)
SELECT (SELECT primera FROM nominales)                           AS primera,
       (SELECT ultima FROM nominales)                            AS ultima,
       (SELECT COUNT(*) FROM (SELECT * FROM a1 MINUS SELECT * FROM a2)) AS solo_en_primera,
       (SELECT COUNT(*) FROM (SELECT * FROM a2 MINUS SELECT * FROM a1)) AS solo_en_ultima
  FROM dual;


-- 6. Visor. Esperado: MV_ALERTA 11.224 y MV_ALERTA_T1 3.742, de la última
--    ejecución (la nominal), y MV_OCUPACION 318.024, de la generación 1.
SELECT 'MV_ALERTA' AS vista, COUNT(*) AS filas, MAX(id_ejecucion) AS de_ejecucion FROM aud.mv_alerta
UNION ALL
SELECT 'MV_ALERTA_T1', COUNT(*), MAX(id_ejecucion) FROM aud.mv_alerta_t1
UNION ALL
SELECT 'MV_OCUPACION', COUNT(*), MAX(id_generacion) FROM aud.mv_ocupacion;


-- 7. Espacio de AUD, en MiB, tras las ejecuciones (RNF5; registro de
--    cambios, K-06).
SELECT segment_name, segment_type, ROUND(SUM(bytes) / 1048576, 1) AS mib
  FROM user_segments
 GROUP BY segment_name, segment_type
 ORDER BY mib DESC;
