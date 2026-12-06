# Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
# Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
# Copyright (c) 2026 Juan José Mora Villalón
# SPDX-License-Identifier: MIT

"""Registra en CARTO.FICHERO_CARGA un GeoPackage del FEGA antes de cargarlo.

Es el primer paso del proceso de carga (apartado 4.4.1): anota el fichero con
sus nombres, su fecha de vigencia y sus resúmenes SHA-256, para que
cargar_recintos.py compruebe después que carga exactamente ese fichero.

A partir del comprimido descargado del FEGA y de la copia extraída del
GeoPackage, el programa:
 1. Toma la provincia, la campaña y la fecha de vigencia de los nombres de
    los dos ficheros y comprueba que coinciden.
 2. Calcula el resumen SHA-256 del comprimido y el del GeoPackage, en
    hexadecimal y minúsculas, como exige FICHERO_CARGA.
 3. Comprueba que el comprimido contiene un GeoPackage con ese nombre y que
    su contenido es idéntico, byte a byte, a la copia extraída: mismo tamaño
    y mismo resumen SHA-256.
 4. Lee del GeoPackage el sistema de referencia de la capa de recintos y
    cuenta sus registros.
 5. Toma como fecha de descarga la de la última modificación del comprimido,
    salvo que se indique otra con --descarga, en la hora local del equipo.
 6. Inserta la fila en FICHERO_CARGA y la confirma. Si la provincia ya está
    registrada en esa campaña, no modifica nada. Como el cargador, espera
    como máximo unos segundos (--espera) a que otra sesión libere la tabla.
 7. Marca la copia extraída del GeoPackage como de solo lectura.
Con --simular hace los pasos 1 a 5, muestra la fila y no se conecta a la base
de datos.

Necesita cargar_recintos.py en la misma carpeta, del que toma la conexión,
el nombre de la capa y el tratamiento de los bloqueos.

Uso, desde PowerShell:
    $env:CARTO_PWD = Read-Host "Contraseña de CARTO" -MaskInput
    python registrar_fichero.py RUTA_DEL_ZIP RUTA_DEL_GPKG
    python registrar_fichero.py RUTA_DEL_ZIP RUTA_DEL_GPKG --simular
    python registrar_fichero.py RUTA_DEL_ZIP RUTA_DEL_GPKG --descarga "2026-09-30 14:28:20"

Primera versión (18/11/2026).
"""

import argparse
import hashlib
import os
import re
import stat
import sys
import zipfile
from contextlib import closing
from datetime import datetime
from pathlib import Path

import oracledb

from cargar_recintos import (CAPA, COLUMNA_GEOM, DSN, ESPERA, Bloqueo, abrir_gpkg,
                             esperar_bloqueo, miles, resumen_sha256)

# Nombres del FEGA: 11_CADIZ_rec_2025_20250110_gpkg.zip contiene
# 0111_CADIZ_rec_2025_20250110.gpkg (01, Andalucía; 11, Cádiz; campaña 2025;
# vigencia 10/01/2025).
PATRON_ZIP = re.compile(r"^(\d{2})_([^_]+)_rec_(\d{4})_(\d{8})_gpkg\.zip$", re.IGNORECASE)
PATRON_GPKG = re.compile(r"^\d{2}(\d{2})_([^_]+)_rec_(\d{4})_(\d{8})\.gpkg$", re.IGNORECASE)

SQL_INSERTAR = """
INSERT INTO fichero_carga
       (campana, provincia, nombre_zip, nombre_gpkg, sha256_zip, sha256_gpkg,
        fecha_vigencia, fecha_descarga, srid, n_registros)
VALUES (:campana, :provincia, :nombre_zip, :nombre_gpkg, :sha256_zip, :sha256_gpkg,
        TO_DATE(:vigencia, 'YYYY-MM-DD'),
        TO_TIMESTAMP_TZ(:descarga, 'YYYY-MM-DD HH24:MI:SS TZH:TZM'),
        :srid, :n_registros)
RETURNING id_fichero INTO :id_fichero"""


def datos_del_nombre(ruta_zip, ruta_gpkg):
    """Provincia, campaña y fecha de vigencia, tomadas de los nombres de los
    dos ficheros, que deben coincidir."""
    mz = PATRON_ZIP.match(ruta_zip.name)
    mg = PATRON_GPKG.match(ruta_gpkg.name)
    if mz is None:
        sys.exit(f"El nombre del comprimido no sigue el patrón del FEGA "
                 f"(PP_NOMBRE_rec_AAAA_AAAAMMDD_gpkg.zip): {ruta_zip.name}")
    if mg is None:
        sys.exit(f"El nombre del GeoPackage no sigue el patrón del FEGA "
                 f"(CCPP_NOMBRE_rec_AAAA_AAAAMMDD.gpkg): {ruta_gpkg.name}")
    if [g.upper() for g in mz.groups()] != [g.upper() for g in mg.groups()]:
        sys.exit(f"El comprimido ({ruta_zip.name}) y el GeoPackage ({ruta_gpkg.name}) no "
                 "corresponden a la misma provincia, campaña y fecha de vigencia.")
    provincia, _, campana, vigencia = mg.groups()
    try:
        vigencia = datetime.strptime(vigencia, "%Y%m%d").date()
    except ValueError:
        sys.exit(f"Fecha de vigencia no válida en el nombre: {vigencia}")
    return int(provincia), int(campana), vigencia


def comprobar_contenido(ruta_zip, ruta_gpkg, sha256_gpkg):
    """Comprueba que el comprimido contiene un GeoPackage con el nombre de la
    copia extraída y que su contenido es idéntico a ella. Devuelve los
    nombres de todo lo que contiene el comprimido."""
    with zipfile.ZipFile(ruta_zip) as z:
        miembros = [i for i in z.infolist() if not i.is_dir()]
        nombres = [i.filename for i in miembros]
        candidatos = [i for i in miembros
                      if Path(i.filename).name.lower() == ruta_gpkg.name.lower()]
        if len(candidatos) != 1:
            sys.exit(f"El comprimido no contiene un único {ruta_gpkg.name}; "
                     f"contiene: {', '.join(nombres)}.")
        info = candidatos[0]
        tamano = ruta_gpkg.stat().st_size
        if info.file_size != tamano:
            sys.exit(f"La copia extraída mide {miles(tamano)} bytes y la del comprimido, "
                     f"{miles(info.file_size)}: no son el mismo fichero.")
        resumen = hashlib.sha256()
        try:
            with z.open(info) as f:
                for bloque in iter(lambda: f.read(1 << 20), b""):
                    resumen.update(bloque)
        except NotImplementedError as e:
            sys.exit(f"Python no puede descomprimir este comprimido ({e}); no se ha "
                     "podido comprobar la copia extraída y no se registra nada.")
    if resumen.hexdigest() != sha256_gpkg:
        sys.exit("La copia extraída no es idéntica al GeoPackage del comprimido "
                 f"(SHA-256 {sha256_gpkg} frente a {resumen.hexdigest()}). Vuelva a "
                 "extraerla y no se registra nada.")
    return nombres


def leer_gpkg(ruta_gpkg):
    """Sistema de referencia (código EPSG) de la capa de recintos y número de registros."""
    with closing(abrir_gpkg(ruta_gpkg)) as gpkg:
        fila = gpkg.execute(
            "SELECT s.organization, s.organization_coordsys_id"
            "  FROM gpkg_geometry_columns g"
            "  JOIN gpkg_spatial_ref_sys s ON s.srs_id = g.srs_id"
            " WHERE lower(g.table_name) = ? AND lower(g.column_name) = ?",
            (CAPA, COLUMNA_GEOM)).fetchone()
        if fila is None:
            sys.exit(f"El GeoPackage no tiene la capa {CAPA} con la columna {COLUMNA_GEOM}.")
        organizacion, codigo = fila
        if str(organizacion).upper() != "EPSG":
            sys.exit(f"El sistema de referencia de la capa no es de EPSG: {organizacion}:{codigo}.")
        n_registros = gpkg.execute(f'SELECT COUNT(*) FROM "{CAPA}"').fetchone()[0]
    return int(codigo), n_registros


def momento_descarga(ruta_zip, texto):
    """Fecha y hora de descarga con la diferencia horaria del equipo en ese
    momento, como texto para TO_TIMESTAMP_TZ; y su origen."""
    if texto:
        momento = datetime.strptime(texto, "%Y-%m-%d %H:%M:%S").astimezone()
        origen = "indicada con --descarga"
    else:
        momento = datetime.fromtimestamp(ruta_zip.stat().st_mtime).astimezone()
        origen = "última modificación del comprimido"
    diferencia = momento.strftime("%z")  # +0100
    return f"{momento:%Y-%m-%d %H:%M:%S} {diferencia[:3]}:{diferencia[3:]}", origen


def registrar(con, fila, espera):
    """Inserta la fila si la provincia no está registrada en la campaña.

    Devuelve (id_fichero, True) si la ha insertado, o (id_fichero, False) si
    ya existía con el mismo GeoPackage; se detiene si existía con otro."""
    with con.cursor() as cur:
        # Bloqueo de la tabla con espera limitada: una inserción sin confirmar
        # de la misma provincia en otra sesión haría esperar sin límite.
        esperar_bloqueo(
            cur, f"LOCK TABLE fichero_carga IN EXCLUSIVE MODE WAIT {espera}", None,
            "al registrar",
            "la tabla FICHERO_CARGA tiene cambios sin confirmar de otra sesión, u otro "
            f"proceso la está modificando, y no se ha liberado en {espera} s.")
        cur.execute("SELECT id_fichero, nombre_gpkg, sha256_gpkg, estado FROM fichero_carga"
                    " WHERE campana = :1 AND provincia = :2",
                    [fila["campana"], fila["provincia"]])
        existente = cur.fetchall()
        if existente:
            con.rollback()
            id_fichero, nombre, sha, estado = existente[0]
            if nombre == fila["nombre_gpkg"] and sha == fila["sha256_gpkg"]:
                return id_fichero, False
            sys.exit(f"La provincia {fila['provincia']} ya está registrada en la campaña "
                     f"{fila['campana']} con otro fichero: id_fichero {id_fichero}, {nombre}, "
                     f"SHA-256 {sha}, estado {estado}. No se registra nada.")
        id_fichero = cur.var(oracledb.DB_TYPE_NUMBER)
        cur.execute(SQL_INSERTAR, {**fila, "id_fichero": id_fichero})
        con.commit()
        return int(id_fichero.getvalue()[0]), True


def main():
    parser = argparse.ArgumentParser(
        description="Registra en CARTO.FICHERO_CARGA un GeoPackage del FEGA antes de cargarlo.")
    parser.add_argument("zip", help="ruta del comprimido descargado del FEGA")
    parser.add_argument("gpkg", help="ruta de la copia extraída del GeoPackage")
    parser.add_argument("--descarga", help='fecha y hora de descarga, "AAAA-MM-DD HH:MM:SS", '
                                           "en la hora local del equipo; por defecto, la de la "
                                           "última modificación del comprimido")
    parser.add_argument("--espera", type=int, default=ESPERA,
                        help="segundos que se espera, como máximo, a que otra sesión libere "
                             f"la tabla (por defecto, {ESPERA})")
    parser.add_argument("--simular", action="store_true",
                        help="calcula y muestra la fila sin conectarse a la base de datos")
    args = parser.parse_args()
    if not 1 <= args.espera <= 3600:
        parser.error("--espera debe estar entre 1 y 3600 segundos")
    if args.descarga:
        try:
            datetime.strptime(args.descarga, "%Y-%m-%d %H:%M:%S")
        except ValueError:
            parser.error('--descarga debe tener la forma "AAAA-MM-DD HH:MM:SS"')
    ruta_zip, ruta_gpkg = Path(args.zip), Path(args.gpkg)
    for ruta in (ruta_zip, ruta_gpkg):
        if not ruta.is_file():
            sys.exit(f"No existe el fichero {ruta}.")
    clave = os.environ.get("CARTO_PWD")
    if not args.simular and not clave:
        sys.exit("Defina antes la variable de entorno CARTO_PWD.")

    provincia, campana, vigencia = datos_del_nombre(ruta_zip, ruta_gpkg)
    sha256_zip = resumen_sha256(ruta_zip)
    sha256_gpkg = resumen_sha256(ruta_gpkg)
    contenido = comprobar_contenido(ruta_zip, ruta_gpkg, sha256_gpkg)
    srid, n_registros = leer_gpkg(ruta_gpkg)
    descarga, origen = momento_descarga(ruta_zip, args.descarga)

    print(f"Comprimido: {ruta_zip.name}, {miles(ruta_zip.stat().st_size)} bytes; "
          f"SHA-256 {sha256_zip}.")
    print(f"  Contenido: {', '.join(contenido)}.")
    print(f"GeoPackage: {ruta_gpkg.name}, {miles(ruta_gpkg.stat().st_size)} bytes; "
          f"SHA-256 {sha256_gpkg}; idéntico al del comprimido.")
    print(f"Provincia {provincia}, campaña {campana}, vigencia {vigencia:%d/%m/%Y}; "
          f"EPSG:{srid}; {miles(n_registros)} registros.")
    print(f"Descarga: {descarga} ({origen}).")

    fila = {"campana": campana, "provincia": provincia,
            "nombre_zip": ruta_zip.name, "nombre_gpkg": ruta_gpkg.name,
            "sha256_zip": sha256_zip, "sha256_gpkg": sha256_gpkg,
            "vigencia": f"{vigencia:%Y-%m-%d}", "descarga": descarga,
            "srid": srid, "n_registros": n_registros}
    if args.simular:
        print("Simulación: no se ha conectado a la base de datos ni se ha registrado nada.")
        return

    try:
        with oracledb.connect(user="carto", password=clave, dsn=DSN) as con:
            id_fichero, nuevo = registrar(con, fila, args.espera)
    except Bloqueo as b:
        sys.exit(f"Detenido por un bloqueo {b.momento}: {b.detalle}\n"
                 "Confirme (COMMIT) o deshaga (ROLLBACK) los cambios pendientes en la sesión "
                 "que los tenga, por ejemplo una hoja de SQL Developer, y vuelva a ejecutar "
                 "el registro. Para saber qué sesión es, ejecute diagnostico_bloqueos.sql "
                 "como SYSTEM.\nNo se ha registrado nada.")
    if nuevo:
        print(f"Registrado en FICHERO_CARGA con id_fichero {id_fichero} (estado EN_CURSO).")
    else:
        print(f"Ya estaba registrado con el mismo GeoPackage (id_fichero {id_fichero}); "
              "no se ha modificado nada.")
    # Solo lectura: en Windows, os.chmod sin permiso de escritura activa el
    # atributo de solo lectura del fichero.
    os.chmod(ruta_gpkg, stat.S_IREAD)
    print("Copia del GeoPackage marcada de solo lectura.")
    print(f'Siguiente paso: python cargar_recintos.py "{args.gpkg}"')


if __name__ == "__main__":
    main()
