-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- 08_verdad_tablas.sql
-- Esquema VERDAD: verdad de referencia del generador (apartado 4.5.3).
--
-- Ejecutar conectado como VERDAD a FREEPDB1, con «Ejecutar script» (F5),
-- después de 06_usuarios.sql. Guardar con codificación UTF-8.
-- Los nombres llevan delante el esquema: los objetos se crean siempre en
-- VERDAD, y un usuario sin privilegios sobre VERDAD recibe un error sin
-- crear nada en otro esquema.
--
-- Orden de creación: 1. GENERACION  2. ETIQUETA
--
-- VERDAD no tiene privilegios sobre otros esquemas y solo EVAL puede leer
-- sus tablas (Tabla 9). AUD no tiene ningún privilegio sobre ellas
-- (requisito RNF3).
--
-- Clases de las etiquetas (apartado 4.5.2):
--   T1  referencia inexistente (por línea; sin recinto, porque no existe)
--   T2  sobredeclaración individual (por línea)
--   T3  sobredeclaración concurrente (por recinto)
--   T4  uso incompatible (por línea)
--   C1  control: línea individual con un exceso inferior a la tolerancia
--       (por línea)
--   C2  control: líneas concurrentes cuya suma no supera la tolerancia
--       (por recinto)
--   C3  control: línea en un recinto de pastos declarada exactamente por
--       su superficie de referencia (por línea)
-- Las etiquetas por línea anotan también su recinto, salvo las T1.
--
-- Solo se usa sintaxis disponible también en Oracle 19c (requisito RNF6).
-- =====================================================================


-- =====================================================================
-- 1. GENERACION
-- El identificador lo asigna el gestor al registrar la generación, porque
-- no forma parte de los ficheros: si formara parte, dos ejecuciones con la
-- misma semilla darían ficheros distintos (criterio (a) del OE3).
-- =====================================================================

CREATE TABLE verdad.generacion (
    id_generacion      NUMBER(10) GENERATED ALWAYS AS IDENTITY,
    semilla            NUMBER(20)                NOT NULL,
    parametros         CLOB                      NOT NULL,
    version_generador  VARCHAR2(40 CHAR)         NOT NULL,
    sha256             CHAR(64)                  NOT NULL,
    fecha              TIMESTAMP WITH TIME ZONE  DEFAULT SYSTIMESTAMP NOT NULL,

    CONSTRAINT pk_generacion
        PRIMARY KEY (id_generacion),

    CONSTRAINT ck_generacion_semilla
        CHECK (semilla >= 0),

    CONSTRAINT ck_generacion_parametros
        CHECK (parametros IS JSON),

    CONSTRAINT ck_generacion_sha
        CHECK (REGEXP_LIKE(sha256, '^[0-9a-f]{64}$'))
);

COMMENT ON TABLE verdad.generacion IS
    'Generaciones de datos sintéticos: semilla, parámetros, versión del generador y resumen de los ficheros producidos.';
COMMENT ON COLUMN verdad.generacion.id_generacion IS
    'Identificador de la generación, asignado por el gestor al registrarla. DECL.CARGA y AUD.EJECUCION usan el mismo valor.';
COMMENT ON COLUMN verdad.generacion.semilla IS
    'Semilla del generador de bits PCG64 de NumPy (apartado 4.5.3).';
COMMENT ON COLUMN verdad.generacion.parametros IS
    'Parámetros de la generación en JSON (Tabla 11), incluida la tolerancia nominal.';
COMMENT ON COLUMN verdad.generacion.version_generador IS
    'Versión del generador que produjo los ficheros (por ejemplo, el identificador de su versión en el repositorio).';
COMMENT ON COLUMN verdad.generacion.sha256 IS
    'Resumen SHA-256 del conjunto de ficheros producidos, en hexadecimal y minúsculas. Dos generaciones son idénticas si coincide (criterio (a) del OE3).';
COMMENT ON COLUMN verdad.generacion.fecha IS
    'Fecha y hora del registro de la generación, con zona horaria.';


-- =====================================================================
-- 2. ETIQUETA
-- =====================================================================

CREATE TABLE verdad.etiqueta (
    id_generacion    NUMBER(10)          NOT NULL,
    n                NUMBER(10)          NOT NULL,
    clase            VARCHAR2(2 CHAR)    NOT NULL,
    campana          NUMBER(4)           NOT NULL,
    id_linea         NUMBER(10),
    dn_oid           NUMBER(10),
    magnitud         NUMBER,

    CONSTRAINT pk_etiqueta
        PRIMARY KEY (id_generacion, n),

    -- Al borrar una generación se borran sus etiquetas.
    CONSTRAINT fk_etiqueta_generacion
        FOREIGN KEY (id_generacion)
        REFERENCES verdad.generacion (id_generacion)
        ON DELETE CASCADE,

    CONSTRAINT ck_etiqueta_clase
        CHECK (clase IN ('T1', 'T2', 'T3', 'T4', 'C1', 'C2', 'C3')),

    -- Nivel de cada clase: por línea o por recinto, el mismo en que la
    -- auditoría emite sus alertas (apartado 4.5.3).
    CONSTRAINT ck_etiqueta_nivel
        CHECK (
            (clase = 'T1' AND id_linea IS NOT NULL AND dn_oid IS NULL)
            OR
            (clase IN ('T2', 'T4', 'C1', 'C3')
             AND id_linea IS NOT NULL AND dn_oid IS NOT NULL)
            OR
            (clase IN ('T3', 'C2') AND id_linea IS NULL AND dn_oid IS NOT NULL)
        ),

    -- T1 y T4 no tienen magnitud; las demás clases, sí (en C3 es 0).
    CONSTRAINT ck_etiqueta_magnitud
        CHECK (
            (clase IN ('T1', 'T4') AND magnitud IS NULL)
            OR
            (clase NOT IN ('T1', 'T4') AND magnitud IS NOT NULL)
        )
);

-- Cada línea y cada recinto tienen como mucho una etiqueta por generación,
-- porque los recintos de cada tipo y de los controles son conjuntos
-- disjuntos (apartado 4.5.2). Son índices únicos sobre expresiones: las
-- etiquetas sin línea (o sin recinto) dan una clave nula y no entran.
CREATE UNIQUE INDEX verdad.ux_etiqueta_linea
    ON verdad.etiqueta (
        CASE WHEN id_linea IS NOT NULL THEN id_generacion END,
        CASE WHEN id_linea IS NOT NULL THEN campana END,
        id_linea);

CREATE UNIQUE INDEX verdad.ux_etiqueta_recinto
    ON verdad.etiqueta (
        CASE WHEN dn_oid IS NOT NULL THEN id_generacion END,
        CASE WHEN dn_oid IS NOT NULL THEN campana END,
        dn_oid);

COMMENT ON TABLE verdad.etiqueta IS
    'Verdad de referencia: una etiqueta por cada anomalía y cada caso de control sembrados en una generación.';
COMMENT ON COLUMN verdad.etiqueta.id_generacion IS
    'Generación a la que pertenece la etiqueta. Referencia a GENERACION.';
COMMENT ON COLUMN verdad.etiqueta.n IS
    'Número de la etiqueta dentro de la generación.';
COMMENT ON COLUMN verdad.etiqueta.clase IS
    'T1 a T4: tipo de anomalía (Tabla 12). C1: control individual; C2: control concurrente; C3: control de pastos (apartado 4.5.2).';
COMMENT ON COLUMN verdad.etiqueta.campana IS
    'Campaña de la línea o del recinto etiquetado.';
COMMENT ON COLUMN verdad.etiqueta.id_linea IS
    'Línea etiquetada (DECL.LINEA). Nula en las clases que se etiquetan por recinto (T3 y C2).';
COMMENT ON COLUMN verdad.etiqueta.dn_oid IS
    'Recinto etiquetado o recinto de la línea etiquetada (CARTO.RECINTO). Nulo en T1, que cita un recinto inexistente.';
COMMENT ON COLUMN verdad.etiqueta.magnitud IS
    'Exceso relativo sembrado respecto de la superficie de referencia (0,03 = 3 %): de la línea en T2, C1 y C3, y de la suma de las líneas en T3 y C2. Nulo en T1 y T4.';


-- =====================================================================
-- 3. Privilegios de EVAL (Tabla 9)
-- =====================================================================

GRANT SELECT ON verdad.generacion TO eval;
GRANT SELECT ON verdad.etiqueta   TO eval;


-- =====================================================================
-- 4. Comprobaciones
-- =====================================================================

-- 4.1. Tablas. Esperado: ETIQUETA y GENERACION.
SELECT table_name, tablespace_name
  FROM all_tables
 WHERE owner = 'VERDAD'
 ORDER BY table_name;

-- 4.2. Restricciones con nombre. Esperado: todas ENABLED y VALIDATED.
SELECT table_name, constraint_name, constraint_type, status, validated
  FROM all_constraints
 WHERE owner = 'VERDAD'
   AND constraint_name NOT LIKE 'SYS\_%' ESCAPE '\'
 ORDER BY table_name, constraint_type, constraint_name;

-- 4.3. Índices. Esperado: PK_ETIQUETA, PK_GENERACION, UX_ETIQUETA_LINEA
--      y UX_ETIQUETA_RECINTO (estos dos, FUNCTION-BASED NORMAL), además
--      del índice del CLOB, con nombre del sistema.
SELECT index_name, index_type, uniqueness, status
  FROM all_indexes
 WHERE owner = 'VERDAD'
 ORDER BY index_name;

-- 4.4. Concesiones. Esperado: solo EVAL, con SELECT sobre ETIQUETA y
--      GENERACION. Ninguna a AUD (requisito RNF3).
SELECT grantee,
       table_name,
       LISTAGG(privilege, ', ') WITHIN GROUP (ORDER BY privilege) AS privilegios
  FROM all_tab_privs
 WHERE table_schema = 'VERDAD'
 GROUP BY grantee, table_name
 ORDER BY grantee, table_name;


-- =====================================================================
-- Para rehacer el esquema durante el desarrollo, en orden inverso:
--   DROP TABLE verdad.etiqueta   PURGE;
--   DROP TABLE verdad.generacion PURGE;
-- =====================================================================
