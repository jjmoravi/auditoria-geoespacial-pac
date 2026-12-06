# Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
# Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
# Copyright (c) 2026 Juan José Mora Villalón
# SPDX-License-Identifier: MIT

"""Genera las declaraciones y los pagos sintéticos de una campaña y su verdad
de referencia (apartado 4.5 y Tabla 11 del capítulo 4).

Lee los recintos de CARTO.RECINTO_AUDITABLE, con la clase y el grupo de su
uso, conectado como DECL (Tabla 9), y escribe en una carpeta nueva:
  importes_unitarios.csv, solicitantes.csv, solicitudes.csv, lineas.csv y
  pagos.csv, para DECL; etiquetas.csv, para VERDAD; parametros.json y
  resumen.json; manifiesto.sha256, con el resumen SHA-256 de cada uno de los
  ficheros anteriores; y version.txt, que no entra en el manifiesto.
El resumen de la generación es el SHA-256 de manifiesto.sha256. Dos
ejecuciones con la misma semilla, los mismos parámetros y la misma cartografía
deben dar el mismo resumen (criterio (a) del OE3). No modifica la base de
datos: la carga la hace cargar_generacion.py.

Población (apartado 4.5.1):
 - Declarables: recintos de uso agrícola con superficie de referencia de al
   menos 1 m², para que la línea, redondeada por defecto al metro cuadrado,
   no sea nula.
 - La cobertura fija los recintos con línea normal, elegidos al azar entre los
   declarables. Se agrupan por municipio, en el orden de su referencia, en
   solicitantes de tamaño geométrico (media de 8 recintos). Cada recinto da
   una línea con el grupo de su uso y la superficie de referencia completa
   (probabilidad 0,8) o una fracción uniforme entre 0,5 y 1, redondeada por
   defecto al metro cuadrado.
 - Una solicitud por solicitante y un pago por línea, salvo las T1: superficie
   por importe unitario de la región del recinto (región 0 si no tiene).
   Importes unitarios ficticios, uniformes entre 100 y 400 euros por hectárea.
Anomalías y controles (apartado 4.5.2):
 - Número de anomalías: frecuencia × líneas normales, redondeado, repartido a
   partes iguales entre T1 a T4 (el resto, a los primeros tipos). Una cuarta
   parte de las T2 se siembra en recintos de pastos con CSP menor que 100, con
   la superficie declarada entre la de referencia y la geométrica.
 - Un control por cada T2 o T3 (proporción 1): C1 por cada T2 normal, C3 por
   cada T2 de pastos y C2 por cada T3.
 - Los casos usan recintos declarables que no tienen línea normal, salvo T4,
   que usa recintos de uso no agrícola, y nunca repiten recinto. Cada línea de
   un caso se asigna a un solicitante del mismo municipio; las T3 y C2, a dos o
   tres solicitantes distintos.
 - T1: referencia de un recinto declarable con un número de recinto mayor que
   el máximo de su parcela en CARTO.RECINTO, que por tanto no existe.
 - Excesos (exceso = superficie declarada / superficie de referencia − 1):
   controles C1 y C2 entre 0,5τ y 0,9τ; anomalías T2 y T3 entre 1,1τ y 1,5τ
   (próxima) o entre 5τ y 10τ (alejada). Se recalcula tras redondear y, si el
   caso queda fuera de su banda, se descarta y se toma otro recinto.
 - Etiquetas: T1, T2, T4, C1 y C3 por línea; T3 y C2 por recinto; la magnitud
   es el exceso tras redondear (nula en T1 y T4).

Reproducibilidad (apartado 4.5.3):
 - Un único generador de NumPy con el generador de bits PCG64 explícito.
 - Recintos leídos en el orden de dn_oid; identificadores asignados en orden.
 - Solo se usan enteros aleatorios y números uniformes de doble precisión, y
   sobre ellos sumas, productos, divisiones y redondeos de Python, que IEEE 754
   obliga a redondear correctamente; ninguna función trascendente, cuyo
   resultado depende de la biblioteca matemática de cada plataforma (la
   distribución geométrica se obtiene con ensayos de Bernoulli). La política
   de compatibilidad de NumPy solo garantiza la misma secuencia con la misma
   compilación, en el mismo entorno y en la misma máquina: por eso las
   ejecuciones del experimento se hacen en el contenedor, y la coincidencia
   con el entorno virtual se comprueba con los resúmenes (LEEME.md).
 - Python 3.12, la versión del entorno virtual y del contenedor: desde la
   3.12, sum() suma los números de coma flotante con suma compensada
   (gh-100425), y otra versión podría dar otros resultados. El programa avisa
   si se ejecuta con otra, y anota en version.txt las versiones de Python y
   de NumPy y la plataforma.
 - Ficheros de texto UTF-8 con fin de línea LF, filas ordenadas por clave e
   importes y superficies escritos como decimales exactos, de modo que Windows
   y Linux producen los mismos bytes.

Uso, desde PowerShell:
    $env:DECL_PWD = Read-Host "Contraseña de DECL" -MaskInput
    python generar_declaraciones.py --semilla 1 --frecuencia 0.05 --magnitud proxima --salida generaciones/g0001
    python generar_declaraciones.py ... --provincias 11 14 21 41   # Andalucía occidental
Sin base de datos (pruebas), con los recintos en ficheros CSV:
    python generar_declaraciones.py ... --entrada CARPETA   # recintos.csv y parcelas.csv
En el contenedor de las ejecuciones del experimento, véase LEEME.md. La
cadena de conexión se toma de la variable ORA_DSN (por defecto,
localhost:1522/FREEPDB1).

Primera versión (19/11/2026).
"""
import argparse
import csv
import hashlib
import io
import json
import math
import os
import platform
import sys
import time
from decimal import ROUND_HALF_UP, Decimal
from pathlib import Path

import numpy as np

VERSION = "1.0"
# En el contenedor, la base está en el anfitrión: ORA_DSN=host.docker.internal:1522/FREEPDB1.
DSN = os.environ.get("ORA_DSN", "localhost:1522/FREEPDB1")

POR_DEFECTO = {
    "campana": 2025,
    "provincias": [14],
    "cobertura": 0.6,
    "recintos_por_solicitante": 8,
    "declaracion_completa": 0.8,
    "fraccion_minima": 0.5,
    "tolerancia": 0.02,
    "bandas": {"control": [0.5, 0.9], "proxima": [1.1, 1.5], "alejada": [5.0, 10.0]},
    "proporcion_controles": 1,
    "concurrentes": [2, 3],
    "fraccion_t2_pastos": 0.25,
    "importe_ha": ["100.00", "400.00"],
    "salto_t1": 5,
}

GRUPOS = ("TC", "CP", "PT")
ORDEN_CLASES = ("T1", "T2", "T3", "T4", "C1", "C2", "C3")

# Columnas de los recintos, en el orden de la consulta y de recintos.csv.
COLUMNAS = ("dn_oid", "provincia", "municipio", "agregado", "zona", "poligono",
            "parcela", "recinto", "uso_sigpac", "clase", "grupo", "region", "csp",
            "sup_geom", "sup_referencia")
(DN_OID, PROVINCIA, MUNICIPIO, AGREGADO, ZONA, POLIGONO, PARCELA, RECINTO,
 USO, CLASE, GRUPO, REGION, CSP, SUP_GEOM, SUP_REF) = range(len(COLUMNAS))

SQL_RECINTOS = """
SELECT r.dn_oid, r.provincia, r.municipio, r.agregado, r.zona, r.poligono,
       r.parcela, r.recinto, r.uso_sigpac, u.clase, u.grupo, r.region, r.csp,
       r.sup_geom, r.sup_referencia
  FROM carto.recinto_auditable r
  JOIN carto.uso_sigpac u
    ON u.uso = r.uso_sigpac
 WHERE r.campana = :campana
   AND r.provincia IN ({})
 ORDER BY r.dn_oid"""

# Número de recinto máximo de cada parcela en toda la cartografía, incluidos
# los recintos no auditables, para construir referencias inexistentes (T1).
SQL_PARCELAS = """
SELECT provincia, municipio, agregado, zona, poligono, parcela, MAX(recinto)
  FROM carto.recinto
 WHERE campana = :campana
   AND provincia IN ({})
 GROUP BY provincia, municipio, agregado, zona, poligono, parcela"""


class Agotado(Exception):
    """No quedan recintos que cumplan las condiciones de un tipo de caso."""


def miles(n):
    """Número entero con punto como separador de millares."""
    return f"{n:,}".replace(",", ".")


def segundos(x):
    """Segundos con un decimal y coma decimal."""
    return f"{x:.1f}".replace(".", ",")


# ---------------------------------------------------------------------------
# Lectura de los recintos
# ---------------------------------------------------------------------------

def leer_bd(clave, campana, provincias):
    """Recintos auditables y máximo número de recinto por parcela, desde la
    base de datos, conectado como DECL."""
    import oracledb
    marcas = ", ".join(f":p{i}" for i in range(len(provincias)))
    binds = {"campana": campana, **{f"p{i}": p for i, p in enumerate(provincias)}}
    with oracledb.connect(user="decl", password=clave, dsn=DSN) as con:
        with con.cursor() as cur:
            cur.arraysize = 10000
            cur.execute(SQL_RECINTOS.format(marcas), binds)
            recintos = [tuple(fila) for fila in cur]
            cur.execute(SQL_PARCELAS.format(marcas), binds)
            parcelas = {tuple(fila[:6]): fila[6] for fila in cur}
    return recintos, parcelas


def _entero(texto):
    return int(texto) if texto != "" else None


def _real(texto):
    return float(texto) if texto != "" else None


def leer_csv(carpeta, campana, provincias):
    """Recintos y parcelas desde recintos.csv y parcelas.csv (pruebas sin base
    de datos). Mismas columnas que las consultas, con cabecera."""
    convertir = (_entero, _entero, _entero, _entero, _entero, _entero, _entero,
                 _entero, str, str, lambda t: t or None, _entero, _real, _real, _real)
    recintos = []
    with open(Path(carpeta) / "recintos.csv", encoding="utf-8", newline="") as f:
        lector = csv.reader(f)
        if tuple(next(lector)) != COLUMNAS:
            sys.exit("recintos.csv no tiene las columnas esperadas.")
        for fila in lector:
            r = tuple(c(v) for c, v in zip(convertir, fila))
            if r[PROVINCIA] in provincias:
                recintos.append(r)
    recintos.sort(key=lambda r: r[DN_OID])
    parcelas = {}
    with open(Path(carpeta) / "parcelas.csv", encoding="utf-8", newline="") as f:
        lector = csv.reader(f)
        next(lector)
        for fila in lector:
            v = tuple(int(x) for x in fila)
            if v[0] in provincias:
                parcelas[v[:6]] = v[6]
    return recintos, parcelas


# ---------------------------------------------------------------------------
# Generación
# ---------------------------------------------------------------------------

class Generador:
    """Construye la población sintética, los casos y las etiquetas.

    Todas las llamadas al generador aleatorio siguen un orden fijo, que solo
    depende de los parámetros y de los recintos leídos.
    """

    def __init__(self, recintos, parcelas, p):
        self.r = recintos
        self.parcelas = parcelas
        self.p = p
        self.rng = np.random.Generator(np.random.PCG64(p["semilla"]))
        self.tau = p["tolerancia"]
        self.lineas = []      # [id_solicitud, provincia, ..., recinto, grupo, m2, dn_oid, seq]
        self.etiquetas = []   # (clase, seq de la línea o None, dn_oid o None, magnitud o None)
        self.usado = bytearray(len(recintos))
        self.descartes = {}
        self.t2_pastos = 0

    # -- utilidades ----------------------------------------------------------

    def uniforme(self):
        return float(self.rng.random())

    def entero(self, bajo, alto):
        """Entero uniforme en [bajo, alto)."""
        return int(self.rng.integers(bajo, alto))

    def banda(self, nombre):
        bajo, alto = self.p["bandas"][nombre]
        return bajo * self.tau, alto * self.tau

    def superficie_normal(self, s_ref):
        """Superficie de una línea que no excede la de referencia, en m²."""
        if self.uniforme() < self.p["declaracion_completa"]:
            m2 = math.floor(s_ref)
        else:
            f_min = self.p["fraccion_minima"]
            m2 = math.floor((f_min + (1.0 - f_min) * self.uniforme()) * s_ref)
            if m2 < 1:
                m2 = math.floor(s_ref)
        return m2

    def nueva_linea(self, id_solicitud, ref, grupo, m2, dn_oid):
        seq = len(self.lineas)
        self.lineas.append([id_solicitud, *ref, grupo, m2, dn_oid, seq])
        return seq

    def referencia(self, i):
        x = self.r[i]
        return (x[PROVINCIA], x[MUNICIPIO], x[AGREGADO], x[ZONA], x[POLIGONO],
                x[PARCELA], x[RECINTO])

    def descartar(self, tipo, motivo):
        d = self.descartes.setdefault(tipo, {"redondeo": 0, "solicitantes": 0})
        d[motivo] += 1

    # -- población -----------------------------------------------------------

    def importes(self):
        """Importe unitario ficticio por región, con la región 0 por defecto."""
        bajo = int(Decimal(self.p["importe_ha"][0]) * 100)
        alto = int(Decimal(self.p["importe_ha"][1]) * 100)
        regiones = sorted({x[REGION] for x in self.r if x[REGION] is not None})
        self.importe = {}
        for region in [0] + regiones:
            self.importe[region] = Decimal(self.entero(bajo, alto + 1)) / 100

    def poblacion(self):
        p = self.p
        n = len(self.r)
        self.declarables = [i for i in range(n)
                            if self.r[i][CLASE] == "AGRICOLA" and self.r[i][SUP_REF] >= 1]
        self.no_agricolas = [i for i in range(n)
                             if self.r[i][CLASE] == "NO_AGRICOLA" and self.r[i][SUP_REF] >= 1]
        self.pastos = bytearray(n)
        for i in self.declarables:
            x = self.r[i]
            if x[GRUPO] == "PT" and x[CSP] is not None and x[CSP] < 100:
                self.pastos[i] = 1

        orden = self.rng.permutation(len(self.declarables))
        k = math.floor(p["cobertura"] * len(self.declarables) + 0.5)
        cubiertos = sorted((self.declarables[int(j)] for j in orden[:k]),
                           key=lambda i: (*self.referencia(i), self.r[i][DN_OID]))
        # Los declarables sin línea normal, en orden aleatorio, para los casos.
        self.libres = [self.declarables[int(j)] for j in orden[k:]]
        self.n_normales = k

        # Solicitantes: recintos cubiertos de cada municipio, en el orden de su
        # referencia, en grupos de tamaño geométrico (ensayos de Bernoulli con
        # probabilidad 1 / media).
        media = p["recintos_por_solicitante"]
        self.solicitantes = []        # (provincia, municipio)
        self.por_municipio = {}       # (provincia, municipio) -> [id_solicitud]
        pos = 0
        while pos < len(cubiertos):
            mun = self.referencia(cubiertos[pos])[:2]
            fin = pos
            while fin < len(cubiertos) and self.referencia(cubiertos[fin])[:2] == mun:
                fin += 1
            while pos < fin:
                tam = 1
                while self.entero(0, media) != 0:
                    tam += 1
                id_sol = len(self.solicitantes) + 1
                self.solicitantes.append(mun)
                self.por_municipio.setdefault(mun, []).append(id_sol)
                for i in cubiertos[pos:min(pos + tam, fin)]:
                    self.usado[i] = 1
                    x = self.r[i]
                    m2 = self.superficie_normal(x[SUP_REF])
                    self.nueva_linea(id_sol, self.referencia(i), x[GRUPO], m2, x[DN_OID])
                pos = min(pos + tam, fin)

    # -- casos -----------------------------------------------------------------

    def configurar(self):
        p = self.p
        a = math.floor(p["frecuencia"] * self.n_normales + 0.5)
        base, resto = divmod(a, 4)
        t = [base + (1 if j < resto else 0) for j in range(4)]
        t2p = math.floor(p["fraccion_t2_pastos"] * t[1] + 0.5)
        prop = p["proporcion_controles"]
        self.configurado = {
            "T1": t[0], "T2": t[1], "T3": t[2], "T4": t[3],
            "T2_pastos": t2p,
            "C1": math.floor(prop * (t[1] - t2p) + 0.5),
            "C2": math.floor(prop * t[2] + 0.5),
            "C3": math.floor(prop * t2p + 0.5),
        }

    def siguiente(self, lista, cursor, elegible):
        """Siguiente recinto no usado de la lista que cumple la condición."""
        while cursor[0] < len(lista):
            i = lista[cursor[0]]
            cursor[0] += 1
            if not self.usado[i] and elegible(i):
                return i
        return None

    def solicitantes_de(self, i, k, tipo):
        """k solicitantes distintos del municipio del recinto, o None."""
        lista = self.por_municipio.get(self.referencia(i)[:2], [])
        if len(lista) < k:
            self.descartar(tipo, "solicitantes")
            return None
        if k == 1:
            return [lista[self.entero(0, len(lista))]]
        elegidos = self.rng.choice(len(lista), size=k, replace=False)
        return [lista[int(j)] for j in elegidos]

    def sembrar(self, tipo, n, lista, elegible, construir):
        """Siembra n casos de un tipo, tomando recintos de la lista."""
        cursor = [0]
        hechos = 0
        while hechos < n:
            i = self.siguiente(lista, cursor, elegible)
            if i is None:
                raise Agotado(f"no quedan recintos para {tipo}: {hechos} de {n} casos.")
            self.usado[i] = 1
            if construir(i):
                hechos += 1
        return hechos

    def caso_individual(self, tipo, clase, banda, tope_geom):
        """T2 o C1 (o T2 de pastos, con tope_geom): una línea con exceso en la banda."""
        bajo, alto = self.banda(banda)

        def construir(i):
            x = self.r[i]
            e = bajo + (alto - bajo) * self.uniforme()
            m2 = math.floor(x[SUP_REF] * (1.0 + e))
            exceso = m2 / x[SUP_REF] - 1.0
            if not (bajo <= exceso <= alto) or (tope_geom and m2 > math.floor(x[SUP_GEOM])):
                self.descartar(tipo, "redondeo")
                return False
            sol = self.solicitantes_de(i, 1, tipo)
            if sol is None:
                return False
            seq = self.nueva_linea(sol[0], self.referencia(i), x[GRUPO], m2, x[DN_OID])
            self.etiquetas.append((clase, seq, x[DN_OID], exceso))
            if tope_geom:
                self.t2_pastos += 1
            return True
        return construir

    def caso_pastos_exacto(self, i):
        """C3: línea en un recinto de pastos por su superficie de referencia."""
        x = self.r[i]
        m2 = math.floor(x[SUP_REF])
        sol = self.solicitantes_de(i, 1, "C3")
        if sol is None:
            return False
        seq = self.nueva_linea(sol[0], self.referencia(i), x[GRUPO], m2, x[DN_OID])
        self.etiquetas.append(("C3", seq, x[DN_OID], m2 / x[SUP_REF] - 1.0))
        return True

    def caso_concurrente(self, tipo, banda):
        """T3 o C2: dos o tres líneas de solicitantes distintos, cada una sin
        exceder la referencia, cuya suma tiene un exceso en la banda."""
        bajo, alto = self.banda(banda)
        kmin, kmax = self.p["concurrentes"]

        def construir(i):
            x = self.r[i]
            k = self.entero(kmin, kmax + 1)
            e = bajo + (alto - bajo) * self.uniforme()
            pesos = [0.25 + 0.5 * self.uniforme() for _ in range(k)]
            total = x[SUP_REF] * (1.0 + e)
            suma_pesos = sum(pesos)
            partes = [math.floor(total * w / suma_pesos) for w in pesos]
            exceso = sum(partes) / x[SUP_REF] - 1.0
            if (not (bajo <= exceso <= alto) or min(partes) < 1
                    or max(partes) > math.floor(x[SUP_REF])):
                self.descartar(tipo, "redondeo")
                return False
            sols = self.solicitantes_de(i, k, tipo)
            if sols is None:
                return False
            for sol, m2 in zip(sols, partes):
                self.nueva_linea(sol, self.referencia(i), x[GRUPO], m2, x[DN_OID])
            self.etiquetas.append((tipo, None, x[DN_OID], exceso))
            return True
        return construir

    def caso_t1(self, i):
        """T1: referencia del recinto con un número de recinto inexistente."""
        x = self.r[i]
        ref = self.referencia(i)
        maximo = self.parcelas[ref[:6]]
        numero = maximo + 1 + self.entero(0, self.p["salto_t1"])
        m2 = self.superficie_normal(x[SUP_REF])
        sol = self.solicitantes_de(i, 1, "T1")
        if sol is None:
            return False
        seq = self.nueva_linea(sol[0], (*ref[:6], numero), x[GRUPO], m2, None)
        self.etiquetas.append(("T1", seq, None, None))
        return True

    def caso_t4(self, i):
        """T4: línea en un recinto no agrícola, con grupo al azar y sin exceso."""
        x = self.r[i]
        grupo = GRUPOS[self.entero(0, len(GRUPOS))]
        m2 = self.superficie_normal(x[SUP_REF])
        sol = self.solicitantes_de(i, 1, "T4")
        if sol is None:
            return False
        seq = self.nueva_linea(sol[0], self.referencia(i), grupo, m2, x[DN_OID])
        self.etiquetas.append(("T4", seq, x[DN_OID], None))
        return True

    def casos(self):
        c = self.configurado
        pastos = lambda i: self.pastos[i] == 1
        general = lambda i: self.pastos[i] == 0
        magnitud = self.p["magnitud"]
        # Orden fijo: primero los que necesitan recintos de pastos, más escasos.
        self.sembrar("T2_pastos", c["T2_pastos"], self.libres, pastos,
                     self.caso_individual("T2_pastos", "T2", magnitud, True))
        self.sembrar("C3", c["C3"], self.libres, pastos, self.caso_pastos_exacto)
        self.sembrar("T2", c["T2"] - c["T2_pastos"], self.libres, general,
                     self.caso_individual("T2", "T2", magnitud, False))
        self.sembrar("C1", c["C1"], self.libres, general,
                     self.caso_individual("C1", "C1", "control", False))
        self.sembrar("T3", c["T3"], self.libres, general, self.caso_concurrente("T3", magnitud))
        self.sembrar("C2", c["C2"], self.libres, general, self.caso_concurrente("C2", "control"))
        self.sembrar("T1", c["T1"], self.libres, general, self.caso_t1)
        orden = self.rng.permutation(len(self.no_agricolas))
        lista_t4 = [self.no_agricolas[int(j)] for j in orden]
        self.sembrar("T4", c["T4"], lista_t4, lambda i: True, self.caso_t4)

    # -- salida ----------------------------------------------------------------

    def ensamblar(self):
        """Identificadores de línea y de pago, pagos y etiquetas ordenadas."""
        region = {x[DN_OID]: x[REGION] for x in self.r}
        self.lineas.sort(key=lambda l: (l[0], *l[1:8], l[11]))
        id_de_seq = {}
        for id_linea, l in enumerate(self.lineas, start=1):
            id_de_seq[l[11]] = id_linea
        self.pagos = []
        centimo = Decimal("0.01")
        for id_linea, l in enumerate(self.lineas, start=1):
            dn_oid = l[10]
            if dn_oid is None:  # T1: cita un recinto inexistente, no se paga
                continue
            reg = region[dn_oid] if region[dn_oid] is not None else 0
            importe = (Decimal(l[9]) * self.importe[reg] / 10000).quantize(
                centimo, rounding=ROUND_HALF_UP)
            self.pagos.append((len(self.pagos) + 1, id_linea, importe))
        etiq = []
        for clase, seq, dn_oid, magnitud in self.etiquetas:
            id_linea = id_de_seq[seq] if seq is not None else None
            etiq.append((ORDEN_CLASES.index(clase), id_linea or 0, dn_oid or 0,
                         clase, id_linea, dn_oid, magnitud))
        etiq.sort()
        self.etiquetas_finales = [e[3:] for e in etiq]

    def resumen(self):
        generado = {c: 0 for c in ORDEN_CLASES}
        for clase, *_ in self.etiquetas:
            generado[clase] += 1
        generado["T2_pastos"] = self.t2_pastos
        return {
            "recintos_leidos": len(self.r),
            "declarables": len(self.declarables),
            "no_agricolas": len(self.no_agricolas),
            "pastos_csp_menor_100": int(sum(self.pastos)),
            "lineas_normales": self.n_normales,
            "solicitantes": len(self.solicitantes),
            "configurado": self.configurado,
            "generado": generado,
            "descartados": {k: self.descartes[k] for k in sorted(self.descartes)},
            "lineas": len(self.lineas),
            "pagos": len(self.pagos),
            "importes_unitarios": len(self.importe),
        }


# ---------------------------------------------------------------------------
# Ficheros
# ---------------------------------------------------------------------------

def ha(m2):
    """Metros cuadrados enteros como hectáreas con cuatro decimales exactos."""
    return f"{m2 // 10000}.{m2 % 10000:04d}"


def texto_csv(cabecera, filas):
    buf = io.StringIO()
    w = csv.writer(buf, lineterminator="\n")
    w.writerow(cabecera)
    w.writerows(filas)
    return buf.getvalue().encode("utf-8")


def json_canonico(objeto):
    return (json.dumps(objeto, sort_keys=True, ensure_ascii=False, indent=1) + "\n").encode("utf-8")


def ficheros(g, p):
    """Contenido de cada fichero de la generación, como bytes."""
    campana = p["campana"]
    vacio = lambda v: "" if v is None else v
    return {
        "importes_unitarios.csv": texto_csv(
            ("campana", "region", "importe_ha"),
            ((campana, reg, f"{imp:.2f}") for reg, imp in sorted(g.importe.items()))),
        "solicitantes.csv": texto_csv(
            ("id_solicitante", "provincia", "municipio"),
            ((f"SOL{i:07d}", prov, mun) for i, (prov, mun) in enumerate(g.solicitantes, start=1))),
        "solicitudes.csv": texto_csv(
            ("campana", "id_solicitud", "id_solicitante"),
            ((campana, i, f"SOL{i:07d}") for i in range(1, len(g.solicitantes) + 1))),
        "lineas.csv": texto_csv(
            ("campana", "id_linea", "id_solicitud", "provincia", "municipio", "agregado",
             "zona", "poligono", "parcela", "recinto", "grupo_declarado", "sup_declarada_ha"),
            ((campana, id_linea, l[0], *l[1:8], l[8], ha(l[9]))
             for id_linea, l in enumerate(g.lineas, start=1))),
        "pagos.csv": texto_csv(
            ("campana", "id_pago", "id_linea", "importe"),
            ((campana, id_pago, id_linea, f"{imp:.2f}") for id_pago, id_linea, imp in g.pagos)),
        "etiquetas.csv": texto_csv(
            ("n", "clase", "campana", "id_linea", "dn_oid", "magnitud"),
            ((n, clase, campana, vacio(id_linea), vacio(dn_oid),
              "" if mag is None else f"{mag:.10f}")
             for n, (clase, id_linea, dn_oid, mag) in enumerate(g.etiquetas_finales, start=1))),
        "parametros.json": json_canonico(p),
        "resumen.json": json_canonico(g.resumen()),
    }


def escribir(carpeta, contenidos):
    """Escribe los ficheros y el manifiesto; devuelve el resumen de la generación."""
    carpeta.mkdir(parents=True, exist_ok=True)
    lineas = []
    for nombre in sorted(contenidos):
        datos = contenidos[nombre]
        (carpeta / nombre).write_bytes(datos)
        lineas.append(f"{hashlib.sha256(datos).hexdigest()}  {nombre}\n")
    manifiesto = "".join(lineas).encode("utf-8")
    (carpeta / "manifiesto.sha256").write_bytes(manifiesto)
    # Fines de línea normalizados a LF: una copia del programa con CRLF
    # (Windows) y otra con LF (Linux) dan la misma versión.
    programa = hashlib.sha256(Path(__file__).read_bytes().replace(b"\r\n", b"\n")).hexdigest()
    (carpeta / "version.txt").write_bytes(
        f"{VERSION}+{programa[:16]}\ngenerar_declaraciones.py {VERSION}, SHA-256 {programa}\n"
        f"{entorno()}\n".encode("utf-8"))
    return hashlib.sha256(manifiesto).hexdigest()


def entorno():
    """Versiones de Python y de NumPy y plataforma, para el registro."""
    return (f"Python {platform.python_version()}; NumPy {np.__version__}; "
            f"{platform.system()} {platform.machine()}")


# ---------------------------------------------------------------------------
# Programa principal
# ---------------------------------------------------------------------------

def parametros(args):
    p = json.loads(json.dumps(POR_DEFECTO))
    p["semilla"] = args.semilla
    p["frecuencia"] = args.frecuencia
    p["magnitud"] = args.magnitud
    for clave in ("campana", "cobertura", "tolerancia", "fraccion_t2_pastos"):
        valor = getattr(args, clave)
        if valor is not None:
            p[clave] = valor
    if args.provincias:
        p["provincias"] = sorted(set(args.provincias))
    return p


def comprobar(p):
    errores = []
    if not 0 <= p["semilla"] < 10 ** 20:
        errores.append("la semilla debe ser un entero de 0 a 10^20 − 1")
    if not 0 < p["frecuencia"] < 1:
        errores.append("la frecuencia debe estar entre 0 y 1 (0.05 = 5 %)")
    if not 0 < p["cobertura"] <= 1:
        errores.append("la cobertura debe estar entre 0 y 1")
    if not 0 < p["tolerancia"] < 1:
        errores.append("la tolerancia debe estar entre 0 y 1 (0.02 = 2 %)")
    if not 0 <= p["fraccion_t2_pastos"] <= 1:
        errores.append("la fracción de T2 en pastos debe estar entre 0 y 1")
    if not all(1 <= x <= 52 for x in p["provincias"]):
        errores.append("las provincias son códigos de 1 a 52")
    return errores


def main():
    ap = argparse.ArgumentParser(
        description="Genera declaraciones y pagos sintéticos y su verdad de referencia.")
    ap.add_argument("--semilla", type=int, required=True, help="semilla del generador PCG64")
    ap.add_argument("--frecuencia", type=float, required=True,
                    help="proporción de anomalías sobre las líneas normales (0.01, 0.05 o 0.10)")
    ap.add_argument("--magnitud", choices=("proxima", "alejada"), required=True,
                    help="banda de exceso de las anomalías T2 y T3")
    ap.add_argument("--salida", required=True, help="carpeta nueva para los ficheros")
    ap.add_argument("--provincias", type=int, nargs="+", help="códigos de provincia (por defecto, 14)")
    ap.add_argument("--campana", type=int)
    ap.add_argument("--cobertura", type=float)
    ap.add_argument("--tolerancia", type=float, help="tolerancia nominal τ (por defecto, 0.02)")
    ap.add_argument("--fraccion-t2-pastos", dest="fraccion_t2_pastos", type=float)
    ap.add_argument("--entrada", help="carpeta con recintos.csv y parcelas.csv, en lugar de la base")
    args = ap.parse_args()

    p = parametros(args)
    errores = comprobar(p)
    if errores:
        ap.error("; ".join(errores))
    salida = Path(args.salida)
    if salida.exists() and any(salida.iterdir()):
        sys.exit(f"La carpeta {salida} ya existe y no está vacía; indique otra.")

    print(f"Entorno: {entorno()}.")
    if sys.version_info[:2] != (3, 12):
        print("Aviso: el experimento usa Python 3.12; con otra versión los ficheros podrían "
              "ser distintos (apartado de reproducibilidad del programa).")
    inicio = time.perf_counter()
    if args.entrada:
        recintos, parcelas = leer_csv(args.entrada, p["campana"], p["provincias"])
    else:
        clave = os.environ.get("DECL_PWD")
        if not clave:
            sys.exit("Defina antes la variable de entorno DECL_PWD.")
        recintos, parcelas = leer_bd(clave, p["campana"], p["provincias"])
    leido = time.perf_counter()
    if not recintos:
        sys.exit("No hay recintos auditables para esa campaña y esas provincias.")

    g = Generador(recintos, parcelas, p)
    g.importes()
    g.poblacion()
    g.configurar()
    try:
        g.casos()
    except Agotado as e:
        sys.exit(f"Generación detenida, sin escribir nada: {e} Reduzca la frecuencia o "
                 "amplíe el ámbito.")
    g.ensamblar()
    resumen = g.resumen()
    contenidos = ficheros(g, p)
    sha = escribir(salida, contenidos)
    fin = time.perf_counter()

    c, gen = resumen["configurado"], resumen["generado"]
    print(f"Recintos leídos: {miles(resumen['recintos_leidos'])} ({segundos(leido - inicio)} s).")
    print(f"Declarables: {miles(resumen['declarables'])}; de pastos con CSP < 100: "
          f"{miles(resumen['pastos_csp_menor_100'])}; no agrícolas: {miles(resumen['no_agricolas'])}.")
    print(f"Solicitantes: {miles(resumen['solicitantes'])}; líneas normales: "
          f"{miles(resumen['lineas_normales'])}.")
    print("Casos (configurado / generado):")
    for clase in ORDEN_CLASES:
        extra = (f" (en pastos: {miles(c['T2_pastos'])} / {miles(gen['T2_pastos'])})"
                 if clase == "T2" else "")
        print(f"  {clase}: {miles(c[clase])} / {miles(gen[clase])}{extra}")
    for tipo, d in resumen["descartados"].items():
        print(f"  Descartados en {tipo}: {d['redondeo']} por redondeo y "
              f"{d['solicitantes']} por falta de solicitantes en el municipio.")
    print(f"Líneas: {miles(resumen['lineas'])}; pagos: {miles(resumen['pagos'])}.")
    print(f"Resumen SHA-256 de la generación: {sha}")
    print(f"Tiempo total: {segundos(fin - inicio)} s.")


if __name__ == "__main__":
    main()
