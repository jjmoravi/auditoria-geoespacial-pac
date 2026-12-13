# Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
# Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
# Copyright (c) 2026 Juan José Mora Villalón
# SPDX-License-Identifier: MIT

"""Pruebas sin Oracle de cronometro.py y evaluar_linea_base.py.

  - cronometro.py, con la entrada simulada: un paso repetido por un error,
    una nota, el flujo propuesto, el modo libre, una repetición duplicada y
    una interrupción; además, una repetición cortada y reanudada con --forzar
    y --pasos, y otra cortada y repetida desde el principio.
  - evaluar_linea_base.py tiempos, sobre ese registro: une la sesión
    reanudada a la cortada y descarta el intento cortado que se repitió.
  - evaluar_linea_base.py comparar, con un sustituto de python-oracledb sobre
    DuckDB y los datos ficticios de probar_pasos_qgis.py: once recintos, uno
    de ellos con una geometría que se corta a sí misma, y dieciséis líneas
    con todos los tipos y controles. Tres repeticiones de la línea base: la
    que dio QGIS (una T2 de más, en el recinto de la geometría no válida),
    una idéntica a la auditoría y otra con errores de manipulación (una T1
    perdida, una T4 repetida y una fila no válida), con coma decimal.

Necesita duckdb (pip install duckdb). Uso, en la carpeta raíz del repositorio:
    python evaluacion\\linea_base\\pruebas\\probar_linea_base.py
Tercera versión (13/12/2026): prueba la reanudación de una repetición cortada,
para la segunda versión de evaluar_linea_base.py.
Segunda versión (10/12/2026): los programas que se prueban escriben en UTF-8
(PYTHONIOENCODING y PYTHONUTF8), porque en Windows Python escribe en una
tubería con la página de códigos del sistema y la prueba lee UTF-8.
Primera versión (10/12/2026).
"""
import csv
import os
import subprocess
import sys
import tempfile
from pathlib import Path

import duckdb

CARPETA = Path(__file__).resolve().parents[1]
CRONOMETRO = CARPETA / "cronometro.py"
EVALUAR = CARPETA / "evaluar_linea_base.py"
# En Windows, sin esto, la salida de los procesos hijos llega en cp1252.
UTF8 = dict(os.environ, PYTHONIOENCODING="utf-8", PYTHONUTF8="1")

SUSTITUTO = r'''
"""Sustituto mínimo de python-oracledb sobre DuckDB para probar_linea_base.py."""
import os
import re
from types import SimpleNamespace
import duckdb

defaults = SimpleNamespace(fetch_decimals=False)
AREAS_ORIGINALES = {109: 0.0}


def connect(user=None, password=None, dsn=None):
    if not password:
        raise Exception("ORA-01017: invalid username/password")
    return Conexion()


class Conexion:
    def __init__(self):
        self.con = duckdb.connect(os.environ["PRUEBA_DUCKDB"], read_only=True)

    def cursor(self):
        return Cursor(self.con)

    def close(self):
        self.con.close()


class Cursor:
    def __init__(self, con):
        self.con = con
        self.description = None
        self._filas = []

    def execute(self, sql, binds=None):
        binds = binds or {}
        if "SDO_AREA" in sql:
            self.description = [("AREA",)]
            self._filas = [(AREAS_ORIGINALES.get(int(binds["dn_oid"])),)]
            return
        sql = re.sub(r":(\w+)", r"$\1", sql)
        r = self.con.execute(sql, binds)
        self.description = [(d[0].upper(),) for d in r.description]
        self._filas = r.fetchall()

    def fetchall(self):
        return self._filas
'''

# dn_oid: (parcela, recinto, uso, csp, área corregida en m²)
RECINTOS = {101: (1, 1, "TA", None), 102: (1, 2, "PS", 50), 103: (2, 1, "TA", None),
            104: (3, 1, "ED", None), 105: (4, 1, "TA", None), 106: (5, 1, "TA", None),
            107: (6, 1, "PS", 50), 108: (6, 2, "PS", 50), 109: (7, 1, "TA", None),
            110: (8, 1, "ED", None), 111: (9, 1, "ZV", None)}
# id_linea: (dn_oid o None si T1, número de recinto declarado si T1, grupo, m², importe)
LINEAS = {1: (101, None, "TC", 10000, "100.00"), 2: (None, 99, "TC", 5000, None),
          3: (105, None, "TC", 10300, "103.00"), 4: (105, None, "TC", 1, "0.01"),
          5: (103, None, "TC", 5200, "52.00"), 6: (103, None, "CP", 5100, "51.00"),
          7: (104, None, "PT", 9000, "90.00"), 8: (106, None, "TC", 5000, "50.00"),
          9: (106, None, "TC", 5150, "51.50"), 10: (107, None, "PT", 5150, "51.50"),
          11: (108, None, "PT", 5000, "50.00"), 12: (109, None, "TC", 9000, "90.00"),
          13: (110, None, "TC", 10500, "105.00"), 14: (111, None, "TC", 3000, "30.00"),
          15: (102, None, "PT", 5050, "50.50"), 16: (101, None, "TC", 10150, "101.50")}
# Alertas de la auditoría (Tabla 12 con la superficie de la geometría corregida).
ALERTAS = [("T1", 2, None, None, None), ("T2", 3, 105, "0.03", "103.00"),
           ("T2", 10, 107, "0.03", "51.50"), ("T2", 13, 110, "0.05", "105.00"),
           ("T3", None, 101, "1.015", "201.50"), ("T3", None, 103, "0.03", "103.00"),
           ("T4", 7, 104, None, "90.00"), ("T4", 13, 110, None, "105.00")]

R1 = """TIPO;CAMPANA;ID_LINEA;DN_OID;EXCESO;IMPORTE
T1;2025;2;;;
T2;2025;3;105;0.03;103
T2;2025;10;107;0.03;51.5
T2;2025;12;109;;90
T2;2025;13;110;0.05;105
T3;2025;;101;1.015;201.5
T3;2025;;103;0.03;103
T4;2025;7;104;;90
T4;2025;13;110;;105
"""
R2 = R1.replace("T2;2025;12;109;;90\n", "")
R3 = """TIPO;CAMPANA;ID_LINEA;DN_OID;EXCESO;IMPORTE
T2;2025;3;105;0,03;103
T2;2025;10;107;0,03;51,5
T2;2025;13;110;0,05;105
T3;2025;;101;1,015;201,5
T3;2025;;103;0,03;103
T4;2025;7;104;;90
T4;2025;7;104;;90
T4;2025;13;110;;105
T3;2025;5;101;;
"""

fallos = []
hechas = []


def comprobar(condicion, texto):
    print(("  correcto: " if condicion else "  FALLO:    ") + texto)
    hechas.append(texto)
    if not condicion:
        fallos.append(texto)


def crear_base(ruta):
    con = duckdb.connect(str(ruta))
    for s in ("aud", "decl", "carto"):
        con.execute(f"CREATE SCHEMA {s}")
    con.execute("""CREATE TABLE aud.ejecucion (id_ejecucion INT, id_generacion INT,
                   tipo_tolerancia VARCHAR, tolerancia DECIMAL(10,4),
                   version_auditoria VARCHAR, estado VARCHAR)""")
    con.execute("""CREATE TABLE aud.alerta (id_ejecucion INT, n_alerta INT, tipo VARCHAR,
                   campana INT, id_linea INT, dn_oid BIGINT, exceso DECIMAL(20,10),
                   importe DECIMAL(12,2))""")
    con.execute("CREATE TABLE aud.generacion_cargada (id_generacion INT)")
    con.execute("""CREATE TABLE decl.linea (campana INT, id_linea INT, provincia INT,
                   municipio INT, agregado INT, zona INT, poligono INT, parcela INT,
                   recinto INT, grupo_declarado VARCHAR, sup_declarada_ha DECIMAL(10,4))""")
    con.execute("""CREATE TABLE carto.recinto (campana INT, dn_oid BIGINT, provincia INT,
                   municipio INT, agregado INT, zona INT, poligono INT, parcela INT,
                   recinto INT, uso_sigpac VARCHAR, csp INT)""")
    con.execute("""CREATE TABLE carto.recinto_auditable (campana INT, dn_oid BIGINT,
                   sup_referencia DOUBLE)""")
    con.execute("""CREATE TABLE carto.incidencia_geom (campana INT, dn_oid BIGINT,
                   error_original VARCHAR, resultado VARCHAR, correccion VARCHAR)""")
    for e in (501, 502, 503):
        con.execute("INSERT INTO aud.ejecucion VALUES (?, 1, 'RELATIVA', 0.02, '1.0', 'COMPLETA')",
                    [e])
        for n, (tipo, id_linea, dn_oid, exceso, importe) in enumerate(ALERTAS, start=1):
            con.execute("INSERT INTO aud.alerta VALUES (?, ?, ?, 2025, ?, ?, ?, ?)",
                        [e, n, tipo, id_linea, dn_oid, exceso, importe])
    con.execute("INSERT INTO aud.generacion_cargada VALUES (1)")
    for dn_oid, (parcela, numero, uso, csp) in RECINTOS.items():
        con.execute("INSERT INTO carto.recinto VALUES (2025, ?, 14, 21, 0, 0, 7, ?, ?, ?, ?)",
                    [dn_oid, parcela, numero, uso, csp])
        con.execute("INSERT INTO carto.recinto_auditable VALUES (2025, ?, ?)",
                    [dn_oid, 10000.0 * (csp or 100) / 100])
    con.execute("""INSERT INTO carto.incidencia_geom VALUES (2025, 109,
                   '13349 [Element <1>] [Ring <1>][Edge <1>][Edge <4>]', 'CORREGIDA', 'RECTIFY')""")
    for id_linea, (dn_oid, numero_t1, grupo, m2, _) in LINEAS.items():
        parcela, numero = (1, numero_t1) if dn_oid is None else RECINTOS[dn_oid][:2]
        con.execute("INSERT INTO decl.linea VALUES (2025, ?, 14, 21, 0, 0, 7, ?, ?, ?, ?)",
                    [id_linea, parcela, numero, grupo, m2 / 10000])
    con.close()


def leer(ruta):
    with open(ruta, encoding="utf-8", newline="") as f:
        return list(csv.DictReader(f, delimiter=";"))


def cronometro(registro, *args, entrada):
    return subprocess.run([sys.executable, str(CRONOMETRO), *args, "--registro", str(registro)],
                          input=entrada, capture_output=True, text=True, encoding="utf-8",
                          env=UTF8)


def main():
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        registro = tmp / "tiempos.csv"

        print("cronometro.py")
        pasos = [f"L{i}" for i in range(1, 25)]
        entrada = []
        for p in pasos:
            entrada.append("")                           # empezar
            if p == "L3":
                entrada += ["n", "separador decimal revisado", ""]
            elif p == "L9":
                entrada += ["r", "", ""]                 # repetido: empezar y terminar otra vez
            else:
                entrada.append("")
        r = cronometro(registro, "linea_base", "1", entrada="\n".join(entrada) + "\n")
        comprobar(r.returncode == 0, f"línea base r1 terminada (código {r.returncode})")
        filas = leer(registro)
        comprobar(len(filas) == 25, f"25 filas en el registro: 24 pasos y una repetición ({len(filas)})")
        l9 = [f for f in filas if f["paso"] == "L9"]
        comprobar([(f["intento"], f["resultado"]) for f in l9] == [("1", "repetido"), ("2", "hecho")],
                  "L9: intento 1 repetido e intento 2 hecho")
        comprobar([f["nota"] for f in filas if f["paso"] == "L3"] == ["separador decimal revisado"],
                  "L3: nota registrada")
        comprobar([f["orden"] for f in filas] == [str(i) for i in range(1, 26)],
                  "orden correlativo de 1 a 25")

        r = cronometro(registro, "propuesto", "1", entrada="\n\n\n\n")
        comprobar(r.returncode == 0, "propuesto r1 terminado")
        p = [f for f in leer(registro) if f["flujo"] == "propuesto"]
        comprobar([(f["paso"], f["cuenta"]) for f in p] == [("P1", "1"), ("P2", "0")],
                  "propuesto: P1 cuenta y P2 no")

        r = cronometro(registro, "linea_base", "1", entrada="\n")
        comprobar(r.returncode != 0 and "ya está en el registro" in (r.stderr + r.stdout),
                  "una repetición ya registrada se rechaza sin --forzar")

        r = cronometro(registro, "propuesto", "2", entrada="\n")
        comprobar(r.returncode == 2, f"interrupción: código 2 ({r.returncode})")
        comprobar(not [f for f in leer(registro) if f["repeticion"] == "2"],
                  "interrupción antes de terminar el primer paso: nada registrado")

        r = cronometro(registro, "real", "1", entrada="\n\n\n\n\nr\n\n\nf\n")
        comprobar(r.returncode == 0, "modo libre terminado con f")
        real = [f for f in leer(registro) if f["flujo"] == "real"]
        comprobar([(f["paso"], f["resultado"], f["descripcion"]) for f in real] ==
                  [("1", "hecho", ""), ("2", "hecho", ""), ("3", "repetido", ""),
                   ("3", "hecho", "")],
                  "modo libre: pasos numerados, sin descripción, con un repetido")

        # Repetición 2: el cronómetro se corta tras L3 y se reanuda desde L4.
        r = cronometro(registro, "linea_base", "2", entrada="\n" * 6)
        r2 = [f for f in leer(registro) if f["flujo"] == "linea_base" and f["repeticion"] == "2"]
        comprobar(r.returncode == 2 and [f["paso"] for f in r2] == ["L1", "L2", "L3"],
                  "línea base r2 cortada tras L3: tres pasos registrados")
        with open(CARPETA / "pasos_linea_base.csv", encoding="utf-8", newline="") as f:
            lista = list(csv.DictReader(f, delimiter=";"))
        desde_l4 = tmp / "pasos_desde_L4.csv"
        with open(desde_l4, "w", encoding="utf-8", newline="") as f:
            w = csv.writer(f, delimiter=";", lineterminator="\n")
            w.writerow(("codigo", "cuenta", "descripcion"))
            for fila in lista[3:]:
                w.writerow((fila["codigo"], fila["cuenta"], fila["descripcion"]))
        r = cronometro(registro, "linea_base", "2", "--forzar", "--pasos", str(desde_l4),
                       entrada="\n" * 42)
        comprobar(r.returncode == 0, "línea base r2 reanudada desde L4 con --forzar y --pasos")
        # Repetición 3: un intento cortado tras L2 y otro entero, desde L1.
        r = cronometro(registro, "linea_base", "3", entrada="\n" * 4)
        comprobar(r.returncode == 2, "línea base r3: primer intento cortado tras L2")
        r = cronometro(registro, "linea_base", "3", "--forzar", entrada="\n" * 48)
        comprobar(r.returncode == 0, "línea base r3 repetida entera con --forzar")

        print("evaluar_linea_base.py tiempos")
        salida = tmp / "salida"
        r = subprocess.run([sys.executable, str(EVALUAR), "tiempos", "--registro", str(registro),
                            "--salida", str(salida)], capture_output=True, text=True,
                           encoding="utf-8", env=UTF8)
        comprobar(r.returncode == 0, f"tiempos sin error ({r.stderr.strip()[:200]})")
        res = {(f["flujo"], f["repeticion"]): f for f in leer(salida / "tiempos_resumen.csv")}
        comprobar(res[("linea_base", "1")]["pasos_manuales"] == "25"
                  and res[("linea_base", "1")]["repetidos"] == "1"
                  and res[("linea_base", "1")]["completa"] == "SI",
                  "línea base r1: 25 pasos manuales, 1 repetido, completa")
        comprobar(res[("propuesto", "1")]["pasos_manuales"] == "1", "propuesto r1: 1 paso manual")
        comprobar(res[("real", "1")]["pasos_manuales"] == "4", "análisis real 1: 4 pasos manuales")
        comprobar(all(float(f["ciclo_s"]) >= 0 for f in res.values()), "ciclos no negativos")
        x = res[("linea_base", "2")]
        comprobar((x["completa"], x["pasos_manuales"], x["sesiones_unidas"],
                   x["sesiones_anteriores"]) == ("SI", "24", "2", "0"),
                  "línea base r2: la sesión reanudada se une a la cortada (completa, 24 pasos)")
        filas_r2 = [f for f in leer(registro) if f["flujo"] == "linea_base" and f["repeticion"] == "2"]
        primera = min(f["sesion"] for f in filas_r2)
        comprobar(x["sesion"] == primera
                  and x["inicio"] == min(f["inicio"] for f in filas_r2 if f["sesion"] == primera)
                  and x["fin"] == max(f["fin"] for f in filas_r2),
                  "línea base r2: el ciclo va del primer paso de la sesión cortada al último de la reanudada")
        y = res[("linea_base", "3")]
        comprobar((y["completa"], y["pasos_manuales"], y["sesiones_unidas"],
                   y["sesiones_anteriores"]) == ("SI", "24", "1", "1"),
                  "línea base r3: el intento cortado se descarta (24 pasos, 1 sesión anterior)")
        comprobar("[2 sesiones unidas]" in r.stdout and "[1 sesión anterior descartada]" in r.stdout
                  and "1 paso manual (0 repetidos)" in r.stdout and "(1 repetido)" in r.stdout,
                  "tiempos informa de las sesiones unidas y descartadas, con el singular")

        print("evaluar_linea_base.py comparar")
        base = tmp / "prueba.duckdb"
        crear_base(base)
        sust = tmp / "sustituto"
        sust.mkdir()
        (sust / "oracledb.py").write_text(SUSTITUTO, encoding="utf-8")
        lb = tmp / "linea_base"
        for nombre, texto in (("r1", R1), ("r2", R2), ("r3", R3)):
            (lb / nombre).mkdir(parents=True)
            (lb / nombre / "resultados.csv").write_text(texto, encoding="utf-8")
        entorno = dict(UTF8, PYTHONPATH=str(sust), PRUEBA_DUCKDB=str(base),
                       AUD_PWD="x", CARTO_PWD="x")
        r = subprocess.run([sys.executable, str(EVALUAR), "comparar", "--linea-base", str(lb),
                            "--ejecuciones", "501", "502", "503", "--carto",
                            "--salida", str(salida)],
                           capture_output=True, text=True, encoding="utf-8", env=entorno)
        print("\n".join("    " + x for x in r.stdout.splitlines()))
        comprobar(r.returncode == 0, f"comparar sin error ({r.stderr.strip()[:300]})")
        res = {(f["origen"], f["id"]): f for f in leer(salida / "resumenes.csv")}
        sha = res[("propuesto", "501")]["sha256"]
        comprobar(res[("propuesto", "502")]["sha256"] == sha == res[("propuesto", "503")]["sha256"],
                  "las tres ejecuciones dan el mismo texto canónico")
        comprobar(res[("linea_base", "r2")]["sha256"] == sha,
                  "r2, idéntica a la auditoría: mismo resumen")
        comprobar(res[("linea_base", "r1")]["sha256"] != sha, "r1: otro resumen")
        conc = {(f["repeticion"], f["tipo"]): f for f in leer(salida / "concordancia.csv")}
        comprobar((conc[("r1", "T2")]["ambos"], conc[("r1", "T2")]["solo_linea_base"],
                   conc[("r1", "T2")]["solo_propuesto"]) == ("3", "1", "0"),
                  "r1, T2: 3 comunes y 1 solo en la línea base")
        comprobar(conc[("r1", "T2")]["exceso_dif_max"] == "0", "r1, T2: excesos comunes iguales")
        comprobar(all(conc[("r2", t)]["solo_linea_base"] == conc[("r2", t)]["solo_propuesto"] == "0"
                      for t in ("T1", "T2", "T3", "T4")), "r2: ninguna discrepancia")
        comprobar((conc[("r3", "T1")]["ambos"], conc[("r3", "T1")]["solo_propuesto"]) == ("0", "1"),
                  "r3, T1: la perdida solo está en el flujo propuesto")
        comprobar(conc[("r3", "T4")]["solo_linea_base"] == "1", "r3, T4: la repetida cuenta de más")
        disc = leer(salida / "discrepancias.csv")
        d1 = [d for d in disc if d["repeticion"] == "r1"]
        comprobar(len(d1) == 1 and d1[0]["tipo"] == "T2" and d1[0]["id_linea"] == "12"
                  and d1[0]["dn_oid"] == "109", "r1: la discrepancia es la T2 de la línea 12")
        if d1:
            d = d1[0]
            comprobar(d["sup_declarada_m2"] == "9000" and d["sup_referencia_m2"] == "10000.0"
                      and d["error_original"].startswith("13349") and d["correccion"] == "RECTIFY"
                      and d["area_original_m2"] == "0.0" and d["auditable"] == "SI",
                      "r1: explicada por la geometría no válida (13349, RECTIFY, área original 0)")
        d3 = {(d["origen"], d["tipo"], d["id_linea"]): d for d in disc if d["repeticion"] == "r3"}
        t1 = d3.get(("solo_propuesto", "T1", "2"))
        comprobar(t1 is not None and "no existe" in t1["detalle"]
                  and t1["referencia_declarada"] == "14-21-0-0-7-1-99",
                  "r3: T1 perdida, con su referencia, que no existe")
        t4 = d3.get(("solo_linea_base", "T4", "7"))
        comprobar(t4 is not None and t4["detalle"] == "repetida en la línea base",
                  "r3: T4 repetida")
        comprobar(any(d["origen"] == "fila_no_valida" and "T3" in d["detalle"] for d in disc
                      if d["repeticion"] == "r3"), "r3: la fila no válida se lista")
        canon = (salida / "canonico" / "ejecucion_501.txt").read_text(encoding="utf-8")
        comprobar(canon.splitlines()[:3] == ["TIPO;CAMPANA;ID_LINEA;DN_OID", "T1;2025;2;",
                                             "T2;2025;3;105"] and canon.endswith("\n")
                  and "\r" not in canon, "texto canónico: cabecera, orden, nulos y fin de línea")

    print(f"\n{len(hechas) - len(fallos)} de {len(hechas)} comprobaciones correctas.")
    return 1 if fallos else 0


if __name__ == "__main__":
    sys.exit(main())
