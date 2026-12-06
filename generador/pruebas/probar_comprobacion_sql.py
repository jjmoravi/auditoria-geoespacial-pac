# Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
# Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
# Copyright (c) 2026 Juan José Mora Villalón
# SPDX-License-Identifier: MIT

"""Prueba la lógica de comprobar_generacion.sql sin Oracle: carga una
generación y los recintos ficticios en DuckDB, traduce mecánicamente las
funciones propias de Oracle de las consultas 3 y 4 y comprueba que:
  - con la generación tal cual, todos los recuentos son «correcto» y todas
    las reglas dan 0 fallos;
  - con cada alteración deliberada, la regla correspondiente da fallos.
No prueba la sintaxis de Oracle: eso solo puede hacerse en la base.
Uso: python probar_comprobacion_sql.py CARPETA_GENERACION CARPETA_ENTRADA
"""
import csv
import re
import sys
from pathlib import Path

import duckdb

RAIZ = Path(__file__).resolve().parent.parent


def consultas_duckdb():
    """Consultas 3 y 4 del script, traducidas a DuckDB."""
    texto = (RAIZ / "comprobar_generacion.sql").read_text(encoding="utf-8")
    sentencias = [s for s in re.split(r";\s*\n", texto) if re.sub(r"--[^\n]*", "", s).strip()]
    traducidas = []
    for s in sentencias[2:4]:
        s = re.sub(r"JSON_VALUE\(([^,]+), ('[^']+')\s+RETURNING NUMBER\)",
                   r"CAST(json_extract_string(\1, \2) AS DOUBLE)", s)
        s = re.sub(r"JSON_VALUE\(([^,]+), ('[^']+')\)", r"json_extract_string(\1, \2)", s)
        s = re.sub(r"FROM gen,\s+JSON_TABLE\(gen\.parametros, '\$\.provincias\[\*\]'\s+"
                   r"COLUMNS \(provincia NUMBER PATH '\$'\)\) jt",
                   "FROM (SELECT CAST(unnest(from_json(json_extract(gen.parametros, "
                   "'$.provincias'), '[\"INTEGER\"]')) AS INTEGER) AS provincia FROM gen) jt", s)
        s = s.replace("AS NUMBER)", "AS DOUBLE)")
        traducidas.append(s)
    return traducidas


def tabla_csv(con, nombre, ruta, columnas):
    """Crea una tabla con los tipos dados a partir de un CSV con cabecera
    (los campos vacíos pasan a nulos)."""
    with open(ruta, encoding="utf-8", newline="") as f:
        cabecera = next(csv.reader(f))
    assert cabecera == [c for c, _ in columnas], f"columnas de {ruta}"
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
    con.execute("CREATE MACRO regexp_like(a, p) AS regexp_matches(a, p)")
    con.execute("CREATE MACRO to_binary_double(x) AS CAST(x AS DOUBLE)")

    # CARTO: recintos auditables del CSV y, en las parcelas cuyo máximo es
    # mayor, recintos no auditables con los números que faltan.
    tabla_csv(con, "rec_csv", ent / "recintos.csv",
              [("dn_oid", "BIGINT"), ("provincia", "INT"), ("municipio", "INT"),
               ("agregado", "INT"), ("zona", "INT"), ("poligono", "INT"), ("parcela", "INT"),
               ("recinto", "INT"), ("uso_sigpac", "VARCHAR"), ("clase", "VARCHAR"),
               ("grupo", "VARCHAR"), ("region", "INT"), ("csp", "INT"), ("sup_geom", "DOUBLE"),
               ("sup_referencia", "DOUBLE")])
    tabla_csv(con, "parc_csv", ent / "parcelas.csv",
              [("provincia", "INT"), ("municipio", "INT"), ("agregado", "INT"), ("zona", "INT"),
               ("poligono", "INT"), ("parcela", "INT"), ("max_recinto", "INT")])
    con.execute("""CREATE TABLE carto.uso_sigpac AS
                   SELECT DISTINCT uso_sigpac AS uso, clase, grupo FROM rec_csv""")
    con.execute("""CREATE TABLE carto.recinto AS
                   SELECT 2025 AS campana, dn_oid, provincia, municipio, agregado, zona, poligono,
                          parcela, recinto, uso_sigpac, region, csp, sup_geom, TRUE AS auditable
                     FROM rec_csv""")
    con.execute("""INSERT INTO carto.recinto
                   SELECT 2025, 9000000000 + row_number() OVER (), p.provincia, p.municipio,
                          p.agregado, p.zona, p.poligono, p.parcela, n.numero, 'ED', NULL, NULL,
                          100.0, FALSE
                     FROM parc_csv p
                     JOIN (SELECT provincia, municipio, agregado, zona, poligono, parcela,
                                  MAX(recinto) AS m
                             FROM rec_csv GROUP BY ALL) a USING (provincia, municipio, agregado,
                                                                  zona, poligono, parcela)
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
    con.execute("CREATE TABLE aud.vinculo (campana INT, id_linea BIGINT, dn_oid BIGINT)")

    # DECL y VERDAD, desde los ficheros de la generación.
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
    tabla_csv(con, "verdad.etiqueta", gen / "etiquetas.csv",
              [("n", "BIGINT"), ("clase", "VARCHAR"), ("campana", "INT"), ("id_linea", "BIGINT"),
               ("dn_oid", "BIGINT"), ("magnitud", "DOUBLE")])
    con.execute("ALTER TABLE verdad.etiqueta ADD COLUMN id_generacion INT DEFAULT 7")
    con.execute("""CREATE TABLE verdad.generacion (id_generacion INT, semilla BIGINT,
                   parametros VARCHAR, version_generador VARCHAR, sha256 VARCHAR)""")
    parametros = (gen / "parametros.json").read_text(encoding="utf-8")
    con.execute("INSERT INTO verdad.generacion VALUES (7, 1, ?, 'prueba', 'x')", [parametros])
    con.execute("""CREATE TABLE decl.carga AS
                   SELECT 7 AS id_generacion, 'COMPLETA' AS estado,
                          now() AS inicio, now() AS fin""")
    return con


def ejecutar(con, consultas):
    recuentos = con.execute(consultas[0]).fetchall()
    reglas = {fila[0][:2]: fila[1] for fila in con.execute(consultas[1]).fetchall()}
    return recuentos, reglas


def main():
    gen, ent = Path(sys.argv[1]), Path(sys.argv[2])
    consultas = consultas_duckdb()
    ok = []

    def caso(nombre, condicion, detalle=""):
        ok.append(condicion)
        print(f"{'correcto' if condicion else 'ERROR   '}  {nombre}{detalle}")

    # 1. Generación sin alterar.
    con = cargar(gen, ent)
    recuentos, reglas = ejecutar(con, consultas)
    for concepto, esperado, obtenido, resultado in recuentos:
        print(f"    {concepto:45} {esperado!s:>8} {obtenido!s:>8}  {resultado}")
    caso("sin alterar: recuentos correctos",
         all(r[3] in ("correcto", "información") for r in recuentos))
    caso("sin alterar: 37 reglas sin fallos",
         len(reglas) == 37 and all(v == 0 for v in reglas.values()),
         "" if all(v == 0 for v in reglas.values())
         else f" ({ {k: v for k, v in reglas.items() if v} })")
    con.close()

    # 2. Alteraciones: cada una debe hacer fallar las reglas indicadas.
    def linea_de(con, clase):
        return con.execute("SELECT id_linea FROM verdad.etiqueta WHERE clase = ? "
                           "ORDER BY n LIMIT 1", [clase]).fetchone()[0]

    def recinto_de(con, clase):
        return con.execute("SELECT dn_oid FROM verdad.etiqueta WHERE clase = ? "
                           "ORDER BY n LIMIT 1", [clase]).fetchone()[0]

    def normal(con):
        return con.execute("""
            SELECT l.id_linea FROM decl.linea l
              JOIN carto.recinto r USING (provincia, municipio, agregado, zona, poligono,
                                          parcela, recinto)
             WHERE NOT EXISTS (SELECT 1 FROM verdad.etiqueta e WHERE e.dn_oid = r.dn_oid)
             ORDER BY l.id_linea LIMIT 1""").fetchone()[0]

    def otro_municipio(con):
        i = normal(con)
        prov, mun = con.execute("SELECT provincia, municipio FROM decl.linea WHERE id_linea = ?",
                                [i]).fetchone()
        sol = con.execute("""SELECT s.id_solicitud FROM decl.solicitud s
                               JOIN decl.solicitante so USING (id_solicitante)
                              WHERE so.provincia <> ? OR so.municipio <> ?
                              ORDER BY s.id_solicitud LIMIT 1""", [prov, mun]).fetchone()[0]
        con.execute("UPDATE decl.linea SET id_solicitud = ? WHERE id_linea = ?", [sol, i])

    alteraciones = [
        ("carga EN_CURSO", ["01"],
         lambda c: c.execute("UPDATE decl.carga SET estado = 'EN_CURSO', fin = NULL")),
        ("identificador con formato de DNI", ["04", "05"],
         lambda c: (c.execute("UPDATE decl.solicitante SET id_solicitante = '12345678Z' "
                              "WHERE id_solicitante = 'SOL0000001'"),
                    c.execute("UPDATE decl.solicitud SET id_solicitante = '12345678Z' "
                              "WHERE id_solicitante = 'SOL0000001'"))),
        ("línea en otro municipio que su solicitante", ["07"], otro_municipio),
        ("segunda línea en un recinto normal", ["09", "35"],
         lambda c: c.execute("""INSERT INTO decl.linea
                                SELECT campana, 999999, id_solicitud, provincia, municipio,
                                       agregado, zona, poligono, parcela, recinto,
                                       grupo_declarado, sup_declarada_ha
                                  FROM decl.linea WHERE id_linea = ?""", [normal(c)])),
        ("T1 que cita un recinto existente", ["12", "13"],
         lambda c: c.execute("UPDATE decl.linea SET recinto = 1 WHERE id_linea = ?",
                             [linea_de(c, "T1")])),
        ("T2 sin exceso", ["18", "20"],
         lambda c: c.execute("""UPDATE decl.linea l SET sup_declarada_ha =
                                  (SELECT floor(a.sup_referencia) / 10000
                                     FROM carto.recinto_auditable a
                                    WHERE a.dn_oid = ?)
                                WHERE l.id_linea = ?""",
                             [recinto_de(c, "T2"), linea_de(c, "T2")])),
        ("C3 por debajo de la referencia", ["20", "24"],
         lambda c: c.execute("UPDATE decl.linea SET sup_declarada_ha = sup_declarada_ha - 0.0001 "
                             "WHERE id_linea = ?", [linea_de(c, "C3")])),
        ("T4 en recinto agrícola", ["25"],
         lambda c: c.execute("UPDATE carto.recinto SET uso_sigpac = 'TA' WHERE dn_oid = ?",
                             [recinto_de(c, "T4")])),
        ("T3 con una línea menos", ["32", "34"],
         lambda c: (c.execute("""DELETE FROM decl.pago WHERE id_linea IN
                                   (SELECT MIN(l.id_linea) FROM decl.linea l
                                      JOIN carto.recinto r USING (provincia, municipio, agregado,
                                                                  zona, poligono, parcela, recinto)
                                     WHERE r.dn_oid = ?)""", [recinto_de(c, "T3")]),
                    c.execute("""DELETE FROM decl.linea WHERE id_linea IN
                                   (SELECT MIN(l.id_linea) FROM decl.linea l
                                      JOIN carto.recinto r USING (provincia, municipio, agregado,
                                                                  zona, poligono, parcela, recinto)
                                     WHERE r.dn_oid = ?)""", [recinto_de(c, "T3")]))),
        ("pago con un céntimo de más", ["37"],
         lambda c: c.execute("UPDATE decl.pago SET importe = importe + 0.01 WHERE id_pago = 1")),
        ("pago borrado", ["35"],
         lambda c: c.execute("DELETE FROM decl.pago WHERE id_pago = 2")),
        ("T2 sin etiqueta", ["11"],
         lambda c: c.execute("DELETE FROM verdad.etiqueta WHERE id_linea = ?",
                             [linea_de(c, "T2")])),
    ]
    for nombre, esperadas, alterar in alteraciones:
        con = cargar(gen, ent)
        alterar(con)
        recuentos, reglas = ejecutar(con, consultas)
        fallan = sorted(k for k, v in reglas.items() if v)
        distintos = [r[0] for r in recuentos if r[3] == "DISTINTO"]
        caso(f"{nombre}: fallan {', '.join(esperadas)}",
             all(reglas[k] > 0 for k in esperadas),
             f" (fallan {fallan}; recuentos distintos: {distintos})")
        con.close()

    print(f"{sum(ok)} de {len(ok)} comprobaciones correctas.")
    sys.exit(0 if all(ok) else 1)


if __name__ == "__main__":
    main()
