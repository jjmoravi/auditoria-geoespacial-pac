# Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
# Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
# Copyright (c) 2026 Juan José Mora Villalón
# SPDX-License-Identifier: MIT

"""Comprueba que la cartografía guardada en CARTO coincide con los GeoPackage
del FEGA de los que se cargó.

Sirve para descartar alteraciones silenciosas de los datos guardados, por
ejemplo por un fallo de la memoria del equipo (apartado 5.1 de la memoria).
No modifica la base de datos: solo hace consultas.

Para cada GeoPackage:
 1. Comprueba que es el fichero registrado en FICHERO_CARGA (resumen SHA-256)
    y repite la inspección del cargador: capa, sistema de referencia,
    esquema, número de registros y cabeceras.
 2. Recorre a la vez el GeoPackage y RECINTO, por orden de dn_oid, y compara
    cada recinto con lo que el cargador habría guardado a partir del fichero,
    con sus mismas funciones:
     - los atributos, uno a uno; en las columnas enteras, con el redondeo que
       aplica Oracle al guardar un valor con decimales;
     - la geometría tal como se cargó (tipo, sistema de referencia, elementos
       y todas las coordenadas, que deben ser idénticas): la de RECINTO o, si
       VALIDAR_RECINTOS la corrigió, la original que guarda INCIDENCIA_GEOM.
       De cada coordenada distinta se indica cuántos bits cambian en su valor
       en coma flotante: un solo bit es la huella típica de un fallo de
       memoria.
    Los recintos que faltan en RECINTO, salvo los rechazados en la carga
    (RECHAZO_CARGA), y los que sobran son diferencias.
 3. Recalcula en el gestor la corrección de las geometrías corregidas, con la
    misma regla que VALIDAR_RECINTOS, y la compara con la guardada. Las no
    corregidas deben conservar en RECINTO la geometría original.
 4. Recalcula en el gestor SUP_GEOM con la misma expresión que
    CALCULAR_SUPERFICIES (tercera versión) y cuenta las diferencias.
Con --csv compara además USO_SIGPAC con el CSV del anexo IV y con las
descripciones del primer GeoPackage, como hace cargar_usos.py.

Uso, desde PowerShell, en la carpeta raíz del repositorio:
    $env:CARTO_PWD = Read-Host "Contraseña de CARTO" -MaskInput
    python cartografia\\comprobar_carga.py RUTA_DEL_GPKG [RUTA_DEL_GPKG ...]
    python cartografia\\comprobar_carga.py RUTA_DEL_GPKG --limite 1000
    python cartografia\\comprobar_carga.py RUTA1 RUTA2 RUTA3 RUTA4 --csv cartografia\\usos_sigpac_anexo_iv.csv --diferencias diferencias.csv

--limite compara solo los N primeros recintos de cada fichero, por orden de
dn_oid, para probar el programa. --diferencias guarda todas las diferencias
en un fichero CSV; en pantalla se muestran como mucho 20 por comprobación.
Termina con código 0 si no hay ninguna diferencia, 1 si las hay y 2 si algún
fichero no se ha podido comprobar.
"""
import argparse
import csv
import os
import struct
import sys
import time
from collections import Counter
from contextlib import closing
from decimal import ROUND_HALF_UP, Decimal
from pathlib import Path

import oracledb

from cargar_recintos import (ATRIBUTOS, CAPA, COLUMNA_FID, COLUMNA_GEOM, DSN, SDO_GTYPE,
                             SRS_SIN_DEFINIR, Rechazo, abrir_gpkg, componer, decodificar_wkb,
                             inspeccionar, leer_registro, miles, orientar, resumen_sha256,
                             separar_cabecera)
from cargar_usos import leer_csv, preparar_filas
from cargar_usos import leer_gpkg as leer_descripciones

LOTE = 2000        # filas por lectura de la base de datos
EJEMPLOS = 20      # diferencias que se muestran por fichero y comprobación
TOLERANCIA = Decimal("0.005")  # la de CALCULAR_SUPERFICIES por defecto

SQL_RECHAZOS = "SELECT dn_oid FROM rechazo_carga WHERE id_fichero = :id_fichero"

SQL_RECINTOS = (
    "SELECT r.dn_oid, r.campana, " + ", ".join(f"r.{a}" for a in ATRIBUTOS) + ","
    "       r.geom, i.resultado, i.geom_original"
    "  FROM recinto r"
    "  LEFT JOIN incidencia_geom i ON i.campana = r.campana AND i.dn_oid = r.dn_oid"
    " WHERE r.campana = :campana"
    "   AND r.dn_oid BETWEEN :desde AND :hasta"
    "   AND r.id_fichero = :id_fichero"
    " ORDER BY r.dn_oid")

# Recintos del fichero fuera del intervalo de dn_oid del GeoPackage: sobran.
SQL_FUERA = """SELECT dn_oid, COUNT(*) OVER () AS fuera
  FROM recinto
 WHERE id_fichero = :id_fichero
   AND (dn_oid < :desde OR dn_oid > :hasta)
 ORDER BY dn_oid
 FETCH FIRST :ejemplos ROWS ONLY"""

# La función repite la corrección de VALIDAR_RECINTOS (03_carto_procesos.sql):
# RECTIFY_GEOMETRY y, si el resultado no es un polígono ni un multipolígono,
# sus polígonos reunidos con SDO_UTIL.APPEND (función POLIGONOS_DE).
SQL_CORREGIDAS = """WITH
    FUNCTION corregida (p_geom       IN MDSYS.SDO_GEOMETRY,
                        p_tolerancia IN NUMBER,
                        p_correccion IN VARCHAR2) RETURN MDSYS.SDO_GEOMETRY IS
        v_geom      MDSYS.SDO_GEOMETRY;
        v_resultado MDSYS.SDO_GEOMETRY;
        v_elemento  MDSYS.SDO_GEOMETRY;
    BEGIN
        v_geom := SDO_UTIL.RECTIFY_GEOMETRY(p_geom, p_tolerancia);
        IF p_correccion = 'RECTIFY' THEN
            RETURN v_geom;
        END IF;
        FOR k IN 1 .. SDO_UTIL.GETNUMELEM(v_geom) LOOP
            v_elemento := SDO_UTIL.EXTRACT(v_geom, k);
            IF v_elemento.sdo_gtype IN (2003, 2007) THEN
                IF v_resultado IS NULL THEN
                    v_resultado := v_elemento;
                ELSE
                    v_resultado := SDO_UTIL.APPEND(v_resultado, v_elemento);
                END IF;
            END IF;
        END LOOP;
        RETURN v_resultado;
    END;
SELECT r.dn_oid, i.correccion, r.geom,
       corregida(i.geom_original, i.tolerancia, i.correccion)
  FROM recinto r
  JOIN incidencia_geom i ON i.campana = r.campana AND i.dn_oid = r.dn_oid
 WHERE r.id_fichero = :id_fichero
   AND r.dn_oid <= :hasta
   AND i.resultado = 'CORREGIDA'
 ORDER BY r.dn_oid"""

# La misma expresión que CALCULAR_SUPERFICIES con p_srid_plano nulo: huso UTM
# del centro del rectángulo envolvente. Los recintos sin corregir no tienen
# superficie. DECODE trata dos nulos como iguales.
SQL_SUPERFICIES = """SELECT dn_oid, sup_geom, calculada, COUNT(*) OVER () AS distintas
  FROM (SELECT r.dn_oid, r.sup_geom,
               CASE WHEN i.resultado = 'NO_CORREGIDA' THEN NULL
                    ELSE SDO_GEOM.SDO_AREA(
                             SDO_CS.TRANSFORM(
                                 r.geom,
                                 25800 + TRUNC(((SDO_GEOM.SDO_MIN_MBR_ORDINATE(r.geom, 1)
                                                 + SDO_GEOM.SDO_MAX_MBR_ORDINATE(r.geom, 1)) / 2
                                                + 180) / 6) + 1),
                             :tolerancia)
               END AS calculada
          FROM recinto r
          LEFT JOIN incidencia_geom i ON i.campana = r.campana AND i.dn_oid = r.dn_oid
         WHERE r.id_fichero = :id_fichero
           AND r.dn_oid <= :hasta)
 WHERE DECODE(sup_geom, calculada, 0, 1) = 1
 ORDER BY dn_oid
 FETCH FIRST :ejemplos ROWS ONLY"""

SQL_USOS = "SELECT uso, descripcion, clase, grupo FROM uso_sigpac"


def plural(n, singular, plural_):
    """«1 coordenada distinta», «2 coordenadas distintas»."""
    return f"{miles(n)} {singular if n == 1 else plural_}"


class Diferencias:
    """Diferencias encontradas: las cuenta, muestra las primeras y, si se pide,
    las guarda todas en un CSV."""

    def __init__(self, ruta_csv):
        self.total = 0
        self.por_comprobacion = Counter()
        self.fichero_csv = None
        if ruta_csv:
            self.fichero_csv = open(ruta_csv, "w", encoding="utf-8", newline="")
            self.csv = csv.writer(self.fichero_csv)
            self.csv.writerow(["fichero", "dn_oid", "comprobacion", "detalle"])

    def anotar(self, fichero, dn_oid, comprobacion, detalle):
        self.total += 1
        self.por_comprobacion[fichero, comprobacion] += 1
        if self.por_comprobacion[fichero, comprobacion] <= EJEMPLOS:
            clave = f"uso {dn_oid}" if fichero == "USO_SIGPAC" else f"dn_oid {dn_oid}"
            print(f"  DIFERENCIA en {comprobacion}, {clave}: {detalle}")
        elif self.por_comprobacion[fichero, comprobacion] == EJEMPLOS + 1:
            print(f"  ... hay más diferencias en {comprobacion}; no se muestran.")
        if self.fichero_csv:
            self.csv.writerow([fichero, dn_oid, comprobacion, detalle])

    def cerrar(self):
        if self.fichero_csv:
            self.fichero_csv.close()


# ---------------------------------------------------------------------------
# Valores esperados y guardados
# ---------------------------------------------------------------------------

def valor_esperado(valor, entero):
    """Valor que guarda Oracle a partir del valor del GeoPackage.

    Devuelve el valor (Decimal, texto o None) y si Oracle lo ha redondeado.
    entero: la columna es NUMBER con escala 0, que redondea a la unidad, con
    los empates hacia fuera del cero.
    """
    if valor is None or valor == "":  # Oracle guarda la cadena vacía como NULL
        return None, False
    if isinstance(valor, str):
        return valor, False
    # str de un número en coma flotante es su representación más corta que
    # lo reproduce exactamente; python-oracledb lo convierte así a NUMBER.
    decimal = Decimal(repr(valor)) if isinstance(valor, float) else Decimal(valor)
    if entero:
        redondeado = decimal.quantize(Decimal(1), rounding=ROUND_HALF_UP)
        return redondeado, redondeado != decimal
    return decimal, False


def geometria_esperada(blob, srs_admitidos, srid):
    """Geometría que guardó el cargador para el blob del GeoPackage: tipo,
    SRID, SDO_ELEM_INFO y SDO_ORDINATES, con las mismas funciones."""
    tipo_wkb, poligonos = decodificar_wkb(blob, separar_cabecera(blob, srs_admitidos))
    orientar(poligonos, Counter())
    elem_info, ordenadas = componer(poligonos)
    return SDO_GTYPE[tipo_wkb], srid, list(elem_info), list(ordenadas)


def geometria_guardada(geom):
    """Los mismos cuatro datos de un objeto SDO_GEOMETRY leído del gestor."""
    if geom is None:
        return None
    elem = geom.SDO_ELEM_INFO.aslist() if geom.SDO_ELEM_INFO is not None else []
    ords = geom.SDO_ORDINATES.aslist() if geom.SDO_ORDINATES is not None else []
    gtype = int(geom.SDO_GTYPE) if geom.SDO_GTYPE is not None else None
    srid = int(geom.SDO_SRID) if geom.SDO_SRID is not None else None
    return gtype, srid, list(map(int, elem)), list(map(float, ords))


def bits_distintos(a, b):
    """Bits distintos entre dos números en coma flotante de 64 bits."""
    x = struct.unpack("<Q", struct.pack("<d", a))[0]
    y = struct.unpack("<Q", struct.pack("<d", b))[0]
    return bin(x ^ y).count("1")


def comparar_geometrias(esperada, guardada):
    """None si son idénticas; si no, la descripción de la diferencia."""
    if guardada is None:
        return "no hay geometría guardada"
    gtype_e, srid_e, elem_e, ords_e = esperada
    gtype_g, srid_g, elem_g, ords_g = guardada
    if gtype_e != gtype_g:
        return f"SDO_GTYPE {gtype_g}, se esperaba {gtype_e}"
    if srid_e != srid_g:
        return f"SDO_SRID {srid_g}, se esperaba {srid_e}"
    if elem_e != elem_g:
        return (f"SDO_ELEM_INFO distinto: {elem_g[:9]}..., se esperaba {elem_e[:9]}... "
                f"({len(elem_g)} y {len(elem_e)} valores)")
    if len(ords_e) != len(ords_g):
        return f"{len(ords_g) // 2} vértices, se esperaban {len(ords_e) // 2}"
    if ords_e != ords_g:
        distintas = [k for k, (a, b) in enumerate(zip(ords_e, ords_g)) if a != b]
        k = distintas[0]
        cuales = ", la" if len(distintas) == 1 else "; la primera, la"
        bits = bits_distintos(ords_e[k], ords_g[k])
        return (f"{plural(len(distintas), 'coordenada distinta', 'coordenadas distintas')}"
                f"{cuales} n.º {k + 1}: {ords_g[k]!r} en lugar de {ords_e[k]!r} "
                f"({plural(bits, 'bit distinto', 'bits distintos')})")
    return None


# ---------------------------------------------------------------------------
# Comprobaciones
# ---------------------------------------------------------------------------

def filas_de(cur):
    """Las filas de una consulta, leídas por lotes."""
    while filas := cur.fetchmany(LOTE):
        yield from filas


def comparar_recintos(con, gpkg, registro, srs_admitidos, desde, hasta, limite, dif, nombre):
    """Paso 2: atributos y geometría cargada de cada recinto. Devuelve las
    estadísticas."""
    est = Counter()
    redondeados = Counter()
    with con.cursor() as cur:
        cur.execute(SQL_RECHAZOS, id_fichero=registro["id_fichero"])
        rechazados = {int(f[0]) for f in cur.fetchall()}

    consulta = (f'SELECT {COLUMNA_FID}, {", ".join(ATRIBUTOS)}, {COLUMNA_GEOM}'
                f' FROM "{CAPA}" ORDER BY {COLUMNA_FID}')
    parametros = ()
    if limite:
        consulta += " LIMIT ?"
        parametros = (limite,)
    origen = gpkg.execute(consulta, parametros)

    with con.cursor() as cur:
        cur.arraysize = LOTE
        cur.prefetchrows = LOTE + 1
        cur.execute(SQL_RECINTOS, campana=registro["campana"], desde=desde, hasta=hasta,
                    id_fichero=registro["id_fichero"])
        # Columnas enteras (NUMBER con escala 0), en las que Oracle redondea.
        enteras = {d[0].lower(): d[1] == oracledb.DB_TYPE_NUMBER and d[5] == 0
                   for d in cur.description}
        n_atr = len(ATRIBUTOS)
        guardadas = filas_de(cur)
        fila = next(guardadas, None)

        for dn_oid, *atributos, blob in filas_de(origen):
            # Recintos de RECINTO que no están en el GeoPackage.
            while fila is not None and int(fila[0]) < dn_oid:
                dif.anotar(nombre, int(fila[0]), "existencia",
                           "está en RECINTO pero no en el GeoPackage")
                est["sobran"] += 1
                fila = next(guardadas, None)
            if fila is None or int(fila[0]) > dn_oid:
                if dn_oid in rechazados:
                    est["rechazados"] += 1
                else:
                    dif.anotar(nombre, dn_oid, "existencia",
                               "está en el GeoPackage pero no en RECINTO")
                    est["faltan"] += 1
                continue

            est["comparados"] += 1
            if fila[1] != registro["campana"]:
                dif.anotar(nombre, dn_oid, "atributo campana",
                           f"{fila[1]!r}, se esperaba {registro['campana']!r}")
            for columna, valor, guardado in zip(ATRIBUTOS, atributos, fila[2:2 + n_atr]):
                esperado, redondeado = valor_esperado(valor, enteras[columna])
                if redondeado:
                    redondeados[columna] += 1
                if esperado != guardado:
                    dif.anotar(nombre, dn_oid, f"atributo {columna}",
                               f"{guardado!r} en RECINTO, {esperado!r} según el GeoPackage")
                    est["atributos_distintos"] += 1

            geom, resultado, geom_original = fila[2 + n_atr:]
            try:
                esperada = geometria_esperada(blob, srs_admitidos, registro["srid"])
            except Rechazo as r:
                dif.anotar(nombre, dn_oid, "geometría cargada",
                           f"el GeoPackage no se puede convertir ({r.motivo}), "
                           "pero el recinto está en RECINTO")
                est["geometrias_distintas"] += 1
                fila = next(guardadas, None)
                continue
            if resultado is None:
                cargada, origen_geom = geom, "geometría cargada (RECINTO)"
            else:
                cargada, origen_geom = geom_original, "geometría cargada (INCIDENCIA_GEOM)"
                est[f"incidencias_{resultado}"] += 1
            diferencia = comparar_geometrias(esperada, geometria_guardada(cargada))
            if diferencia:
                dif.anotar(nombre, dn_oid, origen_geom, diferencia)
                est["geometrias_distintas"] += 1
            if resultado == "NO_CORREGIDA":
                diferencia = comparar_geometrias(esperada, geometria_guardada(geom))
                if diferencia:
                    dif.anotar(nombre, dn_oid, "geometría sin corregir (RECINTO)", diferencia)
                    est["geometrias_distintas"] += 1
            est["vertices"] += len(esperada[3]) // 2

            if est["comparados"] % 100_000 == 0:
                print(f"  {miles(est['comparados'])} recintos comparados")
            fila = next(guardadas, None)

        while fila is not None:
            dif.anotar(nombre, int(fila[0]), "existencia",
                       "está en RECINTO pero no en el GeoPackage")
            est["sobran"] += 1
            fila = next(guardadas, None)

        if not limite:
            cur.execute(SQL_FUERA, id_fichero=registro["id_fichero"], desde=desde, hasta=hasta,
                        ejemplos=EJEMPLOS)
            for dn_oid, fuera in cur.fetchall():
                dif.anotar(nombre, int(dn_oid), "existencia",
                           "está en RECINTO pero no en el GeoPackage")
                est["sobran"] += 1
                est["fuera"] = int(fuera)
            if est["fuera"] > EJEMPLOS:
                est["sobran"] += est["fuera"] - EJEMPLOS
                dif.total += est["fuera"] - EJEMPLOS  # las no leídas cuentan en el total
    return est, redondeados


def comparar_corregidas(con, registro, hasta, dif, nombre):
    """Paso 3: la geometría corregida guardada frente a la corrección
    recalculada a partir de la original. Devuelve el número por corrección."""
    cuentas = Counter()
    with con.cursor() as cur:
        cur.arraysize = LOTE
        cur.execute(SQL_CORREGIDAS, id_fichero=registro["id_fichero"], hasta=hasta)
        for dn_oid, correccion, guardada, recalculada in filas_de(cur):
            cuentas[correccion] += 1
            if recalculada is None:
                dif.anotar(nombre, int(dn_oid), "geometría corregida (RECINTO)",
                           f"la corrección {correccion} recalculada no da ningún polígono")
                continue
            diferencia = comparar_geometrias(geometria_guardada(recalculada),
                                             geometria_guardada(guardada))
            if diferencia:
                dif.anotar(nombre, int(dn_oid), "geometría corregida (RECINTO)",
                           f"{correccion}: {diferencia}")
    return cuentas


def comparar_superficies(con, registro, hasta, dif, nombre):
    """Paso 4: SUP_GEOM frente a la superficie recalculada. Devuelve el número
    de diferencias."""
    with con.cursor() as cur:
        cur.execute(SQL_SUPERFICIES, id_fichero=registro["id_fichero"], hasta=hasta,
                    tolerancia=TOLERANCIA, ejemplos=EJEMPLOS)
        filas = cur.fetchall()
    for dn_oid, guardada, calculada, _ in filas:
        dif.anotar(nombre, int(dn_oid), "superficie (SUP_GEOM)",
                   f"{'nula' if guardada is None else guardada} guardada, "
                   f"{'nula' if calculada is None else calculada} recalculada")
    total = int(filas[0][3]) if filas else 0
    if total > EJEMPLOS and dif.fichero_csv:
        print(f"  El CSV solo recoge las {EJEMPLOS} primeras diferencias de superficie; "
              f"hay {miles(total)}.")
    return total


def comparar_usos(con, ruta_gpkg, ruta_csv, dif):
    """USO_SIGPAC frente al CSV y a las descripciones del GeoPackage."""
    try:
        filas = preparar_filas(leer_descripciones(ruta_gpkg), leer_csv(ruta_csv))
    except SystemExit as e:  # los códigos del CSV y del GeoPackage no coinciden
        dif.anotar("USO_SIGPAC", "-", "fuentes", str(e.code))
        return 0
    esperadas = {f[0]: tuple(f) for f in filas}
    with con.cursor() as cur:
        cur.execute(SQL_USOS)
        guardadas = {f[0]: tuple(f) for f in cur.fetchall()}
    for uso in sorted(set(esperadas) | set(guardadas)):
        if uso not in guardadas:
            dif.anotar("USO_SIGPAC", uso, "USO_SIGPAC", "falta en la tabla")
        elif uso not in esperadas:
            dif.anotar("USO_SIGPAC", uso, "USO_SIGPAC", "sobra en la tabla")
        elif guardadas[uso] != esperadas[uso]:
            dif.anotar("USO_SIGPAC", uso, "USO_SIGPAC",
                       f"{guardadas[uso]} en la tabla, {esperadas[uso]} según las fuentes")
    return len(esperadas)


def comprobar_fichero(con, ruta, limite, dif):
    """Las cuatro comprobaciones de un GeoPackage. Devuelve False si no se ha
    podido comprobar."""
    nombre = ruta.name
    inicio = time.perf_counter()
    total_antes = dif.total
    print(f"\n== {nombre}")
    if not ruta.is_file():
        print(f"  No se puede comprobar: no existe el fichero {ruta}.")
        return False
    try:
        registro = leer_registro(con, nombre)
    except SystemExit as e:
        print(f"  No se puede comprobar: {e.code}")
        return False
    # Con fetch_decimals, los números llegan como Decimal; estos son enteros.
    for clave in ("id_fichero", "campana", "provincia", "srid", "n_registros"):
        registro[clave] = int(registro[clave])
    print(f"  id_fichero {registro['id_fichero']}, campaña {registro['campana']}, "
          f"provincia {registro['provincia']}, estado {registro['estado']}.")
    if registro["estado"] != "COMPLETA":
        dif.anotar(nombre, "-", "registro", f"carga en estado {registro['estado']}")
    if resumen_sha256(ruta) != registro["sha256_gpkg"]:
        print("  No se puede comprobar: el resumen SHA-256 del fichero no coincide con el "
              "registrado en FICHERO_CARGA; no es el fichero que se cargó.")
        return False
    with closing(abrir_gpkg(ruta)) as gpkg:
        try:
            srs_id, tipo, _ = inspeccionar(gpkg, registro)
        except SystemExit as e:
            print(f"  No se puede comprobar: {e.code}")
            return False
        print(f"  Resumen SHA-256 e inspección correctos: {tipo}, EPSG:{registro['srid']}, "
              f"{miles(registro['n_registros'])} registros.")
        desde, hasta = gpkg.execute(
            f'SELECT min({COLUMNA_FID}), max({COLUMNA_FID}) FROM "{CAPA}"').fetchone()
        if limite:
            (hasta,) = gpkg.execute(
                f'SELECT max({COLUMNA_FID}) FROM (SELECT {COLUMNA_FID} FROM "{CAPA}"'
                f' ORDER BY {COLUMNA_FID} LIMIT ?)', (limite,)).fetchone()
            print(f"  Solo los {miles(limite)} primeros recintos (dn_oid hasta {hasta}).")

        est, redondeados = comparar_recintos(con, gpkg, registro, (srs_id, SRS_SIN_DEFINIR),
                                             desde, hasta, limite, dif, nombre)
    print(f"  Recintos comparados: {miles(est['comparados'])} "
          f"({miles(est['vertices'])} vértices); faltan {miles(est['faltan'])}, "
          f"sobran {miles(est['sobran'])}, rechazados en la carga {miles(est['rechazados'])}.")
    print(f"  Con incidencia en INCIDENCIA_GEOM: {miles(est['incidencias_CORREGIDA'])} "
          f"corregidos y {miles(est['incidencias_NO_CORREGIDA'])} sin corregir.")
    print(f"  Atributos distintos: {miles(est['atributos_distintos'])}; "
          f"geometrías cargadas distintas: {miles(est['geometrias_distintas'])}.")
    for columna, n in sorted(redondeados.items()):
        print(f"  Aviso: {plural(n, 'valor', 'valores')} de {columna} con decimales en el "
              "GeoPackage; la columna de RECINTO es entera y Oracle redondea al guardar.")

    cuentas = comparar_corregidas(con, registro, hasta, dif, nombre)
    distintas = dif.por_comprobacion[nombre, "geometría corregida (RECINTO)"]
    print(f"  Geometrías corregidas recalculadas: {miles(sum(cuentas.values()))} "
          f"({', '.join(f'{c} {miles(n)}' for c, n in sorted(cuentas.items())) or 'ninguna'}); "
          f"distintas: {miles(distintas)}.")

    n_sup = comparar_superficies(con, registro, hasta, dif, nombre)
    print(f"  Superficies (SUP_GEOM) distintas de las recalculadas: {miles(n_sup)}.")
    if n_sup > EJEMPLOS:
        dif.total += n_sup - EJEMPLOS  # las no leídas cuentan en el total

    nuevas = dif.total - total_antes
    print(f"  Resultado: {'ninguna diferencia' if nuevas == 0 else plural(nuevas, 'diferencia', 'diferencias')}"
          f" ({time.perf_counter() - inicio:.0f} s).")
    return True


def main():
    parser = argparse.ArgumentParser(
        description="Comprueba que la cartografía guardada en CARTO coincide con los "
                    "GeoPackage del FEGA de los que se cargó.")
    parser.add_argument("gpkg", nargs="+", help="rutas de los GeoPackage cargados")
    parser.add_argument("--csv", help="CSV del anexo IV, para comprobar también USO_SIGPAC")
    parser.add_argument("--diferencias", help="fichero CSV donde guardar todas las diferencias")
    parser.add_argument("--limite", type=int,
                        help="prueba: solo los N primeros recintos de cada fichero")
    args = parser.parse_args()
    if args.limite is not None and args.limite <= 0:
        parser.error("--limite debe ser un número positivo")
    clave = os.environ.get("CARTO_PWD")
    if not clave:
        sys.exit("Defina antes la variable de entorno CARTO_PWD.")

    oracledb.defaults.fetch_decimals = True  # NUMBER como Decimal: valores exactos
    dif = Diferencias(args.diferencias)
    no_comprobados = 0
    inicio = time.perf_counter()
    try:
        with oracledb.connect(user="carto", password=clave, dsn=DSN) as con:
            for ruta in map(Path, args.gpkg):
                if not comprobar_fichero(con, ruta, args.limite, dif):
                    no_comprobados += 1
            if args.csv:
                print("\n== USO_SIGPAC")
                antes = dif.total
                n = comparar_usos(con, Path(args.gpkg[0]), Path(args.csv), dif)
                print(f"  {n} usos comparados; diferencias: {dif.total - antes}.")
    finally:
        dif.cerrar()

    print(f"\nTotal: {'ninguna diferencia' if dif.total == 0 else plural(dif.total, 'diferencia', 'diferencias')}"
          f"{' en lo comprobado' if no_comprobados else ''}"
          f"; ficheros no comprobados: {no_comprobados}"
          f" ({time.perf_counter() - inicio:.0f} s).")
    if no_comprobados:
        sys.exit(2)
    if dif.total:
        sys.exit(1)


if __name__ == "__main__":
    main()
