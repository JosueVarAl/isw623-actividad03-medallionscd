# Bitácora de ejecuciones

Registro de la corrida completa de punta a punta del flujo ETL (Lote 1 → Lote 2 → reproceso del Lote 2), ejecutando los scripts del repositorio en el orden indicado en el `README.md`.

| Dato | Valor |
|---|---|
| Fecha | 4 de diciembre de 2026 (hora de Costa Rica, UTC-6) |
| Motor | Microsoft SQL Server 2022 Developer Edition (16.0.4315.2), contenedor Docker `mcr.microsoft.com/mssql/server:2022-latest` |
| Base de datos | `Actividad03_MedallionSCD` (creada desde cero con `00` y `01`) |
| Intercalación | `SQL_Latin1_General_CP1_CI_AS` |
| Ejecutado por | Brandon Prado Mora (Integrante 5) |

> Las columnas de fecha de `etl.LoteCarga` se guardan en UTC (`SYSUTCDATETIME()`), por eso en las evidencias aparecen como 2026-12-05 02:56. En la tabla de abajo se muestran en hora de Costa Rica.

> Nota del entorno: SQL Server sobre Linux no admite la opción `CODEPAGE` de `BULK INSERT`. Para esta corrida los dos CSV se pasaron a UTF-16 y se usó `DATAFILETYPE = 'widechar'`; los datos que llegan a Bronze son los mismos (9 y 13 filas, con tildes correctas). En Windows con SSMS el script `02` se ejecuta tal como está en el repositorio.

## Resumen por ejecución

| # | Hora (CR) | Fase | Lote | Scripts | Bronze | Stage válidos | Stage rechazados | Gold insertados | Gold actualizados | Estado final del lote | Resultado de `07` |
|---|---|---|---|---|---|---|---|---|---|---|---|
| 1 | 20:56:11 | Carga inicial | 1 · `clientes_lote_inicial.csv` · INICIAL | 02, 03, 04, 05, 06, 07 | 9 | 8 | 1 | 24 | 0 | `COMPLETADO` | 12 de 12 pruebas PASA |
| 2 | 20:56:12 | Carga posterior | 2 · `clientes_lote_posterior.csv` · POSTERIOR | 02, 03, 05, 06, 07 | 13 | 9 | 4 | 16 | 19 | `COMPLETADO` | 28 de 28 pruebas PASA |
| 3 | 20:56:14 | Reproceso del Lote 2 | 3 · `clientes_lote_posterior.csv` · POSTERIOR | 02, 03, 05, 06, 07 | 0 | 0 | 0 | 0 | 0 | `OMITIDO_DUPLICADO` | 28 de 28 pruebas PASA |

## Detalle de rechazos por lote

| Lote | id_cliente | CodigoMotivo |
|---|---|---|
| 1 | C009 | `CORREO_INVALIDO` |
| 2 | C011 (segunda aparición) | `DUPLICADO_EN_LOTE` |
| 2 | C012 | `NOMBRE_VACIO` |
| 2 | C013 | `FECHA_INVALIDA` |
| 2 | (sin id) | `ID_CLIENTE_VACIO` |

## Desglose de los conteos de Gold

| Lote | Script | Insertados | Actualizados |
|---|---|---|---|
| 1 | 05 | 16 (8 en `DimCliente` + 8 versiones en `DimClienteSCD2`) | 0 |
| 1 | 06 | 8 (versiones en `DimClienteSCD6`) | 0 |
| 2 | 05 | 7 (C010 y C011 en `DimCliente` + 5 versiones nuevas en `DimClienteSCD2`) | 7 (2 correos SCD1 + 3 versiones SCD2 cerradas + 2 versiones vigentes refrescadas) |
| 2 | 06 | 9 (4 filas en `HistClienteSCD4` + 5 versiones nuevas en `DimClienteSCD6`) | 12 (4 filas de `DimCliente` por SCD3/SCD4 + 3 versiones SCD6 cerradas + 2 vigentes refrescadas + 3 históricas con propagación SCD1) |

La alerta SCD0 de C001 (1 fila en `gold.AuditoriaSCD0`) no se suma a estos conteos porque no modifica la dimensión.

## Prueba de reproceso (idempotencia)

Se volvió a ejecutar `02` con `@LoteAEjecutar = 'POSTERIOR'` y luego `03`, `05` y `06` sin parámetros.

| Script | Mensaje obtenido |
|---|---|
| 02 | `El archivo "clientes_lote_posterior.csv" ya existe en Bronze (LoteCargaId = 2). No se duplicaron registros.` Se registró el LoteCargaId 3 con estado `OMITIDO_DUPLICADO`. |
| 03 | `No hay lotes en estado BRONZE_CARGADO pendientes de procesar. Nada que hacer (idempotencia).` |
| 05 | `No hay lotes en estado STAGE_COMPLETADO pendientes. Nada que hacer (idempotencia).` |
| 06 | `No hay lotes en estado GOLD_COMPLETADO pendientes. Nada que hacer (idempotencia).` |

Conteo de filas antes y después del reproceso:

| Tabla | Antes | Después |
|---|---|---|
| `bronze.ClienteRaw` | 22 | 22 |
| `stage.Cliente` | 17 | 17 |
| `stage.ClienteRechazado` | 5 | 5 |
| `gold.DimCliente` | 10 | 10 |
| `gold.AuditoriaSCD0` | 1 | 1 |
| `gold.DimClienteSCD2` | 13 | 13 |
| `gold.HistClienteSCD4` | 4 | 4 |
| `gold.DimClienteSCD6` | 13 | 13 |

Los `CHECKSUM_AGG` de `DimCliente`, `DimClienteSCD2` y `DimClienteSCD6` también son iguales antes y después, o sea que no solo no se agregaron filas: tampoco cambió ningún valor.

**Resultado de la prueba de reproceso: correcto.** El archivo no se volvió a cargar y ninguna capa cambió.

## Evidencias

Las salidas completas de cada ejecución están en [`entregables/evidencias/`](../entregables/evidencias/README.md).
