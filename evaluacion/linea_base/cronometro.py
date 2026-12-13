# Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
# Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
# Copyright (c) 2026 Juan José Mora Villalón
# SPDX-License-Identifier: MIT

"""Cronómetro por pasos para el OE6 (PROTOCOLO.md, apartados 7 y 9).

Muestra cada paso del protocolo y registra la hora a la que empieza y
termina, pulsando Intro. Cada paso se escribe en el registro en cuanto
termina, de modo que una interrupción no pierde lo ya registrado.

Flujos:
  linea_base  pasos L1 a L24 (pasos_linea_base.csv);
  propuesto   pasos P1 y P2 (pasos_propuesto.csv);
  real        modo libre, para el contraste con análisis reales: solo
              numera los pasos y anota sus tiempos, sin ninguna descripción.

Al terminar un paso:
  Intro  el paso queda hecho;
  r      el paso se repite por un error: queda registrado como repetido y
         vuelve a empezar (la repetición cuenta como un paso manual más);
  n      añade una nota genérica, sin ningún dato del contenido, y sigue
         esperando el final del paso.
En el modo libre, «f» al empezar un paso termina el análisis.

Uso, desde PowerShell, en la carpeta raíz del repositorio:
    python evaluacion\\linea_base\\cronometro.py linea_base 1
    python evaluacion\\linea_base\\cronometro.py propuesto 1
    python evaluacion\\linea_base\\cronometro.py real 1

Registro: evaluacion/resultados/linea_base/tiempos.csv (opción --registro),
con punto y coma, punto decimal, UTF-8 y fin de línea LF. Las horas son
locales, en ISO 8601 con su desplazamiento; la duración de cada paso se mide
con un reloj monótono. Una repetición ya registrada no se vuelve a registrar
salvo con --forzar; entonces se distingue por la columna «sesion». El
resumen (evaluar_linea_base.py tiempos) usa la última sesión que empieza por
el primer paso del flujo, unida a las que la continúan: las reanudadas con
--forzar y --pasos desde un paso posterior, tras un corte.

Segunda versión (13/12/2026): solo cambia este comentario, por la segunda
versión de evaluar_linea_base.py.
Primera versión (10/12/2026).
"""
import argparse
import csv
import sys
import time
from datetime import datetime
from pathlib import Path

CARPETA = Path(__file__).resolve().parent
REGISTRO = CARPETA.parent / "resultados" / "linea_base" / "tiempos.csv"
PASOS = {"linea_base": CARPETA / "pasos_linea_base.csv",
         "propuesto": CARPETA / "pasos_propuesto.csv"}
COLUMNAS = ("flujo", "repeticion", "sesion", "orden", "paso", "intento", "cuenta",
            "resultado", "inicio", "fin", "segundos", "nota", "descripcion")


class Fin(Exception):
    """La entrada terminó antes que el protocolo (Ctrl+Z, Ctrl+C o fin de fichero)."""


def leer_pasos(ruta):
    with open(ruta, encoding="utf-8", newline="") as f:
        filas = list(csv.DictReader(f, delimiter=";"))
    pasos = [(fila["codigo"].strip(), int(fila["cuenta"]), fila["descripcion"].strip())
             for fila in filas]
    if not pasos or len({p[0] for p in pasos}) != len(pasos):
        raise SystemExit(f"Lista de pasos vacía o con códigos repetidos: {ruta}")
    return pasos


def ahora():
    return datetime.now().astimezone().isoformat(timespec="milliseconds")


def entrada(texto):
    try:
        return input(texto)
    except (EOFError, KeyboardInterrupt):
        raise Fin from None


class Registro:
    def __init__(self, ruta, flujo, repeticion, forzar):
        self.ruta = Path(ruta)
        self.flujo = flujo
        self.repeticion = repeticion
        self.sesion = ahora()
        self.orden = 0
        self.ruta.parent.mkdir(parents=True, exist_ok=True)
        nuevo = not self.ruta.exists() or self.ruta.stat().st_size == 0
        if not nuevo:
            with open(self.ruta, encoding="utf-8", newline="") as f:
                lector = csv.DictReader(f, delimiter=";")
                if tuple(lector.fieldnames or ()) != COLUMNAS:
                    raise SystemExit(f"El registro {self.ruta} no tiene las columnas esperadas.")
                previas = {(fila["flujo"], fila["repeticion"]) for fila in lector}
            if (flujo, str(repeticion)) in previas and not forzar:
                raise SystemExit(f"La repetición {repeticion} de «{flujo}» ya está en el "
                                 f"registro. Use --forzar para registrarla otra vez.")
        self.fichero = open(self.ruta, "a", encoding="utf-8", newline="")
        self.escritor = csv.writer(self.fichero, delimiter=";", lineterminator="\n")
        if nuevo:
            self.escritor.writerow(COLUMNAS)
            self.fichero.flush()

    def escribir(self, paso, intento, cuenta, resultado, inicio, fin, segundos, nota,
                 descripcion):
        self.orden += 1
        self.escritor.writerow((self.flujo, self.repeticion, self.sesion, self.orden, paso,
                                intento, cuenta, resultado, inicio, fin, f"{segundos:.3f}",
                                nota, descripcion))
        self.fichero.flush()

    def cerrar(self):
        self.fichero.close()


def cronometrar_paso(registro, codigo, cuenta, descripcion, primero, libre=False):
    """Cronometra un paso hasta que queda hecho y devuelve el número de intentos.
    En el modo libre, «f» al empezar termina el análisis y devuelve 0."""
    intento = 1
    while True:
        etiqueta = f"[{codigo}] {descripcion}" if descripcion else f"[paso {codigo}]"
        print(f"\n{etiqueta}" + (f" (intento {intento})" if intento > 1 else ""))
        if primero and intento == 1:
            print("   El tiempo de ciclo empieza al pulsar Intro.")
        if libre and intento == 1:
            if entrada("   Intro para EMPEZAR (f: fin del análisis)> ").strip().lower() == "f":
                return 0
        else:
            entrada("   Intro para EMPEZAR> ")
        inicio, t0 = ahora(), time.perf_counter()
        notas = []
        while True:
            r = entrada("   Intro al TERMINAR (r: repetir por un error; n: nota)> ").strip().lower()
            if r == "n":
                notas.append(entrada("   Nota (genérica, sin datos del contenido): ").strip())
                continue
            if r in ("", "r"):
                break
            print("   Respuesta no válida: Intro, r o n.")
        fin, t1 = ahora(), time.perf_counter()
        resultado = "repetido" if r == "r" else "hecho"
        registro.escribir(codigo, intento, cuenta, resultado, inicio, fin, t1 - t0,
                          " | ".join(n for n in notas if n), descripcion)
        print(f"   {resultado}: {t1 - t0:.1f} s")
        if resultado == "hecho":
            return intento
        intento += 1
        primero = False


def main():
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    p.add_argument("flujo", choices=("linea_base", "propuesto", "real"))
    p.add_argument("repeticion", type=int, help="número de la repetición o del análisis real")
    p.add_argument("--registro", default=str(REGISTRO))
    p.add_argument("--pasos", help="lista de pasos (por defecto, la del flujo)")
    p.add_argument("--forzar", action="store_true",
                   help="registrar otra vez una repetición ya registrada")
    a = p.parse_args()
    if a.repeticion < 1:
        p.error("la repetición empieza en 1")

    registro = Registro(a.registro, a.flujo, a.repeticion, a.forzar)
    print(f"Cronómetro del OE6: {a.flujo}, repetición {a.repeticion}. Registro: {registro.ruta}")
    t_inicio = time.perf_counter()
    manuales = repetidos = 0
    try:
        if a.flujo == "real":
            print("Modo libre: Intro al empezar y al terminar cada paso manual; "
                  "f al empezar un paso para terminar el análisis.")
            n = 0
            while True:
                intentos = cronometrar_paso(registro, str(n + 1), 1, "", n == 0, libre=True)
                if intentos == 0:
                    break
                n += 1
                manuales += intentos
                repetidos += intentos - 1
        else:
            pasos = leer_pasos(a.pasos or PASOS[a.flujo])
            for i, (codigo, cuenta, descripcion) in enumerate(pasos):
                intentos = cronometrar_paso(registro, codigo, cuenta, descripcion, i == 0)
                manuales += intentos * cuenta
                repetidos += intentos - 1
    except Fin:
        registro.cerrar()
        print("\nInterrumpido: queda registrado lo terminado hasta ahora.", file=sys.stderr)
        return 2
    registro.cerrar()
    print(f"\nTerminado: {manuales} pasos manuales ({repetidos} repetidos por error), "
          f"{time.perf_counter() - t_inicio:.1f} s desde que se lanzó el cronómetro. "
          "El tiempo de ciclo lo calcula evaluar_linea_base.py tiempos.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
