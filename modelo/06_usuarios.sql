-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- 06_usuarios.sql
-- Usuarios DECL, VERDAD, AUD, EVAL y VISOR de la Tabla 9, con sus espacios
-- de tablas y sus privilegios de sistema, y privilegios de DECL y AUD
-- sobre los objetos de CARTO.
--
-- Ejecutar conectado como SYSTEM a FREEPDB1, con «Ejecutar script» (F5),
-- después de los scripts 01 a 05. Guardar con codificación UTF-8.
--
-- Pide la contraseña de cada usuario. No se guardan en el script ni
-- aparecen en la salida (SET VERIFY OFF), y al final se borran las
-- variables. No pueden contener comillas de ningún tipo. El bloque que
-- las usa captura sus propios errores y muestra solo el mensaje del
-- gestor, para que SQL Developer no repita en la salida el texto del
-- bloque con las contraseñas sustituidas.
-- Requiere verificación: si el cuadro de SQL Developer oculta lo que se
-- escribe (opción HIDE de ACCEPT).
--
-- Se puede repetir: los espacios de tablas y los usuarios que ya existen
-- no se modifican (tampoco su contraseña), y repetir una concesión no da
-- error.
--
-- Espacios de tablas: uno por esquema con objetos propios, como
-- CARTO_DATA, y en su mismo directorio. Los tamaños máximos son una
-- salvaguarda: el límite efectivo es el de 12 GB de datos de usuario de la
-- edición Free.
--
-- Privilegios (Tabla 9). Todos se conceden directamente a cada usuario y
-- ninguno mediante roles: los procedimientos almacenados no usan los
-- privilegios recibidos por un rol, y REFERENCES no puede concederse a un
-- rol (apartado 4.2).
--   DECL    CREATE SESSION y CREATE TABLE. Lectura de CARTO.RECINTO,
--           CARTO.RECINTO_AUDITABLE y CARTO.USO_SIGPAC, para el generador.
--   VERDAD  CREATE SESSION, CREATE TABLE y CREATE SEQUENCE (la columna de
--           identidad de GENERACION lo necesita). Ninguno sobre otros
--           esquemas.
--   AUD     CREATE SESSION, CREATE TABLE, CREATE VIEW, CREATE PROCEDURE,
--           CREATE SEQUENCE (columna de identidad de EJECUCION) y CREATE
--           MATERIALIZED VIEW. Lectura y referencia sobre CARTO.RECINTO y
--           CARTO.USO_SIGPAC, y lectura de CARTO.RECINTO_AUDITABLE. Los
--           privilegios sobre DECL los concede 07_decl_tablas.sql. Ninguno
--           sobre VERDAD (requisito RNF3).
--   EVAL    CREATE SESSION. La lectura de AUD y de VERDAD la conceden
--           08_verdad_tablas.sql y 09_aud_tablas.sql.
--   VISOR   CREATE SESSION. La lectura de las vistas materializadas del
--           visor se concederá al crearlas.
--
-- Solo se usa sintaxis disponible también en Oracle 19c (requisito RNF6).
-- =====================================================================

SET SERVEROUTPUT ON
SET VERIFY OFF

ACCEPT clave_decl   CHAR PROMPT 'Contraseña de DECL: '   HIDE
ACCEPT clave_verdad CHAR PROMPT 'Contraseña de VERDAD: ' HIDE
ACCEPT clave_aud    CHAR PROMPT 'Contraseña de AUD: '    HIDE
ACCEPT clave_eval   CHAR PROMPT 'Contraseña de EVAL: '   HIDE
ACCEPT clave_visor  CHAR PROMPT 'Contraseña de VISOR: '  HIDE


-- =====================================================================
-- 1. Espacios de tablas
-- =====================================================================

DECLARE
    v_dir  VARCHAR2(513);

    PROCEDURE crear_espacio (p_nombre  IN VARCHAR2,
                             p_tamano  IN VARCHAR2,
                             p_maximo  IN VARCHAR2) IS
        v_n  PLS_INTEGER;
    BEGIN
        SELECT COUNT(*)
          INTO v_n
          FROM dba_tablespaces
         WHERE tablespace_name = p_nombre;

        IF v_n > 0 THEN
            DBMS_OUTPUT.PUT_LINE(p_nombre || ': ya existía; no se modifica.');
        ELSE
            EXECUTE IMMEDIATE 'CREATE TABLESPACE ' || p_nombre
                || ' DATAFILE ''' || v_dir || LOWER(p_nombre) || '01.dbf'''
                || ' SIZE ' || p_tamano || ' REUSE'
                || ' AUTOEXTEND ON NEXT ' || p_tamano
                || ' MAXSIZE ' || p_maximo;
            DBMS_OUTPUT.PUT_LINE(p_nombre || ': creado.');
        END IF;
    END crear_espacio;

BEGIN
    IF USER <> 'SYSTEM' OR SYS_CONTEXT('USERENV', 'CON_NAME') <> 'FREEPDB1' THEN
        RAISE_APPLICATION_ERROR(-20001,
            'Ejecute el script como SYSTEM conectado a FREEPDB1.');
    END IF;

    -- Directorio de los ficheros de datos: el de CARTO_DATA.
    SELECT SUBSTR(file_name, 1, INSTR(file_name, '/', -1))
      INTO v_dir
      FROM dba_data_files
     WHERE tablespace_name = 'CARTO_DATA'
       AND ROWNUM = 1;

    crear_espacio('DECL_DATA',   '100M', '2G');
    crear_espacio('VERDAD_DATA', '50M',  '1G');
    crear_espacio('AUD_DATA',    '100M', '4G');
END;
/


-- =====================================================================
-- 2. Usuarios
-- Este bloque no termina nunca con error: si algo falla, muestra el
-- mensaje del gestor y sigue con el usuario siguiente.
-- =====================================================================

DECLARE
    -- p_espacio nulo: usuario sin objetos propios, sin cuota en ningún
    -- espacio de tablas.
    PROCEDURE crear_usuario (p_nombre   IN VARCHAR2,
                             p_clave    IN VARCHAR2,
                             p_espacio  IN VARCHAR2) IS
        v_n  PLS_INTEGER;
    BEGIN
        SELECT COUNT(*)
          INTO v_n
          FROM dba_users
         WHERE username = p_nombre;

        IF v_n > 0 THEN
            DBMS_OUTPUT.PUT_LINE(p_nombre || ': ya existía; no se modifica su contraseña.');
        ELSIF p_clave IS NULL
              OR INSTR(p_clave, '"') > 0
              OR INSTR(p_clave, '''') > 0 THEN
            DBMS_OUTPUT.PUT_LINE(p_nombre || ': NO CREADO, la contraseña está vacía o tiene comillas.');
        ELSE
            EXECUTE IMMEDIATE 'CREATE USER ' || p_nombre
                || ' IDENTIFIED BY "' || p_clave || '"'
                || CASE
                       WHEN p_espacio IS NOT NULL THEN
                           ' DEFAULT TABLESPACE ' || p_espacio
                           || ' QUOTA UNLIMITED ON ' || p_espacio
                   END;
            DBMS_OUTPUT.PUT_LINE(p_nombre || ': creado.');
        END IF;
    EXCEPTION
        WHEN OTHERS THEN
            -- Los mensajes de CREATE USER no incluyen la contraseña.
            DBMS_OUTPUT.PUT_LINE(p_nombre || ': NO CREADO. ' || SQLERRM);
    END crear_usuario;

BEGIN
    IF USER <> 'SYSTEM' OR SYS_CONTEXT('USERENV', 'CON_NAME') <> 'FREEPDB1' THEN
        DBMS_OUTPUT.PUT_LINE('Usuarios no creados: el script debe ejecutarse como SYSTEM en FREEPDB1.');
        RETURN;
    END IF;

    crear_usuario('DECL',   q'[&clave_decl]',   'DECL_DATA');
    crear_usuario('VERDAD', q'[&clave_verdad]', 'VERDAD_DATA');
    crear_usuario('AUD',    q'[&clave_aud]',    'AUD_DATA');
    crear_usuario('EVAL',   q'[&clave_eval]',   NULL);
    crear_usuario('VISOR',  q'[&clave_visor]',  NULL);
END;
/

UNDEFINE clave_decl
UNDEFINE clave_verdad
UNDEFINE clave_aud
UNDEFINE clave_eval
UNDEFINE clave_visor


-- =====================================================================
-- 3. Privilegios de sistema
-- =====================================================================

GRANT CREATE SESSION, CREATE TABLE TO decl;

GRANT CREATE SESSION, CREATE TABLE, CREATE SEQUENCE TO verdad;

GRANT CREATE SESSION, CREATE TABLE, CREATE VIEW, CREATE PROCEDURE,
      CREATE SEQUENCE, CREATE MATERIALIZED VIEW TO aud;

GRANT CREATE SESSION TO eval;

GRANT CREATE SESSION TO visor;


-- =====================================================================
-- 4. Privilegios sobre objetos de CARTO
-- SYSTEM los concede en nombre de CARTO (privilegio GRANT ANY OBJECT
-- PRIVILEGE de su rol DBA).
-- =====================================================================

-- Generador: población de recintos (RECINTO_AUDITABLE y USO_SIGPAC) y
-- comprobación de que las referencias de las anomalías T1 no existen en
-- la cartografía (RECINTO, incluidos los recintos no auditables).
GRANT SELECT ON carto.recinto           TO decl;
GRANT SELECT ON carto.recinto_auditable TO decl;
GRANT SELECT ON carto.uso_sigpac        TO decl;

-- Auditoría: REFERENCES permite crear las claves ajenas de VINCULO hacia
-- RECINTO y de COMPATIBILIDAD hacia USO_SIGPAC.
GRANT SELECT, REFERENCES ON carto.recinto    TO aud;
GRANT SELECT, REFERENCES ON carto.uso_sigpac TO aud;
GRANT SELECT ON carto.recinto_auditable      TO aud;


-- =====================================================================
-- 5. Comprobaciones
-- =====================================================================

-- 5.1. Usuarios. Esperado: los cinco, OPEN; DECL, VERDAD y AUD con su
--      espacio de tablas; EVAL y VISOR con el de la base de datos (USERS).
SELECT username, account_status, default_tablespace, created
  FROM dba_users
 WHERE username IN ('DECL', 'VERDAD', 'AUD', 'EVAL', 'VISOR')
 ORDER BY username;

-- 5.2. Ficheros de datos. Esperado: los tres nuevos en el directorio de
--      CARTO_DATA, con su tamaño inicial y su máximo.
SELECT tablespace_name,
       file_name,
       ROUND(bytes / 1048576)    AS mib,
       ROUND(maxbytes / 1048576) AS max_mib,
       autoextensible
  FROM dba_data_files
 WHERE tablespace_name IN ('CARTO_DATA', 'DECL_DATA', 'VERDAD_DATA', 'AUD_DATA')
 ORDER BY tablespace_name;

-- 5.3. Cuotas. Esperado: DECL, VERDAD y AUD, cada uno en su espacio de
--      tablas, con MAX_BYTES = -1 (ilimitada); EVAL y VISOR, ninguna.
SELECT username, tablespace_name, max_bytes
  FROM dba_ts_quotas
 WHERE username IN ('DECL', 'VERDAD', 'AUD', 'EVAL', 'VISOR')
 ORDER BY username;

-- 5.4. Privilegios de sistema. Esperado:
--      AUD     CREATE MATERIALIZED VIEW, CREATE PROCEDURE, CREATE SEQUENCE,
--              CREATE SESSION, CREATE TABLE, CREATE VIEW
--      DECL    CREATE SESSION, CREATE TABLE
--      EVAL    CREATE SESSION
--      VERDAD  CREATE SEQUENCE, CREATE SESSION, CREATE TABLE
--      VISOR   CREATE SESSION
SELECT grantee,
       LISTAGG(privilege, ', ') WITHIN GROUP (ORDER BY privilege) AS privilegios
  FROM dba_sys_privs
 WHERE grantee IN ('DECL', 'VERDAD', 'AUD', 'EVAL', 'VISOR')
 GROUP BY grantee
 ORDER BY grantee;

-- 5.5. Roles. Esperado: ninguna fila.
SELECT grantee, granted_role
  FROM dba_role_privs
 WHERE grantee IN ('DECL', 'VERDAD', 'AUD', 'EVAL', 'VISOR')
 ORDER BY grantee, granted_role;

-- 5.6. Privilegios sobre objetos de CARTO. Esperado:
--      AUD   RECINTO (REFERENCES, SELECT); RECINTO_AUDITABLE (SELECT);
--            USO_SIGPAC (REFERENCES, SELECT)
--      DECL  RECINTO, RECINTO_AUDITABLE y USO_SIGPAC (SELECT)
SELECT grantee,
       table_name,
       LISTAGG(privilege, ', ') WITHIN GROUP (ORDER BY privilege) AS privilegios
  FROM dba_tab_privs
 WHERE owner = 'CARTO'
 GROUP BY grantee, table_name
 ORDER BY grantee, table_name;


-- =====================================================================
-- Para deshacer durante el desarrollo, como SYSTEM y en este orden
-- (CASCADE borra también los objetos del usuario; AUD va antes que DECL
-- porque sus claves ajenas apuntan a DECL):
--   DROP USER visor;
--   DROP USER eval;
--   DROP USER aud    CASCADE;
--   DROP USER verdad CASCADE;
--   DROP USER decl   CASCADE;
--   DROP TABLESPACE aud_data    INCLUDING CONTENTS AND DATAFILES;
--   DROP TABLESPACE verdad_data INCLUDING CONTENTS AND DATAFILES;
--   DROP TABLESPACE decl_data   INCLUDING CONTENTS AND DATAFILES;
-- =====================================================================
