/*
===============================================================================
Actividad 03: Carga de datos y dimensiones lentamente cambiantes (Medallion + SCD)
Script:       00_crear_base_datos_y_esquemas.sql
Responsable:  Integrante 1 (Base de datos, Bronze y datos CSV)
Descripción:  Crea la base de datos Actividad03_MedallionSCD y los cuatro
              esquemas de la arquitectura Medallion en SQL Server:
                - etl    : Control de lotes, auditoría y conteos por capa.
                - bronze : Ingesta cruda sin modificar desde archivos CSV.
                - stage  : Capa Silver (limpieza, tipado, validación y rechazos).
                - gold   : Modelo analítico y dimensiones SCD (0, 1, 2, 3, 4 y 6).
Idempotente:  Sí. Puede ejecutarse múltiples veces sin sobrescribir objetos.
===============================================================================
*/

USE master;
GO

IF DB_ID(N'Actividad03_MedallionSCD') IS NULL
BEGIN
    CREATE DATABASE Actividad03_MedallionSCD;
    PRINT N'Base de datos [Actividad03_MedallionSCD] creada correctamente.';
END
ELSE
BEGIN
    PRINT N'Base de datos [Actividad03_MedallionSCD] ya existe. No se modificó.';
END
GO

USE Actividad03_MedallionSCD;
GO

IF SCHEMA_ID(N'etl') IS NULL
BEGIN
    EXEC (N'CREATE SCHEMA etl AUTHORIZATION dbo;');
    PRINT N'Esquema [etl] creado.';
END
GO

IF SCHEMA_ID(N'bronze') IS NULL
BEGIN
    EXEC (N'CREATE SCHEMA bronze AUTHORIZATION dbo;');
    PRINT N'Esquema [bronze] creado.';
END
GO

IF SCHEMA_ID(N'stage') IS NULL
BEGIN
    EXEC (N'CREATE SCHEMA stage AUTHORIZATION dbo;');
    PRINT N'Esquema [stage] creado.';
END
GO

IF SCHEMA_ID(N'gold') IS NULL
BEGIN
    EXEC (N'CREATE SCHEMA gold AUTHORIZATION dbo;');
    PRINT N'Esquema [gold] creado.';
END
GO

-- Verificación rápida de esquemas creados
SELECT
    s.schema_id,
    s.name AS NombreEsquema,
    USER_NAME(s.principal_id) AS Propietario
FROM sys.schemas AS s
WHERE s.name IN (N'etl', N'bronze', N'stage', N'gold')
ORDER BY s.name;
GO
