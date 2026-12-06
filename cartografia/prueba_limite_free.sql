-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- prueba_limite_free.sql
-- Prueba empírica del límite de 12 GB de datos de usuario de Oracle AI
-- Database Free. La documentación no define qué cuenta en ese límite. La
-- prueba llena un espacio de tablas desechable hasta que el gestor
-- devuelve ORA-12954, anota el tamaño de los ficheros de datos en ese
-- momento y después lo borra todo.
--
-- Ejecutar conectado como SYSTEM a FREEPDB1, con «Ejecutar script» (F5).
-- No toca el esquema CARTO. Escribe del orden de 10 GB en el volumen de
-- Docker y tarda unos minutos, durante los que SQL Developer no muestra
-- nada: los mensajes aparecen al terminar. Conviene no cancelarlo; si se
-- cancela, basta con volver a ejecutarlo, porque al empezar borra los
-- restos de una ejecución anterior. Al terminar, el fichero de la prueba
-- se borra, aunque el disco virtual de Docker en Windows no se reduce solo.
--
-- Segunda versión (18/11/2026): borra al empezar el espacio de tablas
-- PRUEBA_LIMITE si quedó de una ejecución interrumpida, reutiliza el
-- fichero si existe (REUSE) e informa de la duración.
-- Tercera versión (18/11/2026): informa también del espacio ocupado por
-- los segmentos de cada espacio de tablas antes de la prueba y al
-- detenerse, y de las extensiones de la tabla de relleno, para saber qué
-- segmentos cuentan en el límite.
-- =====================================================================

SET SERVEROUTPUT ON SIZE UNLIMITED

DECLARE
    e_limite    EXCEPTION;
    PRAGMA EXCEPTION_INIT(e_limite, -12954);

    -- Cada iteración añade unos 98 MiB (25.000 filas de 4.000 bytes, dos
    -- por bloque). El máximo, unos 15,6 GiB, es solo una salvaguarda.
    c_max_iter  CONSTANT PLS_INTEGER := 160;

    v_dir       VARCHAR2(513);
    v_iter      PLS_INTEGER := 0;
    v_motivo    VARCHAR2(4000);
    v_existe    PLS_INTEGER;
    -- Con zona horaria: el servidor está en UTC y la sesión, posiblemente
    -- no, y restar un TIMESTAMP sin zona daría una hora de más.
    v_inicio    TIMESTAMP WITH TIME ZONE := SYSTIMESTAMP;

    PROCEDURE ficheros (p_titulo IN VARCHAR2) IS
        v_total NUMBER := 0;
    BEGIN
        DBMS_OUTPUT.PUT_LINE(p_titulo);
        FOR f IN (SELECT tablespace_name, SUM(bytes) AS bytes
                    FROM dba_data_files
                   GROUP BY tablespace_name
                   ORDER BY tablespace_name)
        LOOP
            DBMS_OUTPUT.PUT_LINE('  ' || RPAD(f.tablespace_name, 15)
                || LPAD(TO_CHAR(ROUND(f.bytes / 1048576)), 8) || ' MiB'
                || LPAD(TO_CHAR(f.bytes), 16) || ' bytes');
            v_total := v_total + f.bytes;
        END LOOP;
        DBMS_OUTPUT.PUT_LINE('  ' || RPAD('TOTAL', 15)
            || LPAD(TO_CHAR(ROUND(v_total / 1048576)), 8) || ' MiB'
            || LPAD(TO_CHAR(v_total), 16) || ' bytes');
    END ficheros;

    PROCEDURE segmentos (p_titulo IN VARCHAR2) IS
        v_total NUMBER := 0;
    BEGIN
        DBMS_OUTPUT.PUT_LINE(p_titulo);
        FOR s IN (SELECT tablespace_name, SUM(bytes) AS bytes
                    FROM dba_segments
                   GROUP BY tablespace_name
                   ORDER BY tablespace_name)
        LOOP
            DBMS_OUTPUT.PUT_LINE('  ' || RPAD(s.tablespace_name, 15)
                || LPAD(TO_CHAR(ROUND(s.bytes / 1048576, 1)), 10) || ' MiB'
                || LPAD(TO_CHAR(s.bytes), 16) || ' bytes');
            v_total := v_total + s.bytes;
        END LOOP;
        DBMS_OUTPUT.PUT_LINE('  ' || RPAD('TOTAL', 15)
            || LPAD(TO_CHAR(ROUND(v_total / 1048576, 1)), 10) || ' MiB'
            || LPAD(TO_CHAR(v_total), 16) || ' bytes');
    END segmentos;

BEGIN
    IF USER <> 'SYSTEM' OR SYS_CONTEXT('USERENV', 'CON_NAME') <> 'FREEPDB1' THEN
        RAISE_APPLICATION_ERROR(-20001,
            'Ejecute la prueba como SYSTEM conectado a FREEPDB1.');
    END IF;

    -- El fichero de la prueba se crea en el mismo directorio que CARTO_DATA.
    SELECT SUBSTR(file_name, 1, INSTR(file_name, '/', -1))
      INTO v_dir
      FROM dba_data_files
     WHERE tablespace_name = 'CARTO_DATA'
       AND ROWNUM = 1;

    -- Restos de una ejecución interrumpida: se borran antes de empezar.
    SELECT COUNT(*)
      INTO v_existe
      FROM dba_tablespaces
     WHERE tablespace_name = 'PRUEBA_LIMITE';
    IF v_existe > 0 THEN
        DBMS_OUTPUT.PUT_LINE('Se borra PRUEBA_LIMITE, que quedó de una ejecución anterior.');
        EXECUTE IMMEDIATE 'DROP TABLESPACE prueba_limite INCLUDING CONTENTS AND DATAFILES';
    END IF;

    ficheros('Ficheros de datos de FREEPDB1 antes de la prueba:');
    segmentos('Segmentos de FREEPDB1 antes de la prueba:');

    EXECUTE IMMEDIATE 'CREATE TABLESPACE prueba_limite DATAFILE '''
        || v_dir || 'prueba_limite01.dbf'' SIZE 100M REUSE AUTOEXTEND ON NEXT 100M MAXSIZE UNLIMITED';
    EXECUTE IMMEDIATE 'CREATE TABLE system.relleno_limite (c VARCHAR2(4000)) '
        || 'PCTFREE 0 NOLOGGING TABLESPACE prueba_limite';

    BEGIN
        WHILE v_iter < c_max_iter LOOP
            EXECUTE IMMEDIATE 'INSERT /*+ APPEND */ INTO system.relleno_limite '
                || 'SELECT RPAD(''x'', 4000, ''x'') FROM dual CONNECT BY LEVEL <= 25000';
            COMMIT;
            v_iter := v_iter + 1;
        END LOOP;
        v_motivo := 'Sin error tras ' || v_iter || ' iteraciones (máximo de la prueba).';
    EXCEPTION
        WHEN e_limite THEN
            ROLLBACK;
            v_motivo := 'ORA-12954 tras ' || v_iter || ' iteraciones completas.';
        WHEN OTHERS THEN
            ROLLBACK;
            v_motivo := 'Otro error tras ' || v_iter || ' iteraciones completas: '
                || DBMS_UTILITY.FORMAT_ERROR_STACK;
    END;

    DBMS_OUTPUT.PUT_LINE('Resultado: ' || v_motivo);
    DBMS_OUTPUT.PUT_LINE('Duración del llenado: '
        || TO_CHAR(SYSTIMESTAMP - v_inicio));
    ficheros('Ficheros de datos de FREEPDB1 al detenerse:');
    segmentos('Segmentos de FREEPDB1 al detenerse:');

    FOR e IN (SELECT COUNT(*) AS n, MIN(bytes) AS menor, MAX(bytes) AS mayor
                FROM dba_extents
               WHERE owner = 'SYSTEM'
                 AND segment_name = 'RELLENO_LIMITE')
    LOOP
        DBMS_OUTPUT.PUT_LINE('Extensiones de RELLENO_LIMITE: ' || e.n
            || '; menor ' || ROUND(e.menor / 1048576, 3) || ' MiB'
            || '; mayor ' || ROUND(e.mayor / 1048576, 3) || ' MiB.');
    END LOOP;

    EXECUTE IMMEDIATE 'DROP TABLE system.relleno_limite PURGE';
    EXECUTE IMMEDIATE 'DROP TABLESPACE prueba_limite INCLUDING CONTENTS AND DATAFILES';
    ficheros('Ficheros de datos de FREEPDB1 después de borrar la prueba:');

EXCEPTION
    WHEN OTHERS THEN
        DBMS_OUTPUT.PUT_LINE('Error: ' || DBMS_UTILITY.FORMAT_ERROR_STACK);
        -- Limpieza en lo posible; si un objeto no llegó a crearse, se ignora.
        BEGIN
            EXECUTE IMMEDIATE 'DROP TABLE system.relleno_limite PURGE';
        EXCEPTION WHEN OTHERS THEN NULL;
        END;
        BEGIN
            EXECUTE IMMEDIATE 'DROP TABLESPACE prueba_limite INCLUDING CONTENTS AND DATAFILES';
        EXCEPTION WHEN OTHERS THEN NULL;
        END;
        RAISE;
END;
/

-- Comprobación final: no debe quedar nada de la prueba (0 filas).
SELECT tablespace_name FROM dba_tablespaces WHERE tablespace_name = 'PRUEBA_LIMITE';
