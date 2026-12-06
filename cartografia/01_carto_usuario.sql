-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- 01_carto_usuario.sql
-- Espacio de tablas CARTO_DATA y usuario CARTO, propietario de la
-- cartografía, con sus privilegios de sistema.
--
-- Ejecutar conectado como SYSTEM a FREEPDB1, con «Ejecutar script» (F5),
-- antes de los scripts 02 a 05. Guardar con codificación UTF-8.
--
-- Pide la contraseña de CARTO. No se guarda en el script ni aparece en la
-- salida (SET VERIFY OFF), y al final se borra la variable. No puede
-- contener comillas de ningún tipo. El bloque que la usa captura sus
-- propios errores y muestra solo el mensaje del gestor, como en
-- 06_usuarios.sql.
--
-- Se puede repetir: el espacio de tablas y el usuario que ya existen no se
-- modifican (tampoco la contraseña), y repetir una concesión no da error.
-- La sección 4 muestra el resultado.
--
-- Espacio de tablas: fichero carto_data01.dbf, en el directorio de los
-- ficheros de datos de FREEPDB1, de 100 MB, con autoextensión de 100 MB y
-- un máximo de 8 GB. El máximo es una salvaguarda: el límite efectivo es
-- el de 12 GB de datos de usuario de la edición Free.
--
-- Privilegios: CREATE SESSION, CREATE TABLE, CREATE VIEW, CREATE
-- PROCEDURE y CREATE SEQUENCE, que necesitan las columnas de identidad
-- (FICHERO_CARGA). Se conceden directamente, sin roles, como en
-- 06_usuarios.sql.
--
-- Script reconstruido para su publicación a partir del registro de la
-- implementación: crea el mismo espacio de tablas, el mismo usuario y los
-- mismos privilegios con que se trabajó. Durante el desarrollo, CREATE
-- SEQUENCE se concedió después, cuando la creación de FICHERO_CARGA falló
-- con ORA-01031.
--
-- Solo se usa sintaxis disponible también en Oracle 19c (requisito RNF6).
-- =====================================================================

SET SERVEROUTPUT ON
SET VERIFY OFF

ACCEPT clave_carto CHAR PROMPT 'Contraseña de CARTO: ' HIDE


-- =====================================================================
-- 1. Espacio de tablas
-- =====================================================================

DECLARE
    v_dir  VARCHAR2(513);
    v_n    PLS_INTEGER;
BEGIN
    IF USER <> 'SYSTEM' OR SYS_CONTEXT('USERENV', 'CON_NAME') <> 'FREEPDB1' THEN
        RAISE_APPLICATION_ERROR(-20001,
            'Ejecute el script como SYSTEM conectado a FREEPDB1.');
    END IF;

    SELECT COUNT(*)
      INTO v_n
      FROM dba_tablespaces
     WHERE tablespace_name = 'CARTO_DATA';

    IF v_n > 0 THEN
        DBMS_OUTPUT.PUT_LINE('CARTO_DATA: ya existía; no se modifica.');
    ELSE
        -- Directorio de los ficheros de datos de FREEPDB1: el de SYSTEM.
        SELECT SUBSTR(file_name, 1, INSTR(file_name, '/', -1))
          INTO v_dir
          FROM dba_data_files
         WHERE tablespace_name = 'SYSTEM'
           AND ROWNUM = 1;

        EXECUTE IMMEDIATE 'CREATE TABLESPACE carto_data'
            || ' DATAFILE ''' || v_dir || 'carto_data01.dbf'''
            || ' SIZE 100M REUSE'
            || ' AUTOEXTEND ON NEXT 100M'
            || ' MAXSIZE 8G';
        DBMS_OUTPUT.PUT_LINE('CARTO_DATA: creado.');
    END IF;
END;
/


-- =====================================================================
-- 2. Usuario
-- Este bloque no termina nunca con error: si algo falla, muestra el
-- mensaje del gestor.
-- =====================================================================

DECLARE
    PROCEDURE crear_usuario (p_clave IN VARCHAR2) IS
        v_n  PLS_INTEGER;
    BEGIN
        SELECT COUNT(*)
          INTO v_n
          FROM dba_users
         WHERE username = 'CARTO';

        IF v_n > 0 THEN
            DBMS_OUTPUT.PUT_LINE('CARTO: ya existía; no se modifica su contraseña.');
        ELSIF p_clave IS NULL
              OR INSTR(p_clave, '"') > 0
              OR INSTR(p_clave, '''') > 0 THEN
            DBMS_OUTPUT.PUT_LINE('CARTO: NO CREADO, la contraseña está vacía o tiene comillas.');
        ELSE
            EXECUTE IMMEDIATE 'CREATE USER carto'
                || ' IDENTIFIED BY "' || p_clave || '"'
                || ' DEFAULT TABLESPACE carto_data'
                || ' QUOTA UNLIMITED ON carto_data';
            DBMS_OUTPUT.PUT_LINE('CARTO: creado.');
        END IF;
    EXCEPTION
        WHEN OTHERS THEN
            -- Los mensajes de CREATE USER no incluyen la contraseña.
            DBMS_OUTPUT.PUT_LINE('CARTO: NO CREADO. ' || SQLERRM);
    END crear_usuario;

BEGIN
    IF USER <> 'SYSTEM' OR SYS_CONTEXT('USERENV', 'CON_NAME') <> 'FREEPDB1' THEN
        DBMS_OUTPUT.PUT_LINE('CARTO no creado: el script debe ejecutarse como SYSTEM en FREEPDB1.');
        RETURN;
    END IF;

    crear_usuario(q'[&clave_carto]');
END;
/

UNDEFINE clave_carto


-- =====================================================================
-- 3. Privilegios de sistema
-- =====================================================================

GRANT CREATE SESSION, CREATE TABLE, CREATE VIEW, CREATE PROCEDURE,
      CREATE SEQUENCE TO carto;


-- =====================================================================
-- 4. Comprobación
-- Esperado: fichero carto_data01.dbf con autoextensión (YES) de 100 MiB
-- y máximo de 8.192 MiB; CARTO con CARTO_DATA por defecto y cuota
-- ilimitada en él (-1); los cinco privilegios de la sección 3 y ningún
-- rol.
-- =====================================================================

SELECT f.file_name,
       f.autoextensible,
       f.increment_by * t.block_size / 1048576 AS incremento_mib,
       f.maxbytes / 1048576                  AS maximo_mib
  FROM dba_data_files f
  JOIN dba_tablespaces t ON t.tablespace_name = f.tablespace_name
 WHERE f.tablespace_name = 'CARTO_DATA';

SELECT u.username,
       u.default_tablespace,
       q.tablespace_name AS espacio_cuota,
       q.max_bytes       AS cuota
  FROM dba_users u
  LEFT JOIN dba_ts_quotas q ON q.username = u.username
 WHERE u.username = 'CARTO';

SELECT privilege
  FROM dba_sys_privs
 WHERE grantee = 'CARTO'
 ORDER BY privilege;

SELECT COUNT(*) AS roles
  FROM dba_role_privs
 WHERE grantee = 'CARTO';
