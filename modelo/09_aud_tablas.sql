-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- 09_aud_tablas.sql
-- Esquema AUD: tablas de la auditoría (apartados 4.3.3 y 4.6) y carga de
-- la tabla de compatibilidades (Tabla 10). Las vistas de análisis, el
-- paquete de auditoría y las vistas materializadas del visor irán en
-- scripts posteriores.
--
-- Ejecutar conectado como AUD a FREEPDB1, con «Ejecutar script» (F5),
-- después de 06_usuarios.sql y de 07_decl_tablas.sql. Guardar con
-- codificación UTF-8.
-- Los nombres llevan delante el esquema: los objetos se crean siempre en
-- AUD, y un usuario sin privilegios sobre AUD recibe un error sin crear
-- nada en otro esquema.
--
-- Orden de creación, impuesto por las claves ajenas:
--   1. COMPATIBILIDAD  2. VINCULO  3. EJECUCION  4. ALERTA
--
-- Claves ajenas hacia otros esquemas (privilegio REFERENCES concedido
-- directamente a AUD por 06 y 07):
--   COMPATIBILIDAD -> CARTO.USO_SIGPAC
--   VINCULO        -> DECL.LINEA y CARTO.RECINTO, compartiendo CAMPANA
--   EJECUCION      -> DECL.CARGA
-- ALERTA no tiene claves ajenas hacia DECL ni hacia CARTO: conserva las
-- alertas de ejecuciones anteriores aunque DECL se cargue de nuevo con
-- otra generación.
--
-- Solo se usa sintaxis disponible también en Oracle 19c (requisito RNF6).
-- =====================================================================


-- =====================================================================
-- 1. COMPATIBILIDAD
-- =====================================================================

CREATE TABLE aud.compatibilidad (
    uso              VARCHAR2(2 CHAR)   NOT NULL,
    grupo_declarado  VARCHAR2(2 CHAR)   NOT NULL,

    CONSTRAINT pk_compatibilidad
        PRIMARY KEY (uso, grupo_declarado),

    CONSTRAINT fk_compatibilidad_uso
        FOREIGN KEY (uso)
        REFERENCES carto.uso_sigpac (uso),

    CONSTRAINT ck_compatibilidad_grupo
        CHECK (grupo_declarado IN ('TC', 'CP', 'PT'))
);

COMMENT ON TABLE aud.compatibilidad IS
    'Pares admitidos de uso SIGPAC y grupo declarado (Tabla 10). Una línea vinculada cuyo par no figura aquí es una anomalía T4.';
COMMENT ON COLUMN aud.compatibilidad.uso IS
    'Uso SIGPAC del recinto. Referencia a CARTO.USO_SIGPAC.';
COMMENT ON COLUMN aud.compatibilidad.grupo_declarado IS
    'Grupo declarado en la línea: TC, CP o PT.';

-- Pares de la Tabla 10: los tres grupos en los usos agrícolas y en los de
-- la clase «otros»; ninguno en los no agrícolas. La clase de cada uso es
-- la de CARTO.USO_SIGPAC, cargada según el anexo IV del RD 1047/2022.
INSERT INTO aud.compatibilidad (uso, grupo_declarado)
SELECT u.uso, g.grupo
  FROM carto.uso_sigpac u
 CROSS JOIN (SELECT 'TC' AS grupo FROM dual
             UNION ALL
             SELECT 'CP' FROM dual
             UNION ALL
             SELECT 'PT' FROM dual) g
 WHERE u.clase IN ('AGRICOLA', 'OTROS');

COMMIT;


-- =====================================================================
-- 2. VINCULO
-- Correspondencia comprobada entre una línea y un recinto de la misma
-- campaña (apartado 4.3.3). La rellena la resolución de vínculos al
-- comienzo de cada ejecución de la auditoría (apartado 4.6.1).
-- =====================================================================

CREATE TABLE aud.vinculo (
    campana          NUMBER(4)    NOT NULL,
    id_linea         NUMBER(10)   NOT NULL,
    dn_oid           NUMBER(10)   NOT NULL,

    CONSTRAINT pk_vinculo
        PRIMARY KEY (campana, id_linea),

    -- Las dos claves ajenas comparten la columna CAMPANA, de modo que un
    -- vínculo entre una línea y un recinto de campañas distintas incumple
    -- una de ellas (criterio (c) del OE2).
    -- Al borrar líneas de DECL, por ejemplo para cargar otra generación,
    -- sus vínculos se borran con ellas: son datos derivados que cada
    -- ejecución vuelve a calcular.
    CONSTRAINT fk_vinculo_linea
        FOREIGN KEY (campana, id_linea)
        REFERENCES decl.linea (campana, id_linea)
        ON DELETE CASCADE,

    -- Sin borrado en cascada: no se pueden borrar recintos que tengan
    -- líneas vinculadas.
    CONSTRAINT fk_vinculo_recinto
        FOREIGN KEY (campana, dn_oid)
        REFERENCES carto.recinto (campana, dn_oid)
);

-- Oracle no indexa las claves ajenas automáticamente. El índice sirve
-- también para agregar las líneas por recinto (tipo T3).
CREATE INDEX aud.ix_vinculo_recinto
    ON aud.vinculo (campana, dn_oid);

COMMENT ON TABLE aud.vinculo IS
    'Líneas de declaración cuya referencia declarada coincide con un recinto de la cartografía de la misma campaña. Las líneas sin vínculo son anomalías T1.';
COMMENT ON COLUMN aud.vinculo.campana IS
    'Campaña, común a la línea y al recinto: forma parte de las dos claves ajenas.';
COMMENT ON COLUMN aud.vinculo.id_linea IS
    'Línea vinculada. Referencia a DECL.LINEA.';
COMMENT ON COLUMN aud.vinculo.dn_oid IS
    'Recinto con la referencia declarada. Referencia a CARTO.RECINTO.';


-- =====================================================================
-- 3. EJECUCION
-- =====================================================================

CREATE TABLE aud.ejecucion (
    id_ejecucion       NUMBER(10) GENERATED ALWAYS AS IDENTITY,
    id_generacion      NUMBER(10)                NOT NULL,
    tipo_tolerancia    VARCHAR2(8 CHAR)          NOT NULL,
    tolerancia         NUMBER                    NOT NULL,
    version_auditoria  VARCHAR2(40 CHAR)         NOT NULL,
    estado             VARCHAR2(8 CHAR)          DEFAULT 'EN_CURSO' NOT NULL,
    inicio             TIMESTAMP WITH TIME ZONE  DEFAULT SYSTIMESTAMP NOT NULL,
    fin                TIMESTAMP WITH TIME ZONE,
    mensaje            VARCHAR2(4000),

    CONSTRAINT pk_ejecucion
        PRIMARY KEY (id_ejecucion),

    CONSTRAINT fk_ejecucion_carga
        FOREIGN KEY (id_generacion)
        REFERENCES decl.carga (id_generacion),

    CONSTRAINT ck_ejecucion_tipo
        CHECK (tipo_tolerancia IN ('RELATIVA', 'ABSOLUTA')),

    -- Relativa: fracción de la superficie de referencia (0,02 = 2 %),
    -- menor que 1. Absoluta: metros cuadrados (0,1 ha = 1000). La Tabla 7
    -- incluye la tolerancia 0.
    CONSTRAINT ck_ejecucion_tolerancia
        CHECK (
            tolerancia >= 0
            AND (tipo_tolerancia = 'ABSOLUTA' OR tolerancia < 1)
        ),

    CONSTRAINT ck_ejecucion_estado
        CHECK (estado IN ('EN_CURSO', 'COMPLETA', 'FALLIDA')),

    CONSTRAINT ck_ejecucion_fin
        CHECK (
            (estado = 'EN_CURSO' AND fin IS NULL)
            OR
            (estado IN ('COMPLETA', 'FALLIDA') AND fin IS NOT NULL AND fin >= inicio)
        ),

    CONSTRAINT ck_ejecucion_mensaje
        CHECK (estado <> 'FALLIDA' OR mensaje IS NOT NULL)
);

-- Oracle no indexa las claves ajenas automáticamente.
CREATE INDEX aud.ix_ejecucion_generacion
    ON aud.ejecucion (id_generacion);

COMMENT ON TABLE aud.ejecucion IS
    'Ejecuciones de la auditoría, con la generación auditada, la tolerancia y la versión del código (requisitos RF6 y RNF4).';
COMMENT ON COLUMN aud.ejecucion.id_ejecucion IS
    'Identificador de la ejecución, asignado por el gestor.';
COMMENT ON COLUMN aud.ejecucion.id_generacion IS
    'Generación cargada en DECL al ejecutar la auditoría. Referencia a DECL.CARGA. EVAL la usa para cruzar las alertas con las etiquetas de VERDAD.';
COMMENT ON COLUMN aud.ejecucion.tipo_tolerancia IS
    'RELATIVA (fracción de la superficie de referencia) o ABSOLUTA (metros cuadrados).';
COMMENT ON COLUMN aud.ejecucion.tolerancia IS
    'Valor de la tolerancia: fracción menor que 1 si es relativa (0,02 = 2 %); metros cuadrados si es absoluta. Puede ser 0.';
COMMENT ON COLUMN aud.ejecucion.version_auditoria IS
    'Versión del código de auditoría que se ejecutó.';
COMMENT ON COLUMN aud.ejecucion.estado IS
    'EN_CURSO, COMPLETA o FALLIDA.';
COMMENT ON COLUMN aud.ejecucion.inicio IS
    'Fecha y hora de inicio, con zona horaria.';
COMMENT ON COLUMN aud.ejecucion.fin IS
    'Fecha y hora de fin, con zona horaria. Nula mientras está en curso.';
COMMENT ON COLUMN aud.ejecucion.mensaje IS
    'Mensaje de error de una ejecución fallida.';


-- =====================================================================
-- 4. ALERTA
-- =====================================================================

CREATE TABLE aud.alerta (
    id_ejecucion     NUMBER(10)          NOT NULL,
    n_alerta         NUMBER(10)          NOT NULL,
    tipo             VARCHAR2(2 CHAR)    NOT NULL,
    campana          NUMBER(4)           NOT NULL,
    id_linea         NUMBER(10),
    dn_oid           NUMBER(10),
    exceso           NUMBER,
    importe          NUMBER(12,2),

    CONSTRAINT pk_alerta
        PRIMARY KEY (id_ejecucion, n_alerta),

    -- Al borrar una ejecución, por ejemplo una fallida, se borran sus
    -- alertas.
    CONSTRAINT fk_alerta_ejecucion
        FOREIGN KEY (id_ejecucion)
        REFERENCES aud.ejecucion (id_ejecucion)
        ON DELETE CASCADE,

    -- Una sola alerta de cada tipo por línea o recinto en cada ejecución,
    -- para no contar dos veces un mismo exceso (apartado 4.6.2). En Oracle,
    -- dos filas con los mismos valores y nulos en las mismas columnas
    -- también se consideran repetidas.
    CONSTRAINT uk_alerta_caso
        UNIQUE (id_ejecucion, tipo, campana, id_linea, dn_oid),

    CONSTRAINT ck_alerta_tipo
        CHECK (tipo IN ('T1', 'T2', 'T3', 'T4')),

    -- Nivel de cada tipo (Tabla 12): T1, T2 y T4 por línea; T3 por recinto.
    -- T1 no tiene recinto, porque cita uno que no existe.
    CONSTRAINT ck_alerta_nivel
        CHECK (
            (tipo = 'T1' AND id_linea IS NOT NULL AND dn_oid IS NULL)
            OR
            (tipo IN ('T2', 'T4') AND id_linea IS NOT NULL AND dn_oid IS NOT NULL)
            OR
            (tipo = 'T3' AND id_linea IS NULL AND dn_oid IS NOT NULL)
        ),

    -- El exceso solo se calcula en T2 y T3, y queda nulo si la superficie
    -- de referencia es 0.
    CONSTRAINT ck_alerta_exceso
        CHECK (tipo IN ('T2', 'T3') OR exceso IS NULL),

    CONSTRAINT ck_alerta_importe
        CHECK (importe >= 0)
);

COMMENT ON TABLE aud.alerta IS
    'Alertas de cada ejecución de la auditoría, por línea (T1, T2 y T4) o por recinto (T3) (Tabla 12).';
COMMENT ON COLUMN aud.alerta.id_ejecucion IS
    'Ejecución que emitió la alerta. Referencia a EJECUCION.';
COMMENT ON COLUMN aud.alerta.n_alerta IS
    'Número de la alerta dentro de la ejecución.';
COMMENT ON COLUMN aud.alerta.tipo IS
    'Tipo de anomalía: T1 a T4 (Tabla 12).';
COMMENT ON COLUMN aud.alerta.campana IS
    'Campaña de la línea o del recinto.';
COMMENT ON COLUMN aud.alerta.id_linea IS
    'Línea afectada (DECL.LINEA). Nula en T3.';
COMMENT ON COLUMN aud.alerta.dn_oid IS
    'Recinto afectado o recinto de la línea afectada (CARTO.RECINTO). Nulo en T1.';
COMMENT ON COLUMN aud.alerta.exceso IS
    'Exceso relativo observado sobre la superficie de referencia (0,03 = 3 %): de la línea en T2 y de la suma de las líneas en T3. Nulo en T1 y T4, y si la superficie de referencia es 0.';
COMMENT ON COLUMN aud.alerta.importe IS
    'Importe pagado asociado, en euros: el de la línea, o la suma de los de las líneas del recinto en T3. Nulo si no hay pago.';


-- =====================================================================
-- 5. Privilegios de EVAL (Tabla 9)
-- =====================================================================

GRANT SELECT ON aud.ejecucion TO eval;
GRANT SELECT ON aud.alerta    TO eval;


-- =====================================================================
-- 6. Comprobaciones
-- =====================================================================

-- 6.1. Tablas. Esperado: ALERTA, COMPATIBILIDAD, EJECUCION y VINCULO.
SELECT table_name, tablespace_name
  FROM all_tables
 WHERE owner = 'AUD'
 ORDER BY table_name;

-- 6.2. Restricciones con nombre. Esperado: todas ENABLED y VALIDATED.
SELECT table_name, constraint_name, constraint_type, status, validated
  FROM all_constraints
 WHERE owner = 'AUD'
   AND constraint_name NOT LIKE 'SYS\_%' ESCAPE '\'
 ORDER BY table_name, constraint_type, constraint_name;

-- 6.3. Compatibilidades por clase de uso (Tabla 10). Esperado:
--      AGRICOLA 22 usos y 66 pares; NO_AGRICOLA 8 usos y 0 pares;
--      OTROS 2 usos y 6 pares. Total, 72 pares.
SELECT u.clase,
       COUNT(DISTINCT u.uso) AS usos,
       COUNT(c.uso)          AS pares
  FROM carto.uso_sigpac u
  LEFT JOIN aud.compatibilidad c
    ON c.uso = u.uso
 GROUP BY u.clase
 ORDER BY u.clase;

-- 6.4. Concesiones de AUD. Esperado: EVAL con SELECT sobre ALERTA y
--      EJECUCION.
SELECT grantee,
       table_name,
       LISTAGG(privilege, ', ') WITHIN GROUP (ORDER BY privilege) AS privilegios
  FROM all_tab_privs
 WHERE table_schema = 'AUD'
 GROUP BY grantee, table_name
 ORDER BY grantee, table_name;

-- 6.5. Separación de funciones (requisito RNF3): AUD no puede leer VERDAD.
--      Solo es una prueba si se ejecuta como AUD. Esperado: ninguna fila
--      en la consulta y, en el bloque, el error ORA-00942 (tabla o vista
--      inexistente), que es el que da el gestor cuando falta el privilegio.
SELECT owner, table_name
  FROM all_tables
 WHERE owner = 'VERDAD';

SET SERVEROUTPUT ON

DECLARE
    e_no_existe   EXCEPTION;
    PRAGMA EXCEPTION_INIT(e_no_existe, -942);
    e_sin_privilegio EXCEPTION;
    PRAGMA EXCEPTION_INIT(e_sin_privilegio, -1031);
    v_n           NUMBER;
BEGIN
    IF USER <> 'AUD' THEN
        DBMS_OUTPUT.PUT_LINE('Comprobación omitida: solo es válida conectado como AUD.');
        RETURN;
    END IF;

    EXECUTE IMMEDIATE 'SELECT COUNT(*) FROM verdad.etiqueta' INTO v_n;
    DBMS_OUTPUT.PUT_LINE('ERROR: AUD puede leer VERDAD.ETIQUETA (' || v_n || ' filas).');
EXCEPTION
    WHEN e_no_existe OR e_sin_privilegio THEN
        DBMS_OUTPUT.PUT_LINE('Correcto: AUD no puede leer VERDAD.ETIQUETA. ' || SQLERRM);
END;
/


-- =====================================================================
-- Para rehacer el esquema durante el desarrollo, en orden inverso:
--   DROP TABLE aud.alerta         PURGE;
--   DROP TABLE aud.ejecucion      PURGE;
--   DROP TABLE aud.vinculo        PURGE;
--   DROP TABLE aud.compatibilidad PURGE;
-- =====================================================================
