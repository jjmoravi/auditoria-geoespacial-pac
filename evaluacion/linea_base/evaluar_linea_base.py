# Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
# Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
# Copyright (c) 2026 Juan José Mora Villalón
# SPDX-License-Identifier: MIT

"""Evaluación del OE6 (PROTOCOLO.md, apartado 8).

Órdenes:
  comparar  Lee la tabla de resultados de cada repetición de la línea base
            (<carpeta>/rN/resultados.csv) y las alertas de las ejecuciones del
            flujo propuesto (AUD.ALERTA, conectado como AUD). Da el resumen
            SHA-256 del texto canónico de cada una, la concordancia por tipo y
            la lista de discrepancias, con los datos de la base que sirven
            para explicarlas. Con --carto, conectado también como CARTO, añade
            la incidencia geométrica de cada recinto con discrepancia y el
            área de su geometría original en EPSG:25830.
  tiempos   Resume el registro de cronometro.py: pasos manuales y tiempo de
            ciclo de cada repetición, y su mediana y rango por flujo. De cada
            repetición toma su último intento: la última sesión que empieza
            por el primer paso del flujo, unida a las que la continúan, que
            son las reanudadas con --forzar y --pasos desde un paso posterior.
            Las sesiones anteriores a ese intento se descartan.

Texto canónico: la cabecera TIPO;CAMPANA;ID_LINEA;DN_OID y una línea por
alerta, con los nulos como cadena vacía, ordenadas por tipo, campaña, línea
y recinto (el orden de la numeración de la auditoría), con fin de línea LF
y en UTF-8. No incluye el exceso ni el importe, que la línea base calcula en
coma flotante; las diferencias de exceso se informan aparte.

Uso, desde PowerShell, en la carpeta raíz del repositorio:
    $env:AUD_PWD = Read-Host "Contraseña de AUD" -MaskInput
    python evaluacion\\linea_base\\evaluar_linea_base.py comparar --linea-base <trabajo>\\linea_base --ejecuciones 401 402 403
    python evaluacion\\linea_base\\evaluar_linea_base.py tiempos
Con --carto, además: $env:CARTO_PWD = Read-Host "Contraseña de CARTO" -MaskInput
La cadena de conexión se toma de ORA_DSN (por defecto, localhost:1522/FREEPDB1).
Salidas en evaluacion/resultados/linea_base (opción --salida).

Segunda versión (13/12/2026): tiempos une a cada sesión las que la continúan.
La primera tomaba solo la última sesión de cada repetición, y daba por
incompleta una repetición reanudada tras cortar el cronómetro: así ocurrió
con r1 de la línea base, que se cortó durante L10 y se reanudó desde L10.
Además, ordena las sesiones por su hora y no por su texto, añade la columna
sesiones_unidas y escribe el singular cuando corresponde. No cambia ninguna
medida ni la orden comparar.
Primera versión (10/12/2026).
"""
import argparse
import csv
import hashlib
import os
import re
import statistics
import sys
from collections import Counter, defaultdict
from datetime import datetime
from decimal import Decimal, InvalidOperation
from pathlib import Path

CARPETA = Path(__file__).resolve().parent
SALIDA = CARPETA.parent / "resultados" / "linea_base"
REGISTRO = SALIDA / "tiempos.csv"
DSN = os.environ.get("ORA_DSN", "localhost:1522/FREEPDB1")
TIPOS = ("T1", "T2", "T3", "T4")
CABECERA_CANONICA = "TIPO;CAMPANA;ID_LINEA;DN_OID"
LOTE = 500  # identificadores por consulta (IN admite hasta 1.000)
TOLERANCIA_NOMINAL = Decimal("0.02")

SQL_EJECUCION = (
    "SELECT id_ejecucion, id_generacion, tipo_tolerancia, tolerancia,"
    "       version_auditoria, estado"
    "  FROM aud.ejecucion"
    " WHERE id_ejecucion = :id_ejecucion")
SQL_ALERTAS = (
    "SELECT tipo, campana, id_linea, dn_oid, exceso, importe"
    "  FROM aud.alerta"
    " WHERE id_ejecucion = :id_ejecucion"
    " ORDER BY n_alerta")
SQL_GENERACION_CARGADA = "SELECT id_generacion FROM aud.generacion_cargada"
# Líneas con discrepancia: referencia declarada, recinto que la tiene (si
# existe), uso, superficies y si el recinto es auditable. No usa VINCULO, de
# modo que no depende de la última ejecución.
SQL_LINEAS = (
    "SELECT l.id_linea, l.provincia, l.municipio, l.agregado, l.zona,"
    "       l.poligono, l.parcela, l.recinto, l.grupo_declarado,"
    "       l.sup_declarada_ha * 10000 AS sup_declarada_m2,"
    "       r.dn_oid, r.uso_sigpac, r.csp, a.sup_referencia,"
    "       CASE WHEN a.dn_oid IS NULL THEN 'NO' ELSE 'SI' END AS auditable"
    "  FROM decl.linea l"
    "  LEFT JOIN carto.recinto r"
    "    ON r.campana   = l.campana   AND r.provincia = l.provincia"
    "   AND r.municipio = l.municipio AND r.agregado  = l.agregado"
    "   AND r.zona      = l.zona      AND r.poligono  = l.poligono"
    "   AND r.parcela   = l.parcela   AND r.recinto   = l.recinto"
    "  LEFT JOIN carto.recinto_auditable a"
    "    ON a.campana = r.campana AND a.dn_oid = r.dn_oid"
    " WHERE l.campana = :campana AND l.id_linea IN ({lista})")
# Recintos con discrepancia: uso, superficie de referencia y sus líneas.
SQL_RECINTOS = (
    "SELECT r.dn_oid, r.uso_sigpac, r.csp, a.sup_referencia,"
    "       CASE WHEN a.dn_oid IS NULL THEN 'NO' ELSE 'SI' END AS auditable,"
    "       COUNT(l.id_linea) AS lineas,"
    "       SUM(l.sup_declarada_ha * 10000) AS suma_m2,"
    "       MAX(l.sup_declarada_ha * 10000) AS maxima_m2"
    "  FROM carto.recinto r"
    "  LEFT JOIN carto.recinto_auditable a"
    "    ON a.campana = r.campana AND a.dn_oid = r.dn_oid"
    "  LEFT JOIN decl.linea l"
    "    ON l.campana   = r.campana   AND l.provincia = r.provincia"
    "   AND l.municipio = r.municipio AND l.agregado  = r.agregado"
    "   AND l.zona      = r.zona      AND l.poligono  = r.poligono"
    "   AND l.parcela   = r.parcela   AND l.recinto   = r.recinto"
    " WHERE r.campana = :campana AND r.dn_oid IN ({lista})"
    " GROUP BY r.dn_oid, r.uso_sigpac, r.csp, a.sup_referencia, a.dn_oid")
SQL_INCIDENCIAS = (
    "SELECT dn_oid, error_original, resultado, correccion"
    "  FROM carto.incidencia_geom"
    " WHERE campana = :campana AND dn_oid IN ({lista})")
# La línea base calcula el área en EPSG:25830 sobre la geometría publicada.
SQL_AREA_ORIGINAL = (
    "SELECT SDO_GEOM.SDO_AREA(SDO_CS.TRANSFORM(geom_original, 25830), 0.005)"
    "  FROM carto.incidencia_geom"
    " WHERE campana = :campana AND dn_oid = :dn_oid")

COLUMNAS_DISCREPANCIAS = (
    "repeticion", "origen", "tipo", "campana", "id_linea", "dn_oid",
    "exceso_linea_base", "exceso_propuesto", "referencia_declarada", "grupo_declarado",
    "uso_sigpac", "auditable", "csp", "sup_declarada_m2", "sup_referencia_m2",
    "s_ref_linea_base", "lineas", "suma_m2", "maxima_m2",
    "error_original", "resultado", "correccion", "area_original_m2", "detalle")


# ---------------------------------------------------------------------------
# Lectura de la tabla de resultados de la línea base
# ---------------------------------------------------------------------------

def entero(texto):
    """Entero de un campo del CSV; None si está vacío. Admite «12.0» o «12,0»."""
    s = (texto or "").strip().strip('"')
    if s == "" or s.upper() == "NULL":
        return None
    if re.fullmatch(r"-?\d+", s):
        return int(s)
    m = re.fullmatch(r"(-?\d+)[.,]0+", s)
    if m:
        return int(m.group(1))
    raise ValueError(f"no es un entero: «{s}»")


def decimal(texto):
    """Decimal de un campo del CSV con punto o coma decimal; None si está vacío."""
    s = (texto or "").strip().strip('"')
    if s == "" or s.upper() == "NULL":
        return None
    if "," in s and "." in s:
        raise ValueError(f"separadores decimales ambiguos: «{s}»")
    try:
        return Decimal(s.replace(",", "."))
    except InvalidOperation:
        raise ValueError(f"no es un número: «{s}»") from None


def leer_resultados(ruta):
    """Alertas de una tabla de resultados de la línea base, y las filas que no
    se pueden interpretar, con su número de línea y el motivo."""
    texto = Path(ruta).read_text(encoding="utf-8-sig")
    lineas = texto.splitlines()
    if not lineas:
        raise SystemExit(f"Fichero vacío: {ruta}")
    sep = ";" if lineas[0].count(";") >= lineas[0].count(",") else ","
    lector = csv.reader(lineas, delimiter=sep)
    cabecera = [c.strip().strip('"').upper() for c in next(lector)]
    faltan = [c for c in ("TIPO", "CAMPANA", "ID_LINEA", "DN_OID") if c not in cabecera]
    if faltan:
        raise SystemExit(f"{ruta}: faltan las columnas {', '.join(faltan)}")
    alertas, no_validas = [], []
    for n, fila in enumerate(lector, start=2):
        if not any(c.strip() for c in fila):
            continue
        d = dict(zip(cabecera, fila))
        try:
            tipo = d["TIPO"].strip().strip('"').upper()
            if tipo not in TIPOS:
                raise ValueError(f"tipo desconocido: «{tipo}»")
            campana, id_linea, dn_oid = entero(d["CAMPANA"]), entero(d["ID_LINEA"]), entero(d["DN_OID"])
            if campana is None:
                raise ValueError("sin campaña")
            if tipo == "T1" and (id_linea is None or dn_oid is not None):
                raise ValueError("una T1 tiene línea y no tiene recinto")
            if tipo in ("T2", "T4") and (id_linea is None or dn_oid is None):
                raise ValueError(f"una {tipo} tiene línea y recinto")
            if tipo == "T3" and (dn_oid is None or id_linea is not None):
                raise ValueError("una T3 tiene recinto y no tiene línea")
            alertas.append({"tipo": tipo, "campana": campana, "id_linea": id_linea,
                            "dn_oid": dn_oid, "exceso": decimal(d.get("EXCESO")),
                            "importe": decimal(d.get("IMPORTE"))})
        except ValueError as e:
            no_validas.append((n, str(e), sep.join(fila)))
    return alertas, no_validas


# ---------------------------------------------------------------------------
# Texto canónico y concordancia
# ---------------------------------------------------------------------------

def clave(a):
    return (a["tipo"], a["campana"], a["id_linea"], a["dn_oid"])


def orden(k):
    tipo, campana, id_linea, dn_oid = k
    return (tipo, campana, -1 if id_linea is None else id_linea, -1 if dn_oid is None else dn_oid)


def texto_canonico(claves):
    filas = [CABECERA_CANONICA]
    filas += [";".join("" if v is None else str(v) for v in k) for k in sorted(claves, key=orden)]
    return "\n".join(filas) + "\n"


def resumen(claves):
    return hashlib.sha256(texto_canonico(claves).encode("utf-8")).hexdigest()


def comparar_alertas(linea_base, propuesto):
    """Concordancia por tipo entre dos listas de alertas (con repeticiones).
    Devuelve los recuentos por tipo, las discrepancias y la mayor diferencia
    de exceso entre las alertas comunes de cada tipo."""
    c_lb, c_pr = Counter(map(clave, linea_base)), Counter(map(clave, propuesto))
    exceso_lb = {clave(a): a["exceso"] for a in linea_base}
    exceso_pr = {clave(a): a["exceso"] for a in propuesto}
    recuentos = {t: {"ambos": 0, "solo_linea_base": 0, "solo_propuesto": 0} for t in TIPOS}
    difs = {t: None for t in TIPOS}
    discrepancias = []
    for k in sorted(set(c_lb) | set(c_pr), key=orden):
        comunes = min(c_lb[k], c_pr[k])
        recuentos[k[0]]["ambos"] += comunes
        if comunes and exceso_lb.get(k) is not None and exceso_pr.get(k) is not None:
            d = abs(exceso_lb[k] - exceso_pr[k])
            difs[k[0]] = d if difs[k[0]] is None else max(difs[k[0]], d)
        for origen, n, otro in (("solo_linea_base", c_lb[k], c_pr[k]),
                                ("solo_propuesto", c_pr[k], c_lb[k])):
            for _ in range(n - min(n, otro)):
                recuentos[k[0]][origen] += 1
                detalle = "repetida en la línea base" if origen == "solo_linea_base" and c_pr[k] else ""
                discrepancias.append({"origen": origen, "tipo": k[0], "campana": k[1],
                                      "id_linea": k[2], "dn_oid": k[3],
                                      "exceso_linea_base": exceso_lb.get(k),
                                      "exceso_propuesto": exceso_pr.get(k),
                                      "detalle": detalle})
    return recuentos, discrepancias, difs


# ---------------------------------------------------------------------------
# Base de datos
# ---------------------------------------------------------------------------

class Base:
    def __init__(self, usuario, variable):
        import oracledb
        clave_acceso = os.environ.get(variable)
        if not clave_acceso:
            raise SystemExit(f"Falta la variable {variable}: "
                             f'$env:{variable} = Read-Host "Contraseña de {usuario.upper()}" -MaskInput')
        oracledb.defaults.fetch_decimals = True
        self.oracledb = oracledb
        self.con = oracledb.connect(user=usuario, password=clave_acceso, dsn=DSN)

    def filas(self, sql, **binds):
        cur = self.con.cursor()
        cur.execute(sql, binds)
        nombres = [d[0].lower() for d in cur.description]
        return [dict(zip(nombres, f)) for f in cur.fetchall()]

    def por_lotes(self, sql, campana, ids):
        filas = []
        ids = sorted(set(ids))
        for i in range(0, len(ids), LOTE):
            lote = ids[i:i + LOTE]
            binds = {f"i{j}": v for j, v in enumerate(lote)}
            lista = ", ".join(f":i{j}" for j in range(len(lote)))
            filas += self.filas(sql.format(lista=lista), campana=campana, **binds)
        return filas

    def cerrar(self):
        self.con.close()


def alertas_ejecucion(base, id_ejecucion):
    filas = base.filas(SQL_EJECUCION, id_ejecucion=id_ejecucion)
    if not filas:
        raise SystemExit(f"No existe la ejecución {id_ejecucion}.")
    e = filas[0]
    avisos = []
    if e["estado"] != "COMPLETA":
        raise SystemExit(f"La ejecución {id_ejecucion} no está COMPLETA ({e['estado']}).")
    if e["tipo_tolerancia"] != "RELATIVA" or Decimal(e["tolerancia"]) != TOLERANCIA_NOMINAL:
        avisos.append(f"la ejecución {id_ejecucion} no usa la tolerancia nominal "
                      f"({e['tipo_tolerancia']} {e['tolerancia']})")
    alertas = [{"tipo": f["tipo"], "campana": int(f["campana"]),
                "id_linea": None if f["id_linea"] is None else int(f["id_linea"]),
                "dn_oid": None if f["dn_oid"] is None else int(f["dn_oid"]),
                "exceso": f["exceso"], "importe": f["importe"]}
               for f in base.filas(SQL_ALERTAS, id_ejecucion=id_ejecucion)]
    return e, alertas, avisos


def explicar(base, carto, discrepancias):
    """Añade a cada discrepancia los datos de la base que sirven para explicarla."""
    por_campana = defaultdict(lambda: (set(), set()))
    for d in discrepancias:
        lineas, recintos = por_campana[d["campana"]]
        if d["id_linea"] is not None:
            lineas.add(d["id_linea"])
        if d["dn_oid"] is not None:
            recintos.add(d["dn_oid"])
    info_l, info_r, info_g = {}, {}, {}
    for campana, (lineas, recintos) in por_campana.items():
        for f in base.por_lotes(SQL_LINEAS, campana, lineas) if lineas else []:
            info_l[(campana, int(f["id_linea"]))] = f
            if f["dn_oid"] is not None:
                recintos.add(int(f["dn_oid"]))
        for f in base.por_lotes(SQL_RECINTOS, campana, recintos) if recintos else []:
            info_r[(campana, int(f["dn_oid"]))] = f
        if carto is not None and recintos:
            for f in carto.por_lotes(SQL_INCIDENCIAS, campana, recintos):
                g = dict(f)
                try:
                    area = carto.filas(SQL_AREA_ORIGINAL, campana=campana, dn_oid=f["dn_oid"])
                    g["area_original_m2"] = next(iter(area[0].values())) if area else None
                except Exception as e:  # noqa: BLE001  (Oracle puede rechazar la geometría)
                    g["area_original_m2"] = None
                    g["error_area"] = str(e).splitlines()[0]
                info_g[(campana, int(f["dn_oid"]))] = g
    for d in discrepancias:
        c = d["campana"]
        fl = info_l.get((c, d["id_linea"])) if d["id_linea"] is not None else None
        dn = d["dn_oid"] if d["dn_oid"] is not None else (
            int(fl["dn_oid"]) if fl and fl["dn_oid"] is not None else None)
        fr = info_r.get((c, dn)) if dn is not None else None
        fg = info_g.get((c, dn)) if dn is not None else None
        if fl:
            d["referencia_declarada"] = "-".join(str(fl[k]) for k in (
                "provincia", "municipio", "agregado", "zona", "poligono", "parcela", "recinto"))
            d["grupo_declarado"] = fl["grupo_declarado"]
            d["sup_declarada_m2"] = fl["sup_declarada_m2"]
            if d["tipo"] == "T1":
                d["detalle"] = (d["detalle"] + "; " if d["detalle"] else "") + (
                    f"la referencia existe: recinto {fl['dn_oid']}" if fl["dn_oid"] is not None
                    else "la referencia no existe en la cartografía")
        src = fr or fl
        if src:
            for k in ("uso_sigpac", "auditable", "csp"):
                d[k] = src.get(k)
            d["sup_referencia_m2"] = src.get("sup_referencia")
        if fr:
            d["lineas"], d["suma_m2"], d["maxima_m2"] = fr["lineas"], fr["suma_m2"], fr["maxima_m2"]
        # Superficie de referencia que usó la línea base, deducida de su exceso.
        e = d.get("exceso_linea_base")
        base_m2 = d.get("sup_declarada_m2") if d["tipo"] == "T2" else (
            fr["suma_m2"] if fr and d["tipo"] == "T3" else None)
        if e is not None and base_m2 is not None and e != -1:
            d["s_ref_linea_base"] = Decimal(base_m2) / (1 + Decimal(e))
        if fg:
            d["error_original"] = (fg.get("error_original") or "")[:80]
            d["resultado"], d["correccion"] = fg.get("resultado"), fg.get("correccion")
            d["area_original_m2"] = fg.get("area_original_m2")
            if fg.get("error_area"):
                d["detalle"] = (d["detalle"] + "; " if d["detalle"] else "") + \
                    "área original no calculada: " + fg["error_area"]


# ---------------------------------------------------------------------------
# Salidas
# ---------------------------------------------------------------------------

def texto_valor(v):
    if v is None:
        return ""
    if isinstance(v, Decimal):
        s = format(v.normalize() if v == v.to_integral() else v, "f")
        return s.rstrip("0").rstrip(".") if "." in s else s
    if isinstance(v, float):
        return repr(v)
    return str(v)


def escribir_csv(ruta, columnas, filas):
    with open(ruta, "w", encoding="utf-8", newline="") as f:
        w = csv.writer(f, delimiter=";", lineterminator="\n")
        w.writerow(columnas)
        for fila in filas:
            w.writerow([texto_valor(fila.get(c)) for c in columnas])


def es(x, decimales=1):
    """Número con coma decimal y punto de millares."""
    s = f"{x:,.{decimales}f}"
    return s.replace(",", "\x00").replace(".", ",").replace("\x00", ".")


def contar(n, singular, plural):
    return f"{n} {singular if n == 1 else plural}"


# ---------------------------------------------------------------------------
# Órdenes
# ---------------------------------------------------------------------------

def orden_comparar(a):
    carpeta = Path(a.linea_base)
    repeticiones = sorted((p for p in carpeta.glob("r*") if p.is_dir() and re.fullmatch(r"r\d+", p.name)),
                          key=lambda p: int(p.name[1:]))
    if not repeticiones:
        raise SystemExit(f"No hay carpetas r1, r2… en {carpeta}")
    salida = Path(a.salida)
    (salida / "canonico").mkdir(parents=True, exist_ok=True)

    base = Base("aud", "AUD_PWD")
    carto = Base("carto", "CARTO_PWD") if a.carto else None
    avisos = []
    resumenes, propuestos = [], {}
    generaciones = set()
    for id_e in a.ejecuciones:
        e, alertas, av = alertas_ejecucion(base, id_e)
        avisos += av
        generaciones.add(int(e["id_generacion"]))
        claves = list(map(clave, alertas))
        propuestos[id_e] = alertas
        (salida / "canonico" / f"ejecucion_{id_e}.txt").write_text(
            texto_canonico(claves), encoding="utf-8", newline="\n")
        cuenta = Counter(k[0] for k in claves)
        resumenes.append({"origen": "propuesto", "id": id_e, "alertas": len(claves),
                          **{t: cuenta[t] for t in TIPOS}, "sha256": resumen(claves),
                          "filas_no_validas": 0, "repetidas": len(claves) - len(set(claves))})
    if len(generaciones) > 1:
        raise SystemExit(f"Las ejecuciones son de generaciones distintas: {sorted(generaciones)}")
    cargada = base.filas(SQL_GENERACION_CARGADA)
    explicable = bool(cargada) and int(cargada[0]["id_generacion"]) in generaciones
    if not explicable:
        avisos.append("la generación cargada en DECL no es la de las ejecuciones: "
                      "las discrepancias se listan sin los datos de la base")

    referencia = propuestos[a.ejecuciones[0]]
    concordancia, discrepancias_todas = [], []
    for r in repeticiones:
        ruta = r / "resultados.csv"
        if not ruta.exists():
            avisos.append(f"falta {ruta}")
            continue
        alertas, no_validas = leer_resultados(ruta)
        claves = list(map(clave, alertas))
        (salida / "canonico" / f"linea_base_{r.name}.txt").write_text(
            texto_canonico(claves), encoding="utf-8", newline="\n")
        cuenta = Counter(k[0] for k in claves)
        resumenes.append({"origen": "linea_base", "id": r.name, "alertas": len(claves),
                          **{t: cuenta[t] for t in TIPOS}, "sha256": resumen(claves),
                          "filas_no_validas": len(no_validas),
                          "repetidas": len(claves) - len(set(claves))})
        recuentos, discrepancias, difs = comparar_alertas(alertas, referencia)
        if explicable and discrepancias:
            explicar(base, carto, discrepancias)
        for n, motivo, texto in no_validas:
            discrepancias.append({"origen": "fila_no_valida", "tipo": "", "campana": None,
                                  "id_linea": None, "dn_oid": None,
                                  "detalle": f"línea {n} del fichero: {motivo}: {texto}"})
        for d in discrepancias:
            d["repeticion"] = r.name
        discrepancias_todas += discrepancias
        for t in TIPOS:
            concordancia.append({"repeticion": r.name, "tipo": t, **recuentos[t],
                                 "exceso_dif_max": difs[t]})
    base.cerrar()
    if carto:
        carto.cerrar()

    escribir_csv(salida / "resumenes.csv",
                 ("origen", "id", "alertas", *TIPOS, "sha256", "filas_no_validas", "repetidas"),
                 resumenes)
    escribir_csv(salida / "concordancia.csv",
                 ("repeticion", "tipo", "ambos", "solo_linea_base", "solo_propuesto",
                  "exceso_dif_max"), concordancia)
    escribir_csv(salida / "discrepancias.csv", COLUMNAS_DISCREPANCIAS, discrepancias_todas)

    print("Resúmenes del texto canónico de las alertas:")
    for s in resumenes:
        print(f"  {s['origen']:<10} {str(s['id']):<6} {s['alertas']:>7} alertas "
              f"(T1 {s['T1']}, T2 {s['T2']}, T3 {s['T3']}, T4 {s['T4']})  {s['sha256'][:16]}…"
              + (f"  filas no válidas {s['filas_no_validas']}" if s["filas_no_validas"] else ""))
    shas_pr = {s["sha256"] for s in resumenes if s["origen"] == "propuesto"}
    shas_lb = {s["sha256"] for s in resumenes if s["origen"] == "linea_base"}
    n_lb = sum(1 for s in resumenes if s["origen"] == "linea_base")
    print("Criterio (c): las ejecuciones del flujo propuesto dan "
          + ("el mismo texto canónico." if len(shas_pr) == 1 else
             f"{len(shas_pr)} textos distintos."))
    if n_lb:
        print("  Línea base: " + ("las repeticiones dan el mismo texto." if len(shas_lb) == 1
                                  else f"{len(shas_lb)} textos distintos en {n_lb} repeticiones."))
    print(f"Criterio (d), frente a la ejecución {a.ejecuciones[0]}:")
    for r in sorted({c["repeticion"] for c in concordancia}, key=lambda x: int(x[1:])):
        filas = [c for c in concordancia if c["repeticion"] == r]
        partes = [f"{c['tipo']} {c['ambos']}/+{c['solo_linea_base']}/-{c['solo_propuesto']}"
                  for c in filas]
        n_disc = sum(1 for d in discrepancias_todas if d["repeticion"] == r)
        print(f"  {r}: " + ", ".join(partes) + f"  ({n_disc} discrepancias)")
    print("  (comunes/+solo en la línea base/-solo en el flujo propuesto)")
    for av in avisos:
        print("Aviso:", av, file=sys.stderr)
    print(f"Salidas en {salida}")
    return 0


def intentos(sesiones, primero):
    """Agrupa en intentos las sesiones de una repetición, ordenadas por su hora.

    sesiones: {sesion: filas del registro}. Una sesión que no empieza por el
    primer paso del flujo continúa el intento anterior: es una reanudación con
    --forzar y --pasos desde un paso posterior. Cualquier otra empieza un
    intento nuevo. Sin primer paso conocido (modo libre), cada sesión es un
    intento."""
    lista = []
    for sesion in sorted(sesiones, key=datetime.fromisoformat):
        inicial = min(sesiones[sesion], key=lambda x: int(x["orden"]))["paso"]
        if lista and primero is not None and inicial != primero:
            lista[-1].append(sesion)
        else:
            lista.append([sesion])
    return lista


def orden_tiempos(a):
    ruta = Path(a.registro)
    if not ruta.exists():
        raise SystemExit(f"No existe el registro {ruta}")
    with open(ruta, encoding="utf-8", newline="") as f:
        filas = list(csv.DictReader(f, delimiter=";"))
    pasos_flujo = {}
    for flujo, fichero in (("linea_base", "pasos_linea_base.csv"),
                           ("propuesto", "pasos_propuesto.csv")):
        with open(CARPETA / fichero, encoding="utf-8", newline="") as f:
            pasos_flujo[flujo] = [p["codigo"] for p in csv.DictReader(f, delimiter=";")]
    grupos = defaultdict(lambda: defaultdict(list))
    for fila in filas:
        grupos[(fila["flujo"], int(fila["repeticion"]))][fila["sesion"]].append(fila)
    resumen_filas = []
    for (flujo, rep) in sorted(grupos):
        sesiones = grupos[(flujo, rep)]
        pasos = pasos_flujo.get(flujo)
        lista = intentos(sesiones, pasos[0] if pasos else None)
        ultimo = lista[-1]
        g = [x for s in ultimo for x in sesiones[s]]
        inicio = min(datetime.fromisoformat(x["inicio"]) for x in g)
        fin = max(datetime.fromisoformat(x["fin"]) for x in g)
        hechos = Counter(x["paso"] for x in g if x["resultado"] == "hecho")
        completa = all(p in hechos for p in pasos) if pasos else bool(hechos)
        dobles = [p for p in (pasos or []) if hechos[p] > 1]
        if dobles:
            print(f"Aviso: {flujo} {rep}: pasos hechos en más de una de las sesiones unidas: "
                  + ", ".join(dobles), file=sys.stderr)
        resumen_filas.append({
            "flujo": flujo, "repeticion": rep, "sesion": ultimo[0],
            "completa": "SI" if completa else "NO",
            "pasos_manuales": sum(int(x["cuenta"]) for x in g),
            "repetidos": sum(1 for x in g if x["resultado"] == "repetido"),
            "ciclo_s": Decimal(str(round((fin - inicio).total_seconds(), 3))),
            "suma_pasos_s": Decimal(str(round(sum(float(x["segundos"]) for x in g), 3))),
            "inicio": inicio.isoformat(timespec="milliseconds"),
            "fin": fin.isoformat(timespec="milliseconds"),
            "sesiones_unidas": len(ultimo),
            "sesiones_anteriores": sum(len(i) for i in lista[:-1])})
    salida = Path(a.salida)
    salida.mkdir(parents=True, exist_ok=True)
    escribir_csv(salida / "tiempos_resumen.csv",
                 ("flujo", "repeticion", "sesion", "completa", "pasos_manuales", "repetidos",
                  "ciclo_s", "suma_pasos_s", "inicio", "fin", "sesiones_unidas",
                  "sesiones_anteriores"),
                 resumen_filas)
    for flujo in sorted({x["flujo"] for x in resumen_filas}):
        g = [x for x in resumen_filas if x["flujo"] == flujo]
        print(f"{flujo}:")
        for x in g:
            notas = []
            if x["sesiones_unidas"] > 1:
                notas.append(f"{x['sesiones_unidas']} sesiones unidas")
            if x["sesiones_anteriores"]:
                notas.append(contar(x["sesiones_anteriores"], "sesión anterior descartada",
                                    "sesiones anteriores descartadas"))
            print(f"  repetición {x['repeticion']}: "
                  f"{contar(x['pasos_manuales'], 'paso manual', 'pasos manuales')}"
                  f" ({contar(x['repetidos'], 'repetido', 'repetidos')}),"
                  f" ciclo {es(float(x['ciclo_s']))} s"
                  + ("" if x["completa"] == "SI" else ", INCOMPLETA")
                  + (f" [{'; '.join(notas)}]" if notas else ""))
        completas = [x for x in g if x["completa"] == "SI"]
        if completas:
            ciclos = [float(x["ciclo_s"]) for x in completas]
            pasos = [x["pasos_manuales"] for x in completas]
            print(f"  completas: {len(completas)}; ciclo, mediana {es(statistics.median(ciclos))} s"
                  f" (de {es(min(ciclos))} a {es(max(ciclos))}); pasos manuales, mediana "
                  f"{es(statistics.median(pasos), 0 if statistics.median(pasos) % 1 == 0 else 1)}"
                  f" (de {min(pasos)} a {max(pasos)})")
    print(f"Salida: {salida / 'tiempos_resumen.csv'}")
    return 0


def main():
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = p.add_subparsers(dest="orden", required=True)
    c = sub.add_parser("comparar", help="concordancia y reproducibilidad de las alertas")
    c.add_argument("--linea-base", required=True,
                   help="carpeta con las repeticiones r1, r2… y su resultados.csv")
    c.add_argument("--ejecuciones", required=True, type=int, nargs="+",
                   help="ejecuciones del flujo propuesto (la primera es la de referencia)")
    c.add_argument("--carto", action="store_true",
                   help="añadir la incidencia geométrica de los recintos (variable CARTO_PWD)")
    c.add_argument("--salida", default=str(SALIDA))
    t = sub.add_parser("tiempos", help="pasos manuales y tiempo de ciclo")
    t.add_argument("--registro", default=str(REGISTRO))
    t.add_argument("--salida", default=str(SALIDA))
    a = p.parse_args()
    return orden_comparar(a) if a.orden == "comparar" else orden_tiempos(a)


if __name__ == "__main__":
    sys.exit(main())
