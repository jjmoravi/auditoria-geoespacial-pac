# Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
# Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
# Copyright (c) 2026 Juan José Mora Villalón
# SPDX-License-Identifier: MIT

"""Carga la tabla CARTO.USO_SIGPAC.

Une la descripción de cada uso, tomada de la tabla cod_usosigpac del
GeoPackage del FEGA, con su clase y su grupo según el anexo IV del
RD 1047/2022 (fichero usos_sigpac_anexo_iv.csv). Se detiene sin
insertar nada si los códigos de ambas fuentes no coinciden.

Uso, desde PowerShell:
    $env:CARTO_PWD = Read-Host "Contraseña de CARTO" -MaskInput
    python cargar_usos.py RUTA_DEL_GPKG RUTA_DEL_CSV

La inserción falla por clave duplicada si la tabla ya tiene filas. Para
repetirla hay que vaciarla antes, lo que solo es posible mientras
RECINTO esté vacía.
"""
import csv
import os
import sqlite3
import sys
from contextlib import closing
from pathlib import Path

import oracledb

DSN = "localhost:1522/FREEPDB1"


def leer_gpkg(ruta):
    """Devuelve {código: descripción} de la tabla cod_usosigpac."""
    # Apertura en modo de solo lectura: el GeoPackage no se modifica.
    uri = Path(ruta).resolve().as_uri() + "?mode=ro"
    with closing(sqlite3.connect(uri, uri=True)) as con:
        filas = con.execute("SELECT cod_uso, descripcion FROM cod_usosigpac").fetchall()
    return dict(filas)


def leer_csv(ruta):
    """Devuelve {código: (clase, grupo)}; el grupo vacío se convierte en None."""
    with open(ruta, encoding="utf-8", newline="") as f:
        return {fila["uso"]: (fila["clase"], fila["grupo"] or None)
                for fila in csv.DictReader(f)}


def preparar_filas(descripciones, clases):
    """Comprueba que ambas fuentes tienen los mismos códigos y devuelve las filas."""
    solo_gpkg = sorted(set(descripciones) - set(clases))
    solo_csv = sorted(set(clases) - set(descripciones))
    if solo_gpkg or solo_csv:
        sys.exit(f"Los códigos no coinciden. Solo en el GeoPackage: {solo_gpkg}. "
                 f"Solo en el CSV: {solo_csv}. No se ha insertado nada.")
    return [(uso, descripciones[uso], *clases[uso]) for uso in sorted(clases)]


def main(ruta_gpkg, ruta_csv):
    filas = preparar_filas(leer_gpkg(ruta_gpkg), leer_csv(ruta_csv))
    with oracledb.connect(user="carto", password=os.environ["CARTO_PWD"], dsn=DSN) as con:
        with con.cursor() as cur:
            cur.executemany(
                "INSERT INTO uso_sigpac (uso, descripcion, clase, grupo) "
                "VALUES (:1, :2, :3, :4)",
                filas)
        con.commit()
    print(f"Insertados {len(filas)} usos.")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("Uso: python cargar_usos.py RUTA_DEL_GPKG RUTA_DEL_CSV")
    main(sys.argv[1], sys.argv[2])
