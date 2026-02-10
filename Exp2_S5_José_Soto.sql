-- VARIABLE BIND PARA PERIODO
-- Permite ejecución paramétrica según año actual
VARIABLE v_periodo NUMBER

-- Asigna el año anterior al actual como periodo a procesar
EXEC :v_periodo := EXTRACT(YEAR FROM SYSDATE) - 1;

-- INICIO DEL BLOQUE PL/SQL ANÓNIMO
DECLARE
    ----------------------------------------------------------------------------
    -- REGISTRO PL/SQL
    -- Estructura que almacena los datos de una transacción individual
    ----------------------------------------------------------------------------
    TYPE r_transaccion IS RECORD (
        numrun            cliente.numrun%TYPE,           -- RUN del cliente
        dvrun             cliente.dvrun%TYPE,            -- Dígito verificador
        nro_tarjeta       tarjeta_cliente.nro_tarjeta%TYPE, -- Número de tarjeta
        nro_transaccion   transaccion_tarjeta_cliente.nro_transaccion%TYPE, -- Número de transacción
        fecha_transaccion transaccion_tarjeta_cliente.fecha_transaccion%TYPE, -- Fecha de transacción
        tipo_transaccion  tipo_transaccion_tarjeta.nombre_tptran_tarjeta%TYPE, -- Tipo: Avance/Súper Avance
        monto_transaccion transaccion_tarjeta_cliente.monto_total_transaccion%TYPE, -- Monto total con interés
        cod_tptran_tarjeta tipo_transaccion_tarjeta.cod_tptran_tarjeta%TYPE -- Código de tipo de transacción
    );

    -- Variable que contendrá cada registro del cursor
    v_reg r_transaccion;

    ----------------------------------------------------------------------------
    -- VARRAY DE CÓDIGOS DE TRANSACCIÓN
    -- Almacena los códigos numéricos de tipos de transacción a procesar
    -- Según datos: Avance en Efectivo = código 102, Súper Avance = código 103
    ----------------------------------------------------------------------------
    TYPE v_array_codigos IS VARRAY(2) OF NUMBER(4);
    v_codigos v_array_codigos := v_array_codigos(102, 103);  -- Códigos de transacción

    ----------------------------------------------------------------------------
    -- CURSOR EXPLÍCITO SIN PARÁMETROS
    -- Recupera el detalle de transacciones del año especificado
    ----------------------------------------------------------------------------
    CURSOR c_detalle IS
        SELECT  c.numrun,                    -- RUN del cliente
                c.dvrun,                     -- Dígito verificador
                tc.nro_tarjeta,              -- Número de tarjeta
                t.nro_transaccion,           -- Número de transacción
                t.fecha_transaccion,         -- Fecha de la transacción
                tt.nombre_tptran_tarjeta,    -- Tipo de transacción (texto)
                t.monto_total_transaccion,   -- Monto total con interés aplicado
                tt.cod_tptran_tarjeta        -- Código de tipo de transacción
        FROM transaccion_tarjeta_cliente t   -- Tabla principal de transacciones
        JOIN tarjeta_cliente tc              -- Relación con tarjetas
            ON t.nro_tarjeta = tc.nro_tarjeta
        JOIN cliente c                       -- Relación con clientes
            ON tc.numrun = c.numrun
        JOIN tipo_transaccion_tarjeta tt     -- Relación con tipos de transacción
            ON t.cod_tptran_tarjeta = tt.cod_tptran_tarjeta
        -- Filtrar por año
        WHERE EXTRACT(YEAR FROM t.fecha_transaccion) = :v_periodo
        -- Orden ascendente por fecha y RUN
        ORDER BY t.fecha_transaccion, c.numrun;

    ----------------------------------------------------------------------------
    -- CURSOR EXPLÍCITO CON PARÁMETROS
    -- Calcula totales por mes y tipo para el resumen
    ----------------------------------------------------------------------------
    CURSOR c_resumen (p_mes VARCHAR2, p_tipo VARCHAR2) IS
        SELECT SUM(monto_transaccion)  -- Suma de montos para el mes/tipo
        FROM detalle_aporte_sbif       -- Tabla temporal con detalle calculado
        WHERE TO_CHAR(fecha_transaccion,'MMYYYY') = p_mes  -- Filtro por mes-año
          AND tipo_transaccion = p_tipo;                    -- Filtro por tipo

    ----------------------------------------------------------------------------
    -- VARIABLES DE CONTROL Y CÁLCULO
    ----------------------------------------------------------------------------
    v_porcentaje NUMBER;  -- Porcentaje de aporte según tramo SBIF
    v_aporte     NUMBER;  -- Aporte calculado para una transacción
    v_total      NUMBER;  -- Total de registros insertados en detalle
    v_contador   NUMBER := 0;  -- Contador de transacciones procesadas

    ----------------------------------------------------------------------------
    -- EXCEPCIÓN DEFINIDA
    -- Se activa cuando un monto no encuentra tramo correspondiente
    ----------------------------------------------------------------------------
    e_tramo_no_encontrado EXCEPTION;

    ----------------------------------------------------------------------------
    -- EXCEPCIÓN NO PREDEFINIDA
    -- Corresponde a violación de
    -- restricción CHECK (por ejemplo, si el aporte calculado es negativo)
    ----------------------------------------------------------------------------
    e_error_negativo EXCEPTION;  
    PRAGMA EXCEPTION_INIT(e_error_negativo, -2290);  

    ----------------------------------------------------------------------------
    -- FUNCIÓN AUXILIAR: Verifica si un código está en el VARRAY
    ----------------------------------------------------------------------------
    FUNCTION codigo_en_varray(p_codigo NUMBER) RETURN BOOLEAN IS
    BEGIN
        FOR i IN 1..v_codigos.COUNT LOOP
            IF v_codigos(i) = p_codigo THEN
                RETURN TRUE;
            END IF;
        END LOOP;
        RETURN FALSE;
    END codigo_en_varray;

-- INICIO DE LA SECCIÓN EJECUTABLE
BEGIN
    ----------------------------------------------------------------------------
    -- LIMPIEZA DE TABLAS DESTINO
    -- Permite re-ejecución múltiple sin duplicados
    ----------------------------------------------------------------------------
    EXECUTE IMMEDIATE 'TRUNCATE TABLE detalle_aporte_sbif';
    EXECUTE IMMEDIATE 'TRUNCATE TABLE resumen_aporte_sbif';
    
    ----------------------------------------------------------------------------
    -- PROCESAMIENTO DE DETALLE
    -- Recorre todas las transacciones del año
    ----------------------------------------------------------------------------
    OPEN c_detalle;  -- Apertura del cursor explícito
    
    LOOP  -- Estructura de control para recorrer cursor
        FETCH c_detalle INTO v_reg;  -- Obtiene siguiente registro
        EXIT WHEN c_detalle%NOTFOUND;  -- Sale cuando no hay más registros
        
        ------------------------------------------------------------------------
        -- FILTRO POR TIPO DE TRANSACCIÓN USANDO EL VARRAY
        ------------------------------------------------------------------------
        IF codigo_en_varray(v_reg.cod_tptran_tarjeta) THEN
            v_contador := v_contador + 1;  -- Incrementa contador solo si es tipo válido
            
            ------------------------------------------------------------------------
            -- OBTENCIÓN DEL PORCENTAJE SEGÚN TRAMO SBIF
            -- Busca en tabla TRAMO_APORTE_SBIF el porcentaje correspondiente
            ------------------------------------------------------------------------
            BEGIN
                SELECT porc_aporte_sbif
                INTO v_porcentaje
                FROM tramo_aporte_sbif
                WHERE v_reg.monto_transaccion
                      BETWEEN tramo_inf_av_sav AND tramo_sup_av_sav;
                
            EXCEPTION
                WHEN NO_DATA_FOUND THEN  -- Excepción predefinida
                    -- Si no encuentra tramo, activa excepción personalizada
                    DBMS_OUTPUT.PUT_LINE('ERROR: No se encontró tramo para monto: ' || 
                                         v_reg.monto_transaccion || ' (Transacción: ' || 
                                         v_reg.nro_transaccion || ')');
                    RAISE e_tramo_no_encontrado;
            END;
            
            ------------------------------------------------------------------------
            -- CÁLCULO DEL APORTE SBIF
            ------------------------------------------------------------------------
            v_aporte := ROUND(v_reg.monto_transaccion * v_porcentaje / 100);
            
            -- VALIDACIÓN PARA EXCEPCIÓN NO PREDEFINIDA
            IF v_aporte < 0 THEN
                RAISE e_error_negativo;
            END IF;
            ------------------------------------------------------------------------
            -- INSERCIÓN EN TABLA DETALLE_APORTE_SBIF
            -- Almacena cada transacción con su aporte calculado
            ------------------------------------------------------------------------
            INSERT INTO detalle_aporte_sbif
            VALUES (
                v_reg.numrun,            -- RUN del cliente
                v_reg.dvrun,             -- Dígito verificador
                v_reg.nro_tarjeta,       -- Número de tarjeta
                v_reg.nro_transaccion,   -- Número de transacción
                v_reg.fecha_transaccion, -- Fecha de transacción
                v_reg.tipo_transaccion,  -- Tipo: Avance/Súper Avance
                v_reg.monto_transaccion, -- Monto total con interés
                v_aporte                 -- Aporte SBIF calculado
            );
        END IF;  -- Fin del IF codigo_en_varray
        
    END LOOP;  -- Fin del recorrido del cursor
    
    CLOSE c_detalle;  -- Cierre del cursor

    ----------------------------------------------------------------------------
    -- PROCESAMIENTO DE RESUMEN
    -- Genera totales mensuales por tipo de transacción
    ----------------------------------------------------------------------------
    
    -- Bucle para cada mes del año (1 a 12)
    FOR m IN 1..12 LOOP
        -- Bucle para cada código de transacción en el VARRAY
        FOR i IN 1..v_codigos.COUNT LOOP
            DECLARE
                v_mes_anno VARCHAR2(6);  -- Formato MMYYYY
                v_monto    NUMBER;       -- Monto total del mes/tipo
                v_ap_total NUMBER;       -- Aporte total del mes/tipo
                v_tipo_desc VARCHAR2(50); -- Descripción del tipo
            BEGIN
                -- Formatear mes con ceros a la izquierda
                v_mes_anno := LPAD(m,2,'0') || :v_periodo;
                
                -- Obtiene la descripción del tipo de transacción usando VARRAY
                BEGIN
                    SELECT nombre_tptran_tarjeta
                    INTO v_tipo_desc
                    FROM tipo_transaccion_tarjeta
                    WHERE cod_tptran_tarjeta = v_codigos(i);
                EXCEPTION
                    WHEN NO_DATA_FOUND THEN
                        v_tipo_desc := 'Tipo no encontrado (' || v_codigos(i) || ')';
                END;
                
                -- Cursor paramétrico para obtener totales
                OPEN c_resumen(v_mes_anno, v_tipo_desc);
                FETCH c_resumen INTO v_monto;
                CLOSE c_resumen;
                
                -- Solo inserta si hay transacciones en ese mes/tipo
                IF v_monto IS NOT NULL THEN
                    -- Calcular aporte total para el mes/tipo
                    SELECT ROUND(SUM(aporte_sbif))
                    INTO v_ap_total
                    FROM detalle_aporte_sbif
                    WHERE TO_CHAR(fecha_transaccion,'MMYYYY') = v_mes_anno
                      AND tipo_transaccion = v_tipo_desc;
                    
                    -- Insertar en tabla de resumen
                    INSERT INTO resumen_aporte_sbif
                    VALUES (
                        v_mes_anno,        -- Mes y año (formato MMYYYY)
                        v_tipo_desc,       -- Descripción del tipo de transacción
                        v_monto,           -- Monto total de transacciones
                        v_ap_total         -- Aporte total a SBIF
                    );
                END IF;
                
            END;  -- Fin del bloque interno
        END LOOP;  -- Fin del loop de códigos
    END LOOP;  -- Fin del loop de meses
    
    ----------------------------------------------------------------------------
    -- CONFIRMACIÓN CONDICIONAL
    -- Valida integridad antes de confirmar transacción
    ----------------------------------------------------------------------------
    -- Cuenta registros insertados en detalle
    SELECT COUNT(*) INTO v_total FROM detalle_aporte_sbif;
    
    -- Si coinciden los conteos, confirma la transacción
    IF v_total = v_contador AND v_contador > 0 THEN
        COMMIT;  -- Confirma todos los INSERT
        DBMS_OUTPUT.PUT_LINE('✓ Proceso completado exitosamente. Transacción confirmada.');
    ELSE
        ROLLBACK;  -- Revierte todos los cambios
        DBMS_OUTPUT.PUT_LINE('✗ ERROR: Inconsistencia en registros. Transacción revertida.');
    END IF;

-------------------------------------------------------------------------------
-- SECCIÓN DE MANEJO DE EXCEPCIONES
-------------------------------------------------------------------------------
EXCEPTION
    -- EXCEPCIÓN PREDEFINIDA: División por cero
    WHEN ZERO_DIVIDE THEN
        DBMS_OUTPUT.PUT_LINE('✗ Error crítico: División por cero en cálculo de aporte.');
        ROLLBACK;
        
    -- EXCEPCIÓN PREDEFINIDA: Error de conversión de datos
    WHEN VALUE_ERROR THEN
        DBMS_OUTPUT.PUT_LINE('✗ Error de conversión: Verifique tipos de datos.');
        ROLLBACK;
        
    -- EXCEPCIÓN DEFINIDA POR USUARIO: Tramo no encontrado
    WHEN e_tramo_no_encontrado THEN
        DBMS_OUTPUT.PUT_LINE('✗ Error: No existe tramo SBIF definido para el monto de transacción.');
        DBMS_OUTPUT.PUT_LINE('  Revise la tabla TRAMO_APORTE_SBIF.');
        ROLLBACK;

    -- EXCEPCIÓN NO PREDEFINIDA: Aporte calculado negativo
    WHEN e_error_negativo THEN  
        DBMS_OUTPUT.PUT_LINE('✗ Error: aporte calculado negativo'); ROLLBACK;
        
    -- CAPTURA DE ERRORES NO ESPERADOS
    WHEN OTHERS THEN
        DBMS_OUTPUT.PUT_LINE('✗ Error inesperado [' || SQLCODE || ']: ' || SQLERRM);
        ROLLBACK;

-- FIN DEL BLOQUE PL/SQL
END;
/