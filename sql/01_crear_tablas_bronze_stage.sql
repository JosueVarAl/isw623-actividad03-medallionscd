/*
===============================================================================
Actividad 03: Carga de datos y dimensiones lentamente cambiantes (Medallion + SCD)
Script:       01_crear_tablas_bronze_stage.sql
Responsable:  Integrante 1 (Base de datos, Bronze y datos CSV)
Descripción:  Crea las tablas de control (etl), ingesta cruda (bronze) y
              capa Silver (stage):
                - etl.LoteCarga
                - bronze.ClienteRaw
                - stage.Cliente
                - stage.ClienteRechazado
Prerrequisito: Ejecutar 00_crear_base_datos_y_esquemas.sql.
Idempotente:  Sí.
===============================================================================
*/

USE Actividad03_MedallionSCD;
GO

/* ============================================================================
   1. Control de lotes: etl.LoteCarga
   ============================================================================ */
IF OBJECT_ID(N'etl.LoteCarga', N'U') IS NULL
BEGIN
    CREATE TABLE etl.LoteCarga
    (
        LoteCargaId              INT            IDENTITY(1,1) NOT NULL,
        NombreArchivo            NVARCHAR(255)  NOT NULL,
        RutaArchivo              NVARCHAR(500)  NULL,
        TipoLote                 VARCHAR(30)    NOT NULL,
        FechaInicio              DATETIME2(0)   NOT NULL CONSTRAINT DF_LoteCarga_FechaInicio DEFAULT (SYSUTCDATETIME()),
        FechaFin                 DATETIME2(0)   NULL,
        Estado                   VARCHAR(30)    NOT NULL CONSTRAINT DF_LoteCarga_Estado DEFAULT ('EN_PROCESO'),
        RegistrosBronze          INT            NOT NULL CONSTRAINT DF_LoteCarga_RegBronze DEFAULT (0),
        RegistrosStageValidos    INT            NOT NULL CONSTRAINT DF_LoteCarga_RegStageValidos DEFAULT (0),
        RegistrosStageRechazados INT            NOT NULL CONSTRAINT DF_LoteCarga_RegStageRechazados DEFAULT (0),
        RegistrosGoldInsertados  INT            NOT NULL CONSTRAINT DF_LoteCarga_RegGoldInsertados DEFAULT (0),
        RegistrosGoldActualizados INT           NOT NULL CONSTRAINT DF_LoteCarga_RegGoldActualizados DEFAULT (0),
        Observaciones            NVARCHAR(1000) NULL,
        CONSTRAINT PK_etl_LoteCarga PRIMARY KEY CLUSTERED (LoteCargaId),
        CONSTRAINT CK_etl_LoteCarga_TipoLote CHECK (TipoLote IN ('INICIAL', 'POSTERIOR')),
        CONSTRAINT CK_etl_LoteCarga_Estado CHECK (
            Estado IN (
                'EN_PROCESO',
                'BRONZE_CARGADO',
                'STAGE_COMPLETADO',
                'GOLD_COMPLETADO',
                'COMPLETADO',
                'ERROR',
                'OMITIDO_DUPLICADO'
            )
        )
    );

    CREATE NONCLUSTERED INDEX IX_etl_LoteCarga_Archivo_Estado
        ON etl.LoteCarga (NombreArchivo, Estado);

    PRINT N'Tabla [etl.LoteCarga] creada.';
END
ELSE
BEGIN
    PRINT N'Tabla [etl.LoteCarga] ya existe.';
END
GO

/* ============================================================================
   2. Capa Bronze: bronze.ClienteRaw
      Almacena los datos exactamente como vienen en el CSV (todos como texto),
      junto con metadatos de ingesta. Es de solo inserción (append-only):
      nunca actualiza ni borra lotes anteriores.
   ============================================================================ */
IF OBJECT_ID(N'bronze.ClienteRaw', N'U') IS NULL
BEGIN
    CREATE TABLE bronze.ClienteRaw
    (
        RawId               BIGINT        IDENTITY(1,1) NOT NULL,
        LoteCargaId         INT           NOT NULL,
        ArchivoOrigen       NVARCHAR(255) NOT NULL,
        FechaIngesta        DATETIME2(0)  NOT NULL CONSTRAINT DF_ClienteRaw_FechaIngesta DEFAULT (SYSUTCDATETIME()),
        id_cliente          NVARCHAR(100) NULL,
        nombre              NVARCHAR(255) NULL,
        correo              NVARCHAR(255) NULL,
        ciudad              NVARCHAR(150) NULL,
        segmento            NVARCHAR(100) NULL,
        fecha_registro      NVARCHAR(100) NULL,
        fecha_actualizacion NVARCHAR(100) NULL,
        CONSTRAINT PK_bronze_ClienteRaw PRIMARY KEY CLUSTERED (RawId),
        CONSTRAINT FK_bronze_ClienteRaw_LoteCarga
            FOREIGN KEY (LoteCargaId) REFERENCES etl.LoteCarga (LoteCargaId)
    );

    CREATE NONCLUSTERED INDEX IX_bronze_ClienteRaw_LoteCargaId
        ON bronze.ClienteRaw (LoteCargaId)
        INCLUDE (id_cliente, ArchivoOrigen, FechaIngesta);

    PRINT N'Tabla [bronze.ClienteRaw] creada.';
END
ELSE
BEGIN
    PRINT N'Tabla [bronze.ClienteRaw] ya existe.';
END
GO

/* ============================================================================
   3. Capa Silver (datos válidos): stage.Cliente
      Almacena registros depurados, tipados y validados.
      Garantiza exactamente una fila válida por (LoteCargaId, id_cliente).
   ============================================================================ */
IF OBJECT_ID(N'stage.Cliente', N'U') IS NULL
BEGIN
    CREATE TABLE stage.Cliente
    (
        StageClienteId      BIGINT        IDENTITY(1,1) NOT NULL,
        LoteCargaId         INT           NOT NULL,
        RawId               BIGINT        NOT NULL,
        id_cliente          VARCHAR(20)   NOT NULL,
        nombre              NVARCHAR(150) NOT NULL,
        correo              NVARCHAR(200) NOT NULL,
        ciudad              NVARCHAR(100) NOT NULL,
        segmento            NVARCHAR(50)  NOT NULL,
        fecha_registro      DATE          NOT NULL,
        fecha_actualizacion DATE          NOT NULL,
        FechaProcesamiento  DATETIME2(0)  NOT NULL CONSTRAINT DF_stage_Cliente_FechaProc DEFAULT (SYSUTCDATETIME()),
        CONSTRAINT PK_stage_Cliente PRIMARY KEY CLUSTERED (StageClienteId),
        CONSTRAINT FK_stage_Cliente_LoteCarga
            FOREIGN KEY (LoteCargaId) REFERENCES etl.LoteCarga (LoteCargaId),
        CONSTRAINT FK_stage_Cliente_Raw
            FOREIGN KEY (RawId) REFERENCES bronze.ClienteRaw (RawId),
        CONSTRAINT UQ_stage_Cliente_Lote_IdCliente
            UNIQUE NONCLUSTERED (LoteCargaId, id_cliente)
    );

    PRINT N'Tabla [stage.Cliente] creada.';
END
ELSE
BEGIN
    PRINT N'Tabla [stage.Cliente] ya existe.';
END
GO

/* ============================================================================
   4. Capa Silver (datos rechazados): stage.ClienteRechazado
      Registra toda fila que no supere las validaciones de calidad o que sea
      duplicada dentro del mismo lote, junto con el código y detalle del motivo.
   ============================================================================ */
IF OBJECT_ID(N'stage.ClienteRechazado', N'U') IS NULL
BEGIN
    CREATE TABLE stage.ClienteRechazado
    (
        RechazoId           BIGINT         IDENTITY(1,1) NOT NULL,
        LoteCargaId         INT            NOT NULL,
        RawId               BIGINT         NOT NULL,
        id_cliente          NVARCHAR(100)  NULL,
        nombre              NVARCHAR(255)  NULL,
        correo              NVARCHAR(255)  NULL,
        ciudad              NVARCHAR(150)  NULL,
        segmento            NVARCHAR(100)  NULL,
        fecha_registro      NVARCHAR(100)  NULL,
        fecha_actualizacion NVARCHAR(100)  NULL,
        CodigoMotivo        VARCHAR(50)    NOT NULL,
        MotivoRechazo       NVARCHAR(500)  NOT NULL,
        FechaRechazo        DATETIME2(0)   NOT NULL CONSTRAINT DF_stage_ClienteRechazado_Fecha DEFAULT (SYSUTCDATETIME()),
        CONSTRAINT PK_stage_ClienteRechazado PRIMARY KEY CLUSTERED (RechazoId),
        CONSTRAINT FK_stage_ClienteRechazado_LoteCarga
            FOREIGN KEY (LoteCargaId) REFERENCES etl.LoteCarga (LoteCargaId),
        CONSTRAINT FK_stage_ClienteRechazado_Raw
            FOREIGN KEY (RawId) REFERENCES bronze.ClienteRaw (RawId),
        CONSTRAINT UQ_stage_ClienteRechazado_Lote_Raw
            UNIQUE NONCLUSTERED (LoteCargaId, RawId)
    );

    CREATE NONCLUSTERED INDEX IX_stage_ClienteRechazado_LoteCargaId
        ON stage.ClienteRechazado (LoteCargaId)
        INCLUDE (CodigoMotivo, id_cliente);

    PRINT N'Tabla [stage.ClienteRechazado] creada.';
END
ELSE
BEGIN
    PRINT N'Tabla [stage.ClienteRechazado] ya existe.';
END
GO

-- Verificación de tablas creadas en etl, bronze y stage
SELECT
    SCHEMA_NAME(t.schema_id) AS Esquema,
    t.name AS Tabla,
    t.create_date AS FechaCreacion
FROM sys.tables AS t
WHERE SCHEMA_NAME(t.schema_id) IN (N'etl', N'bronze', N'stage')
ORDER BY Esquema, Tabla;
GO
