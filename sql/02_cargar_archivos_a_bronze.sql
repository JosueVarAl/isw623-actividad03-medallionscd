/*
===============================================================================
Actividad 03: Carga de datos y dimensiones lentamente cambiantes (Medallion + SCD)
Script:       02_cargar_archivos_a_bronze.sql
Responsable:  Integrante 1 (Base de datos, Bronze y datos CSV)
Descripción:  Define el procedimiento almacenado etl.usp_CargarArchivoABronze
              para ingerir archivos CSV en bronze.ClienteRaw usando BULK INSERT,
              registrando metadatos en etl.LoteCarga y evitando recargas
              duplicadas del mismo archivo (control de idempotencia).
              Al final incluye el bloque de ejecución configurable por lote.
Prerrequisito:
  - Haber ejecutado 00_crear_base_datos_y_esquemas.sql y 01_crear_tablas_bronze_stage.sql.
  - Que la ruta del archivo CSV sea accesible para el servicio de SQL Server
    (p. ej. C:\actividad-03-medallion-scd\data\source en Windows o
     /var/opt/mssql/data/source en SQL Server sobre Linux/Docker).
===============================================================================
*/

USE Actividad03_MedallionSCD;
GO

CREATE OR ALTER PROCEDURE etl.usp_CargarArchivoABronze
    @RutaDirectorio NVARCHAR(400),
    @NombreArchivo  NVARCHAR(255),
    @TipoLote       VARCHAR(30),
    @LoteCargaId    INT = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Separador       NCHAR(1);
    DECLARE @RutaCompleta    NVARCHAR(500);
    DECLARE @LoteExistenteId INT;
    DECLARE @SqlBulk         NVARCHAR(MAX);
    DECLARE @FilasCargadas   INT = 0;
    DECLARE @MensajePrint    NVARCHAR(1000);
    DECLARE @MensajeError    NVARCHAR(1000);

    -- Validar TipoLote
    IF @TipoLote NOT IN ('INICIAL', 'POSTERIOR')
    BEGIN
        RAISERROR(N'TipoLote inválido (%s). Valores permitidos: INICIAL o POSTERIOR.', 16, 1, @TipoLote);
        RETURN;
    END

    -- Construir ruta completa respetando separador Windows (\) o Linux (/)
    SET @RutaDirectorio = LTRIM(RTRIM(@RutaDirectorio));
    SET @Separador = CASE WHEN CHARINDEX(N'/', @RutaDirectorio) > 0 THEN N'/' ELSE N'\' END;

    IF RIGHT(@RutaDirectorio, 1) IN (N'/', N'\')
        SET @RutaCompleta = @RutaDirectorio + @NombreArchivo;
    ELSE
        SET @RutaCompleta = @RutaDirectorio + @Separador + @NombreArchivo;

    /* ------------------------------------------------------------------------
       Control de idempotencia:
       Si el mismo archivo ya fue ingerido exitosamente en un lote previo,
       se omite la carga en bronze.ClienteRaw y se deja rastro de auditoría
       con Estado = 'OMITIDO_DUPLICADO'.
       ------------------------------------------------------------------------ */
    SELECT TOP (1)
        @LoteExistenteId = LoteCargaId
    FROM etl.LoteCarga
    WHERE NombreArchivo = @NombreArchivo
      AND Estado IN ('BRONZE_CARGADO', 'STAGE_COMPLETADO', 'GOLD_COMPLETADO', 'COMPLETADO')
    ORDER BY LoteCargaId DESC;

    IF @LoteExistenteId IS NOT NULL
    BEGIN
        INSERT INTO etl.LoteCarga
        (
            NombreArchivo,
            RutaArchivo,
            TipoLote,
            FechaInicio,
            FechaFin,
            Estado,
            RegistrosBronze,
            Observaciones
        )
        VALUES
        (
            @NombreArchivo,
            @RutaCompleta,
            @TipoLote,
            SYSUTCDATETIME(),
            SYSUTCDATETIME(),
            'OMITIDO_DUPLICADO',
            0,
            CONCAT(
                N'Carga omitida por control de idempotencia: el archivo ya fue cargado en LoteCargaId = ',
                @LoteExistenteId,
                N'.'
            )
        );

        SET @LoteCargaId = @LoteExistenteId;
        SET @MensajePrint = CONCAT(
            N'[IDEMPOTENCIA] El archivo "', @NombreArchivo,
            N'" ya existe en Bronze (LoteCargaId = ', @LoteExistenteId,
            N'). No se duplicaron registros.'
        );
        PRINT @MensajePrint;
        RETURN;
    END

    -- Registrar nuevo lote en estado EN_PROCESO
    INSERT INTO etl.LoteCarga
    (
        NombreArchivo,
        RutaArchivo,
        TipoLote,
        FechaInicio,
        Estado,
        Observaciones
    )
    VALUES
    (
        @NombreArchivo,
        @RutaCompleta,
        @TipoLote,
        SYSUTCDATETIME(),
        'EN_PROCESO',
        N'Iniciando ingesta cruda hacia bronze.ClienteRaw.'
    );

    SET @LoteCargaId = CAST(SCOPE_IDENTITY() AS INT);

    -- Tabla temporal espejo del CSV (7 columnas crudas como texto)
    CREATE TABLE #ClienteCsvLanding
    (
        id_cliente          NVARCHAR(100) NULL,
        nombre              NVARCHAR(255) NULL,
        correo              NVARCHAR(255) NULL,
        ciudad              NVARCHAR(150) NULL,
        segmento            NVARCHAR(100) NULL,
        fecha_registro      NVARCHAR(100) NULL,
        fecha_actualizacion NVARCHAR(100) NULL
    );

    BEGIN TRY
        -- Cargar CSV al área temporal con soporte UTF-8 (CODEPAGE 65001) y KEEPNULLS
        SET @SqlBulk = N'
            BULK INSERT #ClienteCsvLanding
            FROM ''' + REPLACE(@RutaCompleta, N'''', N'''''') + N'''
            WITH
            (
                FORMAT          = ''CSV'',
                FIRSTROW        = 2,
                FIELDTERMINATOR = '','',
                ROWTERMINATOR   = ''0x0a'',
                CODEPAGE        = ''65001'',
                KEEPNULLS,
                TABLOCK
            );';

        EXEC sp_executesql @SqlBulk;

        BEGIN TRAN;

        -- Insertar en Bronze sin alterar los datos originales y sin modificar lotes previos
        INSERT INTO bronze.ClienteRaw
        (
            LoteCargaId,
            ArchivoOrigen,
            FechaIngesta,
            id_cliente,
            nombre,
            correo,
            ciudad,
            segmento,
            fecha_registro,
            fecha_actualizacion
        )
        SELECT
            @LoteCargaId,
            @NombreArchivo,
            SYSUTCDATETIME(),
            id_cliente,
            nombre,
            correo,
            ciudad,
            segmento,
            fecha_registro,
            fecha_actualizacion
        FROM #ClienteCsvLanding;

        SET @FilasCargadas = @@ROWCOUNT;

        UPDATE etl.LoteCarga
        SET
            Estado          = 'BRONZE_CARGADO',
            RegistrosBronze = @FilasCargadas,
            Observaciones   = CONCAT(N'Ingesta Bronze completada. Filas insertadas: ', @FilasCargadas, N'.')
        WHERE LoteCargaId = @LoteCargaId;

        COMMIT TRAN;

        SET @MensajePrint = CONCAT(
            N'[OK] LoteCargaId = ', @LoteCargaId,
            N' | Archivo: ', @NombreArchivo,
            N' | Filas cargadas en bronze.ClienteRaw: ', @FilasCargadas
        );
        PRINT @MensajePrint;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRAN;

        SET @MensajeError = LEFT(ERROR_MESSAGE(), 1000);

        UPDATE etl.LoteCarga
        SET
            Estado        = 'ERROR',
            FechaFin      = SYSUTCDATETIME(),
            Observaciones = CONCAT(N'Error en carga Bronze: ', @MensajeError)
        WHERE LoteCargaId = @LoteCargaId;

        THROW;
    END CATCH
END
GO

/* ============================================================================
   BLOQUE DE EJECUCIÓN
   ----------------------------------------------------------------------------
   1. Ajuste @RutaDirectorio a la ruta accesible por su servicio SQL Server.
      - Windows (ejemplo): N'C:\actividad-03-medallion-scd\data\source'
      - Linux/Docker:      N'/var/opt/mssql/data/source'
   2. Seleccione @LoteAEjecutar:
      - 'INICIAL'   : Carga clientes_lote_inicial.csv (ejecutar primero).
      - 'POSTERIOR' : Carga clientes_lote_posterior.csv (ejecutar tras validar Lote 1 en Gold).
      - 'AMBOS'     : Carga ambos archivos secuencialmente.
   3. Para probar idempotencia, vuelva a ejecutar con 'POSTERIOR': el control
      deberá registrar OMITIDO_DUPLICADO sin duplicar filas en bronze.ClienteRaw.
   ============================================================================ */

DECLARE @RutaDirectorio NVARCHAR(400) = N'C:\actividad-03-medallion-scd\data\source';
DECLARE @LoteAEjecutar  VARCHAR(20)   = 'INICIAL'; -- Cambiar a 'POSTERIOR' para la segunda carga
DECLARE @LoteId         INT;

IF @LoteAEjecutar IN ('INICIAL', 'AMBOS')
BEGIN
    EXEC etl.usp_CargarArchivoABronze
        @RutaDirectorio = @RutaDirectorio,
        @NombreArchivo  = N'clientes_lote_inicial.csv',
        @TipoLote       = 'INICIAL',
        @LoteCargaId    = @LoteId OUTPUT;
END

IF @LoteAEjecutar IN ('POSTERIOR', 'AMBOS')
BEGIN
    EXEC etl.usp_CargarArchivoABronze
        @RutaDirectorio = @RutaDirectorio,
        @NombreArchivo  = N'clientes_lote_posterior.csv',
        @TipoLote       = 'POSTERIOR',
        @LoteCargaId    = @LoteId OUTPUT;
END
GO

-- Consultas rápidas de verificación de la ingesta Bronze
SELECT
    LoteCargaId,
    NombreArchivo,
    TipoLote,
    Estado,
    RegistrosBronze,
    FechaInicio,
    FechaFin,
    Observaciones
FROM etl.LoteCarga
ORDER BY LoteCargaId;

SELECT
    LoteCargaId,
    ArchivoOrigen,
    COUNT(*) AS FilasEnBronze,
    MIN(FechaIngesta) AS PrimeraIngesta
FROM bronze.ClienteRaw
GROUP BY LoteCargaId, ArchivoOrigen
ORDER BY LoteCargaId;
GO
