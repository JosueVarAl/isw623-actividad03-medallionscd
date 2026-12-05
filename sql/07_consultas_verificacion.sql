/*
===============================================================================
Actividad 03: Carga de datos y dimensiones lentamente cambiantes (Medallion + SCD)
Script:       07_consultas_verificacion.sql
Responsable:  Integrante 5 - Brandon Prado Mora (Verificación, evidencias y defensa)
Descripción:  Consultas de verificación del flujo completo
              CSV -> bronze -> stage -> gold, organizadas en 7 secciones:
                1. Control de lotes e idempotencia (etl.LoteCarga).
                2. Cuadre de conteos entre capas (Bronze = Válidos + Rechazados).
                3. Registros rechazados en Silver con su motivo.
                4. Demostración individual de SCD0, SCD1, SCD2, SCD3, SCD4 y SCD6
                   (casos C001 a C006) + consulta histórica por fecha (C003).
                5. Clientes nuevos y sin cambios (C007, C008, C010, C011).
                6. Integridad: una sola versión vigente (EsActual = 1) por cliente.
                7. Resumen automático PASA / FALLA de todas las pruebas.
Uso:          Ejecutar completo (F5) después de cada fase:
                - Tras el Lote 1  -> evidencias de la carga inicial.
                - Tras el Lote 2  -> evidencias de la carga posterior.
                - Tras el reproceso del Lote 2 -> prueba de idempotencia.
              La sección 7 ajusta los valores esperados según la fase en la
              que se encuentre la base (antes o después del Lote 2).
Solo lectura: Sí. El script únicamente ejecuta SELECT; no modifica datos,
              por lo que puede ejecutarse cuantas veces se quiera.
===============================================================================
*/

USE Actividad03_MedallionSCD;
GO

SET NOCOUNT ON;
GO

/* ============================================================================
   SECCIÓN 1. CONTROL DE LOTES E IDEMPOTENCIA
   ----------------------------------------------------------------------------
   Muestra cada intento de carga registrado en etl.LoteCarga: el lote INICIAL,
   el lote POSTERIOR y, tras el reproceso, el intento OMITIDO_DUPLICADO (que
   no agrega filas en Bronze porque el archivo ya había sido cargado).
   ============================================================================ */

-- 1.1 Bitácora completa de lotes
SELECT
    LoteCargaId,
    NombreArchivo,
    TipoLote,
    Estado,
    RegistrosBronze,
    RegistrosStageValidos,
    RegistrosStageRechazados,
    RegistrosGoldInsertados,
    RegistrosGoldActualizados,
    FechaInicio,
    FechaFin,
    Observaciones
FROM etl.LoteCarga
ORDER BY LoteCargaId;

-- 1.2 Intentos por archivo: cuántas veces se intentó cargar cada CSV y
--     cuántas veces se cargó de verdad (debe ser 1 por archivo).
SELECT
    NombreArchivo,
    COUNT(*)                                                       AS IntentosRegistrados,
    SUM(CASE WHEN Estado NOT IN ('OMITIDO_DUPLICADO', 'ERROR') THEN 1 ELSE 0 END) AS CargasEfectivas,
    SUM(CASE WHEN Estado = 'OMITIDO_DUPLICADO' THEN 1 ELSE 0 END)  AS IntentosOmitidos,
    (SELECT COUNT(*) FROM bronze.ClienteRaw AS b
      WHERE b.ArchivoOrigen = l.NombreArchivo)                     AS FilasEnBronze
FROM etl.LoteCarga AS l
GROUP BY NombreArchivo
ORDER BY MIN(LoteCargaId);

-- 1.3 Total acumulado en Bronze (esperado: 9 tras Lote 1; 22 tras Lote 2 y
--     sigue en 22 después del reproceso).
SELECT COUNT(*) AS TotalFilasBronze
FROM bronze.ClienteRaw;
GO

/* ============================================================================
   SECCIÓN 2. CUADRE DE CONTEOS ENTRE CAPAS
   ----------------------------------------------------------------------------
   Para cada lote cargado: filas en Bronze vs. filas válidas + rechazadas en
   Silver. También compara contra los conteos guardados en etl.LoteCarga.
   Esperado: Lote 1 -> 9 = 8 + 1   |   Lote 2 -> 13 = 9 + 4.
   ============================================================================ */
SELECT
    l.LoteCargaId,
    l.NombreArchivo,
    l.TipoLote,
    ISNULL(b.FilasBronze, 0)     AS FilasBronze,
    ISNULL(s.FilasValidas, 0)    AS FilasStageValidas,
    ISNULL(r.FilasRechazadas, 0) AS FilasStageRechazadas,
    ISNULL(s.FilasValidas, 0) + ISNULL(r.FilasRechazadas, 0) AS TotalSilver,
    CASE
        WHEN ISNULL(b.FilasBronze, 0) = ISNULL(s.FilasValidas, 0) + ISNULL(r.FilasRechazadas, 0)
        THEN 'OK' ELSE 'DESCUADRE'
    END AS CuadreCapas,
    CASE
        WHEN l.RegistrosBronze          = ISNULL(b.FilasBronze, 0)
         AND l.RegistrosStageValidos    = ISNULL(s.FilasValidas, 0)
         AND l.RegistrosStageRechazados = ISNULL(r.FilasRechazadas, 0)
        THEN 'OK' ELSE 'DIFERENTE'
    END AS CuadreContraLoteCarga
FROM etl.LoteCarga AS l
LEFT JOIN (SELECT LoteCargaId, COUNT(*) AS FilasBronze
           FROM bronze.ClienteRaw GROUP BY LoteCargaId) AS b
    ON b.LoteCargaId = l.LoteCargaId
LEFT JOIN (SELECT LoteCargaId, COUNT(*) AS FilasValidas
           FROM stage.Cliente GROUP BY LoteCargaId) AS s
    ON s.LoteCargaId = l.LoteCargaId
LEFT JOIN (SELECT LoteCargaId, COUNT(*) AS FilasRechazadas
           FROM stage.ClienteRechazado GROUP BY LoteCargaId) AS r
    ON r.LoteCargaId = l.LoteCargaId
WHERE l.Estado NOT IN ('OMITIDO_DUPLICADO', 'ERROR')
ORDER BY l.LoteCargaId;
GO

/* ============================================================================
   SECCIÓN 3. REGISTROS RECHAZADOS EN SILVER
   ----------------------------------------------------------------------------
   Esperado Lote 1: C009 (CORREO_INVALIDO).
   Esperado Lote 2: C011 segunda aparición (DUPLICADO_EN_LOTE), C012
   (NOMBRE_VACIO), C013 (FECHA_INVALIDA) y fila sin id (ID_CLIENTE_VACIO).
   ============================================================================ */

-- 3.1 Resumen de rechazos por lote y motivo
SELECT
    r.LoteCargaId,
    l.NombreArchivo,
    r.CodigoMotivo,
    COUNT(*) AS Cantidad
FROM stage.ClienteRechazado AS r
INNER JOIN etl.LoteCarga AS l
    ON l.LoteCargaId = r.LoteCargaId
GROUP BY r.LoteCargaId, l.NombreArchivo, r.CodigoMotivo
ORDER BY r.LoteCargaId, r.CodigoMotivo;

-- 3.2 Detalle de cada registro rechazado
SELECT
    r.LoteCargaId,
    r.RawId,
    ISNULL(r.id_cliente, N'(vacío)') AS id_cliente,
    ISNULL(r.nombre, N'(vacío)')     AS nombre,
    r.correo,
    r.fecha_registro,
    r.CodigoMotivo,
    r.MotivoRechazo
FROM stage.ClienteRechazado AS r
ORDER BY r.LoteCargaId, r.RawId;
GO

/* ============================================================================
   SECCIÓN 4. DEMOSTRACIÓN INDIVIDUAL DE CADA SCD
   ============================================================================ */

/* ----------------------------------------------------------------------------
   4.1 SCD0 - C001 - fecha_registro (atributo inmutable)
   Esperado tras Lote 2: gold.DimCliente conserva 2024-01-15 y
   gold.AuditoriaSCD0 registra el intento de cambio a 2023-12-01.
   ---------------------------------------------------------------------------- */
SELECT
    'SCD0 - DimCliente' AS Prueba,
    d.id_cliente,
    d.nombre,
    d.fecha_registro    AS fecha_registro_en_gold,
    s.fecha_registro    AS fecha_registro_ultimo_lote,
    d.LoteCargaIdUltimo
FROM gold.DimCliente AS d
OUTER APPLY (SELECT TOP (1) sc.fecha_registro
             FROM stage.Cliente AS sc
             WHERE sc.id_cliente = d.id_cliente
             ORDER BY sc.LoteCargaId DESC) AS s
WHERE d.id_cliente = 'C001';

SELECT
    'SCD0 - AuditoriaSCD0' AS Prueba,
    a.AuditoriaSCD0Id,
    a.LoteCargaId,
    a.id_cliente,
    a.ValorOriginal,
    a.ValorRecibido,
    a.FechaDeteccion,
    a.Observacion
FROM gold.AuditoriaSCD0 AS a
WHERE a.id_cliente = 'C001';

/* ----------------------------------------------------------------------------
   4.2 SCD1 - C002 - correo (se sobrescribe, sin historial)
   Esperado tras Lote 2: una sola fila en gold.DimCliente con
   carlos.rojas@empresa.cr. El correo anterior solo queda en Silver (Lote 1).
   ---------------------------------------------------------------------------- */
SELECT
    'SCD1 - DimCliente' AS Prueba,
    d.ClienteKey,
    d.id_cliente,
    d.nombre,
    d.correo,
    d.fecha_actualizacion,
    d.LoteCargaIdUltimo,
    (SELECT COUNT(*) FROM gold.DimCliente AS x WHERE x.id_cliente = d.id_cliente) AS FilasEnDimCliente
FROM gold.DimCliente AS d
WHERE d.id_cliente = 'C002';

-- Correo recibido en cada lote (Silver), para contrastar con Gold
SELECT
    'SCD1 - correo por lote (stage)' AS Prueba,
    s.LoteCargaId,
    s.id_cliente,
    s.correo
FROM stage.Cliente AS s
WHERE s.id_cliente = 'C002'
ORDER BY s.LoteCargaId;

/* ----------------------------------------------------------------------------
   4.3 SCD2 - C003 - segmento (versiones en la propia dimensión)
   Esperado tras Lote 2: dos filas en gold.DimClienteSCD2:
     Bronce: FechaInicio 2026-03-01, FechaFin 2026-03-14, EsActual = 0
     Oro   : FechaInicio 2026-03-15, FechaFin NULL,       EsActual = 1
   ---------------------------------------------------------------------------- */
SELECT
    'SCD2 - DimClienteSCD2' AS Prueba,
    ClienteSCD2Key,
    id_cliente,
    nombre,
    ciudad,
    segmento,
    FechaInicio,
    FechaFin,
    EsActual,
    LoteCargaId
FROM gold.DimClienteSCD2
WHERE id_cliente = 'C003'
ORDER BY FechaInicio;

/* ----------------------------------------------------------------------------
   4.4 Consulta histórica por fecha (pregunta de cierre #2)
   ¿Qué segmento tenía C003 en una fecha dada?
   Regla: FechaInicio <= @Fecha AND (FechaFin IS NULL OR FechaFin >= @Fecha)
   Esperado: 2026-03-05 -> Bronce | 2026-03-20 -> Oro
   ---------------------------------------------------------------------------- */
DECLARE @FechaConsulta DATE = '2026-03-05';

SELECT
    'SCD2 - segmento en fecha pasada' AS Prueba,
    @FechaConsulta AS FechaConsultada,
    id_cliente,
    segmento,
    FechaInicio,
    FechaFin
FROM gold.DimClienteSCD2
WHERE id_cliente = 'C003'
  AND FechaInicio <= @FechaConsulta
  AND (FechaFin IS NULL OR FechaFin >= @FechaConsulta);

-- Misma consulta para varias fechas a la vez (antes, en el límite y después del cambio)
SELECT
    'SCD2 - segmento por fecha' AS Prueba,
    f.FechaConsultada,
    v.id_cliente,
    v.segmento,
    v.FechaInicio,
    v.FechaFin
FROM (VALUES (CAST('2026-03-05' AS DATE)),
             (CAST('2026-03-14' AS DATE)),
             (CAST('2026-03-15' AS DATE)),
             (CAST('2026-03-20' AS DATE))) AS f(FechaConsultada)
LEFT JOIN gold.DimClienteSCD2 AS v
    ON v.id_cliente = 'C003'
   AND v.FechaInicio <= f.FechaConsultada
   AND (v.FechaFin IS NULL OR v.FechaFin >= f.FechaConsultada)
ORDER BY f.FechaConsultada;
GO

/* ----------------------------------------------------------------------------
   4.5 SCD3 - C004 - ciudad (valor actual + valor anterior en la misma fila)
   Esperado tras Lote 2: ciudad_actual = San José, ciudad_anterior = Heredia.
   ---------------------------------------------------------------------------- */
SELECT
    'SCD3 - DimCliente' AS Prueba,
    ClienteKey,
    id_cliente,
    nombre,
    ciudad_actual,
    ciudad_anterior,
    fecha_actualizacion,
    LoteCargaIdUltimo
FROM gold.DimCliente
WHERE id_cliente = 'C004';

/* ----------------------------------------------------------------------------
   4.6 SCD4 - C005 - ciudad y segmento (estado actual + tabla histórica aparte)
   Esperado tras Lote 2:
     DimCliente     : ciudad_actual = Alajuela, segmento = Oro
     HistClienteSCD4: Puntarenas -> Alajuela, Plata -> Oro, FechaCambio 2026-03-15
   ---------------------------------------------------------------------------- */
SELECT
    'SCD4 - estado actual (DimCliente)' AS Prueba,
    ClienteKey,
    id_cliente,
    nombre,
    ciudad_actual,
    segmento,
    fecha_actualizacion,
    LoteCargaIdUltimo
FROM gold.DimCliente
WHERE id_cliente = 'C005';

SELECT
    'SCD4 - historial (HistClienteSCD4)' AS Prueba,
    HistClienteSCD4Id,
    ClienteKey,
    id_cliente,
    ciudad_anterior,
    ciudad_nueva,
    segmento_anterior,
    segmento_nuevo,
    FechaCambio,
    LoteCargaId
FROM gold.HistClienteSCD4
WHERE id_cliente = 'C005'
ORDER BY FechaCambio;

/* ----------------------------------------------------------------------------
   4.7 SCD6 - C006 - híbrido (SCD2 + SCD1 + SCD3)
   Esperado tras Lote 2: dos filas en gold.DimClienteSCD6:
     Versión cerrada : segmento_historico = Estándar, FechaFin 2026-03-14, EsActual 0
     Versión vigente : segmento_historico = VIP,      FechaFin NULL,       EsActual 1
   En AMBAS filas (propagación SCD1): segmento_actual = VIP,
   correo_actual = diego.navarro@nuevo.cr y ciudad_actual = Heredia.
   En la vigente (SCD3): ciudad_anterior = Limón.
   ---------------------------------------------------------------------------- */
SELECT
    'SCD6 - DimClienteSCD6' AS Prueba,
    ClienteSCD6Key,
    id_cliente,
    segmento_historico,
    segmento_actual,
    correo_actual,
    ciudad_actual,
    ciudad_anterior,
    FechaInicio,
    FechaFin,
    EsActual,
    LoteCargaId
FROM gold.DimClienteSCD6
WHERE id_cliente = 'C006'
ORDER BY FechaInicio;
GO

/* ============================================================================
   SECCIÓN 5. CLIENTES NUEVOS Y SIN CAMBIOS
   ----------------------------------------------------------------------------
   C007: limpiado en Silver (espacios y correo en minúsculas).
   C008: sin cambios de negocio en el Lote 2 -> una sola versión en SCD2 y
         SCD6 y ningún registro en HistClienteSCD4.
   C010: cliente nuevo del Lote 2 (nombre limpiado).
   C011: cliente nuevo del Lote 2; solo su primera aparición entra a Gold.
   ============================================================================ */

-- 5.1 Estado en gold.DimCliente
SELECT
    'Nuevos/sin cambios - DimCliente' AS Prueba,
    id_cliente,
    N'[' + nombre + N']' AS nombre_entre_corchetes,  -- corchetes para evidenciar que no hay espacios
    correo,
    ciudad_actual,
    segmento,
    fecha_registro,
    fecha_actualizacion,
    LoteCargaIdUltimo
FROM gold.DimCliente
WHERE id_cliente IN ('C007', 'C008', 'C010', 'C011')
ORDER BY id_cliente;

-- 5.2 Conteo de filas por tabla Gold para estos clientes
SELECT
    'Nuevos/sin cambios - conteos' AS Prueba,
    c.id_cliente,
    (SELECT COUNT(*) FROM gold.DimCliente     d  WHERE d.id_cliente  = c.id_cliente)                    AS FilasDimCliente,
    (SELECT COUNT(*) FROM gold.DimClienteSCD2 d2 WHERE d2.id_cliente = c.id_cliente)                    AS VersionesSCD2,
    (SELECT COUNT(*) FROM gold.DimClienteSCD2 d2 WHERE d2.id_cliente = c.id_cliente AND d2.EsActual = 1) AS VigentesSCD2,
    (SELECT COUNT(*) FROM gold.DimClienteSCD6 d6 WHERE d6.id_cliente = c.id_cliente)                    AS VersionesSCD6,
    (SELECT COUNT(*) FROM gold.DimClienteSCD6 d6 WHERE d6.id_cliente = c.id_cliente AND d6.EsActual = 1) AS VigentesSCD6,
    (SELECT COUNT(*) FROM gold.HistClienteSCD4 h WHERE h.id_cliente  = c.id_cliente)                    AS FilasHistSCD4
FROM (VALUES ('C007'), ('C008'), ('C010'), ('C011')) AS c(id_cliente)
ORDER BY c.id_cliente;

-- 5.3 C011 en Silver: una fila válida y una rechazada por duplicado
SELECT 'C011 - stage.Cliente' AS Prueba, LoteCargaId, RawId, id_cliente, correo,
       CAST(NULL AS VARCHAR(50)) AS CodigoMotivo
FROM stage.Cliente
WHERE id_cliente = 'C011'
UNION ALL
SELECT 'C011 - stage.ClienteRechazado', LoteCargaId, RawId, id_cliente, correo, CodigoMotivo
FROM stage.ClienteRechazado
WHERE id_cliente = 'C011'
ORDER BY RawId;
GO

/* ============================================================================
   SECCIÓN 6. INTEGRIDAD: NO DUPLICIDAD DE VERSIONES VIGENTES
   ----------------------------------------------------------------------------
   Las dos primeras consultas deben devolver 0 filas.
   La tercera muestra el total de clientes vs. versiones vigentes (deben ser
   iguales en cada tabla).
   ============================================================================ */

-- 6.1 DimClienteSCD2: clientes con más de una versión vigente (esperado: 0 filas)
SELECT 'DimClienteSCD2' AS Tabla, id_cliente, COUNT(*) AS VersionesVigentes
FROM gold.DimClienteSCD2
WHERE EsActual = 1
GROUP BY id_cliente
HAVING COUNT(*) > 1;

-- 6.2 DimClienteSCD6: clientes con más de una versión vigente (esperado: 0 filas)
SELECT 'DimClienteSCD6' AS Tabla, id_cliente, COUNT(*) AS VersionesVigentes
FROM gold.DimClienteSCD6
WHERE EsActual = 1
GROUP BY id_cliente
HAVING COUNT(*) > 1;

-- 6.3 Totales por tabla Gold
SELECT 'gold.DimCliente' AS Tabla,
       COUNT(*) AS TotalFilas,
       COUNT(DISTINCT id_cliente) AS ClientesDistintos,
       COUNT(*) AS FilasVigentes
FROM gold.DimCliente
UNION ALL
SELECT 'gold.DimClienteSCD2', COUNT(*), COUNT(DISTINCT id_cliente),
       SUM(CASE WHEN EsActual = 1 THEN 1 ELSE 0 END)
FROM gold.DimClienteSCD2
UNION ALL
SELECT 'gold.DimClienteSCD6', COUNT(*), COUNT(DISTINCT id_cliente),
       SUM(CASE WHEN EsActual = 1 THEN 1 ELSE 0 END)
FROM gold.DimClienteSCD6
UNION ALL
SELECT 'gold.HistClienteSCD4', COUNT(*), COUNT(DISTINCT id_cliente), NULL
FROM gold.HistClienteSCD4
UNION ALL
SELECT 'gold.AuditoriaSCD0', COUNT(*), COUNT(DISTINCT id_cliente), NULL
FROM gold.AuditoriaSCD0;

-- 6.4 Vigencias coherentes: una versión cerrada debe tener FechaFin y una
--     vigente no (esperado: 0 filas)
SELECT 'DimClienteSCD2' AS Tabla, ClienteSCD2Key AS Clave, id_cliente, FechaInicio, FechaFin, EsActual
FROM gold.DimClienteSCD2
WHERE (EsActual = 1 AND FechaFin IS NOT NULL)
   OR (EsActual = 0 AND (FechaFin IS NULL OR FechaFin < FechaInicio))
UNION ALL
SELECT 'DimClienteSCD6', ClienteSCD6Key, id_cliente, FechaInicio, FechaFin, EsActual
FROM gold.DimClienteSCD6
WHERE (EsActual = 1 AND FechaFin IS NOT NULL)
   OR (EsActual = 0 AND (FechaFin IS NULL OR FechaFin < FechaInicio));
GO

/* ============================================================================
   SECCIÓN 7. RESUMEN AUTOMÁTICO PASA / FALLA
   ----------------------------------------------------------------------------
   Compara el valor obtenido contra el esperado. Los valores esperados cambian
   según la fase: si el Lote 2 (POSTERIOR) ya llegó a COMPLETADO se evalúan las
   pruebas de la carga posterior; si no, las de la carga inicial.
   ============================================================================ */
DECLARE @Lote2Completo BIT =
    CASE WHEN EXISTS (SELECT 1 FROM etl.LoteCarga
                      WHERE TipoLote = 'POSTERIOR' AND Estado = 'COMPLETADO')
         THEN 1 ELSE 0 END;

DECLARE @Pruebas TABLE
(
    Orden    INT,
    Prueba   NVARCHAR(120),
    Esperado NVARCHAR(100),
    Obtenido NVARCHAR(100)
);

-- Pruebas comunes a ambas fases
INSERT INTO @Pruebas
SELECT 1, N'Lote 1: Bronze = 9', N'9',
       CAST((SELECT COUNT(*) FROM bronze.ClienteRaw b
             INNER JOIN etl.LoteCarga l ON l.LoteCargaId = b.LoteCargaId
             WHERE l.TipoLote = 'INICIAL') AS NVARCHAR(100))
UNION ALL
SELECT 2, N'Lote 1: válidos en stage = 8', N'8',
       CAST((SELECT COUNT(*) FROM stage.Cliente s
             INNER JOIN etl.LoteCarga l ON l.LoteCargaId = s.LoteCargaId
             WHERE l.TipoLote = 'INICIAL') AS NVARCHAR(100))
UNION ALL
SELECT 3, N'Lote 1: rechazado C009 por CORREO_INVALIDO', N'CORREO_INVALIDO',
       (SELECT TOP (1) r.CodigoMotivo FROM stage.ClienteRechazado r WHERE r.id_cliente = 'C009')
UNION ALL
SELECT 4, N'C007 limpio (correo en minúsculas sin espacios)', N'elena.gomez@correo.cr',
       (SELECT correo FROM gold.DimCliente WHERE id_cliente = 'C007')
UNION ALL
SELECT 5, N'C001 fecha_registro intacta (SCD0)', N'2024-01-15',
       (SELECT CONVERT(NVARCHAR(10), fecha_registro, 23) FROM gold.DimCliente WHERE id_cliente = 'C001')
UNION ALL
SELECT 6, N'Clientes con más de 1 vigente en SCD2', N'0',
       CAST((SELECT COUNT(*) FROM (SELECT id_cliente FROM gold.DimClienteSCD2 WHERE EsActual = 1
                                   GROUP BY id_cliente HAVING COUNT(*) > 1) x) AS NVARCHAR(100))
UNION ALL
SELECT 7, N'Clientes con más de 1 vigente en SCD6', N'0',
       CAST((SELECT COUNT(*) FROM (SELECT id_cliente FROM gold.DimClienteSCD6 WHERE EsActual = 1
                                   GROUP BY id_cliente HAVING COUNT(*) > 1) x) AS NVARCHAR(100));

IF @Lote2Completo = 0
BEGIN
    -- Fase: después del Lote 1
    INSERT INTO @Pruebas
    SELECT 10, N'DimCliente: 8 clientes', N'8', CAST((SELECT COUNT(*) FROM gold.DimCliente) AS NVARCHAR(100))
    UNION ALL
    SELECT 11, N'DimClienteSCD2: 8 versiones vigentes', N'8',
           CAST((SELECT COUNT(*) FROM gold.DimClienteSCD2 WHERE EsActual = 1) AS NVARCHAR(100))
    UNION ALL
    SELECT 12, N'DimClienteSCD6: 8 versiones vigentes', N'8',
           CAST((SELECT COUNT(*) FROM gold.DimClienteSCD6 WHERE EsActual = 1) AS NVARCHAR(100))
    UNION ALL
    SELECT 13, N'HistClienteSCD4 vacía', N'0', CAST((SELECT COUNT(*) FROM gold.HistClienteSCD4) AS NVARCHAR(100))
    UNION ALL
    SELECT 14, N'AuditoriaSCD0 vacía', N'0', CAST((SELECT COUNT(*) FROM gold.AuditoriaSCD0) AS NVARCHAR(100));
END
ELSE
BEGIN
    -- Fase: después del Lote 2 (y del reproceso)
    INSERT INTO @Pruebas
    SELECT 20, N'Bronze acumulado = 22 (9 + 13)', N'22', CAST((SELECT COUNT(*) FROM bronze.ClienteRaw) AS NVARCHAR(100))
    UNION ALL
    SELECT 21, N'Lote 2: válidos en stage = 9', N'9',
           CAST((SELECT COUNT(*) FROM stage.Cliente s
                 INNER JOIN etl.LoteCarga l ON l.LoteCargaId = s.LoteCargaId
                 WHERE l.TipoLote = 'POSTERIOR') AS NVARCHAR(100))
    UNION ALL
    SELECT 22, N'Lote 2: rechazados en stage = 4', N'4',
           CAST((SELECT COUNT(*) FROM stage.ClienteRechazado r
                 INNER JOIN etl.LoteCarga l ON l.LoteCargaId = r.LoteCargaId
                 WHERE l.TipoLote = 'POSTERIOR') AS NVARCHAR(100))
    UNION ALL
    SELECT 23, N'SCD0: intento de C001 auditado (valor recibido)', N'2023-12-01',
           (SELECT TOP (1) CONVERT(NVARCHAR(10), ValorRecibido, 23) FROM gold.AuditoriaSCD0 WHERE id_cliente = 'C001')
    UNION ALL
    SELECT 24, N'SCD1: correo de C002', N'carlos.rojas@empresa.cr',
           (SELECT correo FROM gold.DimCliente WHERE id_cliente = 'C002')
    UNION ALL
    SELECT 25, N'SCD2: versiones de C003', N'2',
           CAST((SELECT COUNT(*) FROM gold.DimClienteSCD2 WHERE id_cliente = 'C003') AS NVARCHAR(100))
    UNION ALL
    SELECT 26, N'SCD2: segmento de C003 el 2026-03-05', N'Bronce',
           (SELECT segmento FROM gold.DimClienteSCD2 WHERE id_cliente = 'C003'
              AND FechaInicio <= '2026-03-05' AND (FechaFin IS NULL OR FechaFin >= '2026-03-05'))
    UNION ALL
    SELECT 27, N'SCD2: segmento vigente de C003', N'Oro',
           (SELECT segmento FROM gold.DimClienteSCD2 WHERE id_cliente = 'C003' AND EsActual = 1)
    UNION ALL
    SELECT 28, N'SCD3: C004 ciudad_actual / ciudad_anterior', N'San José / Heredia',
           (SELECT ciudad_actual + N' / ' + ISNULL(ciudad_anterior, N'NULL') FROM gold.DimCliente WHERE id_cliente = 'C004')
    UNION ALL
    SELECT 29, N'SCD4: C005 estado actual', N'Alajuela / Oro',
           (SELECT ciudad_actual + N' / ' + segmento FROM gold.DimCliente WHERE id_cliente = 'C005')
    UNION ALL
    SELECT 30, N'SCD4: C005 historial separado', N'Puntarenas->Alajuela, Plata->Oro',
           (SELECT TOP (1) ciudad_anterior + N'->' + ciudad_nueva + N', ' + segmento_anterior + N'->' + segmento_nuevo
              FROM gold.HistClienteSCD4 WHERE id_cliente = 'C005')
    UNION ALL
    SELECT 31, N'SCD6: versiones de C006', N'2',
           CAST((SELECT COUNT(*) FROM gold.DimClienteSCD6 WHERE id_cliente = 'C006') AS NVARCHAR(100))
    UNION ALL
    SELECT 32, N'SCD6: filas de C006 con segmento_actual = VIP', N'2',
           CAST((SELECT COUNT(*) FROM gold.DimClienteSCD6 WHERE id_cliente = 'C006' AND segmento_actual = N'VIP') AS NVARCHAR(100))
    UNION ALL
    SELECT 33, N'SCD6: C006 vigente ciudad_actual / ciudad_anterior', N'Heredia / Limón',
           (SELECT ciudad_actual + N' / ' + ISNULL(ciudad_anterior, N'NULL') FROM gold.DimClienteSCD6
             WHERE id_cliente = 'C006' AND EsActual = 1)
    UNION ALL
    SELECT 34, N'C008 sin versiones falsas (SCD2 + SCD6 + HistSCD4)', N'1 + 1 + 0',
           CONCAT((SELECT COUNT(*) FROM gold.DimClienteSCD2 WHERE id_cliente = 'C008'), N' + ',
                  (SELECT COUNT(*) FROM gold.DimClienteSCD6 WHERE id_cliente = 'C008'), N' + ',
                  (SELECT COUNT(*) FROM gold.HistClienteSCD4 WHERE id_cliente = 'C008'))
    UNION ALL
    SELECT 35, N'C010 y C011 insertados en DimCliente', N'2',
           CAST((SELECT COUNT(*) FROM gold.DimCliente WHERE id_cliente IN ('C010', 'C011')) AS NVARCHAR(100))
    UNION ALL
    SELECT 36, N'C011: correo de la primera aparición', N'camila.segura@correo.cr',
           (SELECT correo FROM gold.DimCliente WHERE id_cliente = 'C011')
    UNION ALL
    SELECT 37, N'DimCliente: 10 clientes', N'10', CAST((SELECT COUNT(*) FROM gold.DimCliente) AS NVARCHAR(100))
    UNION ALL
    SELECT 38, N'DimClienteSCD2: 13 filas (10 vigentes + 3 cerradas)', N'13',
           CAST((SELECT COUNT(*) FROM gold.DimClienteSCD2) AS NVARCHAR(100))
    UNION ALL
    SELECT 39, N'DimClienteSCD6: 13 filas (10 vigentes + 3 cerradas)', N'13',
           CAST((SELECT COUNT(*) FROM gold.DimClienteSCD6) AS NVARCHAR(100))
    UNION ALL
    SELECT 40, N'Cada archivo cargado una sola vez en Bronze', N'1',
           CAST((SELECT MAX(c) FROM (SELECT COUNT(*) AS c FROM etl.LoteCarga
                                     WHERE Estado NOT IN ('OMITIDO_DUPLICADO', 'ERROR')
                                     GROUP BY NombreArchivo) x) AS NVARCHAR(100));
END

SELECT
    Orden,
    Prueba,
    Esperado,
    ISNULL(Obtenido, N'(sin dato)') AS Obtenido,
    CASE WHEN Obtenido = Esperado THEN 'PASA' ELSE 'FALLA' END AS Resultado
FROM @Pruebas
ORDER BY Orden;

SELECT
    CASE WHEN @Lote2Completo = 1 THEN 'Después del Lote 2' ELSE 'Después del Lote 1' END AS FaseEvaluada,
    COUNT(*) AS TotalPruebas,
    SUM(CASE WHEN Obtenido = Esperado THEN 1 ELSE 0 END) AS Pasan,
    SUM(CASE WHEN Obtenido = Esperado THEN 0 ELSE 1 END) AS Fallan
FROM @Pruebas;
GO
