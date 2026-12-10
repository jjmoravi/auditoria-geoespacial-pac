-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- flujo_propuesto.sql (primera versión, 10/12/2026)
--
-- Paso P1 del flujo propuesto del OE6 (PROTOCOLO.md): una única orden,
-- un bloque PL/SQL, que ejecuta la auditoría con la tolerancia nominal
-- (relativa del 2 %) y actualiza las tres vistas materializadas del
-- visor, también la de ocupación aunque la generación no haya cambiado.
-- Así cada repetición hace el mismo trabajo que el primer ciclo tras una
-- carga nueva. Por eso el mensaje de la ejecución dice «Visor sin
-- actualizar (p_visor => FALSE)»: el visor lo actualiza la segunda llamada.
--
-- Ejecutar conectado como AUD, con «Ejecutar script» (F5). La consulta
-- final no forma parte de la orden medida: da el número de la ejecución
-- y sus alertas por tipo, para anotarlos.
-- =====================================================================

SET SERVEROUTPUT ON SIZE UNLIMITED

BEGIN
    aud.auditoria.ejecutar('RELATIVA', 0.02, p_visor => FALSE);
    aud.auditoria.actualizar_visor(TRUE);
END;
/

SELECT e.id_ejecucion,
       e.id_generacion,
       e.estado,
       COUNT(CASE WHEN a.tipo = 'T1' THEN 1 END) AS t1,
       COUNT(CASE WHEN a.tipo = 'T2' THEN 1 END) AS t2,
       COUNT(CASE WHEN a.tipo = 'T3' THEN 1 END) AS t3,
       COUNT(CASE WHEN a.tipo = 'T4' THEN 1 END) AS t4
  FROM aud.ejecucion e
  LEFT JOIN aud.alerta a
    ON a.id_ejecucion = e.id_ejecucion
 WHERE e.id_ejecucion = (SELECT MAX(id_ejecucion) FROM aud.ejecucion)
 GROUP BY e.id_ejecucion, e.id_generacion, e.estado;
