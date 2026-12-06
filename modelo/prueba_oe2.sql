-- Proyecto desarrollado como parte del Trabajo de Fin de Estudio del Grado en
-- Ingeniería Informática de la Universidad Internacional de La Rioja (UNIR).
-- Copyright (c) 2026 Juan José Mora Villalón
-- SPDX-License-Identifier: MIT

-- =====================================================================
-- prueba_oe2.sql (primera versión, 19/11/2026)
-- Pruebas del modelo de datos frente a los criterios (a) y (c) del OE2
-- (Tabla 4) y al requisito RNF3:
--   1. Restricciones desactivadas o sin validar en CARTO, DECL, VERDAD y
--      AUD: criterio (a).
--   2. Recuento de restricciones por esquema y tipo.
--   3. Claves ajenas, con sus columnas: las de la coherencia de campaña.
--   4. Vínculos entre campañas: criterio (c). Inserta datos de prueba,
--      intenta los vínculos y lo deshace todo al final (ROLLBACK).
--   5. Separación de funciones: AUD sin ningún acceso a VERDAD (RNF3).
--   6. Privilegios de cada usuario, para compararlos con la Tabla 9.
--
-- Ejecutar conectado como SYSTEM a FREEPDB1, con «Ejecutar script» (F5),
-- después de los scripts 06 a 09. No deja ningún cambio en los datos.
-- La prueba 4 se hace como SYSTEM porque necesita una línea en DECL y un
-- intento de vínculo en AUD dentro de la misma transacción; las claves
-- ajenas se comprueban igual con cualquier usuario. Cuando el generador
-- haya cargado DECL, se repetirá como AUD con líneas reales.
-- =====================================================================

SET SERVEROUTPUT ON SIZE UNLIMITED

-- 1. Restricciones desactivadas o sin validar (criterio (a)). Una
--    restricción ENABLED y VALIDATED garantiza que ninguna fila la
--    incumple. Esperado: ninguna fila.
SELECT owner, table_name, constraint_name, constraint_type, status, validated
  FROM dba_constraints
 WHERE owner IN ('CARTO', 'DECL', 'VERDAD', 'AUD')
   AND table_name NOT LIKE 'BIN$%'
   AND (status <> 'ENABLED' OR validated <> 'VALIDATED')
 ORDER BY owner, table_name, constraint_name;

-- 2. Restricciones por esquema y tipo (P: clave primaria; U: clave única;
--    R: clave ajena; C: comprobación, incluidas las NOT NULL). Esperado:
--    ACTIVAS igual a N en todas las filas.
SELECT owner,
       constraint_type,
       COUNT(*) AS n,
       SUM(CASE WHEN status = 'ENABLED' AND validated = 'VALIDATED'
                THEN 1 ELSE 0 END) AS activas
  FROM dba_constraints
 WHERE owner IN ('CARTO', 'DECL', 'VERDAD', 'AUD')
   AND table_name NOT LIKE 'BIN$%'
 GROUP BY owner, constraint_type
 ORDER BY owner, constraint_type;

-- 3. Claves ajenas. Esperado: 13 (4 en CARTO, 3 en DECL, 1 en VERDAD y 5
--    en AUD). Las de LINEA, PAGO, VINCULO e INCIDENCIA_GEOM empiezan por
--    CAMPANA, y la de RECINTO hacia FICHERO_CARGA la incluye; las dos de
--    VINCULO comparten esa columna.
SELECT c.owner,
       c.table_name,
       c.constraint_name,
       LISTAGG(cc.column_name, ', ') WITHIN GROUP (ORDER BY cc.position) AS columnas,
       r.owner || '.' || r.table_name AS referencia,
       c.delete_rule
  FROM dba_constraints c
  JOIN dba_constraints r
    ON r.owner = c.r_owner
   AND r.constraint_name = c.r_constraint_name
  JOIN dba_cons_columns cc
    ON cc.owner = c.owner
   AND cc.constraint_name = c.constraint_name
 WHERE c.constraint_type = 'R'
   AND c.owner IN ('CARTO', 'DECL', 'VERDAD', 'AUD')
 GROUP BY c.owner, c.table_name, c.constraint_name, r.owner, r.table_name, c.delete_rule
 ORDER BY c.owner, c.table_name, c.constraint_name;


-- 4. Vínculos entre campañas (criterio (c)). Datos de prueba, todos
--    deshechos al final:
--    - un solicitante, su solicitud de 2025 y su solicitud de 2024;
--    - una línea de 2025 y otra de 2024, las dos con la referencia del
--      recinto 1471285255 (Córdoba, campaña 2025).
--    Casos:
--    4.1. Control: línea de 2025 con recinto de 2025. Debe admitirse.
--    4.2. Línea de 2024 con el recinto: no existe ese recinto en 2024.
--         Debe fallar con ORA-02291 por FK_VINCULO_RECINTO.
--    4.3. Recinto de 2025 con la línea de 2024: no existe esa línea en
--         2025. Debe fallar con ORA-02291 por FK_VINCULO_LINEA.
--    4.4. Al borrar la línea de 2025, su vínculo se borra con ella (borrado
--         en cascada de FK_VINCULO_LINEA).
--    4.5. Un identificador de solicitante con formato de DNI se rechaza
--         con ORA-02290 por CK_SOLICITANTE_FORMATO (requisito RNF2).

DECLARE
    e_sin_padre   EXCEPTION;
    PRAGMA EXCEPTION_INIT(e_sin_padre, -2291);
    e_comprobar   EXCEPTION;
    PRAGMA EXCEPTION_INIT(e_comprobar, -2290);

    c_campana     CONSTANT NUMBER(4)    := 2025;
    c_otra        CONSTANT NUMBER(4)    := 2024;
    c_dn_oid      CONSTANT NUMBER(10)   := 1471285255;
    c_solicitante CONSTANT VARCHAR2(10) := 'SOL9999999';
    c_solicitud   CONSTANT NUMBER(10)   := 999999999;
    c_linea_2025  CONSTANT NUMBER(10)   := 999999991;
    c_linea_2024  CONSTANT NUMBER(10)   := 999999992;

    CURSOR c_recinto IS
        SELECT provincia, municipio, agregado, zona, poligono, parcela, recinto
          FROM carto.recinto
         WHERE campana = c_campana
           AND dn_oid  = c_dn_oid;
    r             c_recinto%ROWTYPE;

    v_fallos      PLS_INTEGER := 0;
    v_n           PLS_INTEGER;

    PROCEDURE vincular (p_caso        IN VARCHAR2,
                        p_campana     IN NUMBER,
                        p_linea       IN NUMBER,
                        p_debe_fallar IN BOOLEAN) IS
    BEGIN
        INSERT INTO aud.vinculo (campana, id_linea, dn_oid)
        VALUES (p_campana, p_linea, c_dn_oid);

        IF p_debe_fallar THEN
            v_fallos := v_fallos + 1;
            DBMS_OUTPUT.PUT_LINE(p_caso || ': ERROR, el gestor ha admitido el vínculo.');
        ELSE
            DBMS_OUTPUT.PUT_LINE(p_caso || ': correcto, vínculo admitido.');
        END IF;
    EXCEPTION
        WHEN e_sin_padre THEN
            IF p_debe_fallar THEN
                DBMS_OUTPUT.PUT_LINE(p_caso || ': correcto, rechazado. ' || SQLERRM);
            ELSE
                v_fallos := v_fallos + 1;
                DBMS_OUTPUT.PUT_LINE(p_caso || ': ERROR, rechazado. ' || SQLERRM);
            END IF;
    END vincular;

    PROCEDURE insertar_linea (p_campana IN NUMBER, p_id IN NUMBER) IS
    BEGIN
        INSERT INTO decl.linea (campana, id_linea, id_solicitud,
                                provincia, municipio, agregado, zona,
                                poligono, parcela, recinto,
                                grupo_declarado, sup_declarada_ha)
        VALUES (p_campana, p_id, c_solicitud,
                r.provincia, r.municipio, r.agregado, r.zona,
                r.poligono, r.parcela, r.recinto,
                'TC', 1);
    END insertar_linea;

BEGIN
    IF USER <> 'SYSTEM' OR SYS_CONTEXT('USERENV', 'CON_NAME') <> 'FREEPDB1' THEN
        RAISE_APPLICATION_ERROR(-20001,
            'Ejecute la prueba como SYSTEM conectado a FREEPDB1.');
    END IF;

    OPEN c_recinto;
    FETCH c_recinto INTO r;
    IF c_recinto%NOTFOUND THEN
        CLOSE c_recinto;
        RAISE_APPLICATION_ERROR(-20003,
            'No existe el recinto ' || c_dn_oid || ' en la campaña ' || c_campana || '.');
    END IF;
    CLOSE c_recinto;

    -- Datos de prueba.
    INSERT INTO decl.solicitante (id_solicitante, provincia, municipio)
    VALUES (c_solicitante, r.provincia, r.municipio);

    INSERT INTO decl.solicitud (campana, id_solicitud, id_solicitante)
    VALUES (c_campana, c_solicitud, c_solicitante);
    INSERT INTO decl.solicitud (campana, id_solicitud, id_solicitante)
    VALUES (c_otra, c_solicitud, c_solicitante);

    insertar_linea(c_campana, c_linea_2025);
    insertar_linea(c_otra,    c_linea_2024);

    -- 4.1 a 4.3.
    vincular('4.1. Línea de 2025 con recinto de 2025', c_campana, c_linea_2025, FALSE);
    vincular('4.2. Línea de 2024 con recinto de 2025', c_otra,    c_linea_2024, TRUE);
    vincular('4.3. Recinto de 2025 con línea de 2024', c_campana, c_linea_2024, TRUE);

    -- 4.4. Borrado en cascada.
    DELETE FROM decl.linea
     WHERE campana = c_campana
       AND id_linea = c_linea_2025;

    SELECT COUNT(*)
      INTO v_n
      FROM aud.vinculo
     WHERE campana = c_campana
       AND id_linea = c_linea_2025;

    IF v_n = 0 THEN
        DBMS_OUTPUT.PUT_LINE('4.4. Borrado de la línea: correcto, su vínculo se ha borrado con ella.');
    ELSE
        v_fallos := v_fallos + 1;
        DBMS_OUTPUT.PUT_LINE('4.4. Borrado de la línea: ERROR, el vínculo sigue existiendo.');
    END IF;

    -- 4.5. Identificador con formato de DNI.
    BEGIN
        INSERT INTO decl.solicitante (id_solicitante, provincia, municipio)
        VALUES ('12345678Z', r.provincia, r.municipio);
        v_fallos := v_fallos + 1;
        DBMS_OUTPUT.PUT_LINE('4.5. Identificador con formato de DNI: ERROR, admitido.');
    EXCEPTION
        WHEN e_comprobar THEN
            DBMS_OUTPUT.PUT_LINE('4.5. Identificador con formato de DNI: correcto, rechazado. ' || SQLERRM);
    END;

    ROLLBACK;
    DBMS_OUTPUT.PUT_LINE('Datos de prueba deshechos (ROLLBACK).');

    IF v_fallos = 0 THEN
        DBMS_OUTPUT.PUT_LINE('Resultado: los cinco casos dan el resultado esperado.');
    ELSE
        DBMS_OUTPUT.PUT_LINE('Resultado: ' || v_fallos || ' casos con un resultado distinto del esperado.');
    END IF;
EXCEPTION
    WHEN OTHERS THEN
        ROLLBACK;
        RAISE;
END;
/

-- Comprobación de que no ha quedado nada. Esperado: 0 y 0.
SELECT (SELECT COUNT(*) FROM decl.solicitante WHERE id_solicitante = 'SOL9999999') AS solicitantes,
       (SELECT COUNT(*) FROM aud.vinculo      WHERE id_linea IN (999999991, 999999992)) AS vinculos
  FROM dual;


-- 5. Separación de funciones (requisito RNF3). Esperado: ninguna fila en
--    las tres consultas. La prueba directa, conectado como AUD, está al
--    final de 09_aud_tablas.sql.
-- 5.1. Privilegios sobre objetos de VERDAD concedidos a AUD o a PUBLIC.
SELECT grantee, owner, table_name, privilege
  FROM dba_tab_privs
 WHERE owner = 'VERDAD'
   AND grantee IN ('AUD', 'PUBLIC');

-- 5.2. Roles de AUD: un rol podría darle acceso a VERDAD.
SELECT grantee, granted_role
  FROM dba_role_privs
 WHERE grantee = 'AUD';

-- 5.3. Privilegios de sistema ANY de AUD o de PUBLIC: SELECT ANY TABLE,
--      por ejemplo, permitiría leer VERDAD sin concesión expresa.
SELECT grantee, privilege
  FROM dba_sys_privs
 WHERE grantee IN ('AUD', 'PUBLIC')
   AND privilege LIKE '%ANY%';


-- 6. Privilegios sobre objetos de otros esquemas, por usuario (Tabla 9).
--    Esperado, 13 filas:
--    AUD   CARTO.RECINTO (REFERENCES, SELECT); CARTO.RECINTO_AUDITABLE
--          (SELECT); CARTO.USO_SIGPAC (REFERENCES, SELECT); DECL.CARGA
--          (REFERENCES, SELECT); DECL.LINEA (REFERENCES, SELECT);
--          DECL.PAGO (SELECT)
--    DECL  CARTO.RECINTO, CARTO.RECINTO_AUDITABLE y CARTO.USO_SIGPAC
--          (SELECT)
--    EVAL  AUD.ALERTA, AUD.EJECUCION, VERDAD.ETIQUETA y VERDAD.GENERACION
--          (SELECT)
--    CARTO, VERDAD y VISOR: ninguno (el de VISOR llegará con las vistas
--    materializadas del visor).
SELECT grantee,
       owner || '.' || table_name AS objeto,
       LISTAGG(privilege, ', ') WITHIN GROUP (ORDER BY privilege) AS privilegios
  FROM dba_tab_privs
 WHERE grantee IN ('CARTO', 'DECL', 'VERDAD', 'AUD', 'EVAL', 'VISOR')
 GROUP BY grantee, owner, table_name
 ORDER BY grantee, owner, table_name;

-- 6.1. Objetos de EVAL y VISOR, que no deben tener ninguno. Esperado:
--      ninguna fila.
SELECT owner, object_type, COUNT(*) AS n
  FROM dba_objects
 WHERE owner IN ('EVAL', 'VISOR')
 GROUP BY owner, object_type;
