# Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
# Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
# Copyright (c) 2026 Juan José Mora Villalón
# SPDX-License-Identifier: MIT

"""Comprueba, de forma independiente del generador, que una generación
cumple las reglas del apartado 4.5 a partir de sus ficheros y de los recintos
de entrada (recintos.csv y parcelas.csv). Para las pruebas sin base de datos;
en la base, lo mismo lo hace comprobar_generacion.sql.

Uso: python verificar_generacion.py CARPETA_GENERACION CARPETA_ENTRADA
"""
import csv
import hashlib
import json
import math
import re
import sys
from collections import Counter, defaultdict
from decimal import ROUND_HALF_UP, Decimal
from pathlib import Path


def leer(ruta):
    with open(ruta, encoding="utf-8", newline="") as f:
        return list(csv.DictReader(f))


def main():
    gen, ent = Path(sys.argv[1]), Path(sys.argv[2])
    fallos = []

    def comprobar(condicion, mensaje):
        if not condicion:
            fallos.append(mensaje)

    # Manifiesto
    for linea in (gen / "manifiesto.sha256").read_text(encoding="utf-8").splitlines():
        sha, nombre = linea.split("  ")
        comprobar(hashlib.sha256((gen / nombre).read_bytes()).hexdigest() == sha,
                  f"SHA-256 de {nombre} distinto del manifiesto")
    for nombre in ("lineas.csv", "etiquetas.csv", "pagos.csv"):
        comprobar(b"\r" not in (gen / nombre).read_bytes(), f"{nombre} contiene CR")

    p = json.loads((gen / "parametros.json").read_text(encoding="utf-8"))
    res = json.loads((gen / "resumen.json").read_text(encoding="utf-8"))
    tau = p["tolerancia"]
    banda = {k: (v[0] * tau, v[1] * tau) for k, v in p["bandas"].items()}
    banda_anom = banda[p["magnitud"]]

    recintos = {}
    por_ref = {}
    for r in leer(ent / "recintos.csv"):
        if int(r["provincia"]) not in p["provincias"]:
            continue
        x = {
            "dn_oid": int(r["dn_oid"]),
            "ref": tuple(int(r[c]) for c in ("provincia", "municipio", "agregado", "zona",
                                             "poligono", "parcela", "recinto")),
            "clase": r["clase"], "grupo": r["grupo"],
            "region": int(r["region"]) if r["region"] else None,
            "csp": float(r["csp"]) if r["csp"] else None,
            "sup_geom": float(r["sup_geom"]), "sup_ref": float(r["sup_referencia"]),
        }
        recintos[x["dn_oid"]] = x
        por_ref[x["ref"]] = x
    maximo = {}
    for r in leer(ent / "parcelas.csv"):
        maximo[tuple(int(r[c]) for c in ("provincia", "municipio", "agregado", "zona",
                                         "poligono", "parcela"))] = int(r["max_recinto"])

    sols = leer(gen / "solicitantes.csv")
    solicitudes = leer(gen / "solicitudes.csv")
    lineas = leer(gen / "lineas.csv")
    pagos = leer(gen / "pagos.csv")
    etiquetas = leer(gen / "etiquetas.csv")
    importes = {int(r["region"]): Decimal(r["importe_ha"]) for r in leer(gen / "importes_unitarios.csv")}

    # Identificadores (RNF2 y asignación secuencial)
    patron = re.compile(r"^SOL[0-9]{7}$")
    comprobar(all(patron.match(s["id_solicitante"]) for s in sols), "identificador con otro formato")
    comprobar([s["id_solicitante"] for s in sols] == [f"SOL{i:07d}" for i in range(1, len(sols) + 1)],
              "solicitantes no secuenciales")
    comprobar([int(s["id_solicitud"]) for s in solicitudes] == list(range(1, len(solicitudes) + 1)),
              "solicitudes no secuenciales")
    comprobar(len({s["id_solicitante"] for s in solicitudes}) == len(solicitudes),
              "más de una solicitud por solicitante")
    comprobar([int(l["id_linea"]) for l in lineas] == list(range(1, len(lineas) + 1)),
              "líneas no secuenciales")
    mun_sol = {i: (int(s["provincia"]), int(s["municipio"])) for i, s in enumerate(sols, start=1)}

    # Líneas
    linea = {}
    for l in lineas:
        ref = tuple(int(l[c]) for c in ("provincia", "municipio", "agregado", "zona",
                                        "poligono", "parcela", "recinto"))
        m2 = int(Decimal(l["sup_declarada_ha"]) * 10000)
        comprobar(Decimal(m2) / 10000 == Decimal(l["sup_declarada_ha"]), "superficie con más de 4 decimales")
        comprobar(m2 >= 1, f"línea {l['id_linea']} con superficie nula")
        linea[int(l["id_linea"])] = {"ref": ref, "m2": m2, "grupo": l["grupo_declarado"],
                                     "sol": int(l["id_solicitud"])}
        comprobar(mun_sol[int(l["id_solicitud"])] == ref[:2],
                  f"línea {l['id_linea']} de un solicitante de otro municipio")

    lineas_de = defaultdict(list)   # dn_oid -> [id_linea]
    t1_lineas = set()
    for e in etiquetas:
        if e["clase"] == "T1":
            t1_lineas.add(int(e["id_linea"]))
    for id_linea, l in linea.items():
        if id_linea in t1_lineas:
            continue
        x = por_ref.get(l["ref"])
        comprobar(x is not None, f"línea {id_linea} cita un recinto inexistente sin ser T1")
        if x:
            lineas_de[x["dn_oid"]].append(id_linea)

    # Etiquetas
    cuenta = Counter(e["clase"] for e in etiquetas)
    for clase in ("T1", "T2", "T3", "T4", "C1", "C2", "C3"):
        comprobar(cuenta[clase] == res["configurado"][clase] == res["generado"][clase],
                  f"{clase}: {cuenta[clase]} etiquetas, configurado {res['configurado'][clase]}")
    n_normales = res["lineas_normales"]
    a = math.floor(p["frecuencia"] * n_normales + 0.5)
    comprobar(sum(cuenta[t] for t in ("T1", "T2", "T3", "T4")) == a, "anomalías ≠ frecuencia × normales")
    comprobar(max(cuenta[t] for t in ("T1", "T2", "T3", "T4"))
              - min(cuenta[t] for t in ("T1", "T2", "T3", "T4")) <= 1, "reparto desigual entre tipos")

    etiquetados = set()
    pastos_t2 = 0
    for e in etiquetas:
        clase = e["clase"]
        mag = float(e["magnitud"]) if e["magnitud"] else None
        if clase == "T1":
            l = linea[int(e["id_linea"])]
            comprobar(e["dn_oid"] == "" and mag is None, "T1 con recinto o magnitud")
            comprobar(l["ref"] not in por_ref, "T1 cita un recinto auditable")
            comprobar(l["ref"][6] > maximo[l["ref"][:6]], "T1 cita un número que existe en la parcela")
            continue
        dn = int(e["dn_oid"])
        x = recintos[dn]
        comprobar(dn not in etiquetados, f"recinto {dn} con dos etiquetas")
        etiquetados.add(dn)
        ls = lineas_de[dn]
        if clase in ("T2", "T4", "C1", "C3"):
            comprobar(ls == [int(e["id_linea"])], f"{clase} {dn}: líneas {ls}")
            m2 = linea[ls[0]]["m2"]
            exceso = m2 / x["sup_ref"] - 1.0
            if clase == "T4":
                comprobar(x["clase"] == "NO_AGRICOLA" and mag is None and m2 <= x["sup_ref"],
                          f"T4 {dn} mal construido")
                comprobar(linea[ls[0]]["grupo"] in ("TC", "CP", "PT"), "T4 sin grupo válido")
                continue
            comprobar(x["clase"] == "AGRICOLA", f"{clase} {dn} no agrícola")
            comprobar(linea[ls[0]]["grupo"] == x["grupo"], f"{clase} {dn} con otro grupo")
            comprobar(abs(exceso - mag) < 1e-9, f"{clase} {dn}: magnitud {mag} ≠ {exceso}")
            if clase == "T2":
                comprobar(banda_anom[0] <= exceso <= banda_anom[1], f"T2 {dn} fuera de banda: {exceso}")
                comprobar(exceso > tau, "T2 sin exceder la tolerancia")
                if x["grupo"] == "PT" and x["csp"] is not None and x["csp"] < 100:
                    pastos_t2 += 1
                    comprobar(m2 <= x["sup_geom"], f"T2 de pastos {dn} por encima de la geométrica")
            elif clase == "C1":
                comprobar(banda["control"][0] <= exceso <= banda["control"][1],
                          f"C1 {dn} fuera de banda: {exceso}")
            else:  # C3
                comprobar(x["grupo"] == "PT" and x["csp"] is not None and x["csp"] < 100,
                          f"C3 {dn} no es de pastos con CSP < 100")
                comprobar(m2 == math.floor(x["sup_ref"]), f"C3 {dn} no declara la referencia")
        else:  # T3, C2
            comprobar(e["id_linea"] == "", f"{clase} etiquetada por línea")
            k = len(ls)
            comprobar(k in (2, 3), f"{clase} {dn} con {k} líneas")
            comprobar(len({linea[i]["sol"] for i in ls}) == k, f"{clase} {dn} con solicitantes repetidos")
            comprobar(all(linea[i]["m2"] <= x["sup_ref"] for i in ls),
                      f"{clase} {dn}: alguna línea excede por sí sola la referencia")
            exceso = sum(linea[i]["m2"] for i in ls) / x["sup_ref"] - 1.0
            comprobar(abs(exceso - mag) < 1e-9, f"{clase} {dn}: magnitud ≠ exceso")
            b = banda_anom if clase == "T3" else banda["control"]
            comprobar(b[0] <= exceso <= b[1], f"{clase} {dn} fuera de banda: {exceso}")
    comprobar(pastos_t2 == res["generado"]["T2_pastos"] == res["configurado"]["T2_pastos"],
              f"T2 en pastos: {pastos_t2}")

    # Líneas normales: recintos sin etiqueta, una línea, sin exceder la referencia
    normales = 0
    for dn, ls in lineas_de.items():
        if dn in etiquetados:
            continue
        x = recintos[dn]
        comprobar(len(ls) == 1, f"recinto normal {dn} con {len(ls)} líneas")
        comprobar(x["clase"] == "AGRICOLA" and x["sup_ref"] >= 1, f"recinto normal {dn} no declarable")
        for i in ls:
            comprobar(linea[i]["m2"] <= x["sup_ref"], f"línea normal {i} excede la referencia")
            comprobar(linea[i]["grupo"] == x["grupo"], f"línea normal {i} con otro grupo")
            normales += 1
    comprobar(normales == n_normales, f"líneas normales: {normales} ≠ {n_normales}")

    # Pagos: uno por línea salvo T1, con el importe de la región
    comprobar(len(pagos) == len(linea) - len(t1_lineas), "número de pagos")
    pagadas = set()
    for i, pg in enumerate(pagos, start=1):
        comprobar(int(pg["id_pago"]) == i, "pagos no secuenciales")
        id_linea = int(pg["id_linea"])
        comprobar(id_linea not in t1_lineas, "pago de una línea T1")
        comprobar(id_linea not in pagadas, "dos pagos para una línea")
        pagadas.add(id_linea)
        x = por_ref[linea[id_linea]["ref"]]
        reg = x["region"] if x["region"] is not None else 0
        esperado = (Decimal(linea[id_linea]["m2"]) * importes[reg] / 10000).quantize(
            Decimal("0.01"), rounding=ROUND_HALF_UP)
        comprobar(Decimal(pg["importe"]) == esperado, f"importe del pago {i}")

    print(f"Comprobaciones: {len(fallos)} fallos.")
    for f in fallos[:30]:
        print("  ", f)
    print(f"Etiquetas por clase: {dict(sorted(cuenta.items()))}; T2 en pastos: {pastos_t2}; "
          f"líneas normales: {normales}; pagos: {len(pagos)}.")
    sys.exit(1 if fallos else 0)


if __name__ == "__main__":
    main()
