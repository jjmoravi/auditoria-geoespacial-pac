# Generador de datos sintéticos (OE3)

Programas del apartado 4.5 de la memoria: generan las declaraciones y los pagos sintéticos de una campaña con anomalías y casos de control sembrados, y su verdad de referencia, y los cargan en los esquemas DECL y VERDAD.

| Fichero | Función |
|---|---|
| `generar_declaraciones.py` | Lee los recintos auditables (conectado como DECL) y escribe una generación en una carpeta nueva: un fichero CSV por tabla de DECL, las etiquetas para VERDAD, los parámetros, un resumen y el manifiesto SHA-256. No modifica la base de datos. |
| `cargar_generacion.py` | Comprueba la generación contra su manifiesto, la registra con sus etiquetas en VERDAD (conectado como VERDAD) y sustituye los datos de DECL (conectado como DECL), registrando la carga en DECL.CARGA. |
| `comprobar_generacion.sql` | Comprobaciones en la base de la generación cargada: recuentos por clase, 37 reglas de construcción, identificadores, pagos y restricciones. Se ejecuta como SYSTEM. |
| `Dockerfile`, `.dockerignore`, `requirements.txt` | Imagen de contenedor con las versiones fijadas, para las ejecuciones del experimento. |
| `pruebas/` | Pruebas sin base de datos (véase el último apartado). |

## Requisitos

- La base de datos con los scripts 01 a 09 ejecutados y CARTO cargado.
- Las contraseñas de DECL y de VERDAD.
- Python 3.12 con `requirements.txt` (entorno virtual), o Docker Desktop (contenedor).

## Contraseñas

No se escriben nunca en la orden. Se leen sin mostrarlas, en la misma sesión de PowerShell en que se ejecutan los programas:

```powershell
$env:DECL_PWD = Read-Host "Contraseña de DECL" -MaskInput
$env:VERDAD_PWD = Read-Host "Contraseña de VERDAD" -MaskInput
```

Con `docker run`, la opción `-e DECL_PWD`, sin valor, pasa al contenedor el valor que la variable tiene en la sesión, sin que aparezca en la orden ni en el historial.

## Nombre de las generaciones

Una carpeta por generación, con la configuración en el nombre, por ejemplo `cordoba_f05_proxima_s01` (Córdoba, frecuencia del 5 %, magnitud próxima, semilla 1). En Córdoba son 60: frecuencias de 1 %, 5 % y 10 %, magnitudes próxima y alejada, y semillas de 1 a 10 (Tabla 7).

La carpeta `generaciones` no hace falta versionarla ni sincronizarla: cada generación se reconstruye con su semilla y sus parámetros (`parametros.json`), y el resumen SHA-256 comprueba que es la misma. En Córdoba, cada una ocupará del orden de 20 MiB (estimación a partir de los datos de prueba).

## Entorno virtual (desarrollo y pruebas)

```powershell
python generar_declaraciones.py --semilla 1 --frecuencia 0.05 --magnitud proxima --salida generaciones\cordoba_f05_proxima_s01
python cargar_generacion.py generaciones\cordoba_f05_proxima_s01
```

Después, `comprobar_generacion.sql` como SYSTEM en SQL Developer (F5). Por defecto, la provincia es Córdoba (14), la campaña 2025 y la tolerancia nominal 2 %; `python generar_declaraciones.py --help` muestra todas las opciones.

## Contenedor (ejecuciones del experimento)

Construcción, una vez, desde esta carpeta:

```powershell
docker build -t tfg-generador:1.0 .
docker image inspect --format "{{.Id}}" tfg-generador:1.0
docker run --rm tfg-generador:1.0 python -c "import sys, numpy, oracledb; print(sys.version); print(numpy.__version__, oracledb.__version__)"
```

El punto final de `docker build` es la carpeta de construcción, la actual, donde está el `Dockerfile`; sin él, Docker responde «'docker buildx build' requires 1 argument». El identificador de la imagen y las versiones se anotan en la bitácora: la etiqueta de la imagen base puede reconstruirse con otra versión de Debian, y el identificador es lo que identifica la imagen usada.

Generación y carga. La base de datos está en el anfitrión, al que el contenedor llega como `host.docker.internal`; la carpeta `generaciones` del anfitrión se monta en `/datos`:

```powershell
docker run --rm -e DECL_PWD -e ORA_DSN=host.docker.internal:1522/FREEPDB1 -v "${PWD}\generaciones:/datos" tfg-generador:1.0 python /app/generar_declaraciones.py --semilla 1 --frecuencia 0.05 --magnitud proxima --salida /datos/cordoba_f05_proxima_s01
docker run --rm -e DECL_PWD -e VERDAD_PWD -e ORA_DSN=host.docker.internal:1522/FREEPDB1 -v "${PWD}\generaciones:/datos" tfg-generador:1.0 python /app/cargar_generacion.py /datos/cordoba_f05_proxima_s01
```

El contenedor se ejecuta con un usuario sin privilegios (UID 1000). En Docker Desktop para Windows puede escribir en la carpeta montada; en un anfitrión Linux, la carpeta debe admitir escritura de ese usuario.

## Reproducibilidad

- **Misma semilla, mismo resultado (criterio (a) del OE3).** Dos ejecuciones con la misma semilla y los mismos parámetros deben imprimir el mismo «Resumen SHA-256 de la generación». El generador no sobrescribe: cada ejecución necesita una carpeta nueva.
- **Entorno virtual y contenedor.** La política de compatibilidad de NumPy solo garantiza la misma secuencia de números con la misma compilación, en el mismo entorno y en la misma máquina; por eso el experimento se ejecuta en el contenedor. El generador solo usa operaciones que IEEE 754 obliga a redondear correctamente, de modo que se espera el mismo resultado en el entorno virtual, pero se comprueba: se genera la misma configuración en los dos, en carpetas distintas, y se comparan los resúmenes. Si no coinciden, la referencia es el contenedor.
- **Python 3.12.** Desde la 3.12, `sum()` suma los números de coma flotante con suma compensada (gh-100425); con otra versión los ficheros podrían ser distintos. El generador avisa si se ejecuta con otra, y anota en `version.txt` las versiones de Python y de NumPy y la plataforma.

## Pruebas sin base de datos

```powershell
python pruebas\crear_datos_prueba.py pruebas\datos
python generar_declaraciones.py --semilla 1 --frecuencia 0.1 --magnitud alejada --provincias 14 41 --entrada pruebas\datos --salida pruebas\g1
python pruebas\verificar_generacion.py pruebas\g1 pruebas\datos
python pruebas\probar_cargador.py pruebas\g1
pip install -r pruebas\requirements-pruebas.txt
python pruebas\probar_comprobacion_sql.py pruebas\g1 pruebas\datos
```

- `crear_datos_prueba.py` crea 60.000 recintos ficticios con la estructura de RECINTO_AUDITABLE, solo con sumas y productos, para que los ficheros sean idénticos en cualquier plataforma.
- `verificar_generacion.py` comprueba, de forma independiente del generador, las reglas del apartado 4.5 sobre los ficheros. Esperado: 0 fallos.
- `probar_cargador.py` ejecuta el cargador con un módulo `oracledb` simulado: orden de las operaciones, reutilización de una generación ya registrada, bloqueos, fichero alterado, carga sin terminar con ejecuciones y fallo de las estadísticas. Esperado: 21 de 21.
- `probar_comprobacion_sql.py` traduce a DuckDB las consultas 3 y 4 de `comprobar_generacion.sql` y comprueba que no dan fallos con la generación intacta y que cada alteración deliberada hace fallar su regla. Prueba la lógica, no la sintaxis de Oracle. Esperado: 14 de 14.

Resultados de referencia, obtenidos en Linux x86_64 con Python 3.13 y NumPy 2.5.3 (20/11/2026). Si los de otra máquina coinciden, el generador da el mismo resultado en las dos plataformas:

| Fichero | SHA-256 |
|---|---|
| `pruebas\datos\recintos.csv` | `db75bff4d78e77d57b4ae0d9b287cd133e0efc03a23049e08ef8276e3484539e` |
| `pruebas\datos\parcelas.csv` | `a6ccd0c6c53b70b78685107494efa31335c663d76f2cb6a9580a033a0878d56a` |
| Generación de prueba (resumen impreso) | `3312c6ee708dc7b7a3b403757e31b880b50e0c2194d3427028f1cba2c78d4a70` |

En PowerShell: `Get-FileHash pruebas\datos\recintos.csv`, que da el resumen en mayúsculas.
