-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- diagnostico_bloqueos.sql
-- Qué sesiones tienen bloqueos sobre las tablas de CARTO, desde cuándo y
-- quién espera a quién. Sirve cuando el cargador se detiene con un aviso
-- de bloqueo o cuando un proceso parece no avanzar.
--
-- Ejecutar conectado como SYSTEM a FREEPDB1, con «Ejecutar script» (F5).
-- Solo consulta; no modifica nada. CARTO no puede ejecutarlo: las vistas
-- V$ requieren privilegios que CARTO no tiene.
--
-- Cómo leer el resultado: la sesión que tiene cambios sin confirmar aparece
-- en la consulta 1 con modo ROW EXCLUSIVE; si es una hoja de SQL Developer,
-- su programa es «SQL Developer» y su estado suele ser INACTIVE. El cargador
-- aparece como el programa de Python. Para liberar el bloqueo, lo normal es
-- ir a esa hoja y ejecutar COMMIT o ROLLBACK.
-- Solo como último recurso, si no se puede llegar a esa sesión, SYSTEM
-- puede terminarla, lo que deshace sus cambios sin confirmar:
--     ALTER SYSTEM KILL SESSION 'sid,serial#' IMMEDIATE;
-- =====================================================================

-- 0. Conexión en uso: debe ser SYSTEM en FREEPDB1.
SELECT USER AS usuario,
       SYS_CONTEXT('USERENV', 'CON_NAME') AS contenedor
  FROM dual;

-- 1. Bloqueos de tabla sobre objetos de CARTO. Una sesión con cambios sin
--    confirmar en una tabla tiene sobre ella un bloqueo ROW EXCLUSIVE.
--    INICIO_TRANSACCION está en la hora del servidor (UTC).
SELECT s.sid,
       s.serial#,
       s.username,
       s.program,
       s.machine,
       s.status,
       o.object_name,
       DECODE(l.locked_mode, 0, 'NINGUNO', 1, 'NULL', 2, 'ROW SHARE',
              3, 'ROW EXCLUSIVE', 4, 'SHARE', 5, 'SHARE ROW EXCLUSIVE',
              6, 'EXCLUSIVE', TO_CHAR(l.locked_mode)) AS modo,
       t.start_time   AS inicio_transaccion,
       s.last_call_et AS segundos_desde_ultima_llamada
  FROM v$locked_object l
  JOIN dba_objects o ON o.object_id = l.object_id
  JOIN v$session s ON s.sid = l.session_id
  LEFT JOIN v$transaction t ON t.addr = s.taddr
 WHERE o.owner = 'CARTO'
 ORDER BY s.sid, o.object_name;

-- 2. Sesiones que esperan a otra, con la sesión que las bloquea. El
--    cargador de la tercera versión aparecía aquí con el evento
--    «enq: TX - row lock contention»; el de la cuarta, mientras espera un
--    LOCK TABLE, con «enq: TM - contention».
SELECT w.sid                           AS sid_espera,
       w.username                      AS usuario_espera,
       w.program                       AS programa_espera,
       w.event                         AS evento,
       ROUND(w.wait_time_micro / 1e6)  AS segundos_esperando,
       w.blocking_session              AS sid_bloqueante,
       b.serial#                       AS serial_bloqueante,
       b.username                      AS usuario_bloqueante,
       b.program                       AS programa_bloqueante,
       b.status                        AS estado_bloqueante,
       b.last_call_et                  AS segundos_desde_ultima_llamada
  FROM v$session w
  LEFT JOIN v$session b ON b.sid = w.blocking_session
 WHERE w.blocking_session IS NOT NULL
 ORDER BY w.sid;

-- 3. Última sentencia que ejecutó cada sesión con bloqueos sobre CARTO, para
--    reconocer la hoja de SQL Developer que los tiene. Es la última que
--    terminó, no necesariamente la que causó el bloqueo.
SELECT DISTINCT
       s.sid,
       s.serial#,
       q.sql_text AS ultima_sentencia
  FROM v$locked_object l
  JOIN dba_objects o ON o.object_id = l.object_id
  JOIN v$session s ON s.sid = l.session_id
  LEFT JOIN v$sql q ON q.sql_id = s.prev_sql_id
                   AND q.child_number = s.prev_child_number
 WHERE o.owner = 'CARTO'
 ORDER BY s.sid;
