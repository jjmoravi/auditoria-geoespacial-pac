# Sistema de almacenamiento y análisis geoespacial para auditoría de datos PAC

**Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).**

Autor: Juan José Mora Villalón. Licencia: MIT (fichero [LICENSE](LICENSE)).

## Qué hace

El sistema carga en Oracle AI Database 26ai Free, con sus tipos y funciones espaciales, la cartografía pública del SIGPAC de la campaña 2025 de Andalucía occidental (Cádiz, Córdoba, Huelva y Sevilla). Valida y corrige sus geometrías y calcula la superficie de cada recinto. Sobre ella genera declaraciones y pagos sintéticos de la PAC con anomalías sembradas, sin ningún dato personal real. Después audita, en el propio gestor, con SQL y PL/SQL y una tolerancia parametrizable, cuatro tipos de anomalía:

- **T1, referencia inexistente:** la línea cita un recinto que no existe en la cartografía.
- **T2, sobredeclaración individual:** la superficie de la línea supera la de referencia del recinto en más de la tolerancia.
- **T3, sobredeclaración concurrente:** varias líneas de distintos solicitantes sobre un mismo recinto superan juntas su superficie de referencia en más de la tolerancia.
- **T4, uso incompatible:** la línea declara un grupo de uso agrícola en un recinto cuyo uso SIGPAC no es agrícola.

La evaluación compara las alertas con la verdad de referencia del generador y calcula la precisión, la exhaustividad y F1. QGIS presenta los resultados leyendo directamente tres vistas materializadas del gestor, sin ficheros intermedios.

## Datos

El repositorio no contiene datos.

**Cartografía.** Se descarga del servicio de descargas del SIGPAC del Fondo Español de Garantía Agraria (FEGA), descrito en <https://sigpac-hubcloud.es/html/sdsigpac/descServicio.html>. Se han usado los ficheros de recintos de la campaña 2025 con vigencia del 10/01/2025. El FEGA puede sustituirlos: si el resumen SHA-256 de un fichero no coincide con el de esta tabla, no es la versión utilizada.

| Fichero | SHA-256 |
|---|---|
| `11_CADIZ_rec_2025_20250110_gpkg.zip` | `5c4814a016321b6a53ba00642b0b9dd6094854a7b5149858d1ad42d43764d2bd` |
| `0111_CADIZ_rec_2025_20250110.gpkg` | `65362b5aa5b1a08f25d23f8470768d891a86045545a72e46f77ec17c6305249f` |
| `14_CORDOBA_rec_2025_20250110_gpkg.zip` | `0b939128119368c0b45048e5eb367d7bd3b2ff102582a2b6d7a3ad5441394fcc` |
| `0114_CORDOBA_rec_2025_20250110.gpkg` | `107da12e944db6d8e394a2d5d40d390adec9d9b4ae0fc5bc6c8f3dbab77fcb6d` |
| `21_HUELVA_rec_2025_20250110_gpkg.zip` | `0f2f404ca214b81d19913406b193877b7bcaf0b0cda51802a29db94c3c99dbeb` |
| `0121_HUELVA_rec_2025_20250110.gpkg` | `e10a586c56194885ee1628418f2cf46aa0cd25755c5b5072911007dffa6a8e58` |
| `41_sevilla_rec_2025_20250110_gpkg.zip` | `3dc73e2dce2354edccb4cebb8c498ce72692822c12504b976fe5b5adb2333e52` |
| `0141_SEVILLA_rec_2025_20250110.gpkg` | `c3386b03751935050b88b9ca794cc5d97d4787a708b88b9a88f6a1c904ba6252` |

En PowerShell, `Get-FileHash RUTA` da el resumen SHA-256, en mayúsculas. El programa de registro de ficheros lo calcula también y lo guarda en la tabla FICHERO_CARGA.

**Datos sintéticos.** Los produce el generador de la carpeta `generador`. Cada generación se identifica por el resumen SHA-256 de su manifiesto, y la misma semilla con los mismos parámetros y la misma cartografía da el mismo resumen. La generación de Córdoba con semilla 1, frecuencia 0,05 y magnitud próxima, la del paso 4, tiene el resumen `8d40c91a0f61dd68c60c2447b49050edd81268741da0c271f0687f3d4e6e3fcf`.

## Requisitos

- Docker; en Windows, Docker Desktop con WSL 2.
- La imagen de Oracle AI Database Free 23.26.3.0.0, identificada por su resumen: `container-registry.oracle.com/database/free@sha256:f988b0c04c4c386cd306a2a914c0d7a9702d83acc31b064a28ad8eb6278a8fba`.
- Python 3.12 (se usó la 3.12.10), con las dependencias de `generador/requirements.txt`: NumPy 2.5.4 y python-oracledb 26.1.0. Sirven también para los programas de la cartografía. El generador puede ejecutarse además en su imagen de contenedor (`generador/LEEME.md`).
- Un cliente SQL que ejecute scripts, como SQL Developer (se usó la versión 26.2.0.186.2220), con «Ejecutar script» (F5), o SQLcl.
- QGIS 3.44 con su proveedor de Oracle.
- PowerShell 7, para las órdenes de este documento.

## Estructura

```
cartografia/
  01_carto_usuario.sql        espacio de tablas CARTO_DATA y usuario CARTO
  02_carto_tablas.sql         tablas de la cartografía
  03_carto_procesos.sql       procedimientos VALIDAR_RECINTOS y CALCULAR_SUPERFICIES
  04_carto_indice.sql         metadatos espaciales e índice espacial
  05_carto_vistas.sql         vistas de control
  cargar_usos.py              carga de la tabla USO_SIGPAC
  usos_sigpac_anexo_iv.csv    clase y grupo de cada uso, según el anexo IV del
                              Real Decreto 1047/2022
  registrar_fichero.py        registro de un fichero del FEGA y de sus resúmenes
  cargar_recintos.py          carga de los recintos de un GeoPackage
  (scripts de comprobación, análisis y diagnóstico: tabla siguiente)
modelo/
  06_usuarios.sql             espacios de tablas y usuarios DECL, VERDAD, AUD, EVAL y VISOR
  07_decl_tablas.sql          tablas de DECL
  08_verdad_tablas.sql        tablas de VERDAD
  09_aud_tablas.sql           tablas de AUD
  prueba_oe2.sql              pruebas del modelo de datos
generador/                    generador de datos sintéticos, su cargador, la comprobación
                              en el gestor, el Dockerfile de su imagen y las pruebas
                              (generador/LEEME.md)
auditoria/                    vistas de análisis, vistas materializadas del visor, paquete
                              AUDITORIA, ejecución, evaluación y pruebas (auditoria/LEEME.md)
qgis/                         proyecto del visor
```

El número de los scripts SQL es su orden de ejecución, y cada script indica en su cabecera con qué usuario se ejecuta.

Los scripts de comprobación, análisis y diagnóstico de la cartografía no forman parte de la reconstrucción. Son estos:

| Script | Función |
|---|---|
| `comprobar_carga_prueba.sql` | Comprobaciones de la carga de prueba de Córdoba, con `cargar_recintos.py --limite 1000`. |
| `comprobar_validacion.sql` | Comprobaciones de un fichero tras VALIDAR_RECINTOS y CALCULAR_SUPERFICIES (criterios b y c del OE1). |
| `comprobar_huso.sql` | Huso UTM en el que el FEGA calcula la superficie de los recintos de un fichero. |
| `analizar_huso.sql` | Excepciones a la regla con la que CALCULAR_SUPERFICIES elige el huso. |
| `analizar_no_corregidos.sql` | Análisis uno a uno de los recintos que no cumplen los criterios b o c del OE1. |
| `analizar_multipoligonos.sql` | Partes de los multipolígonos que dejó la corrección de geometrías. |
| `analizar_vecinos.sql` | Relación con sus vecinos de los recintos sin corregir y de las partes de multipolígono más estrechas que la tolerancia. |
| `prueba_tolerancia.sql` | Cómo aplica Oracle la tolerancia al validar una geometría. |
| `diagnostico_correcciones.sql` | Tipos de geometría que dejó la corrección y diferencias de superficie. |
| `diagnostico_bloqueos.sql` | Sesiones con bloqueos sobre las tablas de CARTO. Solo consulta. |
| `recoger_estadisticas.sql` | Estadísticas del optimizador de las tablas de CARTO y plan de ejecución antes y después de recogerlas. |
| `medir_espacio.sql` | Espacio ocupado por CARTO, para estimar si Andalucía cabe en la edición Free. Solo consulta. |
| `prueba_limite_free.sql` | Prueba empírica del límite de 12 GB de la edición Free. Escribe del orden de 10 GB en un espacio de tablas desechable. |
| `restaurar_originales.sql` | Deshizo la corrección de geometrías de Córdoba para repetir la validación con la segunda versión de VALIDAR_RECINTOS. Se conserva como registro: `02_carto_tablas.sql` ya incluye la columna que añadía. |

## Contraseñas

Ningún fichero del repositorio contiene contraseñas. Los scripts SQL que crean usuarios las piden al ejecutarse, sin mostrarlas, y los programas en Python las leen de variables de entorno, que se definen en cada sesión sin que se vean en pantalla:

```powershell
$env:CARTO_PWD = Read-Host "Contraseña de CARTO" -MaskInput
```

## Reconstrucción

Los pasos siguen el orden que exigen los scripts. Las órdenes se ejecutan en PowerShell 7 desde la raíz del repositorio. La variable `$datos` es la carpeta con los ficheros del FEGA, fuera del repositorio, por ejemplo `$datos = "C:\TFG\datos"`. Los scripts SQL se ejecutan con el cliente SQL conectado a `localhost:1522/FREEPDB1` con el usuario que se indica.

### 0. Entorno de Python

```powershell
py -3.12 -m venv .venv
.venv\Scripts\Activate.ps1
pip install -r generador\requirements.txt
```

### 1. Gestor

```powershell
$env:ORACLE_PWD = Read-Host "Contraseña de SYS y SYSTEM" -MaskInput
docker run -d --name oracle_tfg -p 1522:1521 -e ORACLE_PWD `
  -v oradata_tfg:/opt/oracle/oradata `
  container-registry.oracle.com/database/free@sha256:f988b0c04c4c386cd306a2a914c0d7a9702d83acc31b064a28ad8eb6278a8fba
docker logs -f oracle_tfg
```

La opción `-e ORACLE_PWD`, sin valor, pasa al contenedor el valor de la variable sin que aparezca en la orden. La base está lista cuando el registro muestra «DATABASE IS READY TO USE!». Para detener el contenedor con un cierre ordenado de la base: `docker stop -t 120 oracle_tfg`.

### 2. Cartografía

1. `cartografia/01_carto_usuario.sql` como SYSTEM, que pide la contraseña de CARTO, y `02_carto_tablas.sql` y `03_carto_procesos.sql` como CARTO.
2. Usos SIGPAC y primer fichero:

   ```powershell
   $env:CARTO_PWD = Read-Host "Contraseña de CARTO" -MaskInput
   Expand-Archive "$datos\14_CORDOBA_rec_2025_20250110_gpkg.zip" -DestinationPath $datos
   python cartografia\cargar_usos.py "$datos\0114_CORDOBA_rec_2025_20250110.gpkg" cartografia\usos_sigpac_anexo_iv.csv
   python cartografia\registrar_fichero.py "$datos\14_CORDOBA_rec_2025_20250110_gpkg.zip" "$datos\0114_CORDOBA_rec_2025_20250110.gpkg"
   python cartografia\cargar_recintos.py "$datos\0114_CORDOBA_rec_2025_20250110.gpkg"
   ```

3. Como CARTO, con el identificador que el registro asignó al fichero (`SELECT * FROM fichero_carga`):

   ```sql
   SET SERVEROUTPUT ON
   EXEC validar_recintos(ID_FICHERO)
   EXEC calcular_superficies(ID_FICHERO)
   ```

4. Los pasos 2 y 3, salvo la carga de los usos, para Cádiz, Huelva y Sevilla.
5. `04_carto_indice.sql` y `05_carto_vistas.sql`, como CARTO.

### 3. Modelo de análisis

`modelo/06_usuarios.sql` como SYSTEM, que pide las contraseñas de los cinco usuarios; `07_decl_tablas.sql` como DECL; `08_verdad_tablas.sql` como VERDAD, y `09_aud_tablas.sql` como AUD. La prueba del modelo es `prueba_oe2.sql`, como SYSTEM.

### 4. Datos sintéticos

```powershell
$env:DECL_PWD = Read-Host "Contraseña de DECL" -MaskInput
$env:VERDAD_PWD = Read-Host "Contraseña de VERDAD" -MaskInput
python generador\generar_declaraciones.py --semilla 1 --frecuencia 0.05 --magnitud proxima --salida "$datos\generaciones\cordoba_f05_proxima_s01"
python generador\cargar_generacion.py "$datos\generaciones\cordoba_f05_proxima_s01"
```

Por defecto, la provincia es Córdoba (14), la campaña 2025 y la tolerancia nominal del 2 %. La comprobación en el gestor es `generador/comprobar_generacion.sql`, como SYSTEM. El resto de opciones y la ejecución en contenedor están en `generador/LEEME.md`.

### 5. Auditoría

`auditoria/10_aud_vistas.sql`, `11_aud_visor.sql` y `12_aud_auditoria.sql`, como AUD. Después, `ejecutar_auditoria.sql` como AUD y `evaluar_auditoria.sql` como EVAL, y para las seis tolerancias de la evaluación, `ejecutar_tolerancias.sql` como AUD y `evaluar_tolerancias.sql` como EVAL. Los detalles están en `auditoria/LEEME.md`.

### 6. Visor

En QGIS, una conexión Oracle a la base `FREEPDB1` de `localhost`, puerto 1522, con el usuario VISOR, sin guardar la contraseña y con la opción «Also list tables with no geometry» marcada. MV_ALERTA y MV_OCUPACION se cargan como capas de multipolígonos, y MV_ALERTA_T1, como tabla sin geometría. El proyecto de la carpeta `qgis` ya tiene esas capas con sus estilos, en EPSG:25830, y la capa de términos municipales del servicio WFS del DERA (Instituto de Estadística y Cartografía de Andalucía, licencia CC BY 4.0). No guarda la contraseña de VISOR.

## Pruebas sin base de datos

Comprueban la lógica del generador, de su cargador y de las reglas de la auditoría con datos ficticios, con DuckDB y con un sustituto del controlador de Oracle. No comprueban la sintaxis de Oracle ni la de PL/SQL.

```powershell
cd generador
python pruebas\crear_datos_prueba.py pruebas\datos
python generar_declaraciones.py --semilla 1 --frecuencia 0.1 --magnitud alejada --provincias 14 41 --entrada pruebas\datos --salida pruebas\g1
python generar_declaraciones.py --semilla 2 --frecuencia 0.05 --magnitud proxima --provincias 14 41 --entrada pruebas\datos --salida pruebas\g2
python pruebas\verificar_generacion.py pruebas\g1 pruebas\datos
python pruebas\probar_cargador.py pruebas\g1
pip install -r pruebas\requirements-pruebas.txt
python pruebas\probar_comprobacion_sql.py pruebas\g1 pruebas\datos
cd ..\auditoria
python pruebas\probar_auditoria.py ..\generador\pruebas\g1 ..\generador\pruebas\datos ..\generador\pruebas\g2 ..\generador\pruebas\datos
```

Resultados esperados: resúmenes de las generaciones `3312c6ee708dc7b7a3b403757e31b880b50e0c2194d3427028f1cba2c78d4a70` (`g1`) y `e5e9e53c934db7ffc9758e5efe1836921a6e3593bb318745ccfc8c294462eaad` (`g2`), obtenidos en Linux x86_64; 0 fallos en `verificar_generacion.py`; 21 de 21 comprobaciones en `probar_cargador.py`; 14 de 14 en `probar_comprobacion_sql.py`, y 52 de 52 en `probar_auditoria.py`.

## Cabecera de los ficheros

Cada fichero de código empieza con cuatro líneas de comentario con el aviso de UNIR y la licencia, que se añadieron al publicarlo. Las ejecuciones del trabajo se hicieron con los mismos ficheros sin esas líneas, con dos salvedades: ha cambiado el ejemplo de uso del comentario inicial de `cargar_usos.py`, y `cartografia/01_carto_usuario.sql` se ha reconstruido para publicarlo a partir del registro de la implementación, con el mismo espacio de tablas, el mismo usuario y los mismos privilegios (su cabecera lo explica). El generador calcula su versión con el resumen de su propio código: la publicada se identifica como `1.0+ba516d144f84df21`, y la de las ejecuciones, como `1.0+5dc96fd6d15ddcfe`. Los ficheros que genera son los mismos, porque el manifiesto no incluye `version.txt`; la generación de prueba `g1` da el mismo resumen con las dos versiones. Por la misma razón, una imagen del generador construida con este repositorio tendrá un identificador distinto del que recoge la memoria.

## Cómo citar

Los datos de cita están en [CITATION.cff](CITATION.cff); GitHub los muestra en la página del repositorio.
