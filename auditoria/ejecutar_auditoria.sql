-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- ejecutar_auditoria.sql (primera versión, 20/11/2026)
-- Ejecuta la auditoría con la tolerancia nominal (relativa, 2 %) sobre la
-- generación cargada en DECL, la repite para comprobar que da las mismas
-- alertas (criterio (c) del OE6) y muestra los resultados.
--
-- Ejecutar conectado como AUD a FREEPDB1, con «Ejecutar script» (F5),
-- después de 10, 11 y 12. La primera ejecución actualiza también la
-- ocupación del visor (unos 318.000 recintos con su geometría en
-- Córdoba), así que puede tardar unos minutos.
--
-- Otras tolerancias (Tabla 7), sin cambiar el código (criterio (b) del
-- OE4):
--   EXEC aud.auditoria.ejecutar('RELATIVA', 0)
--   EXEC aud.auditoria.ejecutar('RELATIVA', 0.005)
--   EXEC aud.auditoria.ejecutar('RELATIVA', 0.01)
--   EXEC aud.auditoria.ejecutar('RELATIVA', 0.05)
--   EXEC aud.auditoria.ejecutar('ABSOLUTA', 1000)      -- 0,1 ha
-- y, sin actualizar el visor: EXEC aud.auditoria.ejecutar('RELATIVA', 0.02, FALSE)
-- =====================================================================

SET SERVEROUTPUT ON SIZE UNLIMITED


-- 1. Ejecución con la tolerancia nominal.
BEGIN
    aud.auditoria.ejecutar('RELATIVA', 0.02);
END;
/


-- 2. Segunda ejecución con la misma tolerancia. La ocupación del visor no
--    se vuelve a actualizar, porque la generación es la misma.
BEGIN
    aud.auditoria.ejecutar('RELATIVA', 0.02);
END;
/


-- 3. Ejecuciones registradas, con las horas en hora de Madrid.
SELECT id_ejecucion,
       id_generacion,
       tipo_tolerancia,
       tolerancia,
       version_auditoria,
       estado,
       TO_CHAR(inicio AT TIME ZONE 'Europe/Madrid', 'DD/MM/YYYY HH24:MI:SS') AS inicio,
       TO_CHAR(fin AT TIME ZONE 'Europe/Madrid', 'DD/MM/YYYY HH24:MI:SS')    AS fin
  FROM aud.ejecucion
 ORDER BY id_ejecucion;

SELECT id_ejecucion, mensaje
  FROM aud.ejecucion
 ORDER BY id_ejecucion;


-- 4. Alertas de las dos últimas ejecuciones, por tipo. Esperado con la
--    generación 1 de Córdoba: T1 3.742, T2 3.742, T3 3.741 y T4 3.741 en
--    las dos.
SELECT a.id_ejecucion,
       a.tipo,
       COUNT(*)          AS alertas,
       SUM(a.importe)    AS importe,
       MIN(a.exceso)     AS exceso_minimo,
       MAX(a.exceso)     AS exceso_maximo
  FROM aud.alerta a
 WHERE a.id_ejecucion IN (SELECT id_ejecucion
                            FROM (SELECT id_ejecucion
                                    FROM aud.ejecucion
                                   WHERE estado = 'COMPLETA'
                                   ORDER BY id_ejecucion DESC)
                           WHERE ROWNUM <= 2)
 GROUP BY a.id_ejecucion, a.tipo
 ORDER BY a.id_ejecucion, a.tipo;


-- 5. Reproducibilidad (criterio (c) del OE6): alertas de una de las dos
--    últimas ejecuciones que no están, idénticas, en la otra. Esperado: 0
--    y 0.
WITH ultimas AS (
    SELECT MAX(id_ejecucion) AS segunda,
           MIN(id_ejecucion) AS primera
      FROM (SELECT id_ejecucion
              FROM (SELECT id_ejecucion
                      FROM aud.ejecucion
                     WHERE estado = 'COMPLETA'
                     ORDER BY id_ejecucion DESC)
             WHERE ROWNUM <= 2)
),
a1 AS (
    SELECT n_alerta, tipo, campana, id_linea, dn_oid, exceso, importe
      FROM aud.alerta
     WHERE id_ejecucion = (SELECT primera FROM ultimas)
),
a2 AS (
    SELECT n_alerta, tipo, campana, id_linea, dn_oid, exceso, importe
      FROM aud.alerta
     WHERE id_ejecucion = (SELECT segunda FROM ultimas)
)
SELECT (SELECT primera FROM ultimas)                             AS primera,
       (SELECT segunda FROM ultimas)                             AS segunda,
       (SELECT COUNT(*) FROM (SELECT * FROM a1 MINUS SELECT * FROM a2)) AS solo_en_primera,
       (SELECT COUNT(*) FROM (SELECT * FROM a2 MINUS SELECT * FROM a1)) AS solo_en_segunda
  FROM dual;


-- 6. Resumen por provincia de la última ejecución.
SELECT * FROM aud.resumen_provincia ORDER BY campana, provincia;


-- 7. Líneas sobre recintos no auditables (decisión D6). Esperado: 0 líneas
--    en todos, porque el generador solo usa recintos auditables.
SELECT provincia, COUNT(*) AS recintos, SUM(lineas) AS lineas
  FROM aud.recinto_no_auditable
 GROUP BY provincia
 ORDER BY provincia;


-- 8. Visor. Esperado con la generación 1 de Córdoba: MV_ALERTA 11.224
--    (T2, T3 y T4), MV_ALERTA_T1 3.742 y MV_OCUPACION 318.024; índices
--    espaciales VALID / VALID / VALID.
SELECT 'MV_ALERTA' AS vista, COUNT(*) AS filas, MAX(id_ejecucion) AS de_ejecucion FROM aud.mv_alerta
UNION ALL
SELECT 'MV_ALERTA_T1', COUNT(*), MAX(id_ejecucion) FROM aud.mv_alerta_t1
UNION ALL
SELECT 'MV_OCUPACION', COUNT(*), MAX(id_generacion) FROM aud.mv_ocupacion;

SELECT table_name, index_name, status, domidx_status, domidx_opstatus
  FROM user_indexes
 WHERE table_name IN ('MV_ALERTA', 'MV_ALERTA_T1', 'MV_OCUPACION')
 ORDER BY table_name, index_name;


-- 9. Espacio de AUD, en MiB (requisito RNF5; registro de cambios, K-06).
SELECT segment_name, segment_type, ROUND(SUM(bytes) / 1048576, 1) AS mib
  FROM user_segments
 GROUP BY segment_name, segment_type
 ORDER BY mib DESC;
