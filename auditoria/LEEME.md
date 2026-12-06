# Auditoría (OE4)

Capa de análisis, módulo de auditoría y vistas del visor del apartado 4.6 de la memoria, en el esquema AUD, y evaluación con el usuario EVAL. Todo en SQL y PL/SQL, sin exportar datos (criterio (a) del OE4).

| Fichero | Usuario | Función |
|---|---|---|
| `10_aud_vistas.sql` | AUD | Vistas de análisis: LINEA_RESUELTA, OCUPACION_RECINTO, RECINTO_NO_AUDITABLE, GENERACION_CARGADA, ULTIMA_EJECUCION, RESUMEN_MUNICIPIO y RESUMEN_PROVINCIA. |
| `11_aud_visor.sql` | AUD | Vistas materializadas del visor: MV_ALERTA (T2, T3 y T4, con geometría), MV_ALERTA_T1 (sin geometría) y MV_OCUPACION (con geometría); metadatos espaciales, índices, claves primarias (tercera versión: QGIS solo reconoce como clave una restricción de clave primaria) y lectura para VISOR. |
| `12_aud_auditoria.sql` | AUD | Paquete AUDITORIA: `ejecutar(tipo, tolerancia)` y `actualizar_visor`. |
| `ejecutar_auditoria.sql` | AUD | Dos ejecuciones con la tolerancia nominal, comprobación de que dan las mismas alertas y resultados. |
| `evaluar_auditoria.sql` | EVAL | VP, FP y FN por tipo, precisión, exhaustividad y F1; origen y lista de los falsos positivos y negativos. |
| `ejecutar_tolerancias.sql` | AUD | Las otras cinco tolerancias de la Tabla 7, sin actualizar el visor, y otra nominal que lo actualiza; alertas por ejecución, reproducibilidad de la nominal y duraciones (criterio (b) del OE4). |
| `evaluar_tolerancias.sql` | EVAL | Lo mismo que `evaluar_auditoria.sql` para todas las ejecuciones de una generación, con un total por ejecución, el origen de los falsos positivos y la magnitud de los falsos negativos. |
| `pruebas/probar_auditoria.py` | — | Prueba de la lógica en DuckDB, sin Oracle. |

## Orden

En SQL Developer, con «Ejecutar script» (F5): `10`, `11` y `12` como AUD, una sola vez; después, con una generación cargada, `ejecutar_auditoria.sql` como AUD y `evaluar_auditoria.sql` como EVAL; por último, `ejecutar_tolerancias.sql` como AUD y `evaluar_tolerancias.sql` como EVAL.

Los tres primeros pueden volver a ejecutarse enteros: `10` y `12` usan CREATE OR REPLACE, y `11` borra antes las vistas materializadas y sus metadatos. Tras ejecutar `11`, hay que ejecutar `12`, porque el paquete depende de MV_OCUPACION.

## Uso

```sql
SET SERVEROUTPUT ON
EXEC aud.auditoria.ejecutar('RELATIVA', 0.02)          -- tolerancia nominal, 2 %
EXEC aud.auditoria.ejecutar('ABSOLUTA', 1000)          -- 0,1 ha, en m²
EXEC aud.auditoria.ejecutar('RELATIVA', 0.05, FALSE)   -- sin actualizar el visor
```

Cada ejecución:

1. vacía VINCULO;
2. bloquea DECL.CARGA en modo compartido, de modo que no puede empezar una carga mientras dura, y comprueba que la carga más reciente está completa;
3. registra la ejecución, con la generación cargada;
4. resuelve los vínculos;
5. aplica las cuatro reglas de la Tabla 12;
6. confirma todo junto.

Si falla, deshace todo y deja una ejecución FALLIDA con el error. Al final actualiza el visor: las alertas, siempre; la ocupación, solo si cambió la generación, porque no depende de la tolerancia.

## Recintos no auditables (decisión D6)

Una línea que cita un recinto excluido de RECINTO_AUDITABLE queda vinculada (no es T1), no se le aplican T2 a T4 y se cuenta en el mensaje de la ejecución; la vista RECINTO_NO_AUDITABLE enumera esos recintos y sus líneas.

## Prueba sin base de datos

```powershell
cd ..\generador
python generar_declaraciones.py --semilla 2 --frecuencia 0.05 --magnitud proxima --provincias 14 41 --entrada pruebas\datos --salida pruebas\g2
cd ..\auditoria
pip install -r ..\generador\pruebas\requirements-pruebas.txt
python pruebas\probar_auditoria.py ..\generador\pruebas\g1 ..\generador\pruebas\datos ..\generador\pruebas\g2 ..\generador\pruebas\datos
```

Usa dos generaciones ficticias sobre los recintos ficticios de las pruebas del generador: `g1`, la de esas pruebas, con magnitud alejada y frecuencia del 10 %, y `g2`, con magnitud próxima, frecuencia del 5 % y semilla 2, que crea la primera orden. El programa admite cualquier número de pares de carpetas de generación y de entrada. Toma de los scripts las vistas, las consultas de las vistas materializadas, las sentencias del paquete y las consultas de evaluación, y comprueba con seis tolerancias que las alertas coinciden con un cálculo independiente en Python. Con la tolerancia nominal, deben coincidir también con las anomalías sembradas. Prueba la lógica, no la sintaxis de Oracle ni la de PL/SQL, salvo dos restricciones de Oracle que DuckDB no tiene y que se comprueban sobre el texto de los scripts: ninguna subconsulta en la consulta de una vista materializada (ORA-22818) y ninguna función privada del paquete dentro de una sentencia SQL (PLS-00231). También comprueba que `evaluar_tolerancias.sql` da, para cada ejecución y tipo, lo mismo que `evaluar_auditoria.sql`. Esperado: esas 2 comprobaciones y 25 por cada generación; con las dos, 52 de 52. Los resúmenes SHA-256 de las generaciones son `3312c6ee708dc7b7a3b403757e31b880b50e0c2194d3427028f1cba2c78d4a70` (`g1`) y `e5e9e53c934db7ffc9758e5efe1836921a6e3593bb318745ccfc8c294462eaad` (`g2`).
