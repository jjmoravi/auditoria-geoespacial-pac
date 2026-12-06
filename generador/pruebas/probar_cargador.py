# Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
# Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
# Copyright (c) 2026 Juan José Mora Villalón
# SPDX-License-Identifier: MIT

"""Prueba cargar_generacion.py sin base de datos, con un módulo oracledb
simulado que registra las sentencias y lleva la cuenta de las filas.

Comprueba el orden de las operaciones, los parámetros, la reutilización de una
generación ya registrada, el tratamiento de un bloqueo y la detección de un
fichero alterado.
Uso: python probar_cargador.py CARPETA_GENERACION
"""
import importlib
import os
import re
import shutil
import sys
import tempfile
import types
from pathlib import Path


class ErrorBD(Exception):
    pass


class _Error:
    def __init__(self, code):
        self.code = code


class Estado:
    def __init__(self):
        self.reset()

    def reset(self):
        self.tablas = {t: 0 for t in ("carga", "importe_unitario", "solicitante", "solicitud",
                                      "linea", "pago", "generacion", "etiqueta", "vinculo")}
        self.tablas.update(linea=123456, pago=120000, solicitud=15000, solicitante=15000,
                           importe_unitario=14, vinculo=100000)
        self.generaciones = {}   # sha -> (id, n_etiquetas)
        self.carga = {}          # id -> estado
        self.con_ejecuciones = set()  # cargas referenciadas por AUD.EJECUCION
        self.log = []
        self.bloqueada = None
        self.fallo_estadisticas = False
        self.siguiente_id = 7


ESTADO = Estado()


class Var:
    def __init__(self):
        self.valor = None

    def getvalue(self):
        return [self.valor]


class Cursor:
    def __init__(self, usuario):
        self.usuario = usuario
        self.resultado = []
        self.rowcount = 0
        self.tamanos = None

    def __enter__(self):
        return self

    def __exit__(self, *a):
        return False

    def var(self, tipo):
        return Var()

    def setinputsizes(self, *tamanos):
        self.tamanos = tamanos

    def callproc(self, nombre, parameters=None, keyword_parameters=None):
        ESTADO.log.append((self.usuario, "CALL", nombre, keyword_parameters))
        if ESTADO.fallo_estadisticas:
            raise ErrorBD(_Error(20000))

    def execute(self, sql, params=None):
        e = ESTADO
        e.log.append((self.usuario, sql.split()[0], sql, params))
        s = " ".join(sql.split())
        m = re.match(r"LOCK TABLE decl\.(\w+)", s)
        if m:
            if e.bloqueada == m.group(1):
                raise ErrorBD(_Error(30006))
            return
        if s.startswith("SELECT g.id_generacion"):
            g = e.generaciones.get(params[0])
            self.resultado = [g] if g else []
        elif s.startswith("INSERT INTO verdad.generacion"):
            params[4].valor = e.siguiente_id
            e.generaciones[params[3]] = (e.siguiente_id, None)
            e.tablas["generacion"] += 1
        elif s.startswith("SELECT id_generacion FROM decl.carga"):
            self.resultado = [(i,) for i, est in e.carga.items() if est == "EN_CURSO" and i != params[0]]
        elif s.startswith("DELETE FROM decl.carga"):
            if params[0] in e.con_ejecuciones:
                raise ErrorBD(_Error(2292))
            e.carga.pop(params[0], None)
        elif s.startswith("MERGE INTO decl.carga"):
            e.carga[params[0]] = "EN_CURSO"
        elif s.startswith("DELETE FROM decl."):
            t = s.split()[2].split(".")[1]
            lim = int(re.search(r"ROWNUM <= (\d+)", s).group(1))
            n = min(lim, e.tablas[t])
            e.tablas[t] -= n
            if t == "linea":  # borrado en cascada de los vínculos
                e.tablas["vinculo"] = max(0, e.tablas["vinculo"] - n)
            self.rowcount = n
        elif s.startswith("SELECT COUNT(*) FROM decl."):
            self.resultado = [(e.tablas[s.split(".")[1]],)]
        elif s.startswith("UPDATE decl.carga SET estado = 'COMPLETA'"):
            e.carga[params[0]] = "COMPLETA"
        else:
            raise AssertionError(f"sentencia no prevista: {s[:80]}")

    def executemany(self, sql, filas):
        e = ESTADO
        s = " ".join(sql.split())
        t = re.match(r"INSERT INTO (\w+)\.(\w+)", s).group(2)
        n_binds = len(set(re.findall(r":\d+", s)))
        assert all(len(f) == n_binds for f in filas), f"número de valores en {t}"
        if t == "etiqueta":
            assert self.tamanos is not None, "setinputsizes no llamado antes de las etiquetas"
            assert len(self.tamanos) == n_binds
            self.tamanos = None
        e.tablas[t] += len(filas)
        e.log.append((self.usuario, "INSERTMANY", t, len(filas)))

    def fetchall(self):
        return self.resultado

    def fetchone(self):
        return self.resultado[0]


class Conexion:
    def __init__(self, user):
        self.user = user

    def __enter__(self):
        return self

    def __exit__(self, *a):
        return False

    def cursor(self):
        return Cursor(self.user)

    def commit(self):
        ESTADO.log.append((self.user, "COMMIT"))

    def rollback(self):
        ESTADO.log.append((self.user, "ROLLBACK"))


simulado = types.ModuleType("oracledb")
simulado.DatabaseError = ErrorBD
simulado.DB_TYPE_NUMBER = "NUMBER"
simulado.connect = lambda user, password, dsn: Conexion(user)
sys.modules["oracledb"] = simulado
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
cg = importlib.import_module("cargar_generacion")


def ejecutar(carpeta):
    sys.argv = ["cargar_generacion.py", str(carpeta), "--espera", "3"]
    try:
        cg.main()
        return 0
    except SystemExit as s:
        return s.code


def main():
    carpeta = Path(sys.argv[1])
    os.environ["VERDAD_PWD"] = "x"
    os.environ["DECL_PWD"] = "y"
    ok = []

    def caso(nombre, condicion):
        ok.append(condicion)
        print(f"{'correcto' if condicion else 'ERROR   '}  {nombre}")

    datos = cg.leer(carpeta)
    n_lineas = len(datos["linea"])

    # 1. Carga completa sobre una carga anterior.
    r = ejecutar(carpeta)
    e = ESTADO
    caso("1. termina sin error", r in (0, None))
    caso("1. generación registrada y etiquetas cargadas",
         e.tablas["generacion"] == 1 and e.tablas["etiqueta"] == len(datos["etiqueta"]))
    caso("1. DECL con las filas de los ficheros",
         all(e.tablas[t] == len(datos[t]) for t in cg.TABLAS[1:]))
    caso("1. vínculos de la carga anterior borrados en cascada", e.tablas["vinculo"] == 0)
    caso("1. carga COMPLETA", e.carga.get(7) == "COMPLETA")
    orden = [x[2] for x in e.log if x[1] == "DELETE" and "decl.carga" not in x[2]]
    tablas_borradas = [re.search(r"decl\.(\w+)", s).group(1) for s in orden]
    primeras = [t for i, t in enumerate(tablas_borradas) if i == 0 or tablas_borradas[i - 1] != t]
    caso("1. borrado de hijas a padres", primeras == list(cg.BORRADO))
    ins = [x[2] for x in e.log if x[1] == "INSERTMANY" and x[0] == "decl"]
    caso("1. inserción de padres a hijas",
         [t for i, t in enumerate(ins) if i == 0 or ins[i - 1] != t] == list(cg.TABLAS[1:]))
    caso("1. lotes de 5.000 como máximo", all(x[3] <= 5000 for x in e.log if x[1] == "INSERTMANY"))
    caso("1. comprobación de bloqueos al arrancar y ROLLBACK",
         [x[1] for x in e.log if x[0] == "decl"][:7] == ["LOCK"] * 6 + ["ROLLBACK"])
    caso("1. estadísticas de VERDAD y de DECL",
         [x[3]["ownname"] for x in e.log if x[1] == "CALL"] == ["VERDAD", "DECL"])
    caso("1. versión de 40 caracteres como máximo",
         all(len(x[3][2]) <= 40 for x in e.log if x[1] == "INSERT" and "verdad.generacion" in x[2]))

    # 2. Segunda carga de la misma generación: se reutiliza en VERDAD.
    e.log.clear()
    sha = next(iter(e.generaciones))
    e.generaciones[sha] = (7, len(datos["etiqueta"]))
    r = ejecutar(carpeta)
    caso("2. reutiliza la generación sin insertar etiquetas",
         r in (0, None) and not any(x[1] == "INSERTMANY" and x[2] == "etiqueta" for x in e.log))
    caso("2. DECL recargada con las mismas filas", e.tablas["linea"] == n_lineas)

    # 3. Carga en curso de otra generación: se borra su registro.
    e.log.clear()
    e.carga[3] = "EN_CURSO"
    r = ejecutar(carpeta)
    caso("3. borra el registro de la carga sin terminar de otra generación",
         r in (0, None) and 3 not in e.carga and e.carga[7] == "COMPLETA")

    # 4. Bloqueo de otra sesión en LINEA: se detiene sin tocar nada.
    e.log.clear()
    e.bloqueada = "linea"
    antes = dict(e.tablas)
    r = ejecutar(carpeta)
    caso("4. bloqueo: se detiene con un aviso", isinstance(r, str) and "DECL.LINEA" in r)
    caso("4. bloqueo: DECL sin cambios", e.tablas == antes)
    e.bloqueada = None

    # 5. Fichero alterado: no se conecta.
    tmp = Path(tempfile.mkdtemp())
    copia = tmp / "g"
    shutil.copytree(carpeta, copia)
    with open(copia / "pagos.csv", "a", encoding="utf-8") as f:
        f.write("2025,999999,1,1.00\n")
    e.log.clear()
    r = ejecutar(copia)
    caso("5. fichero alterado: se detiene sin conectarse", isinstance(r, str) and not e.log)
    shutil.rmtree(tmp)

    # 6. Carga sin terminar de otra generación que ya tiene ejecuciones:
    #    se detiene sin modificar DECL.
    e.log.clear()
    e.carga[3] = "EN_CURSO"
    e.con_ejecuciones = {3}
    antes = dict(e.tablas)
    carga_antes = dict(e.carga)
    r = ejecutar(carpeta)
    caso("6. ejecuciones: se detiene con un aviso que cita la generación",
         isinstance(r, str) and "generación 3" in r and "DECL no se ha modificado" in r)
    caso("6. ejecuciones: DECL y CARGA sin cambios", e.tablas == antes and e.carga == carga_antes)
    caso("6. ejecuciones: ROLLBACK y sin COMMIT en DECL tras el intento",
         [x[1] for x in e.log if x[0] == "decl"][-1] == "ROLLBACK"
         and not any(x[1] == "COMMIT" for x in e.log if x[0] == "decl"))
    del e.carga[3]
    e.con_ejecuciones = set()

    # 7. Fallo al recoger estadísticas: avisa y la carga queda COMPLETA.
    e.log.clear()
    e.fallo_estadisticas = True
    r = ejecutar(carpeta)
    caso("7. estadísticas: la carga termina COMPLETA pese al fallo",
         r in (0, None) and e.carga[7] == "COMPLETA" and e.tablas["linea"] == n_lineas)
    e.fallo_estadisticas = False

    print(f"{sum(ok)} de {len(ok)} comprobaciones correctas.")
    sys.exit(0 if all(ok) else 1)


if __name__ == "__main__":
    main()
