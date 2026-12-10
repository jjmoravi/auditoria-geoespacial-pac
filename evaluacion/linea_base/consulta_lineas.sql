-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- consulta_lineas.sql (segunda versión, 10/12/2026)
-- Cambio frente a la primera: solo este comentario. El formato «csv» de
-- SQL Developer separa siempre con comas, y la coma decimal partía cada
-- número en dos columnas (PROTOCOLO.md, versión 2).
--
-- Paso L1 de la línea base del OE6 (PROTOCOLO.md): las líneas de
-- declaración con su pago, como las exporta el flujo actual a un fichero
-- de texto delimitado. Ejecutar conectado como DECL con «Ejecutar
-- sentencia» (Ctrl+Intro) y exportar el resultado desde la rejilla de SQL
-- Developer: formato «delimited» (no «csv»), delimitador punto y coma,
-- con cabecera, en UTF8, al fichero rN\lineas.csv (con este formato, SQL
-- Developer propone la extensión .dsv). Las líneas que citan un recinto
-- inexistente no tienen pago.
-- =====================================================================

SELECT l.campana,
       l.id_linea,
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
       p.importe
  FROM decl.linea l
  LEFT JOIN decl.pago p
    ON p.campana = l.campana AND p.id_linea = l.id_linea
 ORDER BY l.campana, l.id_linea;
