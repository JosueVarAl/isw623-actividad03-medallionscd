/*
===============================================================================
Actividad 03: Carga de datos y dimensiones lentamente cambiantes (Medallion + SCD)
Script:       04_crear_dimensiones_gold.sql
Responsable:  Integrante 3 - Daniela Rojas Chaves (Gold: dimensiones y SCD0/1/2)
Descripción:  Crea las cinco tablas de la capa Gold definidas en el contrato
              compartido (sección 4 de la guía), con sus claves primarias,
              foráneas, restricciones UNIQUE e índices filtrados únicos:
                - gold.DimCliente      : estado actual (SCD0, SCD1, SCD3 y
                                         estado actual de SCD4).
                - gold.AuditoriaSCD0   : intentos de cambio sobre fecha_registro.
                - gold.DimClienteSCD2  : versiones históricas por segmento.
                - gold.HistClienteSCD4 : historial separado de ciudad/segmento.
                - gold.DimClienteSCD6  : dimensión híbrida (SCD1 + SCD2 + SCD3).
Prerrequisito: Haber ejecutado 00 y 01 (existen el esquema gold y etl.LoteCarga).
Idempotente:  Sí. Cada objeto se crea solo si no existe (IF OBJECT_ID ... IS NULL
              / IF NOT EXISTS en sys.indexes). No borra ni altera datos.
Convención de vigencia (SCD2 y SCD6):
              Versión vigente  -> FechaFin = NULL y EsActual = 1.
              Versión cerrada  -> FechaFin = día anterior al inicio de la nueva
                                  versión y EsActual = 0.
===============================================================================
*/

USE Actividad03_MedallionSCD;
GO

-- Requeridos por los índices filtrados únicos de Gold (SSMS los trae en ON;
-- se fijan aquí para que el script funcione igual desde sqlcmd u otro cliente).
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

/* ============================================================================
   1. gold.DimCliente
      Una fila por cliente (clave de negocio id_cliente única).
      - fecha_registro          : SCD0, nunca se modifica después de cargarse.
      - correo                  : SCD1, se sobrescribe sin historial.
      - ciudad_actual/anterior  : SCD3 (lo actualiza el script 06).
      - segmento                : estado actual para SCD4 (lo actualiza el 06).
   ============================================================================ */
IF OBJECT_ID(N'gold.DimCliente', N'U') IS NULL
BEGIN
    CREATE TABLE gold.DimCliente
    (
        ClienteKey              INT            IDENTITY(1,1) NOT NULL,
        id_cliente              VARCHAR(20)    NOT NULL,
        nombre                  NVARCHAR(150)  NOT NULL,
        correo                  NVARCHAR(200)  NOT NULL,
        ciudad_actual           NVARCHAR(100)  NOT NULL,
        ciudad_anterior         NVARCHAR(100)  NULL,
        segmento                NVARCHAR(50)   NOT NULL,
        fecha_registro          DATE           NOT NULL,
        fecha_actualizacion     DATE           NOT NULL,
        LoteCargaIdUltimo       INT            NOT NULL,
        FechaUltimaModificacion DATETIME2(0)   NOT NULL CONSTRAINT DF_gold_DimCliente_FechaUltMod DEFAULT (SYSUTCDATETIME()),
        CONSTRAINT PK_gold_DimCliente PRIMARY KEY CLUSTERED (ClienteKey),
        CONSTRAINT UQ_gold_DimCliente_IdCliente UNIQUE NONCLUSTERED (id_cliente),
        CONSTRAINT FK_gold_DimCliente_LoteCarga
            FOREIGN KEY (LoteCargaIdUltimo) REFERENCES etl.LoteCarga (LoteCargaId)
    );

    PRINT N'Tabla [gold.DimCliente] creada.';
END
ELSE
BEGIN
    PRINT N'Tabla [gold.DimCliente] ya existe.';
END
GO

/* ============================================================================
   2. gold.AuditoriaSCD0
      Evidencia de cada intento de cambio sobre fecha_registro (atributo SCD0).
      UNIQUE (LoteCargaId, id_cliente): reprocesar un lote no duplica alertas.
   ============================================================================ */
IF OBJECT_ID(N'gold.AuditoriaSCD0', N'U') IS NULL
BEGIN
    CREATE TABLE gold.AuditoriaSCD0
    (
        AuditoriaSCD0Id BIGINT         IDENTITY(1,1) NOT NULL,
        LoteCargaId     INT            NOT NULL,
        id_cliente      VARCHAR(20)    NOT NULL,
        ValorOriginal   DATE           NOT NULL,
        ValorRecibido   DATE           NOT NULL,
        FechaDeteccion  DATETIME2(0)   NOT NULL CONSTRAINT DF_gold_AuditoriaSCD0_FechaDet DEFAULT (SYSUTCDATETIME()),
        Observacion     NVARCHAR(500)  NOT NULL,
        CONSTRAINT PK_gold_AuditoriaSCD0 PRIMARY KEY CLUSTERED (AuditoriaSCD0Id),
        CONSTRAINT FK_gold_AuditoriaSCD0_LoteCarga
            FOREIGN KEY (LoteCargaId) REFERENCES etl.LoteCarga (LoteCargaId),
        CONSTRAINT UQ_gold_AuditoriaSCD0_Lote_IdCliente
            UNIQUE NONCLUSTERED (LoteCargaId, id_cliente)
    );

    PRINT N'Tabla [gold.AuditoriaSCD0] creada.';
END
ELSE
BEGIN
    PRINT N'Tabla [gold.AuditoriaSCD0] ya existe.';
END
GO

/* ============================================================================
   3. gold.DimClienteSCD2
      Una fila por versión del cliente. El atributo rastreado es segmento.
      ClienteSCD2Key = clave sustituta; id_cliente = clave de negocio.
   ============================================================================ */
IF OBJECT_ID(N'gold.DimClienteSCD2', N'U') IS NULL
BEGIN
    CREATE TABLE gold.DimClienteSCD2
    (
        ClienteSCD2Key INT            IDENTITY(1,1) NOT NULL,
        id_cliente     VARCHAR(20)    NOT NULL,
        nombre         NVARCHAR(150)  NOT NULL,
        correo         NVARCHAR(200)  NOT NULL,
        ciudad         NVARCHAR(100)  NOT NULL,
        segmento       NVARCHAR(50)   NOT NULL,
        fecha_registro DATE           NOT NULL,
        FechaInicio    DATE           NOT NULL,
        FechaFin       DATE           NULL,
        EsActual       BIT            NOT NULL,
        LoteCargaId    INT            NOT NULL,
        CONSTRAINT PK_gold_DimClienteSCD2 PRIMARY KEY CLUSTERED (ClienteSCD2Key),
        CONSTRAINT FK_gold_DimClienteSCD2_LoteCarga
            FOREIGN KEY (LoteCargaId) REFERENCES etl.LoteCarga (LoteCargaId),
        CONSTRAINT CK_gold_DimClienteSCD2_Vigencia
            CHECK ((EsActual = 1 AND FechaFin IS NULL) OR (EsActual = 0 AND FechaFin IS NOT NULL))
    );

    PRINT N'Tabla [gold.DimClienteSCD2] creada.';
END
ELSE
BEGIN
    PRINT N'Tabla [gold.DimClienteSCD2] ya existe.';
END
GO

-- Garantiza una sola versión vigente por cliente
IF NOT EXISTS (SELECT 1 FROM sys.indexes
               WHERE name = N'UX_DimClienteSCD2_Actual'
                 AND object_id = OBJECT_ID(N'gold.DimClienteSCD2'))
BEGIN
    CREATE UNIQUE NONCLUSTERED INDEX UX_DimClienteSCD2_Actual
        ON gold.DimClienteSCD2 (id_cliente)
        WHERE EsActual = 1;

    PRINT N'Índice [UX_DimClienteSCD2_Actual] creado.';
END
GO

-- Apoya la consulta histórica por fecha (FechaInicio <= @Fecha AND FechaFin ...)
IF NOT EXISTS (SELECT 1 FROM sys.indexes
               WHERE name = N'IX_DimClienteSCD2_IdCliente_Vigencia'
                 AND object_id = OBJECT_ID(N'gold.DimClienteSCD2'))
BEGIN
    CREATE NONCLUSTERED INDEX IX_DimClienteSCD2_IdCliente_Vigencia
        ON gold.DimClienteSCD2 (id_cliente, FechaInicio)
        INCLUDE (FechaFin, segmento, EsActual);

    PRINT N'Índice [IX_DimClienteSCD2_IdCliente_Vigencia] creado.';
END
GO

/* ============================================================================
   4. gold.HistClienteSCD4
      Historial separado de cambios de ciudad/segmento (lo llena el script 06).
      UNIQUE (LoteCargaId, id_cliente): reprocesar un lote no duplica historial.
   ============================================================================ */
IF OBJECT_ID(N'gold.HistClienteSCD4', N'U') IS NULL
BEGIN
    CREATE TABLE gold.HistClienteSCD4
    (
        HistClienteSCD4Id      BIGINT         IDENTITY(1,1) NOT NULL,
        ClienteKey             INT            NOT NULL,
        id_cliente             VARCHAR(20)    NOT NULL,
        ciudad_anterior        NVARCHAR(100)  NOT NULL,
        ciudad_nueva           NVARCHAR(100)  NOT NULL,
        segmento_anterior      NVARCHAR(50)   NOT NULL,
        segmento_nuevo         NVARCHAR(50)   NOT NULL,
        FechaCambio            DATE           NOT NULL,
        LoteCargaId            INT            NOT NULL,
        FechaRegistroHistorial DATETIME2(0)   NOT NULL CONSTRAINT DF_gold_HistClienteSCD4_FechaReg DEFAULT (SYSUTCDATETIME()),
        CONSTRAINT PK_gold_HistClienteSCD4 PRIMARY KEY CLUSTERED (HistClienteSCD4Id),
        CONSTRAINT FK_gold_HistClienteSCD4_DimCliente
            FOREIGN KEY (ClienteKey) REFERENCES gold.DimCliente (ClienteKey),
        CONSTRAINT FK_gold_HistClienteSCD4_LoteCarga
            FOREIGN KEY (LoteCargaId) REFERENCES etl.LoteCarga (LoteCargaId),
        CONSTRAINT UQ_gold_HistClienteSCD4_Lote_IdCliente
            UNIQUE NONCLUSTERED (LoteCargaId, id_cliente)
    );

    PRINT N'Tabla [gold.HistClienteSCD4] creada.';
END
ELSE
BEGIN
    PRINT N'Tabla [gold.HistClienteSCD4] ya existe.';
END
GO

/* ============================================================================
   5. gold.DimClienteSCD6
      Dimensión híbrida (la llena el script 06):
        - segmento_historico : SCD2, valor vigente en esa versión.
        - segmento_actual    : SCD1, valor actual repetido en todas las versiones.
        - correo_actual      : SCD1.
        - ciudad_actual/anterior : SCD1 / SCD3.
   ============================================================================ */
IF OBJECT_ID(N'gold.DimClienteSCD6', N'U') IS NULL
BEGIN
    CREATE TABLE gold.DimClienteSCD6
    (
        ClienteSCD6Key     INT            IDENTITY(1,1) NOT NULL,
        id_cliente         VARCHAR(20)    NOT NULL,
        nombre             NVARCHAR(150)  NOT NULL,
        correo_actual      NVARCHAR(200)  NOT NULL,
        ciudad_actual      NVARCHAR(100)  NOT NULL,
        ciudad_anterior    NVARCHAR(100)  NULL,
        segmento_historico NVARCHAR(50)   NOT NULL,
        segmento_actual    NVARCHAR(50)   NOT NULL,
        fecha_registro     DATE           NOT NULL,
        FechaInicio        DATE           NOT NULL,
        FechaFin           DATE           NULL,
        EsActual           BIT            NOT NULL,
        LoteCargaId        INT            NOT NULL,
        CONSTRAINT PK_gold_DimClienteSCD6 PRIMARY KEY CLUSTERED (ClienteSCD6Key),
        CONSTRAINT FK_gold_DimClienteSCD6_LoteCarga
            FOREIGN KEY (LoteCargaId) REFERENCES etl.LoteCarga (LoteCargaId)
    );

    PRINT N'Tabla [gold.DimClienteSCD6] creada.';
END
ELSE
BEGIN
    PRINT N'Tabla [gold.DimClienteSCD6] ya existe.';
END
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes
               WHERE name = N'UX_DimClienteSCD6_Actual'
                 AND object_id = OBJECT_ID(N'gold.DimClienteSCD6'))
BEGIN
    CREATE UNIQUE NONCLUSTERED INDEX UX_DimClienteSCD6_Actual
        ON gold.DimClienteSCD6 (id_cliente)
        WHERE EsActual = 1;

    PRINT N'Índice [UX_DimClienteSCD6_Actual] creado.';
END
GO

-- Verificación: tablas e índices de la capa Gold
SELECT
    SCHEMA_NAME(t.schema_id) AS Esquema,
    t.name                   AS Tabla,
    t.create_date            AS FechaCreacion
FROM sys.tables AS t
WHERE SCHEMA_NAME(t.schema_id) = N'gold'
ORDER BY t.name;

SELECT
    OBJECT_SCHEMA_NAME(i.object_id) + N'.' + OBJECT_NAME(i.object_id) AS Tabla,
    i.name              AS Indice,
    i.is_unique         AS EsUnico,
    i.filter_definition AS Filtro
FROM sys.indexes AS i
WHERE OBJECT_SCHEMA_NAME(i.object_id) = N'gold'
  AND i.name IS NOT NULL
ORDER BY Tabla, Indice;
GO
