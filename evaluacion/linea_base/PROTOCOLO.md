# Protocolo de la línea base (OE6)

**Versión 2, 10/12/2026.** Sustituye a la versión 1, del mismo día, porque la repetición r1 de la línea base tuvo que detenerse. Los cambios y su motivo están en el apartado 11. La versión 1 se escribió antes de ejecutar la línea base, como exige el apartado 3.3.4 de la memoria. Se publicó en el repositorio antes de la sesión de medida (commit `10c4d4e`), de modo que la fecha de su publicación acredita que los pasos se fijaron de antemano. Esta versión se publica antes de repetir r1.

Si durante la ejecución hubiera que cambiar algo, se detiene la sesión, se escribe una versión nueva de este protocolo con el cambio y su motivo, y se repite la repetición afectada. Se conservan las dos versiones y los tiempos de todas las repeticiones, también los de las interrumpidas.

## 1. Objeto y criterios

El OE6 compara el flujo propuesto con el flujo actual, que se reproduce como línea base con un GeoPackage, una hoja de cálculo y QGIS sobre los mismos datos de Córdoba. Compara cuatro cosas: el número de pasos manuales, el tiempo de ciclo, la reproducibilidad y la concordancia de los resultados.

Criterios de aceptación (Tabla 4 de la memoria):

- (a) El flujo propuesto pasa de los datos cargados a los resultados con una única orden, frente a los pasos manuales que se contabilicen en la línea base.
- (b) Su tiempo de ciclo, en mediana de las repeticiones, es inferior al de la línea base.
- (c) Dos ejecuciones independientes producen resultados idénticos.
- (d) Las alertas de ambos flujos concuerdan, o cada discrepancia queda explicada.

## 2. Datos, herramientas y entorno

| Elemento | Valor |
|---|---|
| Cartografía | GeoPackage del FEGA de la provincia de Córdoba, campaña 2025: el mismo fichero que cargó CARTO, comprobado por su resumen SHA-256. Capa `recinto`, en EPSG:4258. |
| Declaraciones | Generación 1, `cordoba_f05_proxima_s01` (semilla 1, frecuencia del 5 %, magnitud próxima), cargada en DECL: 332.877 líneas y 329.135 pagos. |
| Tolerancia | Relativa del 2 %, la nominal. |
| Exportación | Oracle SQL Developer, conectado como DECL. |
| Hoja de cálculo | Microsoft Excel, con la configuración regional española: coma decimal y punto y coma como separador de listas. La versión se anota en la preparación. |
| SIG | QGIS 3.44. La versión exacta se anota en la preparación. |
| Flujo propuesto | Paquete `AUD.AUDITORIA`, versión 1.0, y visor en QGIS con el usuario VISOR. |
| Equipo | El de la Tabla 14 de la memoria, sin otro uso durante la sesión y fuera de las ventanas de mantenimiento automático de la base: de lunes a viernes, de 07:00 a 11:00 en hora peninsular. |

## 3. Medidas

- **Paso manual.** Es cada interacción que mueve, transforma o filtra datos (apartado 3.3.4): exportar, abrir o guardar un fichero, cargar una capa, crear un campo, ejecutar un algoritmo o ejecutar una orden.
  - No cuentan las interacciones que no tocan los datos: navegar por los menús, abrir un diálogo, mirar una tabla, mover el mapa o leer este protocolo.
  - Cada paso de los apartados 5 y 6 es un paso manual, salvo P2, que solo muestra el resultado.
  - Si un paso se repite por un error, la repetición cuenta como un paso más. Se anota su motivo de forma genérica, sin ningún dato del contenido.
- **Tiempo de ciclo.** Es el tiempo transcurrido desde el comienzo del primer paso hasta el final del último, con las esperas y el tiempo entre pasos.
- **Reproducibilidad.** Se mide con el resumen SHA-256 del texto canónico de las alertas de cada ejecución (apartado 8). Para el flujo propuesto se calcula además el de `evaluacion/alertas.py`, que incluye el exceso y el importe.
- **Concordancia.** Para cada tipo de alerta se cuentan tres grupos: las alertas que dan los dos flujos, las que solo da la línea base y las que solo da el flujo propuesto. Una alerta se identifica por su tipo y por su línea (T1, T2 y T4) o por su recinto (T3), como en la Tabla 12.

## 4. Preparación (no se mide)

Se hace una vez, antes de la sesión:

1. Publicar esta versión del protocolo en el repositorio.
2. Cargar la generación 1, desde la carpeta `generador` del repositorio. La ruta de las generaciones es la del equipo.
   ```powershell
   $env:DECL_PWD = Read-Host "Contraseña de DECL" -MaskInput
   $env:VERDAD_PWD = Read-Host "Contraseña de VERDAD" -MaskInput
   python cargar_generacion.py <generaciones>\cordoba_f05_proxima_s01
   ```
3. Comprobar la carga con `generador/comprobar_generacion.sql` (tercera versión), como SYSTEM. Debe dar:
   - consulta 1: generación 1, COMPLETA;
   - consulta 2: LINEA 332.877, PAGO 329.135, etiquetas 22.449 y AUD.VINCULO 0;
   - consulta 3: «correcto» en todas las filas;
   - consulta 4: 0 en las 37 reglas;
   - consulta 5: AUD 68, CARTO 70, DECL 49 y VERDAD 19, ninguna sin validar.
4. Copiar el GeoPackage de Córdoba de la campaña 2025 a una carpeta de trabajo fuera del repositorio, por ejemplo `<trabajo>\linea_base\origen`. Comprobar que su resumen coincide con el registrado en la carga, sin distinguir mayúsculas. El primero se obtiene conectado como CARTO y el segundo en PowerShell:
   ```sql
   SELECT sha256_gpkg FROM carto.fichero_carga WHERE campana = 2025 AND provincia = 14;
   ```
   ```powershell
   (Get-FileHash "<trabajo>\linea_base\origen\<fichero>.gpkg").Hash
   ```
5. Crear las carpetas de las repeticiones, `<trabajo>\linea_base\r1`, `r2` y `r3`. Poner en cada una su propia copia del GeoPackage, porque QGIS puede modificar el fichero al abrirlo.
6. En SQL Developer, comprobar que el separador decimal es la coma (Herramientas → Preferencias → Base de datos → NLS), para que la exportación use el mismo formato que Excel. Abrir dos hojas de trabajo:
   - una conectada como DECL, con `evaluacion/linea_base/consulta_lineas.sql`;
   - otra conectada como AUD, con `evaluacion/linea_base/flujo_propuesto.sql`.
7. En Excel, anotar la versión (Archivo → Cuenta → Acerca de Excel). La configuración regional debe ser la española: coma decimal y punto y coma como separador de listas. Se comprueba en PowerShell, donde estas dos órdenes deben dar `;` y `,`:
   ```powershell
   (Get-Culture).TextInfo.ListSeparator
   (Get-Culture).NumberFormat.NumberDecimalSeparator
   ```
8. En QGIS, anotar la versión y fijar dos opciones en Configuración → Opciones:
   - en Procesos → General, «Filtrado de objetos no válidos» en «No filtrar (mejor rendimiento)». Ningún paso debe descartar recintos por tener una geometría no válida. En la prueba con QGIS 3.34 (apartado 8), esta opción no cambió el resultado; se fija por precaución;
   - en la página «Rendering», que así aparece, sin traducir, en la interfaz española de QGIS 3.44.15, desmarcar «Por omisión, las nuevas capas añadidas al mapa se deben visualizar», para no dibujar los 776.712 recintos al cargarlos.
9. Abrir dos sesiones de QGIS:
   - una con el proyecto del visor, conectada como VISOR. La contraseña se teclea al abrir el proyecto y no se guarda en él;
   - otra vacía, para la línea base.
10. Abrir una consola de PowerShell en la carpeta raíz del repositorio para el cronómetro (apartado 7).
11. Cerrar los demás programas. Si la carpeta de trabajo está sincronizada con la nube (OneDrive u otro servicio), pausar la sincronización durante la sesión y comprobar que los GeoPackage están descargados en el equipo. Así no se suben ni se descargan ficheros mientras se mide.

## 5. Línea base (se mide)

Cada repetición rN (N = 1, 2 o 3) usa un proyecto nuevo en la segunda sesión de QGIS y los ficheros de la carpeta `<trabajo>\linea_base\rN`.

**Durante la repetición no se comparan los recuentos intermedios con los del flujo propuesto.** La línea base debe dar su propio resultado, como en el trabajo real, en el que no se conoce la verdad de referencia.

| Paso | Herramienta | Acción |
|---|---|---|
| L1 | SQL Developer (DECL) | Ejecutar `consulta_lineas.sql` (Ctrl+Intro) y exportar el resultado desde la rejilla. Formato «delimited», no «csv», que separa siempre con comas. Delimitador punto y coma, cabecera, cierres `"` y codificación UTF8. Fichero: `rN\lineas.csv`. SQL Developer propone otra carpeta y, con este formato, la extensión `.dsv`: se cambian las dos. |
| L2 | Excel | Abrir `rN\lineas.csv` con doble clic en el Explorador de archivos, para que Excel aplique la configuración regional: punto y coma como separador y coma decimal. |
| L3 | Excel | Revisar los datos y crear la columna CLAVE con la fórmula del detalle 5.1. |
| L4 | Excel | Guardar como `rN\lineas_revisadas.csv`, tipo «CSV UTF-8 (delimitado por comas)», y cerrar el libro. |
| L5 | QGIS | Añadir la capa `recinto` del GeoPackage de `rN`. |
| L6 | QGIS | Añadir `rN\lineas_revisadas.csv` como texto delimitado (detalle 5.2). |
| L7 | QGIS | Calculadora de campos sobre `recinto`: campo virtual `clave` (detalle 5.3). |
| L8 | QGIS | Calculadora de campos sobre `recinto`: campo virtual `s_ref` (detalle 5.3). |
| L9 | QGIS | «Unir atributos por valor de campo» (detalle 5.4). |
| L10 | QGIS | Calculadora de campos sobre «Capa unida»: campo virtual `sd_m2` (detalle 5.5). |
| L11 | QGIS | Calculadora de campos sobre «Capa unida»: campo virtual `exceso` (detalle 5.5). |
| L12 | QGIS | Calculadora de campos sobre «Capa unida»: campo virtual `t2` (detalle 5.5). |
| L13 | QGIS | Calculadora de campos sobre «Capa unida»: campo virtual `t4` (detalle 5.5). |
| L14 | QGIS | «Agregar» por recinto (detalle 5.6). |
| L15 | QGIS | Calculadora de campos sobre «Agregado»: campo virtual `t3` (detalle 5.6). |
| L16 | QGIS | «Refactorizar campos» sobre «Objetos no unibles»: tabla T1 (detalle 5.7). |
| L17 | QGIS | «Extraer por expresión» sobre «Capa unida», con `"t2" = 1`. |
| L18 | QGIS | «Refactorizar campos» sobre la extracción anterior: tabla T2. |
| L19 | QGIS | «Extraer por expresión» sobre «Agregado», con `"t3" = 1`. |
| L20 | QGIS | «Refactorizar campos» sobre la extracción anterior: tabla T3. |
| L21 | QGIS | «Extraer por expresión» sobre «Capa unida», con `"t4" = 1`. |
| L22 | QGIS | «Refactorizar campos» sobre la extracción anterior: tabla T4. |
| L23 | QGIS | «Combinar capas vectoriales» con T1, T2, T3 y T4: «Combinado» (detalle 5.8). |
| L24 | QGIS | Guardar «Combinado» como `rN\resultados.csv`. Fin del ciclo (detalle 5.8). |

Todos los resultados de los algoritmos son capas temporales; solo la exportación final escribe un fichero. Los algoritmos están en la caja de herramientas de Procesos; entre paréntesis se da su identificador, que no depende del idioma de la interfaz.

### 5.1. Revisión en Excel (L3)

1. La última fila con datos debe ser la 332.878: el encabezado y 332.877 líneas.
2. SUP_DECLARADA_HA e IMPORTE deben verse como números con coma decimal. Se anota y se detiene la repetición si se ven sin coma o como texto, o si cada decimal aparece partido en dos columnas.
3. Las columnas son A CAMPANA, B ID_LINEA, C ID_SOLICITUD, D PROVINCIA, E MUNICIPIO, F AGREGADO, G ZONA, H POLIGONO, I PARCELA, J RECINTO, K GRUPO_DECLARADO, L SUP_DECLARADA_HA y M IMPORTE.
4. En N1 se escribe `CLAVE`, y en N2 esta fórmula, que se rellena hasta la última fila con doble clic en el controlador de relleno:
   ```
   =D2&"-"&E2&"-"&F2&"-"&G2&"-"&H2&"-"&I2&"-"&J2
   ```

### 5.2. Texto delimitado en QGIS (L6)

Capa → Añadir capa → Añadir capa de texto delimitado, con estas opciones:

- codificación UTF-8;
- delimitadores personalizados: punto y coma, que es el que escribe Excel con la configuración española;
- primer registro con los nombres de los campos;
- detección de los tipos de los campos;
- coma como separador decimal;
- sin geometría (solo tabla de atributos).

La vista previa debe mostrar 14 columnas.

### 5.3. Campos virtuales de los recintos (L7 y L8)

Desde la tabla de atributos de `recinto`, en la calculadora de campos, se marca «Crear campo virtual».

- `clave`, de tipo texto y longitud 40:
  ```
  "provincia" || '-' || "municipio" || '-' || "agregado" || '-' || "zona" || '-' || "poligono" || '-' || "parcela" || '-' || "recinto"
  ```
- `s_ref`, de tipo decimal (doble). Es la superficie de referencia del diseño (apartado 4.4.3): el área en ETRS89 / UTM 30N, por el CSP / 100 si el recinto tiene coeficiente. Se calcula sobre la geometría publicada, sin corregirla:
  ```
  CASE WHEN "csp" IS NULL
       THEN area(transform(@geometry, 'EPSG:4258', 'EPSG:25830'))
       ELSE area(transform(@geometry, 'EPSG:4258', 'EPSG:25830')) * "csp" / 100
  END
  ```

### 5.4. Unión de las líneas con los recintos (L9)

«Unir atributos por valor de campo» (`native:joinattributestable`), con estos parámetros:

- capa de entrada: `lineas_revisadas`, campo `CLAVE`;
- capa de entrada 2: `recinto`, campo `clave`;
- campos de la capa 2 que se copian: `dn_oid`, `uso_sigpac` y `s_ref`;
- tipo de unión: tomar solo los atributos del primer objeto coincidente (uno a uno);
- los registros que no pueden unirse no se descartan;
- salidas temporales: «Capa unida» y «Objetos no unibles».

Las líneas de «Objetos no unibles» citan una referencia que no existe en la cartografía: son las alertas T1.

### 5.5. Campos virtuales de las líneas (L10 a L13)

Sobre «Capa unida», con la calculadora de campos y «Crear campo virtual»:

| Paso | Campo | Tipo | Expresión |
|---|---|---|---|
| L10 | `sd_m2` | Decimal (doble) | `"SUP_DECLARADA_HA" * 10000` |
| L11 | `exceso` | Decimal (doble) | `"sd_m2" / "s_ref" - 1` |
| L12 | `t2` | Entero | `if("dn_oid" IS NOT NULL AND "sd_m2" > "s_ref" * 1.02, 1, 0)` |
| L13 | `t4` | Entero | `if("dn_oid" IS NOT NULL AND "uso_sigpac" IN ('AG','CA','ED','FO','MT','IM','ZU','EP'), 1, 0)` |

La lista de L13 son los ocho usos no agrícolas de la Tabla 10. Son los únicos para los que la tabla COMPATIBILIDAD no admite ningún grupo declarado, y las líneas solo declaran los grupos TC, CP y PT.

### 5.6. Recintos con varias líneas (L14 y L15)

L14: «Agregar» (`native:aggregate`) sobre «Capa unida», agrupando por la expresión `"dn_oid"`, con estos agregados. La salida temporal se llama «Agregado».

| Expresión de origen | Función de agregado | Nombre | Tipo |
|---|---|---|---|
| `"CAMPANA"` | first_value | `campana` | Entero |
| `"dn_oid"` | first_value | `dn_oid` | Entero (64 bits) |
| `"ID_LINEA"` | count | `lineas` | Entero |
| `"sd_m2"` | sum | `suma` | Decimal (doble) |
| `"sd_m2"` | maximum | `maxima` | Decimal (doble) |
| `"s_ref"` | first_value | `s_ref` | Decimal (doble) |
| `"IMPORTE"` | sum | `importe` | Decimal (doble) |

L15: sobre «Agregado», el campo virtual `t3`, de tipo entero. Es la regla T3 de la Tabla 12: al menos dos líneas, la suma por encima de la referencia más la tolerancia y ninguna línea por encima por sí sola.

```
if("dn_oid" IS NOT NULL AND "lineas" >= 2 AND "suma" > "s_ref" * 1.02 AND "maxima" <= "s_ref" * 1.02, 1, 0)
```

### 5.7. Tabla de cada tipo (L16 a L22)

«Refactorizar campos» (`native:refactorfields`) deja cada tipo con los mismos seis campos. En el diálogo se borran los campos de entrada y se añaden estos, con su expresión:

| Campo | Tipo | T1 (L16) | T2 (L18) | T3 (L20) | T4 (L22) |
|---|---|---|---|---|---|
| TIPO | Texto (2) | `'T1'` | `'T2'` | `'T3'` | `'T4'` |
| CAMPANA | Entero | `"CAMPANA"` | `"CAMPANA"` | `"campana"` | `"CAMPANA"` |
| ID_LINEA | Entero | `"ID_LINEA"` | `"ID_LINEA"` | `NULL` | `"ID_LINEA"` |
| DN_OID | Entero (64 bits) | `NULL` | `"dn_oid"` | `"dn_oid"` | `"dn_oid"` |
| EXCESO | Decimal (doble) | `NULL` | `"exceso"` | `"suma" / "s_ref" - 1` | `NULL` |
| IMPORTE | Decimal (doble) | `"IMPORTE"` | `"IMPORTE"` | `"importe"` | `"IMPORTE"` |

Una misma línea podría ser a la vez T2 y T4. Por eso cada tipo se extrae por separado y da su propia alerta, como en la auditoría.

### 5.8. Tabla de resultados (L23 y L24)

- L23: «Combinar capas vectoriales» (`native:mergevectorlayers`), con las capas T1, T2, T3 y T4. El algoritmo añade los campos `layer` y `path`, que no se exportan.
- L24: botón derecho sobre «Combinado» → Exportar → Guardar objetos como:
  - formato CSV;
  - fichero `rN\resultados.csv`;
  - solo los campos TIPO, CAMPANA, ID_LINEA, DN_OID, EXCESO e IMPORTE;
  - opción de capa SEPARATOR = SEMICOLON.
  
  QGIS escribe los decimales con punto.

## 6. Flujo propuesto (se mide)

| Paso | Herramienta | Acción |
|---|---|---|
| P1 | SQL Developer (AUD) | Ejecutar `flujo_propuesto.sql` con «Ejecutar script» (F5). |
| P2 | QGIS (visor) | Actualizar el mapa (F5) y esperar a que termine de dibujarse. Fin del ciclo. No cuenta como paso manual. |

`flujo_propuesto.sql` es una única orden: un bloque PL/SQL que ejecuta la auditoría con la tolerancia nominal y actualiza las tres vistas materializadas del visor.

- La vista de ocupación se actualiza siempre, aunque la generación no haya cambiado. Así las tres repeticiones hacen el mismo trabajo que el primer ciclo tras una carga nueva.
- Por eso el mensaje de la ejecución en AUD.EJECUCION dice «Visor sin actualizar (p_visor => FALSE)»: el visor lo actualiza la segunda llamada del mismo bloque.

Después de cada repetición, sin cronómetro, se anota el número de la ejecución que muestra el script. Se comprueba que está COMPLETA y que sus alertas son T1 3.742, T2 3.742, T3 3.741 y T4 3.741, las de la generación 1 con la tolerancia nominal.

## 7. Orden de la sesión y registro de tiempos

Orden, en una sola sesión: línea base r1, propuesto r1, línea base r2, propuesto r2, línea base r3 y propuesto r3.

Cada repetición se cronometra con `cronometro.py`, desde la consola de PowerShell, en la carpeta raíz del repositorio:

```powershell
python evaluacion\linea_base\cronometro.py linea_base 1
python evaluacion\linea_base\cronometro.py propuesto 1
```

- El programa muestra cada paso. Se pulsa Intro al empezarlo y otra vez al terminarlo.
- Si un paso hay que repetirlo por un error, se escribe `r` al terminar. El paso vuelve a empezar y la repetición queda registrada.
- Con `n` se añade una nota genérica, sin ningún dato del contenido.
- Cada paso queda escrito en `evaluacion/resultados/linea_base/tiempos.csv` en cuanto termina, de modo que una interrupción no pierde lo registrado.

## 8. Análisis

Con las tres repeticiones de cada flujo terminadas:

```powershell
$env:AUD_PWD = Read-Host "Contraseña de AUD" -MaskInput
python evaluacion\linea_base\evaluar_linea_base.py comparar --linea-base <trabajo>\linea_base --ejecuciones <e1> <e2> <e3>
python evaluacion\linea_base\evaluar_linea_base.py tiempos
```

**Texto canónico de las alertas.** Tiene una línea de cabecera, `TIPO;CAMPANA;ID_LINEA;DN_OID`, y una línea por alerta, con los valores separados por punto y coma.

- Los nulos se escriben como cadena vacía.
- Las alertas se ordenan por tipo, campaña, línea y recinto.
- El fin de línea es LF, y la codificación, UTF-8.

El orden es el de la numeración de las alertas en la auditoría. El texto deja fuera el exceso y el importe, porque la línea base los calcula en coma flotante. Las diferencias de exceso entre los dos flujos se informan aparte.

**Criterios:**

- (a) Se comparan los pasos manuales de cada repetición de la línea base, contadas las repeticiones de pasos por error, con la única orden del flujo propuesto.
- (b) Se calculan la mediana y el rango del tiempo de ciclo de cada flujo.
- (c) Los textos canónicos de las tres ejecuciones del flujo propuesto deben ser idénticos.
  - Además, su resumen completo (`alertas.py`) debe coincidir con el de la ejecución nominal de la generación 1 en la campaña del OE5.
  - Se informa también si la línea base da el mismo texto en sus tres repeticiones.
- (d) Se comparan por tipo las alertas de cada repetición de la línea base con las del flujo propuesto. Cada discrepancia se lista con los datos de la base que sirven para explicarla:
  - de las líneas: la superficie declarada, la superficie de referencia, el uso y si el recinto es auditable;
  - de los recintos: las líneas y la suma de sus superficies;
  - de las líneas T1: la referencia declarada y si existe un recinto con ella.
  
  Con la opción `--carto`, conectado también como CARTO, se añade la incidencia geométrica del recinto, si la hubo: el error original, el resultado y la corrección.

**Fuentes previsibles de discrepancia,** que se comprueban una a una:

- Geometrías no válidas. La base calcula la superficie sobre la geometría corregida; la línea base, sobre la publicada. En una geometría que se corta a sí misma, el área sin corregir puede ser muy distinta.
- Los recintos no corregidos. La auditoría no aplica las reglas T2 a T4 a los 7 de Córdoba (decisión D6), y la línea base sí. El generador no siembra líneas en ellos, de modo que no se espera ninguna discrepancia por este motivo.
- Errores de manipulación en la exportación, en Excel o en QGIS. Son parte de lo que se mide y se anotan como tales.

**Pruebas de las herramientas.**

- `pruebas/probar_pasos_qgis.py` reproduce con PyQGIS los pasos L6 a L24 sobre once recintos y dieciséis líneas ficticios. Se ejecutó con QGIS 3.34.4 en Linux el 10/12/2026.
  - Las alertas coincidieron con las de las reglas de la Tabla 12, salvo una T2 de más en el recinto cuya geometría se corta a sí misma. QGIS le mide 0 m², porque las áreas de sus dos triángulos, recorridos en sentidos opuestos, se anulan; las reglas de la prueba usan la superficie de los dos triángulos, 10.000 m².
  - Es el mecanismo previsto en la primera fuente de discrepancia.
- `pruebas/probar_linea_base.py` prueba sin Oracle el cronómetro y las dos órdenes de la evaluación: 32 de 32 comprobaciones.

## 9. Contraste con análisis reales

El apartado 3.3.4 prevé registrar, durante el trabajo ordinario, el número de pasos y el tiempo de algunos análisis reales, siempre que la organización lo autorice.

- **Condición.** Solo se hace con la autorización de la organización, obtenida por escrito antes de empezar.
- **Qué se registra.** De cada análisis se anota:
  - una descripción genérica del tipo de análisis, por ejemplo «cruce de declaraciones con la cartografía por municipio»;
  - las herramientas usadas;
  - el número de pasos manuales, con la definición del apartado 3;
  - el tiempo de ciclo.

  El registro se hace con el cronómetro en modo libre, que solo numera los pasos y anota sus tiempos:
  ```powershell
  python evaluacion\linea_base\cronometro.py real 1
  ```
- **Qué no se registra.** Ningún dato del contenido: identificadores, nombres, referencias de recintos, superficies, importes, nombres de ficheros ni resultados.
- **Cómo se presenta.** La memoria lo presenta como contraste cualitativo, sin nombrar la organización. Estos análisis no son reproducibles ni comparables paso a paso con la línea base.

## 10. Amenazas propias de esta medición

- **El operador es el autor.** Conoce el flujo real y los recuentos que da el flujo propuesto.
  - Se mitiga con el protocolo publicado antes de la sesión, con la comparación automática y con el registro de toda desviación.
  - Durante las repeticiones no se comparan los recuentos intermedios (apartado 5).
- **Aprendizaje entre repeticiones.** Se informa del tiempo de cada repetición, no solo de la mediana.
- **Momento de la medición.** La línea base se ejecuta después de la evaluación del flujo propuesto, y no antes, como preveía el apartado 3.3.6. Los datos son los mismos.
- **Repetición interrumpida.** La repetición r1 se detuvo en L3 con la versión 1 y se repite entera con la versión 2. Antes, el operador había hecho L1 a L3 una vez, y L1 y L2 otra vez, fuera del cronómetro, para comprobar la exportación de la versión 2. Se informa del intento interrumpido y de sus tiempos, que se conservan en el registro.
- **Los pasos los define este protocolo.** Otro operador podría usar otras herramientas o resolver un paso de otro modo. El protocolo se publica para que pueda repetirse.

## 11. Versiones

- **Versión 1 (10/12/2026, commit `10c4d4e`).** La publicada antes de la sesión de medida.
- **Versión 2 (10/12/2026).**
  - **Motivo.** La repetición r1 se detuvo en L3, a las 19:51, por el punto 2 del detalle 5.1: en Excel, cada número decimal aparecía partido en dos columnas.
    - L1 pedía el formato CSV con punto y coma. Pero en SQL Developer el formato «csv» separa siempre con comas, con el campo del delimitador desactivado, y no pone los números entre comillas.
    - Con la coma decimal, cada número quedaba partido por un separador más.
    - Con ese fichero, el doble clic no separaba las columnas. Por eso se abrió con Datos → De texto/CSV, que tomó la coma como separador.
  - **Cambios.**
    - L1: formato «delimited», con punto y coma, y fichero con extensión `.csv` en la carpeta de la repetición.
    - L2: el fichero se abre con doble clic, para que Excel aplique la configuración regional.
    - L3: remite a la fórmula del detalle 5.1.
    - Detalle 5.1, punto 2: también se detiene la repetición si los decimales aparecen partidos.
    - Apartado 4: el paso 7 comprueba la configuración regional en PowerShell; el paso 8 nombra las opciones de QGIS como aparecen en su interfaz; y el paso 11 pausa la sincronización en la nube de la carpeta de trabajo, si la hay.
    - Apartado 10: amenaza de la repetición interrumpida.
    - `pasos_linea_base.csv` y el comentario de `consulta_lineas.sql` dicen lo mismo que L1 a L3; la consulta no cambia.
  - **Comprobación.** Antes de publicar esta versión, fuera del cronómetro, se exportó con «delimited» y se abrió el fichero con doble clic. Dio trece columnas, con SUP_DECLARADA_HA e IMPORTE como números con coma decimal. El fichero de la comprobación se guarda en `<trabajo>\linea_base\prueba_formato`.
  - **Intento interrumpido.** Sus tiempos se conservan en el registro, con su sesión. El fichero que exportó no se conservó. La repetición r1 se repite entera con esta versión:
    ```powershell
    python evaluacion\linea_base\cronometro.py linea_base 1 --forzar
    ```
