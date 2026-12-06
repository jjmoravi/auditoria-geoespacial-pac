# Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
# Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
# Copyright (c) 2026 Juan José Mora Villalón
# SPDX-License-Identifier: MIT

"""Crea recintos.csv y parcelas.csv ficticios, con la estructura de
CARTO.RECINTO_AUDITABLE, para probar el generador sin base de datos.

No son datos reales: usos, superficies, CSP y regiones se sortean.
Uso: python crear_datos_prueba.py CARPETA [--recintos 60000] [--semilla 7]
"""
import argparse
import csv
import random
from pathlib import Path

TC = ["IV", "TA", "TH"]
CP = ["OP", "CF", "CI", "CS", "CV", "FF", "FL", "FS", "FV", "FY", "OC", "OF", "OV", "VF", "VI", "VO"]
PT = ["PA", "PR", "PS"]
NO_AGR = ["AG", "CA", "ED", "FO", "MT", "IM", "ZU", "EP"]
OTROS = ["ZC", "ZV"]
REGIONES = [2, 3, 4, 6, 7, 8, 9, 11, 12, 13, 14, 15, 16]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("carpeta")
    ap.add_argument("--recintos", type=int, default=60000)
    ap.add_argument("--semilla", type=int, default=7)
    a = ap.parse_args()
    rnd = random.Random(a.semilla)
    carpeta = Path(a.carpeta)
    carpeta.mkdir(parents=True, exist_ok=True)

    filas, parcelas = [], []
    vistas = set()
    dn_oid = 1470000000
    n = 0
    provincias = [14, 41]
    while n < a.recintos:
        prov = provincias[n * 2 // a.recintos]
        mun = 1 + rnd.randrange(25)
        pol = 1 + rnd.randrange(60)
        parc = 1 + rnd.randrange(400)
        k = 1 + rnd.randrange(6)
        # Algunas parcelas tienen además recintos no auditables, con número
        # mayor que los auditables: el máximo de la parcela debe tenerlos en
        # cuenta.
        extra = rnd.randrange(3) if rnd.random() < 0.05 else 0
        clave = (prov, mun, 0, 0, pol, parc)
        if clave in vistas:
            continue
        vistas.add(clave)
        parcelas.append((*clave, k + extra))
        for rec in range(1, k + 1):
            dn_oid += 1 + rnd.randrange(50)
            u = rnd.random()
            if u < 0.70:
                g = rnd.random()
                grupo = "TC" if g < 0.5 else ("CP" if g < 0.8 else "PT")
                uso = rnd.choice({"TC": TC, "CP": CP, "PT": PT}[grupo])
                clase = "AGRICOLA"
            elif u < 0.95:
                uso, clase, grupo = rnd.choice(NO_AGR), "NO_AGRICOLA", ""
            else:
                uso, clase, grupo = rnd.choice(OTROS), "OTROS", ""
            # Solo sumas y productos, correctamente redondeados según IEEE 754:
            # una potencia o un logaritmo dependerían de la biblioteca
            # matemática de cada plataforma, y los ficheros podrían diferir.
            if rnd.random() < 0.01:
                sup_geom = rnd.uniform(0.05, 1.5)          # astillas y recintos diminutos
            else:
                u = rnd.random()
                sup_geom = 5.0 + 199995.0 * (u * u * u * u)  # de 5 m² a 20 ha, sesgada a pequeños
            sup_geom = round(sup_geom, 6)
            if grupo == "PT" and rnd.random() < 0.7:
                csp = rnd.randrange(10, 100)
            elif rnd.random() < 0.05:
                csp = 100
            else:
                csp = None
            sup_ref = sup_geom if csp is None else sup_geom * csp / 100
            region = None if rnd.random() < 0.37 else rnd.choice(REGIONES)
            filas.append((dn_oid, prov, mun, 0, 0, pol, parc, rec, uso, clase, grupo,
                          "" if region is None else region, "" if csp is None else csp,
                          repr(sup_geom), repr(sup_ref)))
            n += 1
    rnd.shuffle(filas)  # el generador debe ordenar por dn_oid
    with open(carpeta / "recintos.csv", "w", encoding="utf-8", newline="") as f:
        w = csv.writer(f, lineterminator="\n")
        w.writerow(("dn_oid", "provincia", "municipio", "agregado", "zona", "poligono",
                    "parcela", "recinto", "uso_sigpac", "clase", "grupo", "region", "csp",
                    "sup_geom", "sup_referencia"))
        w.writerows(filas)
    with open(carpeta / "parcelas.csv", "w", encoding="utf-8", newline="") as f:
        w = csv.writer(f, lineterminator="\n")
        w.writerow(("provincia", "municipio", "agregado", "zona", "poligono", "parcela", "max_recinto"))
        w.writerows(parcelas)
    print(f"{len(filas)} recintos y {len(parcelas)} parcelas en {carpeta}")


if __name__ == "__main__":
    main()
