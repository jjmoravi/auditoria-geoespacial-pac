# Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
# Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
# Copyright (c) 2026 Juan José Mora Villalón
# SPDX-License-Identifier: MIT

"""Carga en VERDAD y en DECL una generación de generar_declaraciones.py.

Pasos:
 1. Comprueba cada fichero contra manifiesto.sha256 y calcula el resumen de la
    generación (SHA-256 del manifiesto). Si algo no coincide, se detiene sin
    conectarse.
 2. VERDAD, con el usuario VERDAD: si ya hay una generación con ese resumen, la
    reutiliza tras comprobar que tiene el mismo número de etiquetas; si no, la
    registra en GENERACION (semilla, parámetros, versión del generador y
    resumen) y carga sus etiquetas, todo en una sola transacción.
 3. DECL, con el usuario DECL (Tabla 9):
    a. comprueba, sin modificar nada, que ninguna otra sesión tiene cambios sin
       confirmar en las tablas de DECL (véase «Bloqueos»);
    b. registra la carga en CARGA como EN_CURSO, o reabre la de esa generación
       si ya se cargó antes. Si quedó en curso la carga de otra generación,
       borra su registro: sus datos se borran en el paso siguiente;
    c. borra por lotes los datos de la carga anterior, de las tablas hijas a
       las padres. Al borrar las líneas, el gestor borra con ellas sus vínculos
       de AUD.VINCULO (clave ajena con borrado en cascada);
    d. inserta por lotes los datos nuevos y confirma cada lote;
    e. comprueba que cada tabla tiene tantas filas como su fichero, marca la
       carga como COMPLETA y recoge las estadísticas del esquema.
Mientras la carga está EN_CURSO, la auditoría no debe ejecutarse. Si el
programa se interrumpe, basta con volver a ejecutarlo con la misma carpeta.

Bloqueos: como cargar_recintos.py, pide los bloqueos con espera limitada
(LOCK TABLE ... IN EXCLUSIVE MODE WAIT n, opción --espera) al arrancar y al
empezar cada transacción de borrado, para no quedarse esperando sin límite si
otra sesión, por ejemplo una hoja de SQL Developer, tiene cambios sin
confirmar. Límite: DECL no puede bloquear AUD.VINCULO; si AUD tuviera cambios
sin confirmar en esa tabla, el borrado de las líneas esperaría a que los
confirme o deshaga.
Requiere verificación: que el borrado en cascada hacia AUD.VINCULO no exija a
DECL ningún privilegio sobre esa tabla. Se comprobará la primera vez que se
cargue una generación con vínculos ya resueltos.

Carga sin terminar con ejecuciones: si quedó en curso la carga de otra
generación que ya tiene ejecuciones de la auditoría (AUD.EJECUCION la
referencia), su registro no puede borrarse. El programa se detiene sin
modificar DECL y pide terminar antes esa carga.

Estadísticas: se recogen al final de cada esquema. Si fallaran, el programa lo
avisa y la carga sigue siendo válida; pueden recogerse después.

Uso, desde PowerShell:
    $env:VERDAD_PWD = Read-Host "Contraseña de VERDAD" -MaskInput
    $env:DECL_PWD = Read-Host "Contraseña de DECL" -MaskInput
    python cargar_generacion.py generaciones/g0001
    python cargar_generacion.py generaciones/g0001 --espera 60
En el contenedor, véase LEEME.md. La cadena de conexión se toma de la
variable ORA_DSN (por defecto, localhost:1522/FREEPDB1).

Solo usa sentencias disponibles también en Oracle 19c (requisito RNF6).
Primera versión (19/11/2026).
"""
import argparse
import csv
import hashlib
import json
import os
import sys
import time
from decimal import Decimal
from pathlib import Path

import oracledb

# En el contenedor, la base está en el anfitrión: ORA_DSN=host.docker.internal:1522/FREEPDB1.
DSN = os.environ.get("ORA_DSN", "localhost:1522/FREEPDB1")
LOTE = 5000            # filas por inserción y confirmación
LOTE_BORRADO = 50000   # filas por confirmación al borrar la carga anterior
ESPERA = 10
ERRORES_BLOQUEO = (54, 30006)
ERROR_HIJOS = 2292     # ORA-02292: existen filas hijas
# Tablas de DECL en el orden en que se bloquean y se insertan (padres antes
# que hijas) y en el que se borran (hijas antes que padres).
TABLAS = ("carga", "importe_unitario", "solicitante", "solicitud", "linea", "pago")
BORRADO = ("pago", "linea", "solicitud", "solicitante", "importe_unitario")
FICHEROS = ("etiquetas.csv", "importes_unitarios.csv", "lineas.csv", "pagos.csv",
            "parametros.json", "resumen.json", "solicitantes.csv", "solicitudes.csv")
INSTRUCCIONES_BLOQUEO = (
    "Confirme (COMMIT) o deshaga (ROLLBACK) los cambios pendientes en la sesión que los "
    "tenga, por ejemplo una hoja de SQL Developer, y vuelva a ejecutar el programa. "
    "Para saber qué sesión es, ejecute diagnostico_bloqueos.sql como SYSTEM.")


class Bloqueo(Exception):
    """Otra sesión mantiene un bloqueo más tiempo del que se está dispuesto a esperar."""


def miles(n):
    return f"{n:,}".replace(",", ".")


def segundos(x):
    return f"{x:.1f}".replace(".", ",")


# ---------------------------------------------------------------------------
# Ficheros
# ---------------------------------------------------------------------------

def comprobar_manifiesto(carpeta):
    """Comprueba los ficheros y devuelve el resumen SHA-256 de la generación."""
    ruta = carpeta / "manifiesto.sha256"
    if not ruta.exists():
        sys.exit(f"No existe {ruta}.")
    manifiesto = ruta.read_bytes()
    nombres = []
    for linea in manifiesto.decode("utf-8").splitlines():
        sha, nombre = linea.split("  ", 1)
        nombres.append(nombre)
        fichero = carpeta / nombre
        if not fichero.exists():
            sys.exit(f"Falta {nombre}, que figura en el manifiesto.")
        if hashlib.sha256(fichero.read_bytes()).hexdigest() != sha:
            sys.exit(f"El SHA-256 de {nombre} no coincide con el del manifiesto; no se carga nada.")
    if tuple(sorted(nombres)) != FICHEROS:
        sys.exit(f"El manifiesto no lista los ficheros esperados: {', '.join(FICHEROS)}.")
    return hashlib.sha256(manifiesto).hexdigest()


def filas(carpeta, nombre, tipos):
    """Filas de un CSV convertidas con los tipos dados ('' pasa a None)."""
    with open(carpeta / nombre, encoding="utf-8", newline="") as f:
        lector = csv.reader(f)
        next(lector)
        return [tuple(None if v == "" else t(v) for t, v in zip(tipos, fila)) for fila in lector]


def leer(carpeta):
    E, D, S = int, Decimal, str
    return {
        "importe_unitario": filas(carpeta, "importes_unitarios.csv", (E, E, D)),
        "solicitante": filas(carpeta, "solicitantes.csv", (S, E, E)),
        "solicitud": filas(carpeta, "solicitudes.csv", (E, E, S)),
        "linea": filas(carpeta, "lineas.csv", (E, E, E, E, E, E, E, E, E, E, S, D)),
        "pago": filas(carpeta, "pagos.csv", (E, E, E, D)),
        "etiqueta": filas(carpeta, "etiquetas.csv", (E, S, E, E, E, D)),
    }


INSERCION = {
    "importe_unitario": "INSERT INTO decl.importe_unitario (campana, region, importe_ha)"
                        " VALUES (:1, :2, :3)",
    "solicitante": "INSERT INTO decl.solicitante (id_solicitante, provincia, municipio)"
                   " VALUES (:1, :2, :3)",
    "solicitud": "INSERT INTO decl.solicitud (campana, id_solicitud, id_solicitante)"
                 " VALUES (:1, :2, :3)",
    "linea": "INSERT INTO decl.linea (campana, id_linea, id_solicitud, provincia, municipio,"
             " agregado, zona, poligono, parcela, recinto, grupo_declarado, sup_declarada_ha)"
             " VALUES (:1, :2, :3, :4, :5, :6, :7, :8, :9, :10, :11, :12)",
    "pago": "INSERT INTO decl.pago (campana, id_pago, id_linea, importe) VALUES (:1, :2, :3, :4)",
}


# ---------------------------------------------------------------------------
# Bloqueos
# ---------------------------------------------------------------------------

def bloquear(cur, tablas, espera, momento):
    """Bloquea en modo exclusivo las tablas de DECL indicadas, con espera limitada."""
    for tabla in tablas:
        try:
            cur.execute(f"LOCK TABLE decl.{tabla} IN EXCLUSIVE MODE WAIT {espera}")
        except oracledb.DatabaseError as e:
            if codigo(e) in ERRORES_BLOQUEO:
                raise Bloqueo(f"{momento}: la tabla DECL.{tabla.upper()} tiene cambios sin "
                              f"confirmar de otra sesión y no se ha liberado en {espera} s.") from None
            raise


def codigo(error):
    """Número ORA- de un error de oracledb, o None."""
    return getattr(error.args[0], "code", None) if error.args else None


def estadisticas(cur, esquema):
    """Recoge las estadísticas del esquema; si falla, avisa sin detener el programa."""
    try:
        cur.callproc("dbms_stats.gather_schema_stats", keyword_parameters={"ownname": esquema})
        return True
    except oracledb.DatabaseError as e:
        print(f"Aviso: no se han podido recoger las estadísticas de {esquema} ({e}). "
              "La carga es válida; pueden recogerse después.")
        return False


# ---------------------------------------------------------------------------
# Carga
# ---------------------------------------------------------------------------

def cargar_verdad(clave, sha, parametros, version, etiquetas):
    """Registra la generación y sus etiquetas; devuelve (id_generacion, nueva)."""
    with oracledb.connect(user="verdad", password=clave, dsn=DSN) as con:
        with con.cursor() as cur:
            cur.execute(
                "SELECT g.id_generacion,"
                "       (SELECT COUNT(*) FROM verdad.etiqueta e"
                "         WHERE e.id_generacion = g.id_generacion)"
                "  FROM verdad.generacion g"
                " WHERE g.sha256 = :1"
                " ORDER BY g.id_generacion", [sha])
            existentes = cur.fetchall()
            if existentes:
                id_gen, n = existentes[0]
                if n != len(etiquetas):
                    sys.exit(f"La generación {id_gen} tiene el mismo resumen pero {n} etiquetas, "
                             f"no {len(etiquetas)}; no se carga nada.")
                return id_gen, False
            id_var = cur.var(int)
            cur.execute(
                "INSERT INTO verdad.generacion (semilla, parametros, version_generador, sha256)"
                " VALUES (:1, :2, :3, :4) RETURNING id_generacion INTO :5",
                [parametros["semilla"], json.dumps(parametros, sort_keys=True, ensure_ascii=False),
                 version, sha, id_var])
            id_gen = int(id_var.getvalue()[0])
            for i in range(0, len(etiquetas), LOTE):
                # id_linea, dn_oid y magnitud pueden ser nulos: se declaran
                # numéricos para que el tipo no dependa de la primera fila.
                cur.setinputsizes(None, None, None, None, oracledb.DB_TYPE_NUMBER,
                                  oracledb.DB_TYPE_NUMBER, oracledb.DB_TYPE_NUMBER)
                cur.executemany(
                    "INSERT INTO verdad.etiqueta (id_generacion, n, clase, campana, id_linea,"
                    " dn_oid, magnitud) VALUES (:1, :2, :3, :4, :5, :6, :7)",
                    [(id_gen, *e) for e in etiquetas[i:i + LOTE]])
        con.commit()
        with con.cursor() as cur:
            estadisticas(cur, "VERDAD")
    return id_gen, True


def cargar_decl(clave, id_gen, datos, espera):
    """Sustituye los datos de DECL por los de la generación; devuelve los recuentos."""
    with oracledb.connect(user="decl", password=clave, dsn=DSN) as con:
        with con.cursor() as cur:
            try:
                bloquear(cur, TABLAS, espera, "al arrancar")
            finally:
                con.rollback()  # solo era una comprobación

            # b. Registro de la carga.
            bloquear(cur, ("carga",), espera, "al registrar la carga")
            cur.execute("SELECT id_generacion FROM decl.carga"
                        " WHERE estado = 'EN_CURSO' AND id_generacion <> :1", [id_gen])
            for (otra,) in cur.fetchall():
                try:
                    cur.execute("DELETE FROM decl.carga WHERE id_generacion = :1", [otra])
                except oracledb.DatabaseError as e:
                    if codigo(e) != ERROR_HIJOS:
                        raise
                    con.rollback()
                    sys.exit(f"La carga de la generación {otra} quedó sin terminar y ya tiene "
                             "ejecuciones de la auditoría, así que su registro no puede borrarse. "
                             "Termine antes esa carga (vuelva a ejecutar este programa con la "
                             "carpeta de esa generación) y después cargue esta. DECL no se ha "
                             "modificado.")
                print(f"Borrado el registro de la carga sin terminar de la generación {otra}.")
            cur.execute(
                "MERGE INTO decl.carga c"
                " USING (SELECT :1 AS id_generacion FROM dual) s"
                "    ON (c.id_generacion = s.id_generacion)"
                "  WHEN MATCHED THEN UPDATE"
                "       SET c.estado = 'EN_CURSO', c.inicio = SYSTIMESTAMP, c.fin = NULL"
                "  WHEN NOT MATCHED THEN INSERT (id_generacion) VALUES (s.id_generacion)",
                [id_gen])
            con.commit()

            # c. Borrado de la carga anterior.
            borradas = {}
            for tabla in BORRADO:
                borradas[tabla] = 0
                while True:
                    bloquear(cur, (tabla,), espera, f"al borrar DECL.{tabla.upper()}")
                    cur.execute(f"DELETE FROM decl.{tabla} WHERE ROWNUM <= {LOTE_BORRADO}")
                    n = cur.rowcount
                    con.commit()
                    borradas[tabla] += n
                    if n < LOTE_BORRADO:
                        break

            # d. Inserción.
            for tabla in TABLAS[1:]:
                filas_tabla = datos[tabla]
                for i in range(0, len(filas_tabla), LOTE):
                    cur.executemany(INSERCION[tabla], filas_tabla[i:i + LOTE])
                    con.commit()

            # e. Recuentos, cierre y estadísticas.
            recuentos = {}
            for tabla in TABLAS[1:]:
                cur.execute(f"SELECT COUNT(*) FROM decl.{tabla}")
                recuentos[tabla] = cur.fetchone()[0]
                if recuentos[tabla] != len(datos[tabla]):
                    sys.exit(f"DECL.{tabla.upper()} tiene {recuentos[tabla]} filas y el fichero "
                             f"{len(datos[tabla])}; la carga queda EN_CURSO.")
            cur.execute("UPDATE decl.carga SET estado = 'COMPLETA', fin = SYSTIMESTAMP"
                        " WHERE id_generacion = :1", [id_gen])
            con.commit()
            estadisticas(cur, "DECL")
    return borradas, recuentos


def main():
    ap = argparse.ArgumentParser(description="Carga una generación en VERDAD y en DECL.")
    ap.add_argument("carpeta", help="carpeta de la generación (la de --salida del generador)")
    ap.add_argument("--espera", type=int, default=ESPERA,
                    help=f"segundos de espera máxima por un bloqueo (por defecto, {ESPERA})")
    args = ap.parse_args()
    if not 1 <= args.espera <= 3600:
        ap.error("--espera debe estar entre 1 y 3600 segundos")
    clave_verdad = os.environ.get("VERDAD_PWD")
    clave_decl = os.environ.get("DECL_PWD")
    if not clave_verdad or not clave_decl:
        sys.exit("Defina antes las variables de entorno VERDAD_PWD y DECL_PWD.")

    inicio = time.perf_counter()
    carpeta = Path(args.carpeta)
    sha = comprobar_manifiesto(carpeta)
    parametros = json.loads((carpeta / "parametros.json").read_text(encoding="utf-8"))
    version = (carpeta / "version.txt").read_text(encoding="utf-8").splitlines()[0][:40]
    datos = leer(carpeta)
    print(f"Ficheros comprobados con el manifiesto. Resumen de la generación: {sha}")

    try:
        id_gen, nueva = cargar_verdad(clave_verdad, sha, parametros, version, datos["etiqueta"])
        if nueva:
            print(f"VERDAD: generación {id_gen} registrada con "
                  f"{miles(len(datos['etiqueta']))} etiquetas.")
        else:
            print(f"VERDAD: la generación ya estaba registrada con el identificador {id_gen}; "
                  "se reutiliza.")
        t_verdad = time.perf_counter()
        borradas, recuentos = cargar_decl(clave_decl, id_gen, datos, args.espera)
    except Bloqueo as b:
        sys.exit(f"Detenido por un bloqueo {b}\n{INSTRUCCIONES_BLOQUEO}\n"
                 "Si la carga llegó a registrarse, queda EN_CURSO: vuelva a ejecutar el programa.")
    fin = time.perf_counter()

    print("DECL: borradas de la carga anterior " + ", ".join(
        f"{t.upper()} {miles(n)}" for t, n in borradas.items()) + ".")
    print("DECL: cargadas " + ", ".join(
        f"{t.upper()} {miles(n)}" for t, n in recuentos.items()) + ".")
    print(f"Carga de la generación {id_gen}: COMPLETA.")
    print(f"Tiempo: VERDAD {segundos(t_verdad - inicio)} s; DECL {segundos(fin - t_verdad)} s.")


if __name__ == "__main__":
    main()
