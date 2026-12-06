-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- 02_carto_tablas.sql
-- Esquema CARTO: tablas de la cartografía SIGPAC y de su registro de carga.
--
-- Ejecutar conectado como CARTO a la base de datos conectable FREEPDB1.
-- Guardar el fichero con codificación UTF-8 (los comentarios llevan tildes).
--
-- Orden de creación, impuesto por las claves ajenas:
--   1. FICHERO_CARGA  2. USO_SIGPAC  3. RECINTO
--   4. INCIDENCIA_GEOM  5. RECHAZO_CARGA
--
-- Solo se usa sintaxis disponible también en Oracle 19c (requisito RNF6).
-- Los metadatos espaciales y el índice espacial se crean en un script
-- posterior, una vez terminada la carga (apartado 4.3.4).
-- =====================================================================


-- =====================================================================
-- 1. FICHERO_CARGA
-- Un fichero por campaña y provincia. El cargador reutiliza la fila si
-- reintenta una carga interrumpida (estado EN_CURSO).
-- =====================================================================

CREATE TABLE fichero_carga (
    id_fichero       NUMBER GENERATED ALWAYS AS IDENTITY,
    campana          NUMBER(4)                 NOT NULL,
    provincia        NUMBER(10)                NOT NULL,

    nombre_zip       VARCHAR2(255 CHAR)        NOT NULL,
    nombre_gpkg      VARCHAR2(255 CHAR)        NOT NULL,
    sha256_zip       CHAR(64)                  NOT NULL,
    sha256_gpkg      CHAR(64)                  NOT NULL,

    fecha_vigencia   DATE                      NOT NULL,
    fecha_descarga   TIMESTAMP WITH TIME ZONE,

    srid             NUMBER(10)                NOT NULL,
    n_registros      NUMBER(10)                NOT NULL,

    anillos_ext_invertidos NUMBER(10)          DEFAULT 0 NOT NULL,
    anillos_int_invertidos NUMBER(10)          DEFAULT 0 NOT NULL,

    estado           VARCHAR2(8 CHAR)          DEFAULT 'EN_CURSO' NOT NULL,
    inicio           TIMESTAMP WITH TIME ZONE  DEFAULT SYSTIMESTAMP NOT NULL,
    fin              TIMESTAMP WITH TIME ZONE,

    CONSTRAINT pk_fichero_carga
        PRIMARY KEY (id_fichero),

    -- Una sola cartografía por campaña y provincia.
    CONSTRAINT uk_fichero_carga_provincia
        UNIQUE (campana, provincia),

    -- Clave referenciada por RECINTO para garantizar que cada recinto
    -- tiene la campaña y la provincia de su fichero.
    CONSTRAINT uk_fichero_carga_ref
        UNIQUE (id_fichero, campana, provincia),

    CONSTRAINT ck_fichero_carga_estado
        CHECK (estado IN ('EN_CURSO', 'COMPLETA')),

    CONSTRAINT ck_fichero_carga_fin
        CHECK (
            (estado = 'EN_CURSO' AND fin IS NULL)
            OR
            (estado = 'COMPLETA' AND fin IS NOT NULL AND fin >= inicio)
        ),

    CONSTRAINT ck_fichero_carga_provincia
        CHECK (provincia BETWEEN 1 AND 52),

    CONSTRAINT ck_fichero_carga_sha_zip
        CHECK (REGEXP_LIKE(sha256_zip, '^[0-9a-f]{64}$')),

    CONSTRAINT ck_fichero_carga_sha_gpkg
        CHECK (REGEXP_LIKE(sha256_gpkg, '^[0-9a-f]{64}$')),

    CONSTRAINT ck_fichero_carga_registros
        CHECK (n_registros >= 0),

    CONSTRAINT ck_fichero_carga_invertidos
        CHECK (anillos_ext_invertidos >= 0 AND anillos_int_invertidos >= 0)
);

COMMENT ON TABLE fichero_carga IS
    'Registro de los ficheros GeoPackage del FEGA cargados en RECINTO: uno por campaña y provincia.';
COMMENT ON COLUMN fichero_carga.id_fichero IS
    'Identificador interno del fichero cargado.';
COMMENT ON COLUMN fichero_carga.campana IS
    'Campaña de la cartografía.';
COMMENT ON COLUMN fichero_carga.provincia IS
    'Código de la provincia del fichero.';
COMMENT ON COLUMN fichero_carga.nombre_zip IS
    'Nombre del fichero comprimido descargado del servicio del FEGA.';
COMMENT ON COLUMN fichero_carga.nombre_gpkg IS
    'Nombre del fichero GeoPackage contenido en el comprimido.';
COMMENT ON COLUMN fichero_carga.sha256_zip IS
    'Resumen SHA-256 del fichero comprimido, en hexadecimal y minúsculas.';
COMMENT ON COLUMN fichero_carga.sha256_gpkg IS
    'Resumen SHA-256 del fichero GeoPackage, en hexadecimal y minúsculas.';
COMMENT ON COLUMN fichero_carga.fecha_vigencia IS
    'Fecha de vigencia de la cartografía, tomada del nombre del fichero.';
COMMENT ON COLUMN fichero_carga.fecha_descarga IS
    'Fecha y hora de descarga del fichero, con zona horaria.';
COMMENT ON COLUMN fichero_carga.srid IS
    'Sistema de referencia de la capa de recintos según el GeoPackage (código EPSG).';
COMMENT ON COLUMN fichero_carga.n_registros IS
    'Número de recintos del fichero según la inspección previa. Sirve de control del recuento cargado (OE1, criterio a).';
COMMENT ON COLUMN fichero_carga.anillos_ext_invertidos IS
    'Anillos exteriores de los recintos cargados cuyo orden de vértices invirtió el cargador porque estaban en sentido horario (Oracle exige antihorario).';
COMMENT ON COLUMN fichero_carga.anillos_int_invertidos IS
    'Anillos interiores de los recintos cargados cuyo orden de vértices invirtió el cargador porque estaban en sentido antihorario (Oracle exige horario).';
COMMENT ON COLUMN fichero_carga.estado IS
    'Estado de la carga: EN_CURSO mientras se carga, COMPLETA cuando ha terminado.';
COMMENT ON COLUMN fichero_carga.inicio IS
    'Fecha y hora de inicio de la carga, con zona horaria.';
COMMENT ON COLUMN fichero_carga.fin IS
    'Fecha y hora de fin de la carga, con zona horaria. Nula mientras está en curso.';


-- =====================================================================
-- 2. USO_SIGPAC
-- =====================================================================

CREATE TABLE uso_sigpac (
    uso              VARCHAR2(2 CHAR)   NOT NULL,
    descripcion      VARCHAR2(60 CHAR)  NOT NULL,
    clase            VARCHAR2(15 CHAR)  NOT NULL,
    grupo            VARCHAR2(2 CHAR),

    CONSTRAINT pk_uso_sigpac
        PRIMARY KEY (uso),

    CONSTRAINT ck_uso_sigpac_formato
        CHECK (
            NVL(LENGTH(TRIM(uso)), 0) = 2
            AND uso = UPPER(uso)
        ),

    CONSTRAINT ck_uso_sigpac_clase
        CHECK (clase IN ('AGRICOLA', 'NO_AGRICOLA', 'OTROS')),

    CONSTRAINT ck_uso_sigpac_grupo_val
        CHECK (grupo IN ('TC', 'CP', 'PT')),

    CONSTRAINT ck_uso_sigpac_clase_grupo
        CHECK (
            (clase = 'AGRICOLA' AND grupo IS NOT NULL)
            OR
            (clase <> 'AGRICOLA' AND grupo IS NULL)
        )
);

COMMENT ON TABLE uso_sigpac IS
    'Usos SIGPAC con su clasificación según el anexo IV del Real Decreto 1047/2022.';
COMMENT ON COLUMN uso_sigpac.uso IS
    'Código del uso SIGPAC, según la tabla cod_usosigpac del fichero del FEGA.';
COMMENT ON COLUMN uso_sigpac.descripcion IS
    'Descripción del uso, tal como figura en la tabla cod_usosigpac.';
COMMENT ON COLUMN uso_sigpac.clase IS
    'Clase según el anexo IV del RD 1047/2022: AGRICOLA, NO_AGRICOLA u OTROS.';
COMMENT ON COLUMN uso_sigpac.grupo IS
    'Grupo de los usos agrícolas: TC (tierras de cultivo), CP (cultivos permanentes) o PT (pastos). Nulo en las demás clases.';


-- =====================================================================
-- 3. RECINTO
-- Copia fiel de la capa recinto del GeoPackage. No se imponen
-- restricciones de dominio sobre los atributos del FEGA (por ejemplo,
-- csp entre 0 y 100) para no perder recintos por valores que el trabajo
-- no controla; esos dominios se comprueban tras la carga con consultas.
-- =====================================================================

CREATE TABLE recinto (
    campana          NUMBER(4)           NOT NULL,
    dn_oid           NUMBER(10)          NOT NULL,

    -- Referencia SIGPAC, en su orden natural
    provincia        NUMBER(10)          NOT NULL,
    municipio        NUMBER(5)           NOT NULL,
    agregado         NUMBER(5)           NOT NULL,
    zona             NUMBER(10)          NOT NULL,
    poligono         NUMBER(5)           NOT NULL,
    parcela          NUMBER(10)          NOT NULL,
    recinto          NUMBER(10)          NOT NULL,

    dn_surface       NUMBER              NOT NULL,

    pendiente_media  NUMBER(5),
    altitud          NUMBER(5),
    csp              NUMBER(5),
    coef_regadio     NUMBER(5),

    uso_sigpac       VARCHAR2(2 CHAR)    NOT NULL,
    incidencias      VARCHAR2(50 CHAR),
    region           NUMBER(10),

    geom             MDSYS.SDO_GEOMETRY  NOT NULL,
    sup_geom         NUMBER,

    id_fichero       NUMBER              NOT NULL,

    CONSTRAINT pk_recinto
        PRIMARY KEY (campana, dn_oid),

    CONSTRAINT uk_recinto_referencia
        UNIQUE (campana, provincia, municipio, agregado,
                zona, poligono, parcela, recinto),

    CONSTRAINT fk_recinto_uso_sigpac
        FOREIGN KEY (uso_sigpac)
        REFERENCES uso_sigpac (uso),

    -- La clave compuesta impide asociar un recinto a un fichero de otra
    -- campaña o de otra provincia (mismo principio que el apartado 4.3.3).
    CONSTRAINT fk_recinto_fichero
        FOREIGN KEY (id_fichero, campana, provincia)
        REFERENCES fichero_carga (id_fichero, campana, provincia)
);

-- Oracle no indexa las claves ajenas automáticamente. Sin este índice,
-- borrar los recintos de un fichero recorrería la tabla completa.
CREATE INDEX ix_recinto_fichero
    ON recinto (id_fichero, campana, provincia);

COMMENT ON TABLE recinto IS
    'Recintos SIGPAC cargados desde los ficheros GeoPackage del FEGA, uno por recinto y campaña.';
COMMENT ON COLUMN recinto.campana IS
    'Campaña de la cartografía. No figura en el fichero: la asigna el cargador.';
COMMENT ON COLUMN recinto.dn_oid IS
    'Identificador del recinto asignado por el FEGA (DN_OID).';
COMMENT ON COLUMN recinto.provincia IS
    'Código de la provincia (PROVINCIA).';
COMMENT ON COLUMN recinto.municipio IS
    'Código del municipio de Catastro (MUNICIPIO).';
COMMENT ON COLUMN recinto.agregado IS
    'Código del agregado (AGREGADO).';
COMMENT ON COLUMN recinto.zona IS
    'Código de la zona (ZONA).';
COMMENT ON COLUMN recinto.poligono IS
    'Código del polígono (POLIGONO).';
COMMENT ON COLUMN recinto.parcela IS
    'Código de la parcela (PARCELA).';
COMMENT ON COLUMN recinto.recinto IS
    'Código del recinto (RECINTO).';
COMMENT ON COLUMN recinto.dn_surface IS
    'Superficie de la geometría del recinto en metros cuadrados, según el FEGA (DN_SURFACE). Control de la superficie calculada.';
COMMENT ON COLUMN recinto.pendiente_media IS
    'Pendiente media del terreno del recinto en tanto por mil (PENDIENTE_MEDIA).';
COMMENT ON COLUMN recinto.altitud IS
    'Altitud media del terreno del recinto en metros (ALTITUD).';
COMMENT ON COLUMN recinto.csp IS
    'Coeficiente de subvencionabilidad en pastos en tanto por ciento, de 0 a 100 o nulo (CSP).';
COMMENT ON COLUMN recinto.coef_regadio IS
    'Coeficiente de regadío en tierras arables en tanto por ciento, de 0 (secano completo) a 100 (regadío completo) o nulo (COEF_REGADIO).';
COMMENT ON COLUMN recinto.uso_sigpac IS
    'Uso SIGPAC asignado al recinto (USO_SIGPAC). Referencia a USO_SIGPAC.';
COMMENT ON COLUMN recinto.incidencias IS
    'Incidencias del uso asignado: lista de códigos separados por comas (INCIDENCIAS). Descripción en la tabla cod_incidencia del fichero.';
COMMENT ON COLUMN recinto.region IS
    'Región de la ayuda básica a la renta para la sostenibilidad, según las declaraciones de la campaña 2020 (REGION). Descripción en cod_region_2023.';
COMMENT ON COLUMN recinto.geom IS
    'Geometría del recinto (DN_GEOM), con el sistema de referencia del fichero de origen registrado en FICHERO_CARGA.SRID.';
COMMENT ON COLUMN recinto.sup_geom IS
    'Superficie del recinto en metros cuadrados calculada por el gestor con SDO_GEOM.SDO_AREA. Nula hasta el cálculo.';
COMMENT ON COLUMN recinto.id_fichero IS
    'Fichero del que procede el recinto. Referencia a FICHERO_CARGA.';


-- =====================================================================
-- 4. INCIDENCIA_GEOM
-- =====================================================================

CREATE TABLE incidencia_geom (
    campana          NUMBER(4)                 NOT NULL,
    dn_oid           NUMBER(10)                NOT NULL,

    tolerancia       NUMBER                    NOT NULL,
    error_original   VARCHAR2(4000)            NOT NULL,
    geom_original    MDSYS.SDO_GEOMETRY        NOT NULL,

    resultado        VARCHAR2(12 CHAR)         NOT NULL,
    error_posterior  VARCHAR2(4000),
    correccion       VARCHAR2(20 CHAR),
    fecha            TIMESTAMP WITH TIME ZONE  DEFAULT SYSTIMESTAMP NOT NULL,

    CONSTRAINT pk_incidencia_geom
        PRIMARY KEY (campana, dn_oid),

    -- Al borrar los recintos de una provincia para recargarla, sus
    -- incidencias se borran con ellos.
    CONSTRAINT fk_incidencia_geom_recinto
        FOREIGN KEY (campana, dn_oid)
        REFERENCES recinto (campana, dn_oid)
        ON DELETE CASCADE,

    CONSTRAINT ck_incidencia_geom_resultado
        CHECK (resultado IN ('CORREGIDA', 'NO_CORREGIDA')),

    -- NVL evita que un nulo deje pasar la restricción por valor desconocido.
    CONSTRAINT ck_incidencia_geom_coherencia
        CHECK (
            (resultado = 'CORREGIDA'    AND NVL(error_posterior, '-') =  'TRUE')
            OR
            (resultado = 'NO_CORREGIDA' AND NVL(error_posterior, '-') <> 'TRUE')
        ),

    CONSTRAINT ck_incidencia_geom_tolerancia
        CHECK (tolerancia > 0),

    -- La corrección aplicada solo consta si la geometría quedó corregida.
    CONSTRAINT ck_incidencia_geom_correccion
        CHECK (
            (resultado = 'CORREGIDA'    AND NVL(correccion, '-') IN ('RECTIFY', 'RECTIFY_POLIGONOS'))
            OR
            (resultado = 'NO_CORREGIDA' AND correccion IS NULL)
        )
);

COMMENT ON TABLE incidencia_geom IS
    'Geometrías no válidas detectadas tras la carga, con su error original y el resultado de la corrección.';
COMMENT ON COLUMN incidencia_geom.campana IS
    'Campaña del recinto afectado.';
COMMENT ON COLUMN incidencia_geom.dn_oid IS
    'Identificador del recinto afectado.';
COMMENT ON COLUMN incidencia_geom.tolerancia IS
    'Tolerancia empleada en la validación y en la corrección, en metros para datos geodésicos.';
COMMENT ON COLUMN incidencia_geom.error_original IS
    'Resultado de SDO_GEOM.VALIDATE_GEOMETRY_WITH_CONTEXT sobre la geometría cargada: código de error y contexto.';
COMMENT ON COLUMN incidencia_geom.geom_original IS
    'Geometría tal como se cargó, antes de corregirla.';
COMMENT ON COLUMN incidencia_geom.resultado IS
    'CORREGIDA si la geometría rectificada supera la nueva validación, NO_CORREGIDA en otro caso.';
COMMENT ON COLUMN incidencia_geom.error_posterior IS
    'Resultado de la validación tras SDO_UTIL.RECTIFY_GEOMETRY (TRUE si es válida), motivo por el que no quedó ningún polígono o mensaje de la excepción si la corrección falló.';
COMMENT ON COLUMN incidencia_geom.correccion IS
    'Corrección aplicada: RECTIFY si bastó SDO_UTIL.RECTIFY_GEOMETRY, RECTIFY_POLIGONOS si devolvió una colección y se conservaron solo sus polígonos. Nula si no se pudo corregir.';
COMMENT ON COLUMN incidencia_geom.fecha IS
    'Fecha y hora del tratamiento, con zona horaria.';


-- =====================================================================
-- 5. RECHAZO_CARGA
-- =====================================================================

CREATE TABLE rechazo_carga (
    id_fichero       NUMBER                    NOT NULL,
    dn_oid           NUMBER(10)                NOT NULL,
    tipo_motivo      VARCHAR2(30 CHAR)         NOT NULL,
    motivo           VARCHAR2(4000)            NOT NULL,
    fecha            TIMESTAMP WITH TIME ZONE  DEFAULT SYSTIMESTAMP NOT NULL,

    CONSTRAINT pk_rechazo_carga
        PRIMARY KEY (id_fichero, dn_oid),

    CONSTRAINT fk_rechazo_carga_fichero
        FOREIGN KEY (id_fichero)
        REFERENCES fichero_carga (id_fichero)
        ON DELETE CASCADE,

    CONSTRAINT ck_rechazo_carga_tipo
        CHECK (tipo_motivo IN ('CABECERA_NO_VALIDA',
                               'WKB_NO_VALIDO',
                               'GEOMETRIA_VACIA',
                               'TIPO_NO_ADMITIDO',
                               'DIMENSION_NO_ADMITIDA',
                               'ERROR_INSERCION'))
);

COMMENT ON TABLE rechazo_carga IS
    'Filas del fichero de origen que no se cargaron en RECINTO, con su motivo.';
COMMENT ON COLUMN rechazo_carga.id_fichero IS
    'Fichero de origen. Referencia a FICHERO_CARGA.';
COMMENT ON COLUMN rechazo_carga.dn_oid IS
    'Identificador del recinto rechazado (DN_OID).';
COMMENT ON COLUMN rechazo_carga.tipo_motivo IS
    'Categoría del rechazo: cabecera GeoPackage no válida, WKB mal formado, geometría vacía, tipo o dimensión no admitidos, o error del gestor al insertar.';
COMMENT ON COLUMN rechazo_carga.motivo IS
    'Descripción del rechazo, con el mensaje de error del gestor cuando lo hubo.';
COMMENT ON COLUMN rechazo_carga.fecha IS
    'Fecha y hora del rechazo, con zona horaria.';


-- =====================================================================
-- Para rehacer el esquema durante el desarrollo (orden inverso):
--   DROP TABLE rechazo_carga   PURGE;
--   DROP TABLE incidencia_geom PURGE;
--   DROP TABLE recinto         PURGE;
--   DROP TABLE uso_sigpac      PURGE;
--   DROP TABLE fichero_carga   PURGE;
-- =====================================================================
