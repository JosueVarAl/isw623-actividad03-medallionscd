/*
===============================================================================
Actividad 03: Carga de datos y dimensiones lentamente cambiantes (Medallion + SCD)
Script:       05_aplicar_scd0_scd1_scd2.sql
Responsable:  Integrante 3 - Daniela Rojas Chaves (Gold: dimensiones y SCD0/1/2)
Descripción:  Define el procedimiento etl.usp_AplicarSCD0_SCD1_SCD2, que toma
              los registros válidos de stage.Cliente de un lote y los aplica a
              la capa Gold:
                1. Clientes nuevos   -> gold.DimCliente y gold.DimClienteSCD2.
                2. SCD0 fecha_registro -> NO se sobrescribe; el intento de
                   cambio se registra en gold.AuditoriaSCD0.
                3. SCD1 correo (y nombre) -> se sobrescribe en gold.DimCliente
                   sin guardar historial.
                4. SCD2 segmento -> se cierra la versión vigente y se inserta
                   una nueva en gold.DimClienteSCD2.
                5. Actualiza etl.LoteCarga (STAGE_COMPLETADO -> GOLD_COMPLETADO)
                   con los conteos de Gold de este script.
              No toca ciudad_actual, ciudad_anterior ni segmento de
              gold.DimCliente: esos atributos son SCD3/SCD4 y los aplica el
              script 06 (que necesita leer el estado anterior intacto).
Prerrequisito: Haber ejecutado 00 a 04 (lote en estado STAGE_COMPLETADO).
Idempotente:  Sí, por dos controles:
                a) Un lote en GOLD_COMPLETADO o COMPLETADO no se vuelve a aplicar.
                b) Cada operación compara contra Gold (NOT EXISTS / <>), así
                   que aunque se ejecutara de nuevo no duplica versiones,
                   auditorías ni conteos. El índice filtrado único
                   UX_DimClienteSCD2_Actual impide dos versiones vigentes.
Convención de vigencia (SCD2):
              Nueva versión: FechaInicio = fecha_actualizacion del lote,
                             FechaFin = NULL, EsActual = 1.
              Versión cerrada: FechaFin = fecha_actualizacion - 1 día,
                             EsActual = 0.
Conteos en etl.LoteCarga (este script los asigna, el 06 les suma los suyos):
              RegistrosGoldInsertados  = filas nuevas en DimCliente
                                         + filas nuevas en DimClienteSCD2.
              RegistrosGoldActualizados = filas actualizadas en DimCliente (SCD1)
                                         + versiones cerradas en DimClienteSCD2
                                         + versiones vigentes refrescadas (tipo 1).
===============================================================================
*/

USE Actividad03_MedallionSCD;
GO

-- Requeridos por los índices filtrados únicos de Gold (SSMS los trae en ON;
-- se fijan aquí para que el script funcione igual desde sqlcmd u otro cliente).
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE etl.usp_AplicarSCD0_SCD1_SCD2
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
       los lotes que ya pasaron por Silver (STAGE_COMPLETADO).
       Los lotes OMITIDO_DUPLICADO y ERROR nunca tienen ese estado, así que
       quedan fuera automáticamente.
       ------------------------------------------------------------------------ */
    IF @LoteCargaId IS NULL
    BEGIN
        SET @SiguienteLote = 0;

        WHILE 1 = 1
        BEGIN
            SELECT @SiguienteLote = MIN(LoteCargaId)
            FROM etl.LoteCarga
            WHERE Estado = 'STAGE_COMPLETADO'
              AND LoteCargaId > @SiguienteLote;

            IF @SiguienteLote IS NULL BREAK;

            EXEC etl.usp_AplicarSCD0_SCD1_SCD2 @LoteCargaId = @SiguienteLote;
            SET @Procesados += 1;
        END

        IF @Procesados = 0
            PRINT N'[GOLD SCD0/1/2] No hay lotes en estado STAGE_COMPLETADO pendientes. Nada que hacer (idempotencia).';
        ELSE
        BEGIN
            SET @Mensaje = CONCAT(N'[GOLD SCD0/1/2] Lotes procesados en esta ejecución: ', @Procesados, N'.');
            PRINT @Mensaje;
        END

        RETURN;
    END

    /* ------------------------------------------------------------------------
       Modo lote específico: validar que el lote exista y esté listo.
       ------------------------------------------------------------------------ */
    SELECT @Estado = Estado
    FROM etl.LoteCarga
    WHERE LoteCargaId = @LoteCargaId;

    IF @Estado IS NULL
    BEGIN
        RAISERROR(N'El LoteCargaId %d no existe en etl.LoteCarga.', 16, 1, @LoteCargaId);
        RETURN;
    END

    IF @Estado IN ('GOLD_COMPLETADO', 'COMPLETADO')
    BEGIN
        SET @Mensaje = CONCAT(N'[GOLD SCD0/1/2] LoteCargaId = ', @LoteCargaId,
                              N' ya fue aplicado a Gold (estado ', @Estado,
                              N'). No se repite (idempotencia).');
        PRINT @Mensaje;
        RETURN;
    END

    IF @Estado <> 'STAGE_COMPLETADO'
    BEGIN
        SET @Mensaje = CONCAT(N'[GOLD SCD0/1/2] LoteCargaId = ', @LoteCargaId,
                              N' omitido: estado ', @Estado,
                              N' no es procesable en Gold (se requiere STAGE_COMPLETADO).');
        PRINT @Mensaje;
        RETURN;
    END

    DECLARE @NuevosDim       INT = 0;  -- filas insertadas en gold.DimCliente
    DECLARE @AlertasSCD0     INT = 0;  -- intentos de cambio de fecha_registro
    DECLARE @ActualizadosSCD1 INT = 0; -- filas de DimCliente con correo/nombre sobrescrito
    DECLARE @CerradasSCD2    INT = 0;  -- versiones cerradas en DimClienteSCD2
    DECLARE @InsertadasSCD2  INT = 0;  -- versiones nuevas en DimClienteSCD2
    DECLARE @RefrescadasSCD2 INT = 0;  -- versiones vigentes con atributos tipo 1 refrescados

    BEGIN TRY
        /* --------------------------------------------------------------------
           0. Foto del lote desde Silver (ya viene limpio, tipado y sin
              duplicados: una fila por id_cliente).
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
           1. Clientes nuevos en gold.DimCliente.
              ciudad_actual = ciudad recibida, ciudad_anterior = NULL.
           -------------------------------------------------------------------- */
        INSERT INTO gold.DimCliente
        (
            id_cliente, nombre, correo, ciudad_actual, ciudad_anterior, segmento,
            fecha_registro, fecha_actualizacion, LoteCargaIdUltimo, FechaUltimaModificacion
        )
        SELECT
            l.id_cliente, l.nombre, l.correo, l.ciudad, NULL, l.segmento,
            l.fecha_registro, l.fecha_actualizacion, l.LoteCargaId, SYSUTCDATETIME()
        FROM #Lote AS l
        WHERE NOT EXISTS
        (
            SELECT 1 FROM gold.DimCliente AS d WHERE d.id_cliente = l.id_cliente
        );

        SET @NuevosDim = @@ROWCOUNT;

        /* --------------------------------------------------------------------
           2. SCD0 - fecha_registro es inmutable.
              Si llega un valor distinto NO se actualiza gold.DimCliente:
              solo se deja evidencia en gold.AuditoriaSCD0.
              Caso de prueba: C001 conserva 2024-01-15 aunque llegue 2023-12-01.
           -------------------------------------------------------------------- */
        INSERT INTO gold.AuditoriaSCD0
        (
            LoteCargaId, id_cliente, ValorOriginal, ValorRecibido, FechaDeteccion, Observacion
        )
        SELECT
            l.LoteCargaId,
            l.id_cliente,
            d.fecha_registro,
            l.fecha_registro,
            SYSUTCDATETIME(),
            CONCAT(N'Intento de cambio sobre atributo SCD0 fecha_registro rechazado: se conserva ',
                   CONVERT(CHAR(10), d.fecha_registro, 23), N' y se ignora el valor recibido ',
                   CONVERT(CHAR(10), l.fecha_registro, 23), N'.')
        FROM #Lote AS l
        INNER JOIN gold.DimCliente AS d
            ON d.id_cliente = l.id_cliente
        WHERE l.fecha_registro <> d.fecha_registro
          AND NOT EXISTS
          (
              SELECT 1
              FROM gold.AuditoriaSCD0 AS a
              WHERE a.LoteCargaId = l.LoteCargaId
                AND a.id_cliente  = l.id_cliente
          );

        SET @AlertasSCD0 = @@ROWCOUNT;

        /* --------------------------------------------------------------------
           3. SCD1 - correo (y nombre) se sobrescriben sin historial.
              fecha_registro NO se toca (SCD0); ciudad_actual, ciudad_anterior
              y segmento NO se tocan (los aplica el script 06: SCD3/SCD4).
              Caso de prueba: C002 carlos.rojas@correomal.cr -> carlos.rojas@empresa.cr.
           -------------------------------------------------------------------- */
        UPDATE d
        SET
            d.correo                  = l.correo,
            d.nombre                  = l.nombre,
            d.fecha_actualizacion     = l.fecha_actualizacion,
            d.LoteCargaIdUltimo       = l.LoteCargaId,
            d.FechaUltimaModificacion = SYSUTCDATETIME()
        FROM gold.DimCliente AS d
        INNER JOIN #Lote AS l
            ON l.id_cliente = d.id_cliente
        WHERE d.correo <> l.correo
           OR d.nombre <> l.nombre;

        SET @ActualizadosSCD1 = @@ROWCOUNT;

        /* --------------------------------------------------------------------
           4. SCD2 - segmento.
              4.1 Cerrar la versión vigente cuando el segmento cambió.
                  Caso de prueba: C003 Bronce queda cerrada el 2026-03-14.
           -------------------------------------------------------------------- */
        UPDATE d2
        SET
            d2.FechaFin = DATEADD(DAY, -1, l.fecha_actualizacion),
            d2.EsActual = 0
        FROM gold.DimClienteSCD2 AS d2
        INNER JOIN #Lote AS l
            ON l.id_cliente = d2.id_cliente
        WHERE d2.EsActual = 1
          AND d2.segmento <> l.segmento;

        SET @CerradasSCD2 = @@ROWCOUNT;

        /* --------------------------------------------------------------------
              4.2 Insertar versión vigente para todo cliente del lote que no
                  tenga una: clientes nuevos y clientes cuya versión se acaba
                  de cerrar. Caso de prueba: C003 Oro vigente desde 2026-03-15.
                  fecha_registro se toma de DimCliente (valor SCD0 conservado).
           -------------------------------------------------------------------- */
        INSERT INTO gold.DimClienteSCD2
        (
            id_cliente, nombre, correo, ciudad, segmento, fecha_registro,
            FechaInicio, FechaFin, EsActual, LoteCargaId
        )
        SELECT
            l.id_cliente, l.nombre, l.correo, l.ciudad, l.segmento, d.fecha_registro,
            l.fecha_actualizacion, NULL, 1, l.LoteCargaId
        FROM #Lote AS l
        INNER JOIN gold.DimCliente AS d
            ON d.id_cliente = l.id_cliente
        WHERE NOT EXISTS
        (
            SELECT 1
            FROM gold.DimClienteSCD2 AS d2
            WHERE d2.id_cliente = l.id_cliente
              AND d2.EsActual   = 1
        );

        SET @InsertadasSCD2 = @@ROWCOUNT;

        /* --------------------------------------------------------------------
              4.3 Sin cambio de segmento pero con cambio en atributos no
                  rastreados (nombre, correo o ciudad): se corrige la versión
                  vigente en sitio, SIN crear una versión nueva.
                  Ej.: C002 (correo) y C004 (ciudad). C008 no cambia nada,
                  así que no se toca ni se versiona.
           -------------------------------------------------------------------- */
        UPDATE d2
        SET
            d2.nombre = l.nombre,
            d2.correo = l.correo,
            d2.ciudad = l.ciudad
        FROM gold.DimClienteSCD2 AS d2
        INNER JOIN #Lote AS l
            ON l.id_cliente = d2.id_cliente
        WHERE d2.EsActual = 1
          AND d2.segmento = l.segmento
          AND (d2.nombre <> l.nombre OR d2.correo <> l.correo OR d2.ciudad <> l.ciudad);

        SET @RefrescadasSCD2 = @@ROWCOUNT;

        /* --------------------------------------------------------------------
           5. Actualizar control del lote.
           -------------------------------------------------------------------- */
        UPDATE etl.LoteCarga
        SET
            Estado                    = 'GOLD_COMPLETADO',
            RegistrosGoldInsertados   = @NuevosDim + @InsertadasSCD2,
            RegistrosGoldActualizados = @ActualizadosSCD1 + @CerradasSCD2 + @RefrescadasSCD2,
            Observaciones = LEFT(CONCAT(
                Observaciones,
                N' | Gold SCD0/1/2: clientes nuevos=', @NuevosDim,
                N', alertas SCD0=', @AlertasSCD0,
                N', SCD1 actualizados=', @ActualizadosSCD1,
                N', SCD2 versiones cerradas=', @CerradasSCD2,
                N', SCD2 versiones nuevas=', @InsertadasSCD2,
                N', SCD2 vigentes refrescadas=', @RefrescadasSCD2, N'.'), 1000)
        WHERE LoteCargaId = @LoteCargaId;

        COMMIT TRAN;

        SET @Mensaje = CONCAT(
            N'[GOLD SCD0/1/2 OK] LoteCargaId = ', @LoteCargaId,
            N' | Nuevos: ', @NuevosDim,
            N' | Alertas SCD0: ', @AlertasSCD0,
            N' | SCD1: ', @ActualizadosSCD1,
            N' | SCD2 cerradas: ', @CerradasSCD2,
            N' | SCD2 nuevas: ', @InsertadasSCD2,
            N' | SCD2 refrescadas: ', @RefrescadasSCD2);
        PRINT @Mensaje;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRAN;

        UPDATE etl.LoteCarga
        SET
            Estado        = 'ERROR',
            FechaFin      = SYSUTCDATETIME(),
            Observaciones = LEFT(CONCAT(N'Error en Gold SCD0/1/2: ', ERROR_MESSAGE()), 1000)
        WHERE LoteCargaId = @LoteCargaId;

        THROW;
    END CATCH
END
GO

/* ============================================================================
   BLOQUE DE EJECUCIÓN
   ----------------------------------------------------------------------------
   Sin parámetro: aplica todos los lotes en estado STAGE_COMPLETADO, en orden.
   Para intentar reprocesar un lote concreto (prueba de idempotencia):
       EXEC etl.usp_AplicarSCD0_SCD1_SCD2 @LoteCargaId = 2;
   ============================================================================ */
EXEC etl.usp_AplicarSCD0_SCD1_SCD2;
GO

/* ============================================================================
   CONSULTAS RÁPIDAS DE VERIFICACIÓN (Gold SCD0/1/2)
   Esperado tras Lote 1: DimCliente 8 filas, DimClienteSCD2 8 filas vigentes.
   Esperado tras Lote 2: DimCliente 10 filas, DimClienteSCD2 13 filas
                         (10 vigentes + 3 cerradas: C003, C005, C006),
                         AuditoriaSCD0 1 fila (C001).
   ============================================================================ */

-- 1. Estado y conteos de Gold por lote
SELECT
    LoteCargaId, NombreArchivo, TipoLote, Estado,
    RegistrosStageValidos, RegistrosGoldInsertados, RegistrosGoldActualizados,
    Observaciones
FROM etl.LoteCarga
ORDER BY LoteCargaId;

-- 2. SCD0 (C001): fecha_registro se mantiene y el intento queda auditado
SELECT id_cliente, nombre, fecha_registro, fecha_actualizacion, LoteCargaIdUltimo
FROM gold.DimCliente
WHERE id_cliente = 'C001';

SELECT LoteCargaId, id_cliente, ValorOriginal, ValorRecibido, FechaDeteccion, Observacion
FROM gold.AuditoriaSCD0
ORDER BY LoteCargaId, id_cliente;

-- 3. SCD1 (C002): correo sobrescrito, sin historial
SELECT id_cliente, nombre, correo, fecha_actualizacion, LoteCargaIdUltimo, FechaUltimaModificacion
FROM gold.DimCliente
WHERE id_cliente = 'C002';

-- 4. SCD2 (C003): versión Bronce cerrada y versión Oro vigente
SELECT ClienteSCD2Key, id_cliente, segmento, FechaInicio, FechaFin, EsActual, LoteCargaId
FROM gold.DimClienteSCD2
WHERE id_cliente = 'C003'
ORDER BY FechaInicio;

-- 5. Segmento de un cliente en una fecha pasada
DECLARE @Fecha DATE = '2026-03-05';
SELECT id_cliente, segmento, FechaInicio, FechaFin
FROM gold.DimClienteSCD2
WHERE id_cliente = 'C003'
  AND FechaInicio <= @Fecha
  AND (FechaFin IS NULL OR FechaFin >= @Fecha);

-- 6. Todas las versiones de SCD2
SELECT ClienteSCD2Key, id_cliente, nombre, correo, ciudad, segmento, fecha_registro,
       FechaInicio, FechaFin, EsActual, LoteCargaId
FROM gold.DimClienteSCD2
ORDER BY id_cliente, FechaInicio;

-- 7. Integridad: ningún cliente con más de una versión vigente (debe dar 0 filas)
SELECT id_cliente, COUNT(*) AS VersionesVigentes
FROM gold.DimClienteSCD2
WHERE EsActual = 1
GROUP BY id_cliente
HAVING COUNT(*) > 1;
GO
