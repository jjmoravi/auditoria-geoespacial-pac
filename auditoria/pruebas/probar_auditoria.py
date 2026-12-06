# Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
# Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
# Copyright (c) 2026 Juan José Mora Villalón
# SPDX-License-Identifier: MIT

"""Prueba la lógica de la auditoría sin Oracle, en DuckDB, con una
generación de datos ficticios y sus recintos (los de las pruebas del
generador).

Toma de los scripts, tal como están, las vistas de 10_aud_vistas.sql, las
consultas de las vistas materializadas de 11_aud_visor.sql (como vistas
ordinarias), las sentencias de resolución de vínculos y de las cuatro
reglas del paquete de 12_aud_auditoria.sql y la consulta de métricas de
evaluar_auditoria.sql, y las de evaluar_tolerancias.sql. Solo sustituye
las variables de PL/SQL y las funciones propias de Oracle. Comprueba que:
  - con cada tolerancia, las alertas coinciden con las que calcula aparte
    este programa en Python a partir de los ficheros;
  - con la tolerancia nominal, las alertas coinciden exactamente con las
    anomalías sembradas (P = R = 1 en los cuatro tipos), también según la
    consulta de evaluación;
  - una línea que cita un recinto no auditable queda vinculada, sin
    alertas, y se cuenta como no auditada (decisión D6);
  - las vistas del visor y de resumen dan recuentos coherentes;
  - dos ejecuciones con la misma tolerancia dan alertas idénticas;
  - evaluar_tolerancias.sql da, para cada ejecución y tipo, lo mismo que
    evaluar_auditoria.sql, y su total, el origen de los FP y los FN
    cuadran con esas métricas.
No prueba la sintaxis de PL/SQL ni la de Oracle: eso solo puede hacerse en
la base. Sí comprueba, sobre el texto de los scripts, dos restricciones de
Oracle que DuckDB no tiene y que la primera versión incumplió en la base
(04/12/2026): ninguna subconsulta en la consulta de una vista materializada
(ORA-22818) y ninguna función privada del paquete dentro de una sentencia
SQL (PLS-00231).

Uso: python probar_auditoria.py CARPETA_GENERACION CARPETA_ENTRADA [...]
     (pares de carpetas de generación y de entrada)
"""
import csv
import json
import re
import sys
from collections import defaultdict
from decimal import Decimal
from pathlib import Path

import duckdb

RAIZ = Path(__file__).resolve().parent.parent
GENERACION = 7


# ---------------------------------------------------------------------------
# Sentencias tomadas de los scripts
# ---------------------------------------------------------------------------

def texto(nombre):
    return (RAIZ / nombre).read_text(encoding="utf-8")


def vistas():
    return re.findall(r"CREATE OR REPLACE VIEW .*?;", texto("10_aud_vistas.sql"), re.S)


def vistas_materializadas():
    salida = []
    for nombre, consulta in re.findall(
            r"CREATE MATERIALIZED VIEW (aud\.\w+)\s+BUILD IMMEDIATE\s+"
            r"REFRESH COMPLETE ON DEMAND\s+AS\s+(SELECT .*?);", texto("11_aud_visor.sql"), re.S):
        salida.append(f"CREATE OR REPLACE VIEW {nombre} AS {consulta}")
    return salida


def reglas():
    t = texto("12_aud_auditoria.sql")
    vinculo = re.findall(r"INSERT INTO aud\.vinculo .*?;", t, re.S)
    alertas = re.findall(r"INSERT INTO aud\.alerta .*?;", t, re.S)
    no_aud = re.findall(r"SELECT COUNT\(\*\) INTO v_no_auditadas.*?;", t, re.S)
    assert len(vinculo) == 1 and len(alertas) == 4 and len(no_aud) == 1, "sentencias del paquete"
    return vinculo[0], alertas, no_aud[0].replace("INTO v_no_auditadas", "")


def consulta_metricas():
    sentencias = [s for s in re.split(r";\s*\n", texto("evaluar_auditoria.sql"))
                  if re.sub(r"--[^\n]*", "", s).strip()]
    metricas = [s for s in sentencias if "AS f1" in s]
    assert len(metricas) == 1
    return metricas[0]


def consultas_tolerancias():
    sentencias = [s for s in re.split(r";\s*\n", texto("evaluar_tolerancias.sql"))
                  if re.sub(r"--[^\n]*", "", s).strip()]
    salida = {}
    for clave, marca in (("metricas", "AS f1"), ("origen", "AS falsos_positivos"),
                         ("fn", "AS falsos_negativos")):
        elegidas = [x for x in sentencias if marca in x]
        assert len(elegidas) == 1, clave
        salida[clave] = elegidas[0].replace("&id_generacion", "0")
    return salida


def limpiar(sql):
    """Quita los comentarios y vacía los literales de cadena."""
    salida, i, n = [], 0, len(sql)
    while i < n:
        if sql.startswith("--", i):
            j = sql.find("\n", i)
            i = n if j < 0 else j
        elif sql.startswith("/*", i):
            j = sql.find("*/", i + 2)
            i = n if j < 0 else j + 2
            salida.append(" ")
        elif sql[i] == "'":
            j = i + 1
            while j < n:
                if sql[j] == "'":
                    if sql.startswith("''", j):
                        j += 2
                        continue
                    break
                j += 1
            salida.append("''")
            i = j + 1
        else:
            salida.append(sql[i])
            i += 1
    return "".join(salida)


def comprobar_oracle(caso):
    """Restricciones de Oracle que la prueba en DuckDB no detecta."""
    # ORA-22818: la consulta de una vista materializada no admite
    # subconsultas escalares. Se exige que no tenga ninguna subconsulta
    # propia; las de las vistas que consulta no cuentan (MV_ALERTA, que
    # consulta ULTIMA_EJECUCION, se creó sin error en la base).
    visor = limpiar(texto("11_aud_visor.sql"))
    mvs = re.findall(r"CREATE MATERIALIZED VIEW (aud\.\w+)\s+BUILD IMMEDIATE\s+"
                     r"REFRESH COMPLETE ON DEMAND\s+AS\s+(SELECT .*?);", visor, re.S | re.I)
    con_subconsulta = [n for n, q in mvs if len(re.findall(r"\bSELECT\b", q, re.I)) > 1]
    caso("Oracle: ninguna subconsulta en la consulta de las vistas materializadas (ORA-22818)",
         len(mvs) == 3 and not con_subconsulta, f" (con subconsulta: {', '.join(con_subconsulta) or 'ninguna'})")
    # PLS-00231: una función declarada solo en el cuerpo del paquete no
    # puede usarse dentro de una sentencia SQL, ni siquiera del propio cuerpo.
    paquete = limpiar(texto("12_aud_auditoria.sql"))
    spec = re.search(r"CREATE OR REPLACE PACKAGE aud\.auditoria\b.*?END auditoria;",
                     paquete, re.S | re.I).group(0)
    cuerpo = re.search(r"CREATE OR REPLACE PACKAGE BODY aud\.auditoria\b.*?END auditoria;",
                       paquete, re.S | re.I).group(0)
    publicas = {m.lower() for m in re.findall(r"\b(?:FUNCTION|PROCEDURE)\s+(\w+)", spec, re.I)}
    privadas = {m.lower() for m in re.findall(r"\bFUNCTION\s+(\w+)", cuerpo, re.I)} - publicas
    sentencias = re.findall(r"\b(?:INSERT|UPDATE|DELETE|MERGE|SELECT)\b[^;]*;", cuerpo, re.I)
    usos = sorted({f for s in sentencias for f in privadas if re.search(rf"\b{f}\s*\(", s, re.I)})
    caso("Oracle: ninguna función privada del paquete dentro de una sentencia SQL (PLS-00231)",
         len(privadas) > 0 and len(sentencias) > 0 and not usos,
         f" (privadas: {', '.join(sorted(privadas))}; usadas en SQL: {', '.join(usos) or 'ninguna'})")


def sustituir(sql, **valores):
    for nombre, valor in valores.items():
        sql = re.sub(rf"\b{nombre}\b", str(valor), sql)
    return sql.rstrip(";")


# ---------------------------------------------------------------------------
# Base de datos ficticia
# ---------------------------------------------------------------------------

def tabla_csv(con, nombre, ruta, columnas):
    with open(ruta, encoding="utf-8", newline="") as f:
        assert next(csv.reader(f)) == [c for c, _ in columnas], f"columnas de {ruta}"
    tipos = ", ".join(f"'{c}': '{t}'" for c, t in columnas)
    ruta_sql = str(ruta).replace("'", "''")
    con.execute(f"CREATE TABLE {nombre} AS SELECT * FROM read_csv('{ruta_sql}', header = true, "
                f"columns = {{{tipos}}}, nullstr = '', auto_detect = false)")


def cargar(gen, ent):
    con = duckdb.connect()
    for esquema in ("carto", "decl", "verdad", "aud"):
        con.execute(f"CREATE SCHEMA {esquema}")
    con.execute("CREATE TABLE dual AS SELECT 'X' AS dummy")
    con.execute("CREATE MACRO nvl(a, b) AS coalesce(a, b)")

    tabla_csv(con, "rec_csv", ent / "recintos.csv",
              [("dn_oid", "BIGINT"), ("provincia", "INT"), ("municipio", "INT"),
               ("agregado", "INT"), ("zona", "INT"), ("poligono", "INT"), ("parcela", "INT"),
               ("recinto", "INT"), ("uso_sigpac", "VARCHAR"), ("clase", "VARCHAR"),
               ("grupo", "VARCHAR"), ("region", "INT"), ("csp", "INT"), ("sup_geom", "DOUBLE"),
               ("sup_referencia", "DOUBLE")])
    tabla_csv(con, "parc_csv", ent / "parcelas.csv",
              [("provincia", "INT"), ("municipio", "INT"), ("agregado", "INT"), ("zona", "INT"),
               ("poligono", "INT"), ("parcela", "INT"), ("max_recinto", "INT")])
    con.execute("CREATE TABLE carto.uso_sigpac AS "
                "SELECT DISTINCT uso_sigpac AS uso, clase, grupo FROM rec_csv")
    # Recintos auditables del CSV y, en las parcelas cuyo máximo es mayor,
    # recintos no auditables con los números que faltan.
    con.execute("""CREATE TABLE carto.recinto AS
                   SELECT 2025 AS campana, dn_oid, provincia, municipio, agregado, zona,
                          poligono, parcela, recinto, uso_sigpac, region, csp, sup_geom,
                          'POLIGONO ' || dn_oid AS geom, TRUE AS auditable
                     FROM rec_csv""")
    con.execute("""INSERT INTO carto.recinto
                   SELECT 2025, 9000000000 + row_number() OVER (), p.provincia, p.municipio,
                          p.agregado, p.zona, p.poligono, p.parcela, n.numero, 'ED', NULL, NULL,
                          100.0, 'POLIGONO NO AUDITABLE', FALSE
                     FROM parc_csv p
                     JOIN (SELECT provincia, municipio, agregado, zona, poligono, parcela,
                                  MAX(recinto) AS m
                             FROM rec_csv GROUP BY ALL) a
                    USING (provincia, municipio, agregado, zona, poligono, parcela)
                    CROSS JOIN LATERAL (SELECT unnest(range(a.m + 1, p.max_recinto + 1)) AS numero) n
                    WHERE p.max_recinto > a.m""")
    con.execute("""CREATE VIEW carto.recinto_auditable AS
                   SELECT r.*, CASE WHEN r.csp IS NULL THEN r.sup_geom
                                    ELSE r.sup_geom * r.csp / 100 END AS sup_referencia
                     FROM carto.recinto r WHERE r.auditable""")
    con.execute("""CREATE TABLE aud.compatibilidad AS
                   SELECT u.uso, g.grupo AS grupo_declarado
                     FROM carto.uso_sigpac u
                    CROSS JOIN (VALUES ('TC'), ('CP'), ('PT')) g(grupo)
                    WHERE u.clase IN ('AGRICOLA', 'OTROS')""")

    tabla_csv(con, "decl.importe_unitario", gen / "importes_unitarios.csv",
              [("campana", "INT"), ("region", "INT"), ("importe_ha", "DECIMAL(10,2)")])
    tabla_csv(con, "decl.solicitante", gen / "solicitantes.csv",
              [("id_solicitante", "VARCHAR"), ("provincia", "INT"), ("municipio", "INT")])
    tabla_csv(con, "decl.solicitud", gen / "solicitudes.csv",
              [("campana", "INT"), ("id_solicitud", "BIGINT"), ("id_solicitante", "VARCHAR")])
    tabla_csv(con, "decl.linea", gen / "lineas.csv",
              [("campana", "INT"), ("id_linea", "BIGINT"), ("id_solicitud", "BIGINT"),
               ("provincia", "INT"), ("municipio", "INT"), ("agregado", "INT"), ("zona", "INT"),
               ("poligono", "INT"), ("parcela", "INT"), ("recinto", "INT"),
               ("grupo_declarado", "VARCHAR"), ("sup_declarada_ha", "DECIMAL(10,4)")])
    tabla_csv(con, "decl.pago", gen / "pagos.csv",
              [("campana", "INT"), ("id_pago", "BIGINT"), ("id_linea", "BIGINT"),
               ("importe", "DECIMAL(12,2)")])
    con.execute(f"""CREATE TABLE decl.carga AS
                    SELECT {GENERACION} AS id_generacion, 'COMPLETA' AS estado,
                           now() AS inicio, now() AS fin""")
    tabla_csv(con, "verdad.etiqueta_csv", gen / "etiquetas.csv",
              [("n", "BIGINT"), ("clase", "VARCHAR"), ("campana", "INT"), ("id_linea", "BIGINT"),
               ("dn_oid", "BIGINT"), ("magnitud", "DOUBLE")])
    con.execute(f"CREATE TABLE verdad.etiqueta AS SELECT {GENERACION} AS id_generacion, * "
                "FROM verdad.etiqueta_csv")

    con.execute("CREATE TABLE aud.vinculo (campana INT, id_linea BIGINT, dn_oid BIGINT)")
    con.execute("""CREATE TABLE aud.ejecucion (id_ejecucion INT, id_generacion INT,
                   tipo_tolerancia VARCHAR, tolerancia DOUBLE, version_auditoria VARCHAR,
                   estado VARCHAR, inicio TIMESTAMPTZ, fin TIMESTAMPTZ, mensaje VARCHAR)""")
    con.execute("""CREATE TABLE aud.alerta (id_ejecucion INT, n_alerta INT, tipo VARCHAR,
                   campana INT, id_linea BIGINT, dn_oid BIGINT, exceso DOUBLE,
                   importe DECIMAL(12,2))""")

    for v in vistas():
        con.execute(v)
    for v in vistas_materializadas():
        con.execute(v)
    return con


# ---------------------------------------------------------------------------
# Ejecución de la auditoría con las sentencias del paquete
# ---------------------------------------------------------------------------

def auditar(con, id_ejecucion, tipo, tol):
    vinculo, alertas, no_aud = reglas()
    con.execute("DELETE FROM aud.vinculo")
    con.execute("INSERT INTO aud.ejecucion VALUES (?, ?, ?, ?, '1.0', 'COMPLETA', now(), now(), '')",
                [id_ejecucion, GENERACION, tipo, float(tol)])
    vinculos = con.execute(vinculo.rstrip(";")).fetchone()[0]
    n = 0
    cuentas = {}
    for clase, sql in zip(("T1", "T2", "T3", "T4"), alertas):
        filas = con.execute(sustituir(sql, v_id=id_ejecucion, v_n=n, v_tipo=f"'{tipo}'",
                                      v_tol=tol)).fetchone()[0]
        cuentas[clase] = filas
        n += filas
    no_auditadas = con.execute(no_aud).fetchone()[0]
    return vinculos, cuentas, no_auditadas


def alertas_sql(con, id_ejecucion):
    filas = con.execute("SELECT n_alerta, tipo, id_linea, dn_oid, exceso FROM aud.alerta "
                        "WHERE id_ejecucion = ? ORDER BY n_alerta", [id_ejecucion]).fetchall()
    return filas


# ---------------------------------------------------------------------------
# Cálculo independiente en Python
# ---------------------------------------------------------------------------

def leer(ruta):
    with open(ruta, encoding="utf-8", newline="") as f:
        return list(csv.DictReader(f))


def datos(con):
    """Líneas y recintos tal como están en la base (incluidas alteraciones)."""
    recintos = {}
    for (dn, prov, mun, agr, zona, pol, parc, rec, uso, clase, csp, geom_sup,
         auditable) in con.execute(
            """SELECT r.dn_oid, r.provincia, r.municipio, r.agregado, r.zona, r.poligono,
                      r.parcela, r.recinto, r.uso_sigpac, u.clase, r.csp, r.sup_geom,
                      r.auditable
                 FROM carto.recinto r JOIN carto.uso_sigpac u ON u.uso = r.uso_sigpac""").fetchall():
        s_ref = geom_sup if csp is None else geom_sup * csp / 100
        recintos[(prov, mun, agr, zona, pol, parc, rec)] = (dn, s_ref, clase, auditable)
    lineas = con.execute("""SELECT id_linea, provincia, municipio, agregado, zona, poligono,
                                   parcela, recinto, sup_declarada_ha
                              FROM decl.linea""").fetchall()
    return recintos, lineas


def esperado(recintos, lineas, tipo, tol):
    factor = float(Decimal(1) + Decimal(str(tol)))   # como el literal decimal de la consulta

    def umbral(s_ref):
        return s_ref * factor if tipo == "RELATIVA" else s_ref + float(tol)

    alertas = {"T1": set(), "T2": set(), "T3": set(), "T4": set()}
    por_recinto = defaultdict(list)
    no_auditadas = 0
    for id_linea, *ref, ha in lineas:
        x = recintos.get(tuple(ref))
        if x is None:
            alertas["T1"].add(id_linea)
            continue
        dn, s_ref, clase, auditable = x
        if not auditable:
            no_auditadas += 1
            continue
        m2 = int(ha * 10000)
        if m2 > umbral(s_ref):
            alertas["T2"].add(id_linea)
        if clase not in ("AGRICOLA", "OTROS"):
            alertas["T4"].add(id_linea)
        por_recinto[dn].append((m2, s_ref))
    for dn, ls in por_recinto.items():
        s_ref = ls[0][1]
        if len(ls) >= 2 and sum(m for m, _ in ls) > umbral(s_ref) and max(m for m, _ in ls) <= umbral(s_ref):
            alertas["T3"].add(dn)
    return alertas, no_auditadas


def etiquetas(con):
    """Anomalías sembradas y controles, por clase."""
    salida = defaultdict(set)
    for clase, id_linea, dn in con.execute(
            "SELECT clase, id_linea, dn_oid FROM verdad.etiqueta").fetchall():
        salida[clase].add(dn if clase in ("T3", "C2") else id_linea)
    return salida


def conjuntos(filas):
    salida = {"T1": set(), "T2": set(), "T3": set(), "T4": set()}
    for _, tipo, id_linea, dn, _ in filas:
        salida[tipo].add(dn if tipo == "T3" else id_linea)
    return salida


# ---------------------------------------------------------------------------
# Pruebas
# ---------------------------------------------------------------------------

def main():
    args = [Path(a) for a in sys.argv[1:]]
    pares = list(zip(args[0::2], args[1::2]))
    ok = []

    def caso(nombre, condicion, detalle=""):
        ok.append(bool(condicion))
        print(f"{'correcto' if condicion else 'ERROR   '}  {nombre}{detalle}")

    print("--- restricciones de Oracle")
    comprobar_oracle(caso)
    metricas_sql = consulta_metricas()

    for gen, ent in pares:
        p = json.loads((gen / "parametros.json").read_text(encoding="utf-8"))
        nombre = f"{gen.name} ({p['magnitud']}, {p['frecuencia']})"
        print(f"--- {nombre}")
        con = cargar(gen, ent)
        recintos, lineas = datos(con)
        sembradas = etiquetas(con)
        id_ej = 0
        for tipo, tol in (("RELATIVA", "0.02"), ("RELATIVA", "0"), ("RELATIVA", "0.005"),
                          ("RELATIVA", "0.01"), ("RELATIVA", "0.05"), ("ABSOLUTA", "1000")):
            id_ej += 1
            vinculos, cuentas, no_aud = auditar(con, id_ej, tipo, tol)
            filas = alertas_sql(con, id_ej)
            obtenidas = conjuntos(filas)
            previstas, no_aud_previstas = esperado(recintos, lineas, tipo, tol)
            caso(f"{tipo} {tol}: alertas iguales al cálculo independiente",
                 obtenidas == previstas and no_aud == no_aud_previstas,
                 f" ({', '.join(f'{k} {len(v)}' for k, v in obtenidas.items())})")
            caso(f"{tipo} {tol}: numeración 1..N por tipo y clave",
                 [f[0] for f in filas] == list(range(1, len(filas) + 1))
                 and [f[1] for f in filas] == sorted(f[1] for f in filas))
            if tol == "0.02":
                caso("nominal: alertas = anomalías sembradas en los cuatro tipos",
                     all(obtenidas[t] == sembradas[t] for t in ("T1", "T2", "T3", "T4")))
                m = con.execute(sustituir(metricas_sql.replace("&id_ejecucion", str(id_ej)))).fetchall()
                caso("nominal: evaluar_auditoria.sql da P = R = F1 = 1 y ningún FP ni FN",
                     len(m) == 4 and all(r[2] == 0 and r[3] == 0 and r[4] == 1 and r[5] == 1
                                         and r[6] == 1 for r in m), f" ({m})")
                exceso = {f[2] if f[1] != "T3" else f[3]: f[4] for f in filas if f[1] in ("T2", "T3")}
                magnitud = dict(con.execute(
                    "SELECT CASE WHEN clase = 'T3' THEN dn_oid ELSE id_linea END, magnitud "
                    "FROM verdad.etiqueta WHERE clase IN ('T2', 'T3')").fetchall())
                caso("nominal: exceso de T2 y T3 igual a la magnitud sembrada (1E-9)",
                     all(abs(exceso[k] - magnitud[k]) < 1e-9 for k in magnitud))
                # Visor y resúmenes
                mv = con.execute("SELECT COUNT(*), COUNT(DISTINCT id_alerta) FROM aud.mv_alerta").fetchone()
                t1 = con.execute("SELECT COUNT(*) FROM aud.mv_alerta_t1").fetchone()[0]
                ocu = con.execute("SELECT COUNT(*), COUNT(DISTINCT dn_oid), MAX(id_generacion) "
                                  "FROM aud.mv_ocupacion").fetchone()
                recintos_con_lineas = len({recintos[tuple(r)][0] for _, *r, _ in lineas
                                           if tuple(r) in recintos and recintos[tuple(r)][3]})
                caso("nominal: MV_ALERTA = T2 + T3 + T4 y MV_ALERTA_T1 = T1, con identificador único",
                     mv[0] == mv[1] == cuentas["T2"] + cuentas["T3"] + cuentas["T4"]
                     and t1 == cuentas["T1"])
                caso("nominal: MV_OCUPACION, un recinto auditable con líneas por fila",
                     ocu[0] == ocu[1] == recintos_con_lineas and ocu[2] == GENERACION)
                resumen = con.execute("""SELECT SUM(lineas), SUM(alertas_t1), SUM(alertas_t2),
                                                SUM(alertas_t3), SUM(alertas_t4),
                                                SUM(lineas_con_alerta)
                                           FROM aud.resumen_provincia""").fetchone()
                afectadas = set(obtenidas["T1"]) | obtenidas["T2"] | obtenidas["T4"]
                lineas_t3 = {l for l, *r, _ in lineas if tuple(r) in recintos
                             and recintos[tuple(r)][0] in obtenidas["T3"]}
                caso("nominal: RESUMEN_PROVINCIA cuadra con las líneas y las alertas",
                     resumen == (len(lineas), cuentas["T1"], cuentas["T2"], cuentas["T3"],
                                 cuentas["T4"], len(afectadas | lineas_t3)), f" ({resumen})")
            if tol == "0":
                caso("tolerancia 0: T2 = T2 + C1 y T3 = T3 + C2 sembrados",
                     obtenidas["T2"] == sembradas["T2"] | sembradas["C1"]
                     and obtenidas["T3"] == sembradas["T3"] | sembradas["C2"])
        # Reproducibilidad: misma tolerancia, mismas alertas.
        id_ej += 1
        auditar(con, id_ej, "RELATIVA", "0.02")
        a1 = [f for f in alertas_sql(con, 1)]
        a2 = [f for f in alertas_sql(con, id_ej)]
        caso("dos ejecuciones nominales dan alertas idénticas", a1 == a2)

        # D6: una línea normal pasa a citar un recinto no auditable de su parcela.
        fila = con.execute("""
            SELECT l.id_linea, n.recinto
              FROM decl.linea l
              JOIN carto.recinto r USING (provincia, municipio, agregado, zona, poligono,
                                          parcela, recinto)
              JOIN carto.recinto n
                ON (n.provincia, n.municipio, n.agregado, n.zona, n.poligono, n.parcela) =
                   (l.provincia, l.municipio, l.agregado, l.zona, l.poligono, l.parcela)
               AND NOT n.auditable
             WHERE NOT EXISTS (SELECT 1 FROM verdad.etiqueta e WHERE e.dn_oid = r.dn_oid)
             ORDER BY l.id_linea LIMIT 1""").fetchone()
        con.execute("UPDATE decl.linea SET recinto = ? WHERE id_linea = ?", [fila[1], fila[0]])
        recintos, lineas = datos(con)
        id_ej += 1
        vinculos, cuentas, no_aud = auditar(con, id_ej, "RELATIVA", "0.02")
        obtenidas = conjuntos(alertas_sql(con, id_ej))
        vinculada = con.execute("SELECT COUNT(*) FROM aud.vinculo WHERE id_linea = ?",
                                [fila[0]]).fetchone()[0]
        caso("D6: línea sobre un recinto no auditable, vinculada, sin alertas y no auditada",
             vinculada == 1 and no_aud == 1
             and all(fila[0] not in obtenidas[t] for t in ("T1", "T2", "T4"))
             and all(obtenidas[t] == sembradas[t] for t in ("T1", "T2", "T3", "T4")))
        no_aud_vista = con.execute("SELECT SUM(lineas) FROM aud.recinto_no_auditable").fetchone()[0]
        caso("D6: RECINTO_NO_AUDITABLE cuenta esa línea", no_aud_vista == 1)

        # evaluar_tolerancias.sql, sobre todas las ejecuciones anteriores.
        tol = consultas_tolerancias()
        filas = con.execute(sustituir(tol["metricas"])).fetchall()
        por_tipo = {(f[0], f[3]): tuple(f[4:]) for f in filas if f[3] != "Total"}
        totales = {f[0]: tuple(f[4:]) for f in filas if f[3] == "Total"}
        individual = {}
        for i in range(1, id_ej + 1):
            for r in con.execute(sustituir(metricas_sql.replace("&id_ejecucion", str(i)))).fetchall():
                individual[(i, r[0])] = tuple(r[1:])
        caso("evaluar_tolerancias.sql: por ejecución y tipo, igual que evaluar_auditoria.sql",
             por_tipo == individual and len(por_tipo) == 4 * id_ej, f" ({id_ej} ejecuciones)")
        caso("evaluar_tolerancias.sql: el total de cada ejecución suma sus cuatro tipos",
             len(totales) == id_ej and all(
                 totales[i][:3] == tuple(sum(por_tipo[(i, t)][k] for t in ("T1", "T2", "T3", "T4"))
                                         for k in range(3)) for i in totales))
        fp = defaultdict(int)
        for f in con.execute(sustituir(tol["origen"])).fetchall():
            fp[(f[0], f[3])] += f[5]
        fn = {(f[0], f[3]): f[4] for f in con.execute(sustituir(tol["fn"])).fetchall()}
        caso("evaluar_tolerancias.sql: el origen de los FP y los FN cuadran con la métrica",
             all(fp.get(k, 0) == v[1] and fn.get(k, 0) == v[2] for k, v in por_tipo.items())
             and sum(fp.values()) > 0 and sum(fn.values()) > 0,
             f" (FP {sum(fp.values())}, FN {sum(fn.values())})")
        con.close()

    print(f"{sum(ok)} de {len(ok)} comprobaciones correctas.")
    sys.exit(0 if all(ok) else 1)


if __name__ == "__main__":
    main()
