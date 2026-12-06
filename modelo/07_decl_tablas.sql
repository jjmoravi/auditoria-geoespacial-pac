-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- 07_decl_tablas.sql
-- Esquema DECL: declaraciones y pagos sintéticos (apartado 4.3.2) y
-- registro de las cargas de datos del generador.
--
-- Ejecutar conectado como DECL a FREEPDB1, con «Ejecutar script» (F5),
-- después de 06_usuarios.sql. Guardar con codificación UTF-8.
-- Los nombres llevan delante el esquema: los objetos se crean siempre en
-- DECL, y un usuario sin privilegios sobre DECL recibe un error sin crear
-- nada en otro esquema.
--
-- Orden de creación, impuesto por las claves ajenas:
--   1. CARGA  2. IMPORTE_UNITARIO  3. SOLICITANTE  4. SOLICITUD
--   5. LINEA  6. PAGO
--
-- - Los identificadores los asigna el generador (apartado 4.3.2): ninguna
--   tabla usa secuencias ni columnas de identidad.
-- - La campaña forma parte de todas las claves de la cadena de solicitud,
--   línea y pago (apartado 4.3.3).
-- - LINEA no tiene clave ajena hacia RECINTO: la referencia declarada se
--   conserva sin restricciones y su correspondencia con la cartografía se
--   registra en AUD.VINCULO (apartado 4.3.3).
-- - CARGA no figura en la Figura 7 (registro de cambios, C4-23).
--
-- Solo se usa sintaxis disponible también en Oracle 19c (requisito RNF6).
-- =====================================================================


-- =====================================================================
-- 1. CARGA
-- Una fila por cada carga de un conjunto de datos del generador. DECL
-- contiene en cada momento los datos de una sola generación: la de la
-- carga más reciente. AUD.EJECUCION anota la generación que audita cada
-- ejecución, y EVAL la usa para cruzar sus alertas con las etiquetas de
-- esa generación (Tabla 7: varias generaciones, cada una auditada con
-- seis tolerancias). El identificador es el de VERDAD.GENERACION; no hay
-- clave ajena porque DECL no tiene privilegios sobre VERDAD (Tabla 9), y
-- su coincidencia la garantiza el programa de carga.
-- =====================================================================

CREATE TABLE decl.carga (
    id_generacion    NUMBER(10)                NOT NULL,
    estado           VARCHAR2(8 CHAR)          DEFAULT 'EN_CURSO' NOT NULL,
    inicio           TIMESTAMP WITH TIME ZONE  DEFAULT SYSTIMESTAMP NOT NULL,
    fin              TIMESTAMP WITH TIME ZONE,

    CONSTRAINT pk_carga
        PRIMARY KEY (id_generacion),

    CONSTRAINT ck_carga_generacion
        CHECK (id_generacion > 0),

    CONSTRAINT ck_carga_estado
        CHECK (estado IN ('EN_CURSO', 'COMPLETA')),

    CONSTRAINT ck_carga_fin
        CHECK (
            (estado = 'EN_CURSO' AND fin IS NULL)
            OR
            (estado = 'COMPLETA' AND fin IS NOT NULL AND fin >= inicio)
        )
);

-- Como mucho, una carga en curso. Las filas que no están en curso dan una
-- clave nula y no entran en el índice.
CREATE UNIQUE INDEX decl.ux_carga_en_curso
    ON decl.carga (CASE WHEN estado = 'EN_CURSO' THEN 1 END);

COMMENT ON TABLE decl.carga IS
    'Cargas de los conjuntos de datos del generador en DECL. Las tablas de DECL contienen los datos de la carga más reciente.';
COMMENT ON COLUMN decl.carga.id_generacion IS
    'Identificador de la generación cargada, asignado en VERDAD.GENERACION. Lo anota cada ejecución de la auditoría (AUD.EJECUCION).';
COMMENT ON COLUMN decl.carga.estado IS
    'EN_CURSO mientras se carga; COMPLETA cuando ha terminado. La auditoría solo debe ejecutarse sobre una carga completa.';
COMMENT ON COLUMN decl.carga.inicio IS
    'Fecha y hora de inicio de la carga, con zona horaria.';
COMMENT ON COLUMN decl.carga.fin IS
    'Fecha y hora de fin de la carga, con zona horaria. Nula mientras está en curso.';


-- =====================================================================
-- 2. IMPORTE_UNITARIO
-- =====================================================================

CREATE TABLE decl.importe_unitario (
    campana          NUMBER(4)       NOT NULL,
    region           NUMBER(10)      NOT NULL,
    importe_ha       NUMBER(10,2)    NOT NULL,

    CONSTRAINT pk_importe_unitario
        PRIMARY KEY (campana, region),

    -- La región 0 contiene el importe por defecto de las líneas sobre
    -- recintos sin región asignada (apartado 4.3.2).
    CONSTRAINT ck_importe_unitario_region
        CHECK (region >= 0),

    CONSTRAINT ck_importe_unitario_importe
        CHECK (importe_ha > 0)
);

COMMENT ON TABLE decl.importe_unitario IS
    'Importes unitarios ficticios por campaña y región, con los que el generador calcula los pagos. No reproducen los de ninguna ayuda real.';
COMMENT ON COLUMN decl.importe_unitario.campana IS
    'Campaña.';
COMMENT ON COLUMN decl.importe_unitario.region IS
    'Región de la ayuda básica a la renta, con el código de RECINTO.REGION. 0: importe por defecto de los recintos sin región asignada.';
COMMENT ON COLUMN decl.importe_unitario.importe_ha IS
    'Importe ficticio por hectárea, en euros.';


-- =====================================================================
-- 3. SOLICITANTE
-- =====================================================================

CREATE TABLE decl.solicitante (
    id_solicitante   VARCHAR2(10 CHAR)  NOT NULL,
    provincia        NUMBER(10)         NOT NULL,
    municipio        NUMBER(5)          NOT NULL,

    CONSTRAINT pk_solicitante
        PRIMARY KEY (id_solicitante),

    -- Requisito RNF2: prefijo SOL y siete cifras. Son diez caracteres que
    -- empiezan por tres letras, un formato distinto del DNI (ocho cifras y
    -- una letra), del NIE (una letra, siete cifras y una letra) y del NIF
    -- de las personas jurídicas (una letra, siete cifras y un carácter de
    -- control).
    CONSTRAINT ck_solicitante_formato
        CHECK (REGEXP_LIKE(id_solicitante, '^SOL[0-9]{7}$')),

    CONSTRAINT ck_solicitante_provincia
        CHECK (provincia BETWEEN 1 AND 52)
);

COMMENT ON TABLE decl.solicitante IS
    'Solicitantes sintéticos, sin correspondencia con ninguna persona real.';
COMMENT ON COLUMN decl.solicitante.id_solicitante IS
    'Identificador sintético: SOL y siete cifras, un formato que no corresponde a ningún documento de identidad (requisito RNF2).';
COMMENT ON COLUMN decl.solicitante.provincia IS
    'Provincia del municipio de referencia del solicitante.';
COMMENT ON COLUMN decl.solicitante.municipio IS
    'Municipio de referencia del solicitante, con el código de RECINTO.MUNICIPIO. El generador agrupa los recintos de cada solicitante por municipio (apartado 4.5.1).';


-- =====================================================================
-- 4. SOLICITUD
-- =====================================================================

CREATE TABLE decl.solicitud (
    campana          NUMBER(4)          NOT NULL,
    id_solicitud     NUMBER(10)         NOT NULL,
    id_solicitante   VARCHAR2(10 CHAR)  NOT NULL,

    CONSTRAINT pk_solicitud
        PRIMARY KEY (campana, id_solicitud),

    -- Una solicitud por solicitante y campaña. Con el solicitante en
    -- primer lugar, el índice de esta restricción sirve también para la
    -- clave ajena.
    CONSTRAINT uk_solicitud_solicitante
        UNIQUE (id_solicitante, campana),

    CONSTRAINT fk_solicitud_solicitante
        FOREIGN KEY (id_solicitante)
        REFERENCES decl.solicitante (id_solicitante)
);

COMMENT ON TABLE decl.solicitud IS
    'Solicitudes sintéticas: una por solicitante y campaña.';
COMMENT ON COLUMN decl.solicitud.campana IS
    'Campaña de la solicitud.';
COMMENT ON COLUMN decl.solicitud.id_solicitud IS
    'Identificador de la solicitud dentro de la campaña, asignado por el generador.';
COMMENT ON COLUMN decl.solicitud.id_solicitante IS
    'Solicitante. Referencia a SOLICITANTE.';


-- =====================================================================
-- 5. LINEA
-- =====================================================================

CREATE TABLE decl.linea (
    campana           NUMBER(4)          NOT NULL,
    id_linea          NUMBER(10)         NOT NULL,
    id_solicitud      NUMBER(10)         NOT NULL,

    -- Referencia SIGPAC declarada, con los mismos tipos que en RECINTO
    provincia         NUMBER(10)         NOT NULL,
    municipio         NUMBER(5)          NOT NULL,
    agregado          NUMBER(5)          NOT NULL,
    zona              NUMBER(10)         NOT NULL,
    poligono          NUMBER(5)          NOT NULL,
    parcela           NUMBER(10)         NOT NULL,
    recinto           NUMBER(10)         NOT NULL,

    grupo_declarado   VARCHAR2(2 CHAR)   NOT NULL,
    sup_declarada_ha  NUMBER(10,4)       NOT NULL,

    CONSTRAINT pk_linea
        PRIMARY KEY (campana, id_linea),

    CONSTRAINT fk_linea_solicitud
        FOREIGN KEY (campana, id_solicitud)
        REFERENCES decl.solicitud (campana, id_solicitud),

    CONSTRAINT ck_linea_grupo
        CHECK (grupo_declarado IN ('TC', 'CP', 'PT')),

    CONSTRAINT ck_linea_superficie
        CHECK (sup_declarada_ha > 0)
);

-- Oracle no indexa las claves ajenas automáticamente.
CREATE INDEX decl.ix_linea_solicitud
    ON decl.linea (campana, id_solicitud);

COMMENT ON TABLE decl.linea IS
    'Líneas de declaración sintéticas: cada una cita un recinto por su referencia SIGPAC, tal como se declara. La correspondencia con la cartografía se registra en AUD.VINCULO.';
COMMENT ON COLUMN decl.linea.campana IS
    'Campaña de la línea.';
COMMENT ON COLUMN decl.linea.id_linea IS
    'Identificador de la línea dentro de la campaña, asignado por el generador.';
COMMENT ON COLUMN decl.linea.id_solicitud IS
    'Solicitud a la que pertenece la línea. Referencia a SOLICITUD.';
COMMENT ON COLUMN decl.linea.provincia IS
    'Provincia de la referencia SIGPAC declarada.';
COMMENT ON COLUMN decl.linea.municipio IS
    'Municipio de la referencia SIGPAC declarada.';
COMMENT ON COLUMN decl.linea.agregado IS
    'Agregado de la referencia SIGPAC declarada.';
COMMENT ON COLUMN decl.linea.zona IS
    'Zona de la referencia SIGPAC declarada.';
COMMENT ON COLUMN decl.linea.poligono IS
    'Polígono de la referencia SIGPAC declarada.';
COMMENT ON COLUMN decl.linea.parcela IS
    'Parcela de la referencia SIGPAC declarada.';
COMMENT ON COLUMN decl.linea.recinto IS
    'Recinto de la referencia SIGPAC declarada.';
COMMENT ON COLUMN decl.linea.grupo_declarado IS
    'Aprovechamiento declarado: TC (tierras de cultivo), CP (cultivos permanentes) o PT (pastos) (Tabla 10).';
COMMENT ON COLUMN decl.linea.sup_declarada_ha IS
    'Superficie declarada en hectáreas, con cuatro decimales (resolución de 1 m²). El gestor redondea los decimales que sobren, por lo que el generador debe escribir la superficie ya redondeada por defecto (apartado 4.5.1).';


-- =====================================================================
-- 6. PAGO
-- =====================================================================

CREATE TABLE decl.pago (
    campana          NUMBER(4)       NOT NULL,
    id_pago          NUMBER(10)      NOT NULL,
    id_linea         NUMBER(10)      NOT NULL,
    importe          NUMBER(12,2)    NOT NULL,

    CONSTRAINT pk_pago
        PRIMARY KEY (campana, id_pago),

    -- Un único pago por línea (apartado 4.3.2). El índice de esta
    -- restricción sirve también para la clave ajena.
    CONSTRAINT uk_pago_linea
        UNIQUE (campana, id_linea),

    CONSTRAINT fk_pago_linea
        FOREIGN KEY (campana, id_linea)
        REFERENCES decl.linea (campana, id_linea),

    CONSTRAINT ck_pago_importe
        CHECK (importe >= 0)
);

COMMENT ON TABLE decl.pago IS
    'Pagos sintéticos: uno por línea, igual a la superficie declarada por el importe unitario de la región del recinto. Las líneas que citan un recinto inexistente no tienen pago.';
COMMENT ON COLUMN decl.pago.campana IS
    'Campaña del pago.';
COMMENT ON COLUMN decl.pago.id_pago IS
    'Identificador del pago dentro de la campaña, asignado por el generador.';
COMMENT ON COLUMN decl.pago.id_linea IS
    'Línea pagada. Referencia a LINEA.';
COMMENT ON COLUMN decl.pago.importe IS
    'Importe pagado, en euros.';


-- =====================================================================
-- 7. Privilegios de AUD (Tabla 9): lectura y referencia sobre las tablas
--    de DECL que utiliza. REFERENCES le permite crear las claves ajenas
--    de VINCULO hacia LINEA y de EJECUCION hacia CARGA.
-- =====================================================================

GRANT SELECT, REFERENCES ON decl.linea TO aud;
GRANT SELECT, REFERENCES ON decl.carga TO aud;
GRANT SELECT             ON decl.pago  TO aud;


-- =====================================================================
-- 8. Comprobaciones
-- =====================================================================

-- 8.1. Tablas. Esperado: CARGA, IMPORTE_UNITARIO, LINEA, PAGO, SOLICITANTE
--      y SOLICITUD.
SELECT table_name, tablespace_name
  FROM all_tables
 WHERE owner = 'DECL'
 ORDER BY table_name;

-- 8.2. Restricciones con nombre. Esperado: todas ENABLED y VALIDATED.
--      Las NOT NULL, con nombre del sistema, se comprueban en
--      prueba_oe2.sql.
SELECT table_name, constraint_name, constraint_type, status, validated
  FROM all_constraints
 WHERE owner = 'DECL'
   AND constraint_name NOT LIKE 'SYS\_%' ESCAPE '\'
 ORDER BY table_name, constraint_type, constraint_name;

-- 8.3. Concesiones. Esperado: AUD con REFERENCES y SELECT sobre CARGA y
--      LINEA, y con SELECT sobre PAGO.
SELECT grantee,
       table_name,
       LISTAGG(privilege, ', ') WITHIN GROUP (ORDER BY privilege) AS privilegios
  FROM all_tab_privs
 WHERE table_schema = 'DECL'
 GROUP BY grantee, table_name
 ORDER BY grantee, table_name;

-- 8.4. Lectura de CARTO desde DECL (Tabla 9). Solo es una prueba si se
--      ejecuta como DECL. Esperado: 32 usos y, según los recuentos de la
--      bitácora, 2.088.365 recintos auditables (2.088.385 menos los 20 sin
--      corregir). Unos segundos.
SELECT COUNT(*) AS usos FROM carto.uso_sigpac;

SELECT COUNT(*) AS recintos_auditables FROM carto.recinto_auditable;

-- 8.5. Regiones de los recintos, para los importes unitarios del
--      generador. La región 0 se reserva para el importe por defecto:
--      no debe aparecer como código. Recorre RECINTO entero, por lo que
--      tarda más que las anteriores.
SELECT region, COUNT(*) AS recintos
  FROM carto.recinto
 GROUP BY region
 ORDER BY region NULLS FIRST;


-- =====================================================================
-- Para rehacer el esquema durante el desarrollo, en orden inverso. Si ya
-- existen las tablas de AUD, hay que borrar antes VINCULO y EJECUCION,
-- porque sus claves ajenas apuntan a LINEA y a CARGA:
--   DROP TABLE decl.pago             PURGE;
--   DROP TABLE decl.linea            PURGE;
--   DROP TABLE decl.solicitud        PURGE;
--   DROP TABLE decl.solicitante      PURGE;
--   DROP TABLE decl.importe_unitario PURGE;
--   DROP TABLE decl.carga            PURGE;
-- =====================================================================
