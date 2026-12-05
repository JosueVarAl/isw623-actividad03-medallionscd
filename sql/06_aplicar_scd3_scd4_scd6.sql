/*
===============================================================================
Actividad 03: Carga de datos y dimensiones lentamente cambiantes (Medallion + SCD)
Script:       06_aplicar_scd3_scd4_scd6.sql
Responsable:  Integrante 4 - Luis Carlos Jimenez (Gold: SCD3, SCD4 y SCD6)
Descripción:  Define el procedimiento etl.usp_AplicarSCD3_SCD4_SCD6, que toma
              los registros válidos de stage.Cliente de un lote ya procesado
              por el script 05 (estado GOLD_COMPLETADO) y aplica las estrategias
              SCD restantes sobre la capa Gold:
                1. SCD4 (gold.HistClienteSCD4): captura el estado anterior de
                   ciudad_actual y segmento en gold.DimCliente ANTES de
                   actualizarla cuando alguno de los dos atributos cambia.
                2. SCD3 + SCD4 estado actual (gold.DimCliente): actualiza
                   ciudad_anterior / ciudad_actual (SCD3) y segmento (SCD4).
                3. SCD6 (gold.DimClienteSCD6): dimensión híbrida que combina
                   SCD2 (segmento_historico + vigencias), SCD1 (segmento_actual,
                   correo_actual y ciudad_actual propagados a todas las
                   versiones del cliente) y SCD3 (ciudad_anterior).
                4. Cierra el lote en etl.LoteCarga (GOLD_COMPLETADO -> COMPLETADO,
                   FechaFin = SYSUTCDATETIME()) y suma los conteos de Gold.
Prerrequisito: Haber ejecutado 00 a 05 (lote en estado GOLD_COMPLETADO).
Idempotente:  Sí, por tres controles:
                a) Un lote en estado COMPLETADO no se vuelve a procesar.
                b) Los lotes OMITIDO_DUPLICADO, ERROR o sin GOLD_COMPLETADO se omiten.
                c) Cada inserción/actualización compara contra Gold (NOT EXISTS /
                   <>), y tanto UQ_gold_HistClienteSCD4_Lote_IdCliente como
                   UX_DimClienteSCD6_Actual impiden duplicar historial o versiones
                   vigentes.
Convención de vigencia (SCD6):
              Versión vigente -> FechaFin = NULL, EsActual = 1.
              Versión cerrada -> FechaFin = DATEADD(DAY, -1, fecha_actualizacion),
                                 EsActual = 0.
Conteos acumulados en etl.LoteCarga (se suman a los registrados por el 05):
              RegistrosGoldInsertados   += filas en HistClienteSCD4
                                           + versiones nuevas en DimClienteSCD6.
              RegistrosGoldActualizados += filas actualizadas en DimCliente (SCD3/4)
                                           + versiones cerradas en DimClienteSCD6
                                           + versiones vigentes actualizadas (SCD1/3)
                                           + versiones históricas propagadas (SCD1).
===============================================================================
*/

USE Actividad03_MedallionSCD;
GO

-- Requeridos por el índice filtrado único UX_DimClienteSCD6_Actual
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE etl.usp_AplicarSCD3_SCD4_SCD6
    @LoteCargaId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @Estado        VARCHAR(30);
    DECLARE @SiguienteLote INT;
    DECLARE @Procesados    INT = 0;
    DECLARE @Mensaje       NVARCHAR(1000);

    /* ------------------------------------------------------------------------
       Modo automático: sin parámetro se procesan, en orden ascendente, todos
       los lotes que ya completaron la primera fase de Gold (GOLD_COMPLETADO).
       Los lotes OMITIDO_DUPLICADO, ERROR o COMPLETADO quedan fuera.
       ------------------------------------------------------------------------ */
    IF @LoteCargaId IS NULL
    BEGIN
        SET @SiguienteLote = 0;

        WHILE 1 = 1
        BEGIN
            SELECT @SiguienteLote = MIN(LoteCargaId)
            FROM etl.LoteCarga
            WHERE Estado = 'GOLD_COMPLETADO'
              AND LoteCargaId > @SiguienteLote;

            IF @SiguienteLote IS NULL BREAK;

            EXEC etl.usp_AplicarSCD3_SCD4_SCD6 @LoteCargaId = @SiguienteLote;
            SET @Procesados += 1;
        END

        IF @Procesados = 0
            PRINT N'[GOLD SCD3/4/6] No hay lotes en estado GOLD_COMPLETADO pendientes. Nada que hacer (idempotencia).';
        ELSE
        BEGIN
            SET @Mensaje = CONCAT(N'[GOLD SCD3/4/6] Lotes procesados en esta ejecución: ', @Procesados, N'.');
            PRINT @Mensaje;
        END

        RETURN;
    END

    /* ------------------------------------------------------------------------
       Modo lote específico: validar existencia y estado procesable.
       ------------------------------------------------------------------------ */
    SELECT @Estado = Estado
    FROM etl.LoteCarga
    WHERE LoteCargaId = @LoteCargaId;

    IF @Estado IS NULL
    BEGIN
        RAISERROR(N'El LoteCargaId %d no existe en etl.LoteCarga.', 16, 1, @LoteCargaId);
        RETURN;
    END

    IF @Estado = 'COMPLETADO'
    BEGIN
        SET @Mensaje = CONCAT(N'[GOLD SCD3/4/6] LoteCargaId = ', @LoteCargaId,
                              N' ya fue completado (estado COMPLETADO). No se repite (idempotencia).');
        PRINT @Mensaje;
        RETURN;
    END

    IF @Estado <> 'GOLD_COMPLETADO'
    BEGIN
        SET @Mensaje = CONCAT(N'[GOLD SCD3/4/6] LoteCargaId = ', @LoteCargaId,
                              N' omitido: estado ', @Estado,
                              N' no es procesable en esta etapa (se requiere GOLD_COMPLETADO).');
        PRINT @Mensaje;
        RETURN;
    END

    DECLARE @InsertadasSCD4  INT = 0;  -- filas nuevas en gold.HistClienteSCD4
    DECLARE @ActualizadosDim INT = 0;  -- filas actualizadas en gold.DimCliente (SCD3/SCD4)
    DECLARE @CerradasSCD6    INT = 0;  -- versiones cerradas en gold.DimClienteSCD6
    DECLARE @InsertadasSCD6  INT = 0;  -- versiones nuevas en gold.DimClienteSCD6
    DECLARE @RefrescadasSCD6 INT = 0;  -- versiones vigentes actualizadas sin cambio de segmento
    DECLARE @PropagadasSCD6  INT = 0;  -- versiones históricas actualizadas con atributos SCD1

    BEGIN TRY
        /* --------------------------------------------------------------------
           0. Foto del lote desde Silver (una fila válida por id_cliente).
           -------------------------------------------------------------------- */
        IF OBJECT_ID(N'tempdb..#Lote') IS NOT NULL DROP TABLE #Lote;

        SELECT
            s.LoteCargaId,
            s.id_cliente,
            s.nombre,
            s.correo,
            s.ciudad,
            s.segmento,
            s.fecha_registro,
            s.fecha_actualizacion
        INTO #Lote
        FROM stage.Cliente AS s
        WHERE s.LoteCargaId = @LoteCargaId;

        BEGIN TRAN;

        /* --------------------------------------------------------------------
           1. SCD4 (tabla histórica separada gold.HistClienteSCD4).
              IMPORTANTE: capturar ciudad_actual y segmento actuales de
              gold.DimCliente ANTES de sobrescribirlos en el paso 2.
              Se registra historial cuando cambia ciudad o segmento.
              Caso estrella: C005 (Puntarenas/Plata -> Alajuela/Oro).
           -------------------------------------------------------------------- */
        INSERT INTO gold.HistClienteSCD4
        (
            ClienteKey,
            id_cliente,
            ciudad_anterior,
            ciudad_nueva,
            segmento_anterior,
            segmento_nuevo,
            FechaCambio,
            LoteCargaId,
            FechaRegistroHistorial
        )
        SELECT
            d.ClienteKey,
            d.id_cliente,
            d.ciudad_actual,
            l.ciudad,
            d.segmento,
            l.segmento,
            l.fecha_actualizacion,
            l.LoteCargaId,
            SYSUTCDATETIME()
        FROM #Lote AS l
        INNER JOIN gold.DimCliente AS d
            ON d.id_cliente = l.id_cliente
        WHERE (d.ciudad_actual <> l.ciudad OR d.segmento <> l.segmento)
          AND NOT EXISTS
          (
              SELECT 1
              FROM gold.HistClienteSCD4 AS h
              WHERE h.LoteCargaId = l.LoteCargaId
                AND h.id_cliente  = l.id_cliente
          );

        SET @InsertadasSCD4 = @@ROWCOUNT;

        /* --------------------------------------------------------------------
           2. SCD3 (ciudad_actual / ciudad_anterior) + SCD4 estado actual
              (segmento) en gold.DimCliente.
              - Si cambia ciudad: ciudad_anterior toma el valor previo y
                ciudad_actual recibe el nuevo (ej. C004: Heredia -> San José).
              - Si solo cambia segmento (ej. C003): ciudad_anterior no se toca.
              - Si no cambia ciudad ni segmento (ej. C001, C002, C008): no se
                modifica la fila.
           -------------------------------------------------------------------- */
        UPDATE d
        SET
            d.ciudad_anterior         = CASE
                                            WHEN d.ciudad_actual <> l.ciudad THEN d.ciudad_actual
                                            ELSE d.ciudad_anterior
                                        END,
            d.ciudad_actual           = l.ciudad,
            d.segmento                = l.segmento,
            d.fecha_actualizacion     = l.fecha_actualizacion,
            d.LoteCargaIdUltimo       = l.LoteCargaId,
            d.FechaUltimaModificacion = SYSUTCDATETIME()
        FROM gold.DimCliente AS d
        INNER JOIN #Lote AS l
            ON l.id_cliente = d.id_cliente
        WHERE d.ciudad_actual <> l.ciudad
           OR d.segmento      <> l.segmento;

        SET @ActualizadosDim = @@ROWCOUNT;

        /* --------------------------------------------------------------------
           3. SCD6 (gold.DimClienteSCD6: híbrido SCD1 + SCD2 + SCD3).
              3.1 Capturar el estado previo de ciudad de los clientes cuya
                  versión vigente cambia de segmento (dispara nueva versión SCD2).
                  Se captura antes de cerrar la fila para conservar ciudad_anterior.
           -------------------------------------------------------------------- */
        IF OBJECT_ID(N'tempdb..#CambiosSegSCD6') IS NOT NULL DROP TABLE #CambiosSegSCD6;

        SELECT
            d6.ClienteSCD6Key,
            d6.id_cliente,
            d6.ciudad_actual   AS prev_ciudad_actual,
            d6.ciudad_anterior AS prev_ciudad_anterior
        INTO #CambiosSegSCD6
        FROM gold.DimClienteSCD6 AS d6
        INNER JOIN #Lote AS l
            ON l.id_cliente = d6.id_cliente
        WHERE d6.EsActual = 1
          AND d6.segmento_historico <> l.segmento;

        /* --------------------------------------------------------------------
              3.2 Cerrar la versión vigente de quienes cambiaron de segmento.
                  Caso estrella: C006 (Estándar -> VIP, cierra el 2026-03-14).
           -------------------------------------------------------------------- */
        UPDATE d6
        SET
            d6.FechaFin = DATEADD(DAY, -1, l.fecha_actualizacion),
            d6.EsActual = 0
        FROM gold.DimClienteSCD6 AS d6
        INNER JOIN #CambiosSegSCD6 AS c
            ON c.ClienteSCD6Key = d6.ClienteSCD6Key
        INNER JOIN #Lote AS l
            ON l.id_cliente = d6.id_cliente;

        SET @CerradasSCD6 = @@ROWCOUNT;

        /* --------------------------------------------------------------------
              3.3 Insertar versión vigente en gold.DimClienteSCD6 para:
                  - Clientes nuevos (Lote 1 C001-C008; Lote 2 C010, C011):
                    ciudad_anterior = NULL.
                  - Clientes existentes cuya versión acaba de cerrarse
                    (C003, C005, C006): ciudad_anterior conserva la ciudad previa
                    si cambió de ciudad.
                  fecha_registro se toma de gold.DimCliente (respeta SCD0).
           -------------------------------------------------------------------- */
        INSERT INTO gold.DimClienteSCD6
        (
            id_cliente,
            nombre,
            correo_actual,
            ciudad_actual,
            ciudad_anterior,
            segmento_historico,
            segmento_actual,
            fecha_registro,
            FechaInicio,
            FechaFin,
            EsActual,
            LoteCargaId
        )
        SELECT
            l.id_cliente,
            l.nombre,
            l.correo,
            l.ciudad,
            CASE
                WHEN c.id_cliente IS NULL            THEN NULL
                WHEN l.ciudad <> c.prev_ciudad_actual THEN c.prev_ciudad_actual
                ELSE c.prev_ciudad_anterior
            END,
            l.segmento,
            l.segmento,
            d.fecha_registro,
            l.fecha_actualizacion,
            NULL,
            1,
            l.LoteCargaId
        FROM #Lote AS l
        INNER JOIN gold.DimCliente AS d
            ON d.id_cliente = l.id_cliente
        LEFT JOIN #CambiosSegSCD6 AS c
            ON c.id_cliente = l.id_cliente
        WHERE NOT EXISTS
        (
            SELECT 1
            FROM gold.DimClienteSCD6 AS d6
            WHERE d6.id_cliente = l.id_cliente
              AND d6.EsActual   = 1
        );

        SET @InsertadasSCD6 = @@ROWCOUNT;

        /* --------------------------------------------------------------------
              3.4 Clientes existentes SIN cambio de segmento pero con cambio en
                  correo, ciudad o nombre (ej. C002 correo, C004 ciudad):
                  actualizar en sitio la versión vigente sin crear versión falsa.
                  C008 (sin cambios) y C001 (solo intento SCD0) no se modifican.
           -------------------------------------------------------------------- */
        UPDATE d6
        SET
            d6.nombre          = l.nombre,
            d6.correo_actual   = l.correo,
            d6.ciudad_anterior = CASE
                                     WHEN d6.ciudad_actual <> l.ciudad THEN d6.ciudad_actual
                                     ELSE d6.ciudad_anterior
                                 END,
            d6.ciudad_actual   = l.ciudad
        FROM gold.DimClienteSCD6 AS d6
        INNER JOIN #Lote AS l
            ON l.id_cliente = d6.id_cliente
        WHERE d6.EsActual = 1
          AND d6.segmento_historico = l.segmento
          AND (
                  d6.nombre        <> l.nombre
               OR d6.correo_actual <> l.correo
               OR d6.ciudad_actual <> l.ciudad
              );

        SET @RefrescadasSCD6 = @@ROWCOUNT;

        /* --------------------------------------------------------------------
              3.5 Propagar atributos SCD1 (segmento_actual, correo_actual,
                  ciudad_actual y nombre) hacia todas las versiones históricas
                  (EsActual = 0) de los clientes del lote.
                  Ejemplo C006: la fila cerrada de Estándar mantiene
                  segmento_historico = 'Estándar', pero refleja segmento_actual =
                  'VIP', ciudad_actual = 'Heredia' y correo_actual =
                  'diego.navarro@nuevo.cr'.
           -------------------------------------------------------------------- */
        UPDATE d6
        SET
            d6.nombre          = l.nombre,
            d6.correo_actual   = l.correo,
            d6.ciudad_actual   = l.ciudad,
            d6.segmento_actual = l.segmento
        FROM gold.DimClienteSCD6 AS d6
        INNER JOIN #Lote AS l
            ON l.id_cliente = d6.id_cliente
        WHERE d6.EsActual = 0
          AND (
                  d6.nombre          <> l.nombre
               OR d6.correo_actual   <> l.correo
               OR d6.ciudad_actual   <> l.ciudad
               OR d6.segmento_actual <> l.segmento
              );

        SET @PropagadasSCD6 = @@ROWCOUNT;

        /* --------------------------------------------------------------------
           4. Cerrar el lote en etl.LoteCarga y sumar conteos de Gold.
           -------------------------------------------------------------------- */
        UPDATE etl.LoteCarga
        SET
            Estado                    = 'COMPLETADO',
            FechaFin                  = SYSUTCDATETIME(),
            RegistrosGoldInsertados   = RegistrosGoldInsertados + @InsertadasSCD4 + @InsertadasSCD6,
            RegistrosGoldActualizados = RegistrosGoldActualizados
                                        + @ActualizadosDim
                                        + @CerradasSCD6
                                        + @RefrescadasSCD6
                                        + @PropagadasSCD6,
            Observaciones = LEFT(CONCAT(
                Observaciones,
                N' | Gold SCD3/4/6: HistSCD4=', @InsertadasSCD4,
                N', Dim SCD3/4 act=', @ActualizadosDim,
                N', SCD6 cerradas=', @CerradasSCD6,
                N', SCD6 nuevas=', @InsertadasSCD6,
                N', SCD6 vigentes act=', @RefrescadasSCD6,
                N', SCD6 hist propagadas=', @PropagadasSCD6, N'.'), 1000)
        WHERE LoteCargaId = @LoteCargaId;

        COMMIT TRAN;

        SET @Mensaje = CONCAT(
            N'[GOLD SCD3/4/6 OK] LoteCargaId = ', @LoteCargaId,
            N' | HistSCD4: ', @InsertadasSCD4,
            N' | Dim SCD3/4 act: ', @ActualizadosDim,
            N' | SCD6 cerradas: ', @CerradasSCD6,
            N' | SCD6 nuevas: ', @InsertadasSCD6,
            N' | SCD6 vigentes act: ', @RefrescadasSCD6,
            N' | SCD6 hist propagadas: ', @PropagadasSCD6);
        PRINT @Mensaje;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRAN;

        UPDATE etl.LoteCarga
        SET
            Estado        = 'ERROR',
            FechaFin      = SYSUTCDATETIME(),
            Observaciones = LEFT(CONCAT(N'Error en Gold SCD3/4/6: ', ERROR_MESSAGE()), 1000)
        WHERE LoteCargaId = @LoteCargaId;

        THROW;
    END CATCH
END
GO

/* ============================================================================
   BLOQUE DE EJECUCIÓN
   ----------------------------------------------------------------------------
   Sin parámetro: aplica todos los lotes en estado GOLD_COMPLETADO, en orden.
   Para probar idempotencia sobre un lote concreto ya completado:
       EXEC etl.usp_AplicarSCD3_SCD4_SCD6 @LoteCargaId = 2;
   ============================================================================ */
EXEC etl.usp_AplicarSCD3_SCD4_SCD6;
GO

/* ============================================================================
   CONSULTAS RÁPIDAS DE VERIFICACIÓN (Gold SCD3/4/6)
   Esperado tras Lote 1:
     - DimClienteSCD6 : 8 filas vigentes (ciudad_anterior = NULL).
     - HistClienteSCD4: 0 filas.
   Esperado tras Lote 2:
     - DimCliente     : C004 ciudad_actual='San José', ciudad_anterior='Heredia';
                        C005 ciudad_actual='Alajuela', ciudad_anterior='Puntarenas', segmento='Oro';
                        C006 ciudad_actual='Heredia', ciudad_anterior='Limón', segmento='VIP'.
     - HistClienteSCD4: 4 filas (C003, C004, C005, C006).
     - DimClienteSCD6 : 13 filas (10 vigentes + 3 cerradas: C003, C005, C006),
                        con atributos SCD1 propagados a las versiones cerradas.
   ============================================================================ */

-- 1. Estado final y conteos acumulados por lote
SELECT
    LoteCargaId, NombreArchivo, TipoLote, Estado,
    RegistrosStageValidos, RegistrosGoldInsertados, RegistrosGoldActualizados,
    FechaInicio, FechaFin, Observaciones
FROM etl.LoteCarga
ORDER BY LoteCargaId;

-- 2. SCD3 (C004): ciudad_actual y ciudad_anterior en gold.DimCliente
SELECT id_cliente, nombre, ciudad_actual, ciudad_anterior, segmento,
       fecha_actualizacion, LoteCargaIdUltimo
FROM gold.DimCliente
WHERE id_cliente IN ('C004', 'C005', 'C006')
ORDER BY id_cliente;

-- 3. SCD4 (C005 y demás cambios de ciudad/segmento): estado actual + historial separado
SELECT HistClienteSCD4Id, ClienteKey, id_cliente,
       ciudad_anterior, ciudad_nueva, segmento_anterior, segmento_nuevo,
       FechaCambio, LoteCargaId, FechaRegistroHistorial
FROM gold.HistClienteSCD4
ORDER BY LoteCargaId, id_cliente;

-- 4. SCD6 (C006 y resto de clientes): versiones históricas + propagación SCD1 + SCD3
SELECT ClienteSCD6Key, id_cliente, nombre, correo_actual,
       ciudad_actual, ciudad_anterior,
       segmento_historico, segmento_actual,
       fecha_registro, FechaInicio, FechaFin, EsActual, LoteCargaId
FROM gold.DimClienteSCD6
WHERE id_cliente IN ('C003', 'C004', 'C005', 'C006', 'C008')
ORDER BY id_cliente, FechaInicio;

-- 5. Integridad SCD6: ningún cliente con más de una versión vigente (debe dar 0 filas)
SELECT id_cliente, COUNT(*) AS VersionesVigentes
FROM gold.DimClienteSCD6
WHERE EsActual = 1
GROUP BY id_cliente
HAVING COUNT(*) > 1;
GO
