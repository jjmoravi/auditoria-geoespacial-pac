# Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
# Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
# Copyright (c) 2026 Juan José Mora Villalón
# SPDX-License-Identifier: MIT

"""Carga los recintos de un GeoPackage del FEGA en CARTO.RECINTO.

Antes de ejecutarlo, el fichero debe estar registrado en CARTO.FICHERO_CARGA
con su resumen SHA-256, su sistema de referencia y su número de registros.

Pasos:
 0. Comprueba que ninguna otra sesión tiene cambios sin confirmar en las
    tablas de la carga (véase «Bloqueos»). Si los tiene, se detiene sin
    modificar la base de datos.
 1. Comprueba que el fichero es el registrado (resumen SHA-256) y que la capa,
    el tipo de geometría, el sistema de referencia, el esquema de atributos y
    el número de registros son los esperados. Agrupa además las geometrías por
    su cabecera GeoPackage para revisar el srs_id que declara cada una. Si algo
    no coincide, se detiene sin modificar la base de datos.
 2. Si hay una carga anterior sin terminar del mismo fichero, borra sus filas.
 3. Lee los recintos por orden de dn_oid, interpreta la cabecera GeoPackage,
    decodifica el WKB, convierte el sentido de giro de los anillos a la
    convención de Oracle y construye los objetos SDO_GEOMETRY. Los vértices
    no se modifican.
 4. Inserta por lotes con executemany y confirma cada lote. Las geometrías que
    no se pueden convertir y las filas que rechaza el gestor se registran en
    RECHAZO_CARGA sin interrumpir la carga.
 5. Si ha leído el fichero entero, marca la carga como COMPLETA.

Sentido de giro: los ficheros del FEGA siguen la convención de los shapefiles
de ESRI (anillo exterior en sentido horario, interiores en antihorario),
contraria a la de OGC y a la que exige Oracle (exterior antihorario,
interiores horarios). El cargador invierte el orden de los vértices de los
anillos que no siguen la de Oracle; la geometría no cambia, solo el orden de
recorrido. Los anillos invertidos de los recintos insertados se cuentan en
FICHERO_CARGA (anillos_ext_invertidos y anillos_int_invertidos), en la misma
transacción que cada lote. Los de área nula se dejan como están; la
validación del servidor los detectará.

El srs_id de cada cabecera debe ser el de la columna geométrica (requisito 33
de la especificación GeoPackage 1.4). Los ficheros del FEGA llevan en todas
las cabeceras el 0, que la especificación reserva para un sistema geográfico
sin definir (requisito 11). Se admite ese valor y las coordenadas se
interpretan en el sistema declarado para la capa, como hace GDAL al leer;
cualquier otro valor distinto del de la capa detiene la carga.

Bloqueos: si otra sesión tiene cambios sin confirmar en una fila que la carga
tiene que modificar, Oracle hace esperar a la carga hasta que esa sesión
confirme o deshaga, sin límite de tiempo. Para que no ocurra, el cargador
pide antes los bloqueos que necesita y espera por ellos como máximo unos
segundos (opción --espera; 10 por defecto):
 - Al arrancar y al empezar cada transacción del borrado de una carga
   anterior, bloquea en modo exclusivo las tablas de la carga (LOCK TABLE ...
   IN EXCLUSIVE MODE WAIT n). Ese modo permite consultarlas, pero solo se
   obtiene si ninguna otra sesión tiene cambios sin confirmar en ellas. Al
   arrancar es solo una comprobación y el bloqueo se libera enseguida.
 - Al empezar cada lote y al cerrar la carga, bloquea la fila del fichero en
   FICHERO_CARGA (SELECT ... FOR UPDATE WAIT n), que el lote actualiza.
Si la espera se agota, el cargador se detiene con un aviso; nada queda a
medias que la siguiente ejecución no resuelva. Para saber qué sesión tiene
los cambios pendientes, ejecute diagnostico_bloqueos.sql como SYSTEM.
Límite: no impide que se ejecuten a la vez dos cargadores sobre el mismo
fichero; no lo haga.
Solo usa sentencias disponibles también en Oracle 19c (requisito RNF6): no
usa la cláusula WAIT de DELETE, INSERT y UPDATE de la versión 23.26.2.

Uso, desde PowerShell:
    $env:CARTO_PWD = Read-Host "Contraseña de CARTO" -MaskInput
    python cargar_recintos.py RUTA_DEL_GPKG                # carga completa
    python cargar_recintos.py RUTA_DEL_GPKG --limite 1000  # carga de prueba
    python cargar_recintos.py RUTA_DEL_GPKG --espera 60    # espera máxima por un bloqueo, en segundos

Cuarta versión (18/11/2026): comprobación de bloqueos con espera limitada, en
lugar de esperar indefinidamente (incidencia de la carga de Córdoba).
"""
import argparse
import hashlib
import os
import sqlite3
import struct
import sys
import time
from collections import Counter
from contextlib import closing
from pathlib import Path

import oracledb

DSN = "localhost:1522/FREEPDB1"

CAPA = "recinto"
COLUMNA_FID = "dn_oid"
COLUMNA_GEOM = "dn_geom"
# Atributos del GeoPackage, en el orden de las columnas de CARTO.RECINTO.
ATRIBUTOS = ("provincia", "municipio", "agregado", "zona", "poligono",
             "parcela", "recinto", "dn_surface", "pendiente_media", "altitud",
             "csp", "coef_regadio", "uso_sigpac", "incidencias", "region")

LOTE = 5000           # filas por inserción y confirmación
LOTE_BORRADO = 50000  # filas por confirmación al borrar una carga anterior

ESPERA = 10  # segundos de espera máxima, por defecto, a que otra sesión libere un bloqueo
# Tablas que la carga modifica o de las que depende, en el orden en que se
# bloquean: USO_SIGPAC y FICHERO_CARGA son tablas padre de RECINTO;
# INCIDENCIA_GEOM es hija de RECINTO, de modo que sus cambios sin confirmar
# también pueden hacer esperar al borrado de recintos.
TABLAS_CARGA = ("uso_sigpac", "fichero_carga", "recinto", "rechazo_carga", "incidencia_geom")
# Errores de Oracle cuando un bloqueo no se libera dentro de la espera (o con
# NOWAIT): ORA-00054 y ORA-30006. Se tratan los dos en ambas sentencias.
ERRORES_BLOQUEO = (54, 30006)
INSTRUCCIONES_BLOQUEO = (
    "Confirme (COMMIT) o deshaga (ROLLBACK) los cambios pendientes en la sesión que los "
    "tenga, por ejemplo una hoja de SQL Developer, y vuelva a ejecutar el cargador. "
    "Para saber qué sesión es, ejecute diagnostico_bloqueos.sql como SYSTEM.")

# Tamaño en bytes del rectángulo envolvente según el código de los bits 1 a 3
# del octeto de indicadores de la cabecera GeoPackage (los códigos 5 a 7 no
# son válidos).
TAM_ENVOLVENTE = {0: 0, 1: 32, 2: 48, 3: 48, 4: 64}

# srs_id reservado para un sistema geográfico sin definir (requisito 11 de
# GeoPackage); es el que llevan las cabeceras de los ficheros del FEGA.
SRS_SIN_DEFINIR = 0

WKB_POLIGONO = 3
WKB_MULTIPOLIGONO = 6
SDO_GTYPE = {WKB_POLIGONO: 2003, WKB_MULTIPOLIGONO: 2007}

SQL_RECINTO = (
    "INSERT INTO recinto (campana, dn_oid, provincia, municipio, agregado,"
    " zona, poligono, parcela, recinto, dn_surface, pendiente_media, altitud,"
    " csp, coef_regadio, uso_sigpac, incidencias, region, geom, id_fichero)"
    " VALUES (:1, :2, :3, :4, :5, :6, :7, :8, :9, :10, :11, :12, :13, :14,"
    " :15, :16, :17, :18, :19)")
SQL_RECHAZO = (
    "INSERT INTO rechazo_carga (id_fichero, dn_oid, tipo_motivo, motivo)"
    " VALUES (:1, :2, :3, :4)")
SQL_INVERTIDOS = (
    "UPDATE fichero_carga SET"
    " anillos_ext_invertidos = anillos_ext_invertidos + :1,"
    " anillos_int_invertidos = anillos_int_invertidos + :2"
    " WHERE id_fichero = :3")


class Rechazo(Exception):
    """Geometría que no se puede cargar, con su categoría de RECHAZO_CARGA."""

    def __init__(self, tipo, motivo):
        super().__init__(motivo)
        self.tipo = tipo
        self.motivo = motivo


class Bloqueo(Exception):
    """Otra sesión mantiene un bloqueo más tiempo del que se está dispuesto a esperar."""

    def __init__(self, momento, detalle):
        super().__init__(detalle)
        self.momento = momento
        self.detalle = detalle


def miles(n):
    """Número entero con punto como separador de millares."""
    return f"{n:,}".replace(",", ".")


# ---------------------------------------------------------------------------
# Bloqueos
# ---------------------------------------------------------------------------

def esperar_bloqueo(cur, sentencia, parametros, momento, detalle):
    """Ejecuta una sentencia de bloqueo con espera limitada.

    Si el recurso no se libera dentro de la espera, lanza Bloqueo; cualquier
    otro error de la base de datos se propaga tal cual.
    """
    try:
        cur.execute(sentencia, parametros)
    except oracledb.DatabaseError as e:
        if getattr(e.args[0], "code", None) in ERRORES_BLOQUEO:
            raise Bloqueo(momento, detalle) from None
        raise


def bloquear_tablas(cur, espera, momento):
    """Bloquea en modo exclusivo las tablas de la carga, con espera limitada.

    EXCLUSIVE permite consultar la tabla, pero impide cualquier otra actividad
    sobre ella; Oracle solo lo concede si ninguna otra sesión tiene cambios sin
    confirmar en la tabla. El bloqueo dura hasta el final de la transacción.
    Se bloquea una tabla por sentencia, siempre en el mismo orden.
    """
    for tabla in TABLAS_CARGA:
        esperar_bloqueo(
            cur, f"LOCK TABLE {tabla} IN EXCLUSIVE MODE WAIT {espera}", None, momento,
            f"la tabla {tabla.upper()} tiene cambios sin confirmar de otra sesión, u otro "
            f"proceso la está modificando, y no se ha liberado en {espera} s.")


def bloquear_registro(cur, id_fichero, espera, momento):
    """Bloquea la fila del fichero en FICHERO_CARGA, con espera limitada."""
    esperar_bloqueo(
        cur,
        "SELECT id_fichero FROM fichero_carga WHERE id_fichero = :1"
        f" FOR UPDATE WAIT {espera}", [id_fichero], momento,
        f"la fila de FICHERO_CARGA de este fichero (id_fichero {id_fichero}) tiene "
        f"cambios sin confirmar de otra sesión y no se ha liberado en {espera} s.")
    cur.fetchall()


def comprobar_bloqueos(con, espera):
    """Comprueba, sin modificar nada, que ninguna otra sesión tiene cambios sin
    confirmar en las tablas de la carga; si se agota la espera, lanza Bloqueo."""
    try:
        with con.cursor() as cur:
            bloquear_tablas(cur, espera, "al arrancar")
    finally:
        con.rollback()  # libera los bloqueos: solo era una comprobación


# ---------------------------------------------------------------------------
# Registro e inspección del fichero
# ---------------------------------------------------------------------------

def resumen_sha256(ruta):
    """Resumen SHA-256 del fichero, en hexadecimal y minúsculas."""
    resumen = hashlib.sha256()
    with open(ruta, "rb") as f:
        for bloque in iter(lambda: f.read(1 << 20), b""):
            resumen.update(bloque)
    return resumen.hexdigest()


def leer_registro(con, nombre_gpkg):
    """Devuelve la fila de FICHERO_CARGA del GeoPackage o detiene el programa."""
    with con.cursor() as cur:
        cur.execute(
            "SELECT id_fichero, campana, provincia, sha256_gpkg, srid,"
            " n_registros, estado FROM fichero_carga WHERE nombre_gpkg = :1",
            [nombre_gpkg])
        filas = cur.fetchall()
    if len(filas) != 1:
        aviso = ""
        if not filas:
            aviso = (" Si acaba de registrarlo en SQL Developer, confirme antes la "
                     "inserción (COMMIT): las filas sin confirmar no se ven desde otras "
                     "sesiones.")
        sys.exit(f"{nombre_gpkg} no está registrado en FICHERO_CARGA "
                 f"(filas encontradas: {len(filas)}).{aviso}")
    claves = ("id_fichero", "campana", "provincia", "sha256_gpkg", "srid",
              "n_registros", "estado")
    return dict(zip(claves, filas[0]))


def abrir_gpkg(ruta):
    """Abre el GeoPackage en modo de solo lectura."""
    # immutable=1 indica a SQLite que el fichero no cambiará, de modo que no lo
    # bloquea ni vigila sus cambios: el fichero es de solo lectura y su resumen
    # ya se ha comprobado.
    uri = Path(ruta).resolve().as_uri() + "?mode=ro&immutable=1"
    return sqlite3.connect(uri, uri=True)


def inspeccionar(gpkg, registro):
    """Comprueba la capa del GeoPackage contra lo registrado y lo esperado.

    Devuelve el srs_id interno de la capa, el tipo de geometría declarado y el
    censo de cabeceras (los 8 primeros bytes de cada geometría, agrupados).
    Detiene el programa, sin modificar la base de datos, si algo no coincide.
    """
    fila = gpkg.execute(
        "SELECT g.column_name, g.geometry_type_name, g.srs_id, g.z, g.m,"
        "       s.organization, s.organization_coordsys_id"
        "  FROM gpkg_geometry_columns g"
        "  JOIN gpkg_spatial_ref_sys s ON s.srs_id = g.srs_id"
        " WHERE lower(g.table_name) = ?", (CAPA,)).fetchone()
    if fila is None:
        sys.exit(f"El GeoPackage no tiene la capa {CAPA}.")
    columna, tipo, srs_id, z, m, organizacion, codigo = fila

    errores = []
    if columna.lower() != COLUMNA_GEOM:
        errores.append(f"columna geométrica {columna}, se esperaba {COLUMNA_GEOM}")
    if tipo.upper() not in ("POLYGON", "MULTIPOLYGON"):
        errores.append(f"tipo de geometría {tipo}")
    if z == 1 or m == 1:
        errores.append(f"coordenadas Z o M obligatorias (z={z}, m={m})")
    if str(organizacion).upper() != "EPSG" or codigo != registro["srid"]:
        errores.append(f"sistema de referencia {organizacion}:{codigo}, "
                       f"registrado EPSG:{registro['srid']}")
    columnas = {c[1].lower() for c in gpkg.execute(f'PRAGMA table_info("{CAPA}")')}
    esperadas = {COLUMNA_FID, COLUMNA_GEOM, *ATRIBUTOS}
    if columnas != esperadas:
        errores.append(f"esquema distinto (faltan {sorted(esperadas - columnas)}, "
                       f"sobran {sorted(columnas - esperadas)})")
    # Censo de cabeceras: «GP», versión, indicadores y srs_id. La suma de los
    # grupos es el número de registros.
    censo = gpkg.execute(
        f'SELECT substr({COLUMNA_GEOM}, 1, 8), COUNT(*) FROM "{CAPA}"'
        " GROUP BY 1 ORDER BY 2 DESC").fetchall()
    n = sum(cuenta for _, cuenta in censo)
    if n != registro["n_registros"]:
        errores.append(f"{n} registros, registrados {registro['n_registros']}")
    ajenos = sorted({s for prefijo, _ in censo
                     if (s := srs_de_cabecera(prefijo)) is not None
                     and s not in (srs_id, SRS_SIN_DEFINIR)})
    if ajenos:
        errores.append(f"cabeceras con srs_id {ajenos}, distinto del de la capa ({srs_id})")
    if errores:
        sys.exit("Inspección fallida, no se ha modificado la base de datos: "
                 + "; ".join(errores) + ".")
    return srs_id, tipo.upper(), censo


def borrar_carga_anterior(con, id_fichero, espera):
    """Borra los recintos y rechazos de una carga sin terminar del fichero y
    pone a cero los contadores de anillos invertidos.

    Cada transacción empieza bloqueando las tablas de la carga con espera
    limitada, de modo que ningún borrado queda esperando a otra sesión."""
    momento = "al borrar la carga anterior"
    with con.cursor() as cur:
        bloquear_tablas(cur, espera, momento)
        cur.execute("DELETE FROM rechazo_carga WHERE id_fichero = :1", [id_fichero])
        n_rechazos = cur.rowcount
        n_recintos = 0
        while True:
            # Por partes, para no acumular una provincia en una transacción.
            cur.execute("DELETE FROM recinto WHERE id_fichero = :1"
                        " AND ROWNUM <= :2", [id_fichero, LOTE_BORRADO])
            if cur.rowcount == 0:
                break
            n_recintos += cur.rowcount
            con.commit()
            bloquear_tablas(cur, espera, momento)  # el COMMIT los ha liberado
        cur.execute("UPDATE fichero_carga SET inicio = SYSTIMESTAMP,"
                    " anillos_ext_invertidos = 0, anillos_int_invertidos = 0"
                    " WHERE id_fichero = :1", [id_fichero])
    con.commit()
    return n_recintos, n_rechazos


# ---------------------------------------------------------------------------
# Decodificación: cabecera GeoPackage y WKB
# ---------------------------------------------------------------------------

def srs_de_cabecera(prefijo):
    """srs_id de los 8 primeros bytes de una geometría; None si no son una
    cabecera GeoPackage de versión 0."""
    if (not isinstance(prefijo, bytes) or len(prefijo) < 8
            or prefijo[:2] != b"GP" or prefijo[2] != 0):
        return None
    orden = "<" if prefijo[3] & 0x01 else ">"
    return struct.unpack_from(orden + "i", prefijo, 4)[0]


def describir_cabecera(prefijo):
    """Descripción legible de los 8 primeros bytes de una geometría."""
    if prefijo is None:
        return "geometría nula"
    if not isinstance(prefijo, bytes) or len(prefijo) < 8 or prefijo[:2] != b"GP":
        return f"{prefijo!r} (sin cabecera GP)"
    indicadores = prefijo[3]
    partes = [f"versión {prefijo[2]}",
              "little endian" if indicadores & 0x01 else "big endian",
              f"envolvente de {TAM_ENVOLVENTE.get((indicadores >> 1) & 0x07, '?')} bytes"]
    if indicadores & 0x10:
        partes.append("vacía")
    if indicadores & 0x20:
        partes.append("tipo extendido")
    orden = "<" if indicadores & 0x01 else ">"
    partes.append(f"srs_id {struct.unpack_from(orden + 'i', prefijo, 4)[0]}")
    return f"{prefijo.hex().upper()} ({', '.join(partes)})"


def separar_cabecera(blob, srs_admitidos):
    """Interpreta la cabecera GeoPackage y devuelve la posición del WKB.

    srs_admitidos: el srs_id de la capa y el del sistema geográfico sin definir.
    """
    if blob is None:
        raise Rechazo("GEOMETRIA_VACIA", "Geometría nula.")
    if len(blob) < 8 or blob[:2] != b"GP":
        raise Rechazo("CABECERA_NO_VALIDA", "La geometría no empieza por la cabecera GP.")
    version, indicadores = blob[2], blob[3]
    if version != 0:
        raise Rechazo("CABECERA_NO_VALIDA", f"Versión de cabecera {version} no admitida.")
    if indicadores & 0x20:                      # bit 5: tipo extendido
        raise Rechazo("CABECERA_NO_VALIDA", "Geometría GeoPackage de tipo extendido.")
    codigo = (indicadores >> 1) & 0x07          # bits 1 a 3: envolvente
    if codigo not in TAM_ENVOLVENTE:
        raise Rechazo("CABECERA_NO_VALIDA", f"Código de envolvente {codigo} no válido.")
    orden = "<" if indicadores & 0x01 else ">"  # bit 0: orden de los bytes
    (srs_id,) = struct.unpack_from(orden + "i", blob, 4)
    if srs_id not in srs_admitidos:
        raise Rechazo("CABECERA_NO_VALIDA",
                      f"srs_id {srs_id} distinto del de la capa ({srs_admitidos[0]}).")
    if indicadores & 0x10:                      # bit 4: geometría vacía
        raise Rechazo("GEOMETRIA_VACIA", "Geometría vacía según la cabecera.")
    inicio = 8 + TAM_ENVOLVENTE[codigo]
    if len(blob) <= inicio:
        raise Rechazo("CABECERA_NO_VALIDA", "La cabecera ocupa toda la geometría.")
    return inicio


def leer_tipo(blob, pos):
    """Lee el orden de los bytes y el tipo de una geometría WKB."""
    if blob[pos] not in (0, 1):
        raise Rechazo("WKB_NO_VALIDO", f"Orden de bytes {blob[pos]} no válido.")
    orden = "<" if blob[pos] == 1 else ">"
    (tipo,) = struct.unpack_from(orden + "I", blob, pos + 1)
    return orden, tipo, pos + 5


def leer_anillos(blob, pos, orden):
    """Lee los anillos de un polígono WKB, cada uno como tupla x1, y1, x2, y2..."""
    (n_anillos,) = struct.unpack_from(orden + "I", blob, pos)
    pos += 4
    anillos = []
    for _ in range(n_anillos):
        (n_puntos,) = struct.unpack_from(orden + "I", blob, pos)
        pos += 4
        if n_puntos == 0:
            raise Rechazo("WKB_NO_VALIDO", "Anillo sin puntos.")
        anillos.append(struct.unpack_from(f"{orden}{2 * n_puntos}d", blob, pos))
        pos += 16 * n_puntos
    return anillos, pos


def decodificar_wkb(blob, pos):
    """Decodifica un polígono o multipolígono WKB bidimensional.

    Devuelve el tipo WKB y la lista de polígonos; cada polígono es la lista de
    sus anillos, el primero exterior y los demás interiores.
    """
    try:
        orden, tipo, pos = leer_tipo(blob, pos)
        if 1000 <= tipo < 4000:
            raise Rechazo("DIMENSION_NO_ADMITIDA", f"Tipo WKB {tipo}: geometría con Z o M.")
        if tipo == WKB_POLIGONO:
            anillos, pos = leer_anillos(blob, pos, orden)
            poligonos = [anillos] if anillos else []
        elif tipo == WKB_MULTIPOLIGONO:
            (n_poligonos,) = struct.unpack_from(orden + "I", blob, pos)
            pos += 4
            poligonos = []
            for _ in range(n_poligonos):
                orden_p, tipo_p, pos = leer_tipo(blob, pos)
                if tipo_p != WKB_POLIGONO:
                    raise Rechazo("WKB_NO_VALIDO",
                                  f"Multipolígono con un elemento de tipo WKB {tipo_p}.")
                anillos, pos = leer_anillos(blob, pos, orden_p)
                if not anillos:
                    raise Rechazo("WKB_NO_VALIDO", "Multipolígono con un polígono vacío.")
                poligonos.append(anillos)
        else:
            raise Rechazo("TIPO_NO_ADMITIDO",
                          f"Tipo WKB {tipo}: solo se admiten polígonos y multipolígonos.")
    except (struct.error, IndexError):
        raise Rechazo("WKB_NO_VALIDO", "WKB truncado.") from None
    if pos != len(blob):
        raise Rechazo("WKB_NO_VALIDO", f"Sobran {len(blob) - pos} bytes tras el WKB.")
    if not poligonos:
        raise Rechazo("GEOMETRIA_VACIA", "Polígono o multipolígono sin anillos.")
    return tipo, poligonos


def doble_area(anillo):
    """Doble del área con signo de un anillo, por la fórmula del lazo.

    Es positiva si el anillo gira en sentido antihorario. Las coordenadas se
    trasladan al primer vértice para reducir el error de redondeo.
    """
    x0, y0 = anillo[0], anillo[1]
    xs = [x - x0 for x in anillo[0::2]]
    ys = [y - y0 for y in anillo[1::2]]
    return sum(xa * yb - xb * ya
               for xa, ya, xb, yb in zip(xs, ys, xs[1:] + xs[:1], ys[1:] + ys[:1]))


def invertir(anillo):
    """El mismo anillo recorrido en sentido contrario.

    Si el anillo está cerrado, conserva el primer vértice.
    """
    return tuple(c for i in range(len(anillo) - 2, -1, -2) for c in anillo[i:i + 2])


def orientar(poligonos, giros):
    """Convierte los anillos a la convención de Oracle: exterior antihorario e
    interiores horarios.

    Anota en giros el sentido original de cada anillo e invierte el orden de
    los vértices de los que no siguen la convención; los de área nula se dejan
    como están. Devuelve cuántos anillos exteriores e interiores ha invertido.
    """
    n_ext = n_int = 0
    for anillos in poligonos:
        for i, anillo in enumerate(anillos):
            area = doble_area(anillo)
            giro = "antihorario" if area > 0 else "horario" if area < 0 else "nulo"
            giros["exterior" if i == 0 else "interior", giro] += 1
            if i == 0 and area < 0:
                anillos[i] = invertir(anillo)
                n_ext += 1
            elif i > 0 and area > 0:
                anillos[i] = invertir(anillo)
                n_int += 1
    return n_ext, n_int


def componer(poligonos):
    """Devuelve SDO_ELEM_INFO y SDO_ORDINATES de los polígonos.

    Cada anillo es un elemento: 1003 si es exterior y 2003 si es interior, con
    interpretación 1 (lados rectos). El desplazamiento cuenta desde 1.
    """
    elem_info, ordenadas = [], []
    for anillos in poligonos:
        for i, anillo in enumerate(anillos):
            elem_info += (len(ordenadas) + 1, 1003 if i == 0 else 2003, 1)
            ordenadas += anillo
    return elem_info, ordenadas


def construir_sdo(tipos, srid, tipo_wkb, poligonos):
    """Construye el objeto SDO_GEOMETRY con python-oracledb."""
    tipo_geom, tipo_elem, tipo_ord = tipos
    elem_info, ordenadas = componer(poligonos)
    geom = tipo_geom.newobject()
    geom.SDO_GTYPE = SDO_GTYPE[tipo_wkb]
    geom.SDO_SRID = srid
    geom.SDO_ELEM_INFO = tipo_elem.newobject(elem_info)
    geom.SDO_ORDINATES = tipo_ord.newobject(ordenadas)
    return geom


# ---------------------------------------------------------------------------
# Carga
# ---------------------------------------------------------------------------

def cargar(con, gpkg, registro, srs_admitidos, limite, espera):
    """Lee, convierte e inserta los recintos; devuelve las estadísticas."""
    tipos = tuple(con.gettype(nombre) for nombre in (
        "MDSYS.SDO_GEOMETRY", "MDSYS.SDO_ELEM_INFO_ARRAY", "MDSYS.SDO_ORDINATE_ARRAY"))
    id_fichero, campana, srid = registro["id_fichero"], registro["campana"], registro["srid"]
    consulta = (f'SELECT {COLUMNA_FID}, {", ".join(ATRIBUTOS)}, {COLUMNA_GEOM}'
                f' FROM "{CAPA}" ORDER BY {COLUMNA_FID}')
    parametros = ()
    if limite:
        consulta += " LIMIT ?"
        parametros = (limite,)

    est = {"leidas": 0, "insertadas": 0, "motivos": Counter(), "textos": Counter(),
           "tipos": Counter(), "giros": Counter(), "ext_invertidos": 0, "int_invertidos": 0}
    origen = gpkg.execute(consulta, parametros)
    with con.cursor() as cur:
        while filas := origen.fetchmany(LOTE):
            datos, invertidos, rechazos = [], [], []
            for dn_oid, *atributos, blob in filas:
                try:
                    tipo_wkb, poligonos = decodificar_wkb(
                        blob, separar_cabecera(blob, srs_admitidos))
                except Rechazo as r:
                    rechazos.append((id_fichero, dn_oid, r.tipo, r.motivo))
                    continue
                est["tipos"][tipo_wkb] += 1
                n_invertidos = orientar(poligonos, est["giros"])
                try:
                    geom = construir_sdo(tipos, srid, tipo_wkb, poligonos)
                except oracledb.Error as e:
                    rechazos.append((id_fichero, dn_oid, "ERROR_INSERCION", str(e)[:4000]))
                    continue
                datos.append((campana, dn_oid, *atributos, geom, id_fichero))
                invertidos.append(n_invertidos)

            # La transacción del lote empieza bloqueando la fila del fichero,
            # que el lote actualiza (anillos invertidos), con espera limitada.
            bloquear_registro(cur, id_fichero, espera,
                              f"en el lote que empieza en la fila {miles(est['leidas'] + 1)}")
            if datos:
                cur.executemany(SQL_RECINTO, datos, batcherrors=True)
                errores = cur.getbatcherrors()
                for e in errores:
                    rechazos.append((id_fichero, datos[e.offset][1],
                                     "ERROR_INSERCION", e.message[:4000]))
                est["insertadas"] += len(datos) - len(errores)
                # Anillos invertidos de los recintos insertados, en la misma
                # transacción que el lote.
                fallidas = {e.offset for e in errores}
                n_ext = sum(ext for k, (ext, _) in enumerate(invertidos) if k not in fallidas)
                n_int = sum(inte for k, (_, inte) in enumerate(invertidos) if k not in fallidas)
                cur.execute(SQL_INVERTIDOS, [n_ext, n_int, id_fichero])
                est["ext_invertidos"] += n_ext
                est["int_invertidos"] += n_int
            if rechazos:
                cur.executemany(SQL_RECHAZO, rechazos)
                est["motivos"].update(r[2] for r in rechazos)
                est["textos"].update((r[2], r[3]) for r in rechazos)
            con.commit()

            est["leidas"] += len(filas)
            if not limite and est["leidas"] % (10 * LOTE) == 0:
                print(f"  {miles(est['leidas'])} de {miles(registro['n_registros'])} filas")
    return est


def cerrar_carga(con, registro, leidas, espera):
    """Marca la carga como COMPLETA si cuadran los recuentos."""
    id_fichero = registro["id_fichero"]
    with con.cursor() as cur:
        bloquear_registro(cur, id_fichero, espera, "al cerrar la carga")
        cur.execute("SELECT COUNT(*) FROM recinto WHERE id_fichero = :1", [id_fichero])
        (n_recintos,) = cur.fetchone()
        cur.execute("SELECT COUNT(*) FROM rechazo_carga WHERE id_fichero = :1", [id_fichero])
        (n_rechazos,) = cur.fetchone()
        cuadra = leidas == n_recintos + n_rechazos == registro["n_registros"]
        if cuadra:
            cur.execute("UPDATE fichero_carga SET estado = 'COMPLETA', fin = SYSTIMESTAMP"
                        " WHERE id_fichero = :1", [id_fichero])
    con.commit()
    return cuadra, n_recintos, n_rechazos


def informar(est, segundos):
    """Escribe el resumen de la carga."""
    motivos, tipos, giros = est["motivos"], est["tipos"], est["giros"]
    print(f"Leídas {miles(est['leidas'])}; insertadas {miles(est['insertadas'])}; "
          f"rechazadas {miles(sum(motivos.values()))}.")
    for motivo, n in sorted(motivos.items()):
        print(f"  {motivo}: {miles(n)}")
        # Los tres textos más frecuentes de cada categoría
        textos = [(t, c) for (m, t), c in est["textos"].most_common() if m == motivo]
        for texto, c in textos[:3]:
            print(f"    {texto} ({miles(c)})")
    print(f"Geometrías: {miles(tipos[WKB_POLIGONO])} polígonos y "
          f"{miles(tipos[WKB_MULTIPOLIGONO])} multipolígonos.")
    for clase, plural, normal, inverso in (("exterior", "exteriores", "antihorario", "horario"),
                                           ("interior", "interiores", "horario", "antihorario")):
        print(f"Anillos {plural} en el fichero: {miles(giros[clase, normal])} en sentido "
              f"{normal}, {miles(giros[clase, inverso])} en sentido {inverso} y "
              f"{miles(giros[clase, 'nulo'])} de área nula.")
    print(f"Invertidos a la convención de Oracle en los recintos insertados: "
          f"{miles(est['ext_invertidos'])} exteriores y {miles(est['int_invertidos'])} interiores.")
    print(f"Tiempo: {segundos:.1f} s.".replace(".", ",", 1))


def main():
    parser = argparse.ArgumentParser(
        description="Carga los recintos de un GeoPackage del FEGA en CARTO.RECINTO.")
    parser.add_argument("gpkg", help="ruta del GeoPackage registrado en FICHERO_CARGA")
    parser.add_argument("--limite", type=int,
                        help="carga de prueba: número de filas, por orden de dn_oid")
    parser.add_argument("--espera", type=int, default=ESPERA,
                        help="segundos que se espera, como máximo, a que otra sesión libere "
                             f"un bloqueo (por defecto, {ESPERA})")
    args = parser.parse_args()
    if args.limite is not None and args.limite <= 0:
        parser.error("--limite debe ser un número positivo")
    if not 1 <= args.espera <= 3600:
        parser.error("--espera debe estar entre 1 y 3600 segundos")
    clave = os.environ.get("CARTO_PWD")
    if not clave:
        sys.exit("Defina antes la variable de entorno CARTO_PWD.")

    ruta = Path(args.gpkg)
    inicio = time.perf_counter()
    try:
        ejecutar(clave, ruta, args, inicio)
    except Bloqueo as b:
        if b.momento == "al arrancar":
            estado = "No se ha modificado nada."
        else:
            estado = ("La carga queda sin terminar (EN_CURSO): la próxima ejecución borra lo "
                      "cargado de este fichero y la repite desde el principio.")
        sys.exit(f"Detenido por un bloqueo {b.momento}: {b.detalle}\n"
                 f"{INSTRUCCIONES_BLOQUEO}\n{estado}")


def ejecutar(clave, ruta, args, inicio):
    """Comprueba los bloqueos y el fichero, borra la carga anterior sin
    terminar, carga los recintos y cierra la carga."""
    with oracledb.connect(user="carto", password=clave, dsn=DSN) as con:
        comprobar_bloqueos(con, args.espera)
        print("Bloqueos: ninguna otra sesión tiene cambios sin confirmar en las tablas "
              f"de la carga ({', '.join(t.upper() for t in TABLAS_CARGA)}); espera "
              f"máxima por tabla, {args.espera} s.")
        registro = leer_registro(con, ruta.name)
        print(f"Fichero {ruta.name}: id_fichero {registro['id_fichero']}, "
              f"campaña {registro['campana']}, provincia {registro['provincia']}.")
        if registro["estado"] == "COMPLETA":
            sys.exit("La carga de este fichero ya está COMPLETA; no se hace nada.")
        if resumen_sha256(ruta) != registro["sha256_gpkg"]:
            sys.exit("El resumen SHA-256 no coincide con el registrado; no se hace nada.")

        with closing(abrir_gpkg(ruta)) as gpkg:
            srs_id_capa, tipo_capa, censo = inspeccionar(gpkg, registro)
            print(f"Resumen SHA-256 e inspección correctos: {tipo_capa}, "
                  f"EPSG:{registro['srid']}, {miles(registro['n_registros'])} registros.")
            print("Cabeceras GeoPackage (8 primeros bytes):")
            for prefijo, n in censo[:10]:
                print(f"  {describir_cabecera(prefijo)}: {miles(n)}")
            if len(censo) > 10:
                print(f"  ... y {len(censo) - 10} variantes más.")
            if srs_id_capa != SRS_SIN_DEFINIR:
                n_sin_definir = sum(n for prefijo, n in censo
                                    if srs_de_cabecera(prefijo) == SRS_SIN_DEFINIR)
                if n_sin_definir:
                    print(f"Aviso: {miles(n_sin_definir)} cabeceras con srs_id "
                          f"{SRS_SIN_DEFINIR} (sistema geográfico sin definir) en vez del de "
                          f"la capa ({srs_id_capa}); se interpretan en EPSG:{registro['srid']}.")
            srs_admitidos = (srs_id_capa, SRS_SIN_DEFINIR)
            n_recintos, n_rechazos = borrar_carga_anterior(con, registro["id_fichero"],
                                                           args.espera)
            if n_recintos or n_rechazos:
                print(f"Borrada la carga anterior sin terminar: {miles(n_recintos)} "
                      f"recintos y {miles(n_rechazos)} rechazos.")
            if args.limite:
                print(f"Carga de prueba: primeras {miles(args.limite)} filas por dn_oid.")
            est = cargar(con, gpkg, registro, srs_admitidos, args.limite, args.espera)

        informar(est, time.perf_counter() - inicio)
        if args.limite:
            print("Estado: EN_CURSO (carga parcial de prueba).")
            return
        cuadra, n_recintos, n_rechazos = cerrar_carga(con, registro, est["leidas"], args.espera)
        if cuadra:
            print("Estado: COMPLETA.")
        else:
            print(f"Estado: EN_CURSO. Los recuentos no cuadran: {miles(n_recintos)} "
                  f"recintos y {miles(n_rechazos)} rechazos para "
                  f"{miles(registro['n_registros'])} registros.")


if __name__ == "__main__":
    main()
