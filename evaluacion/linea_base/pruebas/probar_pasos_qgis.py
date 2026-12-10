# Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
# Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
# Copyright (c) 2026 Juan José Mora Villalón
# SPDX-License-Identifier: MIT

"""Prueba, en QGIS sin interfaz, de los pasos de QGIS del protocolo de la
línea base (OE6), sobre datos ficticios con resultado conocido.

Reproduce con PyQGIS lo que el protocolo hace en la interfaz:
  B6  capa de texto delimitado (punto y coma, coma decimal, sin geometría);
  B7  campo virtual CLAVE en la capa de recintos;
  B8  campo virtual S_REF (área en EPSG:25830 por el CSP);
  B9  unir atributos por valor de campo, uno a uno, con los no unibles;
  B10-B13 campos virtuales SD_M2, EXCESO, T2 y T4;
  B14 agregar por recinto;
  B15 campo virtual T3;
  B16-B21 refactorizar y extraer cada tipo, combinar y exportar a CSV.
Compara el resultado con las alertas que darían las reglas de la Tabla 12
sobre los mismos datos, con la superficie de la geometría corregida, y
comprueba el efecto del filtrado de geometrías no válidas de Procesos.

Necesita el Python de QGIS (en Windows, la consola de OSGeo4W; en Linux, el
paquete python3-qgis). Se probó con QGIS 3.34.4 en Linux, el 10/12/2026: las
alertas coinciden con las reglas salvo la T2 de la línea 12, en el recinto de
la geometría no válida, en el que QGIS mide 0 m²; el filtrado de geometrías
no válidas de Procesos no cambia el resultado.

Uso: python probar_pasos_qgis.py CARPETA_TEMPORAL
     (en Linux sin pantalla: QT_QPA_PLATFORM=offscreen python3 probar_pasos_qgis.py /tmp/prueba)
Variable opcional QGIS_PREFIX_PATH: la instalación de QGIS (por defecto, /usr).
Primera versión (10/12/2026).
"""
import csv
import math
import os
import sys

from osgeo import ogr, osr

CARPETA = sys.argv[1]
os.makedirs(CARPETA, exist_ok=True)
GPKG = os.path.join(CARPETA, "recintos.gpkg")
CSV_LINEAS = os.path.join(CARPETA, "lineas_revisadas.csv")
CSV_RESULTADOS = os.path.join(CARPETA, "resultados.csv")
TAU = 0.02
NO_AGRICOLAS = ("AG", "CA", "ED", "FO", "MT", "IM", "ZU", "EP")

# ---------------------------------------------------------------------------
# 1. Datos ficticios. Recintos en EPSG:25830 (metros) junto a Córdoba,
#    guardados en EPSG:4258 como los ficheros del FEGA.
# ---------------------------------------------------------------------------
X0, Y0 = 343000.0, 4195000.0


def cuadrado(i, ancho=100.0, alto=100.0):
    x = X0 + i * 500.0
    return [(x, Y0), (x + ancho, Y0), (x + ancho, Y0 + alto), (x, Y0 + alto), (x, Y0)]


# Lazo (polígono no válido): dos triángulos unidos por un vértice, recorridos
# en sentidos opuestos. Área de cada triángulo: 100 × 100 / 2 = 5.000 m².
def lazo(i):
    x = X0 + i * 500.0
    return [(x, Y0), (x + 100, Y0 + 100), (x + 200, Y0), (x + 200, Y0 + 100),
            (x + 100, Y0), (x, Y0 + 100), (x, Y0)]


# dn_oid: (parcela, recinto, uso, csp, anillo, área "corregida" en m²)
RECINTOS = {
    101: (1, 1, "TA", None, cuadrado(0), 10000.0),
    102: (1, 2, "PS", 50, cuadrado(1), 10000.0),
    103: (2, 1, "TA", None, cuadrado(2, 200.0, 50.0), 10000.0),
    104: (3, 1, "ED", None, cuadrado(3), 10000.0),
    105: (4, 1, "TA", None, cuadrado(4), 10000.0),
    106: (5, 1, "TA", None, cuadrado(5), 10000.0),
    107: (6, 1, "PS", 50, cuadrado(6), 10000.0),
    108: (6, 2, "PS", 50, cuadrado(7), 10000.0),
    109: (7, 1, "TA", None, lazo(8), 10000.0),   # las reglas usan los 2 triángulos
    110: (8, 1, "ED", None, cuadrado(10), 10000.0),
    111: (9, 1, "ZV", None, cuadrado(11), 10000.0),
}

wgs = osr.SpatialReference(); wgs.ImportFromEPSG(4258)
utm = osr.SpatialReference(); utm.ImportFromEPSG(25830)
for s in (wgs, utm):
    s.SetAxisMappingStrategy(osr.OAMS_TRADITIONAL_GIS_ORDER)
a_geo = osr.CoordinateTransformation(utm, wgs)

if os.path.exists(GPKG):
    os.remove(GPKG)
ds = ogr.GetDriverByName("GPKG").CreateDataSource(GPKG)
capa = ds.CreateLayer("recinto", wgs, ogr.wkbMultiPolygon,
                      options=["FID=dn_oid", "GEOMETRY_NAME=dn_geom"])
for nombre, tipo in (("provincia", ogr.OFTInteger), ("municipio", ogr.OFTInteger),
                     ("agregado", ogr.OFTInteger), ("zona", ogr.OFTInteger),
                     ("poligono", ogr.OFTInteger), ("parcela", ogr.OFTInteger),
                     ("recinto", ogr.OFTInteger), ("dn_surface", ogr.OFTReal),
                     ("csp", ogr.OFTInteger), ("uso_sigpac", ogr.OFTString)):
    capa.CreateField(ogr.FieldDefn(nombre, tipo))
for dn_oid, (parcela, numero, uso, csp, anillo, _) in RECINTOS.items():
    r = ogr.Geometry(ogr.wkbLinearRing)
    for x, y in anillo:
        r.AddPoint_2D(x, y)
    pol = ogr.Geometry(ogr.wkbPolygon); pol.AddGeometry(r)
    mp = ogr.Geometry(ogr.wkbMultiPolygon); mp.AddGeometry(pol)
    mp.Transform(a_geo)
    f = ogr.Feature(capa.GetLayerDefn())
    f.SetFID(dn_oid)
    for k, v in (("provincia", 14), ("municipio", 21), ("agregado", 0), ("zona", 0),
                 ("poligono", 7), ("parcela", parcela), ("recinto", numero),
                 ("dn_surface", 10000.0), ("uso_sigpac", uso)):
        f.SetField(k, v)
    if csp is not None:
        f.SetField("csp", csp)
    f.SetGeometry(mp)
    capa.CreateFeature(f)
ds = None


def s_ref_oracle(dn_oid):
    _, _, _, csp, _, area = RECINTOS[dn_oid]
    return area if csp is None else area * csp / 100


# Líneas: (id_linea, dn_oid o None para T1, número de recinto declarado si T1,
#          grupo, superficie declarada en m², importe)
LINEAS = [
    (1, 101, None, "TC", 10000, 100.0),        # normal, completa
    (2, None, 99, "TC", 5000, None),           # T1: parcela 1, recinto 99
    (3, 105, None, "TC", 10300, 103.0),        # T2 (3 %)
    (4, 105, None, "TC", 1, 0.01),             # segunda línea de 105: T2 ya, no T3
    (5, 103, None, "TC", 5200, 52.0),          # T3: 5.200 + 5.100 = 10.300
    (6, 103, None, "CP", 5100, 51.0),
    (7, 104, None, "PT", 9000, 90.0),          # T4
    (8, 106, None, "TC", 5000, 50.0),          # C2: 5.000 + 5.150 = 10.150
    (9, 106, None, "TC", 5150, 51.5),
    (10, 107, None, "PT", 5150, 51.5),         # T2 en pastos: 5.150 > 5.000 × 1,02
    (11, 108, None, "PT", 5000, 50.0),         # C3: la superficie de referencia
    (12, 109, None, "TC", 9000, 90.0),         # normal para Oracle; en el lazo,
                                               # QGIS mide 0 m² y da T2
    (13, 110, None, "TC", 10500, 105.0),       # T2 y T4 a la vez
    (14, 111, None, "TC", 3000, 30.0),         # ZV: sin alerta
    (15, 102, None, "PT", 5050, 50.5),         # C1 en pastos? 1 %: sin alerta
    (16, 101, None, "TC", 10150, 101.5),       # 1,5 %: no es T2; con la línea 1,
                                               # el recinto 101 suma 20.150: T3
]

with open(CSV_LINEAS, "w", newline="", encoding="utf-8") as f:
    w = csv.writer(f, delimiter=";", lineterminator="\r\n")
    w.writerow(["CAMPANA", "ID_LINEA", "ID_SOLICITUD", "PROVINCIA", "MUNICIPIO",
                "AGREGADO", "ZONA", "POLIGONO", "PARCELA", "RECINTO",
                "GRUPO_DECLARADO", "SUP_DECLARADA_HA", "IMPORTE", "CLAVE"])
    for id_linea, dn_oid, numero_t1, grupo, m2, importe in LINEAS:
        if dn_oid is None:
            parcela, numero = 1, numero_t1
        else:
            parcela, numero = RECINTOS[dn_oid][0], RECINTOS[dn_oid][1]
        ha = f"{m2 / 10000:.4f}".replace(".", ",")
        imp = "" if importe is None else f"{importe:.2f}".replace(".", ",")
        clave = f"14-21-0-0-7-{parcela}-{numero}"
        w.writerow([2025, id_linea, id_linea, 14, 21, 0, 0, 7, parcela, numero,
                    grupo, ha, imp, clave])

# Alertas esperadas con las reglas de la Tabla 12 (superficie corregida).
esperadas = set()
por_recinto = {}
for id_linea, dn_oid, _, grupo, m2, _ in LINEAS:
    if dn_oid is None:
        esperadas.add(("T1", id_linea, None))
        continue
    uso = RECINTOS[dn_oid][2]
    sref = s_ref_oracle(dn_oid)
    if m2 > sref * (1 + TAU):
        esperadas.add(("T2", id_linea, dn_oid))
    if uso in NO_AGRICOLAS:
        esperadas.add(("T4", id_linea, dn_oid))
    por_recinto.setdefault(dn_oid, []).append(m2)
for dn_oid, sds in por_recinto.items():
    sref = s_ref_oracle(dn_oid)
    if len(sds) >= 2 and sum(sds) > sref * (1 + TAU) and max(sds) <= sref * (1 + TAU):
        esperadas.add(("T3", None, dn_oid))

# ---------------------------------------------------------------------------
# 2. Pasos de QGIS.
# ---------------------------------------------------------------------------
os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
from qgis.core import (QgsApplication, QgsCoordinateTransformContext, QgsFeatureRequest,
                       QgsField, QgsProcessingContext, QgsProcessingFeedback,
                       QgsProject, QgsVectorFileWriter, QgsVectorLayer)
from qgis.PyQt.QtCore import QVariant

QgsApplication.setPrefixPath(os.environ.get("QGIS_PREFIX_PATH", "/usr"), True)
app = QgsApplication([], False)
app.initQgis()
sys.path.append(os.path.join(QgsApplication.pkgDataPath(), "python", "plugins"))
import processing  # noqa: E402
from processing.core.Processing import Processing  # noqa: E402
Processing.initialize()

def ejecutar(alg, params, comprobacion):
    ctx = QgsProcessingContext()
    ctx.setProject(QgsProject.instance())
    ctx.setInvalidGeometryCheck(comprobacion)
    return processing.run(alg, params, context=ctx, feedback=QgsProcessingFeedback())


def probar(comprobacion, etiqueta):
    print(f"\n=== Filtrado de geometrías no válidas: {etiqueta} ===")
    QgsProject.instance().clear()
    recintos = QgsVectorLayer(f"{GPKG}|layername=recinto", "recinto", "ogr")
    assert recintos.isValid()
    uri = ("file://" + CSV_LINEAS + "?type=csv&delimiter=;&detectTypes=yes"
           "&decimalPoint=,&geomType=none")
    lineas = QgsVectorLayer(uri, "lineas_revisadas", "delimitedtext")
    assert lineas.isValid(), "CSV no válido"
    QgsProject.instance().addMapLayers([recintos, lineas])
    print("Campos de la capa de líneas:",
          [(f.name(), f.typeName()) for f in lineas.fields()])

    # B7 y B8: campos virtuales en la capa de recintos.
    recintos.addExpressionField(
        "\"provincia\" || '-' || \"municipio\" || '-' || \"agregado\" || '-' || "
        "\"zona\" || '-' || \"poligono\" || '-' || \"parcela\" || '-' || \"recinto\"",
        QgsField("clave", QVariant.String, "text", 40))
    recintos.addExpressionField(
        "CASE WHEN \"csp\" IS NULL "
        "THEN area(transform(@geometry, 'EPSG:4258', 'EPSG:25830')) "
        "ELSE area(transform(@geometry, 'EPSG:4258', 'EPSG:25830')) * \"csp\" / 100 END",
        QgsField("s_ref", QVariant.Double, "double", 20, 6))
    for f in recintos.getFeatures():
        print(f"  recinto {f['dn_oid']}: clave {f['clave']}, s_ref {f['s_ref']:.6f}")

    # B9: unir atributos por valor de campo.
    try:
        r = ejecutar("native:joinattributestable", {
            "INPUT": lineas, "FIELD": "CLAVE", "INPUT_2": recintos, "FIELD_2": "clave",
            "FIELDS_TO_COPY": ["dn_oid", "uso_sigpac", "s_ref"], "METHOD": 1,
            "DISCARD_NONMATCHING": False, "PREFIX": "",
            "OUTPUT": "TEMPORARY_OUTPUT", "NON_MATCHING": "TEMPORARY_OUTPUT"}, comprobacion)
    except Exception as e:  # noqa: BLE001
        print("  La unión se detuvo:", str(e).splitlines()[0])
        return None
    unida = r["OUTPUT"]; no_unibles = r["NON_MATCHING"]
    unida = unida if isinstance(unida, QgsVectorLayer) else QgsVectorLayer(unida)
    no_unibles = (no_unibles if isinstance(no_unibles, QgsVectorLayer)
                  else QgsVectorLayer(no_unibles))
    print(f"  unidas {unida.featureCount()}, no unibles {no_unibles.featureCount()},"
          f" unidos {r.get('JOINED_COUNT')}, no unidos {r.get('UNJOINABLE_COUNT')}")
    QgsProject.instance().addMapLayers([unida, no_unibles])

    # B10 a B13: campos virtuales de la capa unida.
    unida.addExpressionField("\"SUP_DECLARADA_HA\" * 10000",
                             QgsField("sd_m2", QVariant.Double, "double", 20, 4))
    unida.addExpressionField("\"sd_m2\" / \"s_ref\" - 1",
                             QgsField("exceso", QVariant.Double, "double", 20, 10))
    unida.addExpressionField(
        "if(\"dn_oid\" IS NOT NULL AND \"sd_m2\" > \"s_ref\" * 1.02, 1, 0)",
        QgsField("t2", QVariant.Int, "integer"))
    unida.addExpressionField(
        "if(\"dn_oid\" IS NOT NULL AND \"uso_sigpac\" IN "
        "('AG','CA','ED','FO','MT','IM','ZU','EP'), 1, 0)",
        QgsField("t4", QVariant.Int, "integer"))

    # B14: agregar por recinto.
    agg = ejecutar("native:aggregate", {
        "INPUT": unida, "GROUP_BY": "\"dn_oid\"",
        "AGGREGATES": [
            {"aggregate": "first_value", "delimiter": ",", "input": "\"CAMPANA\"",
             "length": 0, "name": "campana", "precision": 0, "type": 2},
            {"aggregate": "first_value", "delimiter": ",", "input": "\"dn_oid\"",
             "length": 0, "name": "dn_oid", "precision": 0, "type": 4},
            {"aggregate": "count", "delimiter": ",", "input": "\"ID_LINEA\"",
             "length": 0, "name": "lineas", "precision": 0, "type": 2},
            {"aggregate": "sum", "delimiter": ",", "input": "\"sd_m2\"",
             "length": 0, "name": "suma", "precision": 0, "type": 6},
            {"aggregate": "maximum", "delimiter": ",", "input": "\"sd_m2\"",
             "length": 0, "name": "maxima", "precision": 0, "type": 6},
            {"aggregate": "first_value", "delimiter": ",", "input": "\"s_ref\"",
             "length": 0, "name": "s_ref", "precision": 0, "type": 6},
            {"aggregate": "sum", "delimiter": ",", "input": "\"IMPORTE\"",
             "length": 0, "name": "importe", "precision": 0, "type": 6}],
        "OUTPUT": "TEMPORARY_OUTPUT"}, comprobacion)["OUTPUT"]
    print("  recintos agregados:", agg.featureCount(),
          [(f["dn_oid"], f["lineas"], f["suma"], f["maxima"]) for f in agg.getFeatures()])
    QgsProject.instance().addMapLayer(agg)

    # B15: campo virtual T3.
    agg.addExpressionField(
        "if(\"dn_oid\" IS NOT NULL AND \"lineas\" >= 2 AND \"suma\" > \"s_ref\" * 1.02"
        " AND \"maxima\" <= \"s_ref\" * 1.02, 1, 0)",
        QgsField("t3", QVariant.Int, "integer"))

    # B16 a B21: cada tipo con los mismos campos, combinar y exportar.
    def campos(tipo, id_linea, dn_oid, exceso, importe):
        return [
            {"expression": f"'{tipo}'", "length": 2, "name": "TIPO", "precision": 0, "type": 10},
            {"expression": "\"CAMPANA\"" if tipo != "T3" else "\"campana\"",
             "length": 0, "name": "CAMPANA", "precision": 0, "type": 2},
            {"expression": id_linea, "length": 0, "name": "ID_LINEA", "precision": 0, "type": 2},
            {"expression": dn_oid, "length": 0, "name": "DN_OID", "precision": 0, "type": 4},
            {"expression": exceso, "length": 0, "name": "EXCESO", "precision": 0, "type": 6},
            {"expression": importe, "length": 0, "name": "IMPORTE", "precision": 0, "type": 6}]

    def refactorizar(capa, mapa):
        return ejecutar("native:refactorfields", {"INPUT": capa, "FIELDS_MAPPING": mapa,
                                                  "OUTPUT": "TEMPORARY_OUTPUT"},
                        comprobacion)["OUTPUT"]

    def extraer(capa, expresion):
        return ejecutar("native:extractbyexpression", {"INPUT": capa, "EXPRESSION": expresion,
                                                       "OUTPUT": "TEMPORARY_OUTPUT"},
                        comprobacion)["OUTPUT"]

    c_t1 = refactorizar(no_unibles, campos("T1", "\"ID_LINEA\"", "NULL", "NULL", "\"IMPORTE\""))
    c_t2 = refactorizar(extraer(unida, "\"t2\" = 1"),
                        campos("T2", "\"ID_LINEA\"", "\"dn_oid\"", "\"exceso\"", "\"IMPORTE\""))
    c_t3 = refactorizar(extraer(agg, "\"t3\" = 1"),
                        campos("T3", "NULL", "\"dn_oid\"", "\"suma\" / \"s_ref\" - 1",
                               "\"importe\""))
    c_t4 = refactorizar(extraer(unida, "\"t4\" = 1"),
                        campos("T4", "\"ID_LINEA\"", "\"dn_oid\"", "NULL", "\"IMPORTE\""))
    comb = ejecutar("native:mergevectorlayers", {"LAYERS": [c_t1, c_t2, c_t3, c_t4],
                                                 "CRS": None, "OUTPUT": "TEMPORARY_OUTPUT"},
                    comprobacion)["OUTPUT"]
    print("  campos de la combinación:", [f.name() for f in comb.fields()])

    # Exportar como lo hace «Guardar objetos como»: CSV con punto y coma.
    opciones = QgsVectorFileWriter.SaveVectorOptions()
    opciones.driverName = "CSV"
    opciones.fileEncoding = "UTF-8"
    opciones.layerOptions = ["SEPARATOR=SEMICOLON"]
    opciones.attributes = [comb.fields().indexOf(n) for n in
                           ("TIPO", "CAMPANA", "ID_LINEA", "DN_OID", "EXCESO", "IMPORTE")]
    destino = CSV_RESULTADOS.replace(".csv", f"_{etiqueta.split()[0]}.csv")
    err = QgsVectorFileWriter.writeAsVectorFormatV3(comb, destino,
                                                    QgsCoordinateTransformContext(), opciones)
    assert err[0] == QgsVectorFileWriter.NoError, err
    obtenidas = set()
    with open(destino, encoding="utf-8") as f:
        for fila in csv.DictReader(f, delimiter=";"):
            obtenidas.add((fila["TIPO"],
                           int(fila["ID_LINEA"]) if fila["ID_LINEA"] else None,
                           int(fila["DN_OID"]) if fila["DN_OID"] else None))
        f.seek(0)
        print("  CSV exportado:\n   " + "   ".join(f.readlines()))
    return obtenidas


print("Alertas esperadas (Tabla 12, superficie corregida):", sorted(esperadas, key=str))
resultados = {}
for comprobacion, etiqueta in ((QgsFeatureRequest.GeometryNoCheck, "sin filtrar"),
                               (QgsFeatureRequest.GeometrySkipInvalid, "omitir no válidas"),
                               (QgsFeatureRequest.GeometryAbortOnInvalid, "detener si no válida")):
    obt = probar(comprobacion, etiqueta)
    resultados[etiqueta] = obt
    if obt is not None:
        print("  solo en QGIS:", sorted(obt - esperadas, key=str))
        print("  solo en las reglas:", sorted(esperadas - obt, key=str))

app.exitQgis()
