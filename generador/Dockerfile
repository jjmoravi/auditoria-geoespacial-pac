# Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
# Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
# Copyright (c) 2026 Juan José Mora Villalón
# SPDX-License-Identifier: MIT

# Imagen de las ejecuciones del experimento (apartados 4.2 y 4.5.3; requisito
# RNF1): Python 3.12.10 y las versiones fijadas en requirements.txt, las
# mismas del entorno virtual de desarrollo. Instrucciones en LEEME.md.
#
# Requiere verificación: que la etiqueta 3.12.10-slim-bookworm siga
# publicada. Tras construir la imagen, anote su identificador en la
# bitácora (docker image inspect), porque la etiqueta puede reconstruirse.
# Paquetes comprobados el 20/11/2026: hay ruedas de numpy 2.5.4 y oracledb
# 26.1.0 para CPython 3.12 en Linux x86_64 y aarch64.
FROM python:3.12.10-slim-bookworm

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1

WORKDIR /app
COPY requirements.txt .
# Solo paquetes precompilados (ruedas): no se compila nada al construir.
RUN pip install --no-cache-dir --only-binary=:all: -r requirements.txt

COPY generar_declaraciones.py cargar_generacion.py ./

# Usuario sin privilegios. Las generaciones se escriben en /datos, que se
# monta desde la carpeta del anfitrión.
RUN useradd --create-home --uid 1000 tfg
USER tfg
WORKDIR /datos
