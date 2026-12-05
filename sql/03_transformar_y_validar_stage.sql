/*
===============================================================================
Actividad 03: Carga de datos y dimensiones lentamente cambiantes (Medallion + SCD)
Script:       03_transformar_y_validar_stage.sql
Responsable:  Integrante 2 (Capa Silver: stage, limpieza y validaciones)
Descripción:  Define el procedimiento etl.usp_TransformarYValidarStage, que toma
              los registros crudos de bronze.ClienteRaw de un lote y:
                1. Limpia espacios / tabs / saltos de línea y normaliza
                   (id_cliente en MAYÚSCULAS, correo en minúsculas).
                2. Convierte tipos (fechas ISO yyyy-mm-dd -> DATE).
                3. Valida campos obligatorios y formatos.
                4. Detecta duplicados de id_cliente dentro del mismo lote.
                5. Inserta válidos en stage.Cliente y rechazados en
                   stage.ClienteRechazado (con CodigoMotivo y MotivoRechazo).
                6. Actualiza conteos y estado del lote en etl.LoteCarga
                   (BRONZE_CARGADO -> STAGE_COMPLETADO).
Prerrequisito: Haber ejecutado 00, 01 y 02 (lote en estado BRONZE_CARGADO).
Idempotente:  Sí. Re-ejecutar sobre un lote ya procesado no duplica filas en
              stage ni altera los conteos (se recalculan desde las tablas).
Compatibilidad: SQL Server 2017+ (TRIM ... FROM, TRY_CONVERT).

Códigos de rechazo (se asigna el PRIMERO que falle, en este orden):
  ID_CLIENTE_VACIO       id_cliente nulo o vacío.
  NOMBRE_VACIO           nombre nulo o vacío.
  CORREO_INVALIDO        correo nulo/vacío, sin '@' (o con más de uno), sin '.'
                         después de '@', o con espacios internos.
  CAMPO_REQUERIDO_VACIO  ciudad o segmento nulo o vacío.
  FECHA_INVALIDA         fecha_registro o fecha_actualizacion no convertible
                         a DATE con formato ISO (yyyy-mm-dd, estilo 23).
  FECHAS_INCONSISTENTES  fecha_registro posterior a fecha_actualizacion.
  LONGITUD_EXCEDIDA      algún valor supera el tamaño de su columna en stage.
  DUPLICADO_EN_LOTE      id_cliente repetido en el mismo lote (se conserva la
                         primera aparición válida por RawId; el resto se rechaza).
===============================================================================
*/

USE Actividad03_MedallionSCD;
GO

CREATE OR ALTER PROCEDURE etl.usp_TransformarYValidarStage
    @LoteCargaId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @Estado         VARCHAR(30);
    DECLARE @SiguienteLote  INT;
    DECLARE @Procesados     INT = 0;
    DECLARE @Mensaje        NVARCHAR(1000);

    /* ------------------------------------------------------------------------
       Modo automático: sin parámetro se procesan, en orden, todos los lotes
       que ya están en Bronze y aún no pasan por Silver (BRONZE_CARGADO).
       Los lotes OMITIDO_DUPLICADO y ERROR se ignoran.
       ------------------------------------------------------------------------ */
    IF @LoteCargaId IS NULL
    BEGIN
        SET @SiguienteLote = 0;

        WHILE 1 = 1
        BEGIN
            SELECT @SiguienteLote = MIN(LoteCargaId)
            FROM etl.LoteCarga
            WHERE Estado = 'BRONZE_CARGADO'
              AND LoteCargaId > @SiguienteLote;

            IF @SiguienteLote IS NULL BREAK;

            EXEC etl.usp_TransformarYValidarStage @LoteCargaId = @SiguienteLote;
            SET @Procesados += 1;
        END

        IF @Procesados = 0
            PRINT N'[SILVER] No hay lotes en estado BRONZE_CARGADO pendientes de procesar. Nada que hacer (idempotencia).';
        ELSE
        BEGIN
            SET @Mensaje = CONCAT(N'[SILVER] Lotes procesados en esta ejecución: ', @Procesados, N'.');
            PRINT @Mensaje;
        END

        RETURN;
    END

    /* ------------------------------------------------------------------------
       Modo lote específico: validar que el lote exista y sea procesable.
       ------------------------------------------------------------------------ */
    SELECT @Estado = Estado
    FROM etl.LoteCarga
    WHERE LoteCargaId = @LoteCargaId;

    IF @Estado IS NULL
    BEGIN
        RAISERROR(N'El LoteCargaId %d no existe en etl.LoteCarga.', 16, 1, @LoteCargaId);
        RETURN;
    END

    IF @Estado IN ('OMITIDO_DUPLICADO', 'ERROR', 'EN_PROCESO')
    BEGIN
        SET @Mensaje = CONCAT(N'[SILVER] LoteCargaId = ', @LoteCargaId,
                              N' omitido: estado ', @Estado, N' no es procesable en Silver.');
        PRINT @Mensaje;
        RETURN;
    END

    -- Caracteres considerados "espacio" al limpiar: espacio, tab, LF, CR y NBSP
    DECLARE @Blancos NVARCHAR(10) = N' ' + NCHAR(9) + NCHAR(10) + NCHAR(13) + NCHAR(160);

    BEGIN TRY
        /* --------------------------------------------------------------------
           1. Limpieza y normalización (sin modificar Bronze).
           -------------------------------------------------------------------- */
        IF OBJECT_ID(N'tempdb..#Limpio') IS NOT NULL DROP TABLE #Limpio;

        SELECT
            r.RawId,
            r.LoteCargaId,
            -- Valores crudos originales (se guardan tal cual en rechazados)
            r.id_cliente          AS raw_id_cliente,
            r.nombre              AS raw_nombre,
            r.correo              AS raw_correo,
            r.ciudad              AS raw_ciudad,
            r.segmento            AS raw_segmento,
            r.fecha_registro      AS raw_fecha_registro,
            r.fecha_actualizacion AS raw_fecha_actualizacion,
            -- Valores limpios (cadena vacía -> NULL)
            UPPER(NULLIF(TRIM(@Blancos FROM r.id_cliente), N''))     AS id_cliente,
            NULLIF(TRIM(@Blancos FROM r.nombre), N'')                 AS nombre,
            LOWER(NULLIF(TRIM(@Blancos FROM r.correo), N''))          AS correo,
            NULLIF(TRIM(@Blancos FROM r.ciudad), N'')                 AS ciudad,
            NULLIF(TRIM(@Blancos FROM r.segmento), N'')               AS segmento,
            NULLIF(TRIM(@Blancos FROM r.fecha_registro), N'')         AS fecha_registro_txt,
            NULLIF(TRIM(@Blancos FROM r.fecha_actualizacion), N'')    AS fecha_actualizacion_txt
        INTO #Limpio
        FROM bronze.ClienteRaw AS r
        WHERE r.LoteCargaId = @LoteCargaId;

        /* --------------------------------------------------------------------
           2. Conversión de tipos + reglas de validación.
              Se asigna el primer motivo que falle (orden del CASE).
           -------------------------------------------------------------------- */
        IF OBJECT_ID(N'tempdb..#Validado') IS NOT NULL DROP TABLE #Validado;

        SELECT
            l.*,
            f.fecha_registro,
            f.fecha_actualizacion,
            v.CodigoMotivo,
            v.MotivoRechazo
        INTO #Validado
        FROM #Limpio AS l
        CROSS APPLY
        (
            SELECT
                TRY_CONVERT(DATE, l.fecha_registro_txt, 23)      AS fecha_registro,
                TRY_CONVERT(DATE, l.fecha_actualizacion_txt, 23) AS fecha_actualizacion
        ) AS f
        CROSS APPLY
        (
            SELECT
                CASE
                    WHEN l.id_cliente IS NULL THEN 'ID_CLIENTE_VACIO'
                    WHEN l.nombre     IS NULL THEN 'NOMBRE_VACIO'
                    WHEN l.correo IS NULL
                      OR l.correo NOT LIKE N'%_@_%._%'
                      OR LEN(l.correo) - LEN(REPLACE(l.correo, N'@', N'')) <> 1
                      OR CHARINDEX(N'.', l.correo, CHARINDEX(N'@', l.correo)) = 0
                      OR CHARINDEX(N' ', l.correo) > 0
                        THEN 'CORREO_INVALIDO'
                    WHEN l.ciudad IS NULL OR l.segmento IS NULL THEN 'CAMPO_REQUERIDO_VACIO'
                    WHEN f.fecha_registro IS NULL OR f.fecha_actualizacion IS NULL THEN 'FECHA_INVALIDA'
                    WHEN f.fecha_registro > f.fecha_actualizacion THEN 'FECHAS_INCONSISTENTES'
                    WHEN LEN(l.id_cliente) > 20 OR LEN(l.nombre) > 150 OR LEN(l.correo) > 200
                      OR LEN(l.ciudad) > 100 OR LEN(l.segmento) > 50
                        THEN 'LONGITUD_EXCEDIDA'
                    ELSE NULL
                END AS CodigoMotivo
        ) AS c
        CROSS APPLY
        (
            SELECT
                c.CodigoMotivo,
                CASE c.CodigoMotivo
                    WHEN 'ID_CLIENTE_VACIO'      THEN N'El campo id_cliente es obligatorio y viene nulo o vacío.'
                    WHEN 'NOMBRE_VACIO'          THEN CONCAT(N'El campo nombre es obligatorio y viene nulo o vacío (id_cliente = ', l.id_cliente, N').')
                    WHEN 'CORREO_INVALIDO'       THEN CONCAT(N'Correo con formato inválido: "', ISNULL(l.raw_correo, N'<NULL>'), N'". Debe tener un único @, un punto en el dominio y no contener espacios.')
                    WHEN 'CAMPO_REQUERIDO_VACIO' THEN CONCAT(N'Campo obligatorio vacío: ',
                                                             CASE WHEN l.ciudad IS NULL THEN N'ciudad ' ELSE N'' END,
                                                             CASE WHEN l.segmento IS NULL THEN N'segmento' ELSE N'' END, N'.')
                    WHEN 'FECHA_INVALIDA'        THEN CONCAT(N'Fecha no válida (formato esperado yyyy-mm-dd). fecha_registro = "',
                                                             ISNULL(l.raw_fecha_registro, N'<NULL>'), N'", fecha_actualizacion = "',
                                                             ISNULL(l.raw_fecha_actualizacion, N'<NULL>'), N'".')
                    WHEN 'FECHAS_INCONSISTENTES' THEN CONCAT(N'fecha_registro (', l.fecha_registro_txt, N') es posterior a fecha_actualizacion (',
                                                             l.fecha_actualizacion_txt, N').')
                    WHEN 'LONGITUD_EXCEDIDA'     THEN N'Uno o más campos superan la longitud máxima permitida en stage.Cliente.'
                END AS MotivoRechazo
        ) AS v;

        /* --------------------------------------------------------------------
           3. Deduplicación por id_cliente dentro del lote (solo entre filas
              que pasaron las validaciones). Se conserva la primera aparición.
           -------------------------------------------------------------------- */
        ;WITH Duplicados AS
        (
            SELECT
                RawId,
                ROW_NUMBER() OVER (PARTITION BY LoteCargaId, id_cliente ORDER BY RawId ASC) AS rn,
                MIN(RawId)   OVER (PARTITION BY LoteCargaId, id_cliente)                  AS RawIdConservado
            FROM #Validado
            WHERE CodigoMotivo IS NULL
        )
        UPDATE v
        SET
            v.CodigoMotivo  = 'DUPLICADO_EN_LOTE',
            v.MotivoRechazo = CONCAT(N'id_cliente ', v.id_cliente,
                                     N' repetido en el mismo lote. Se conservó la primera aparición (RawId = ',
                                     d.RawIdConservado, N').')
        FROM #Validado AS v
        INNER JOIN Duplicados AS d
            ON d.RawId = v.RawId
        WHERE d.rn > 1;

        BEGIN TRAN;

        /* --------------------------------------------------------------------
           4. Insertar válidos en stage.Cliente (idempotente).
           -------------------------------------------------------------------- */
        INSERT INTO stage.Cliente
        (
            LoteCargaId, RawId, id_cliente, nombre, correo, ciudad, segmento,
            fecha_registro, fecha_actualizacion
        )
        SELECT
            v.LoteCargaId, v.RawId, v.id_cliente, v.nombre, v.correo, v.ciudad, v.segmento,
            v.fecha_registro, v.fecha_actualizacion
        FROM #Validado AS v
        WHERE v.CodigoMotivo IS NULL
          AND NOT EXISTS
          (
              SELECT 1
              FROM stage.Cliente AS s
              WHERE s.LoteCargaId = v.LoteCargaId
                AND s.id_cliente  = v.id_cliente
          );

        /* --------------------------------------------------------------------
           5. Insertar rechazados en stage.ClienteRechazado con valores crudos
              originales, código y motivo (idempotente por LoteCargaId+RawId).
           -------------------------------------------------------------------- */
        INSERT INTO stage.ClienteRechazado
        (
            LoteCargaId, RawId, id_cliente, nombre, correo, ciudad, segmento,
            fecha_registro, fecha_actualizacion, CodigoMotivo, MotivoRechazo
        )
        SELECT
            v.LoteCargaId, v.RawId, v.raw_id_cliente, v.raw_nombre, v.raw_correo, v.raw_ciudad,
            v.raw_segmento, v.raw_fecha_registro, v.raw_fecha_actualizacion,
            v.CodigoMotivo, LEFT(v.MotivoRechazo, 500)
        FROM #Validado AS v
        WHERE v.CodigoMotivo IS NOT NULL
          AND NOT EXISTS
          (
              SELECT 1
              FROM stage.ClienteRechazado AS x
              WHERE x.LoteCargaId = v.LoteCargaId
                AND x.RawId       = v.RawId
          );

        /* --------------------------------------------------------------------
           6. Actualizar control del lote. Los conteos se recalculan desde las
              tablas (no se suman), por lo que un reproceso no los duplica.
           -------------------------------------------------------------------- */
        DECLARE @Bronze     INT = (SELECT COUNT(*) FROM bronze.ClienteRaw       WHERE LoteCargaId = @LoteCargaId);
        DECLARE @Validos    INT = (SELECT COUNT(*) FROM stage.Cliente          WHERE LoteCargaId = @LoteCargaId);
        DECLARE @Rechazados INT = (SELECT COUNT(*) FROM stage.ClienteRechazado WHERE LoteCargaId = @LoteCargaId);
        DECLARE @Detalle    NVARCHAR(400);

        SELECT @Detalle = STRING_AGG(CONCAT(CodigoMotivo, N'=', Cantidad), N', ')
        FROM
        (
            SELECT CodigoMotivo, COUNT(*) AS Cantidad
            FROM stage.ClienteRechazado
            WHERE LoteCargaId = @LoteCargaId
            GROUP BY CodigoMotivo
        ) AS m;

        UPDATE etl.LoteCarga
        SET
            RegistrosStageValidos    = @Validos,
            RegistrosStageRechazados = @Rechazados,
            -- No retroceder el estado si el lote ya avanzó a Gold (reproceso)
            Estado = CASE WHEN Estado = 'BRONZE_CARGADO' THEN 'STAGE_COMPLETADO' ELSE Estado END,
            Observaciones = LEFT(CONCAT(
                N'Silver completado. Bronze=', @Bronze,
                N', Válidos=', @Validos,
                N', Rechazados=', @Rechazados,
                CASE WHEN @Bronze = @Validos + @Rechazados
                     THEN N' (cuadre OK)'
                     ELSE N' (ADVERTENCIA: no cuadra Bronze vs Silver)' END,
                CASE WHEN @Detalle IS NOT NULL THEN CONCAT(N'. Motivos: ', @Detalle) ELSE N'' END,
                N'.'), 1000)
        WHERE LoteCargaId = @LoteCargaId;

        COMMIT TRAN;

        SET @Mensaje = CONCAT(
            N'[SILVER OK] LoteCargaId = ', @LoteCargaId,
            N' | Bronze: ', @Bronze,
            N' | stage.Cliente: ', @Validos,
            N' | stage.ClienteRechazado: ', @Rechazados);
        PRINT @Mensaje;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRAN;

        UPDATE etl.LoteCarga
        SET
            Estado        = 'ERROR',
            FechaFin      = SYSUTCDATETIME(),
            Observaciones = LEFT(CONCAT(N'Error en transformación Silver: ', ERROR_MESSAGE()), 1000)
        WHERE LoteCargaId = @LoteCargaId;

        THROW;
    END CATCH
END
GO

/* ============================================================================
   BLOQUE DE EJECUCIÓN
   ----------------------------------------------------------------------------
   Sin parámetro: procesa todos los lotes en estado BRONZE_CARGADO, en orden.
   Para reprocesar un lote concreto (prueba de idempotencia):
       EXEC etl.usp_TransformarYValidarStage @LoteCargaId = 2;
   ============================================================================ */
EXEC etl.usp_TransformarYValidarStage;
GO

/* ============================================================================
   CONSULTAS RÁPIDAS DE VERIFICACIÓN (Silver)
   Esperado:  Lote INICIAL   -> Bronze 9  = 8 válidos + 1 rechazado
              Lote POSTERIOR -> Bronze 13 = 9 válidos + 4 rechazados
   ============================================================================ */

-- 1. Estado y conteos por lote
SELECT
    LoteCargaId, NombreArchivo, TipoLote, Estado,
    RegistrosBronze, RegistrosStageValidos, RegistrosStageRechazados,
    Observaciones
FROM etl.LoteCarga
ORDER BY LoteCargaId;

-- 2. Cuadre Bronze = Válidos + Rechazados por lote
SELECT
    l.LoteCargaId,
    l.NombreArchivo,
    b.FilasBronze,
    ISNULL(s.FilasValidas, 0)    AS FilasValidas,
    ISNULL(x.FilasRechazadas, 0) AS FilasRechazadas,
    CASE WHEN b.FilasBronze = ISNULL(s.FilasValidas, 0) + ISNULL(x.FilasRechazadas, 0)
         THEN 'OK' ELSE 'NO CUADRA' END AS Cuadre
FROM etl.LoteCarga AS l
CROSS APPLY (SELECT COUNT(*) AS FilasBronze FROM bronze.ClienteRaw AS r WHERE r.LoteCargaId = l.LoteCargaId) AS b
OUTER APPLY (SELECT COUNT(*) AS FilasValidas FROM stage.Cliente AS c WHERE c.LoteCargaId = l.LoteCargaId) AS s
OUTER APPLY (SELECT COUNT(*) AS FilasRechazadas FROM stage.ClienteRechazado AS z WHERE z.LoteCargaId = l.LoteCargaId) AS x
WHERE l.Estado NOT IN ('OMITIDO_DUPLICADO', 'ERROR')
ORDER BY l.LoteCargaId;

-- 3. Registros válidos en Silver
SELECT LoteCargaId, RawId, id_cliente, nombre, correo, ciudad, segmento,
       fecha_registro, fecha_actualizacion
FROM stage.Cliente
ORDER BY LoteCargaId, id_cliente;

-- 4. Registros rechazados con su motivo
SELECT LoteCargaId, RawId, id_cliente, nombre, correo, fecha_registro,
       CodigoMotivo, MotivoRechazo
FROM stage.ClienteRechazado
ORDER BY LoteCargaId, RawId;
GO
