# Resultados de la carga inicial (Lote 1)

Archivo: `data/source/clientes_lote_inicial.csv` · `LoteCargaId = 1` · `TipoLote = INICIAL`
Scripts ejecutados: `00`, `01`, `02` (`@LoteAEjecutar = 'INICIAL'`), `03`, `04`, `05`, `06` y `07`.
Detalle de la corrida en [`logs/ejecuciones.md`](../logs/ejecuciones.md).

## 1. Control del lote (`etl.LoteCarga`)

| LoteCargaId | NombreArchivo | TipoLote | Estado | Bronze | Válidos | Rechazados | Gold insertados | Gold actualizados |
|---|---|---|---|---|---|---|---|---|
| 1 | clientes_lote_inicial.csv | INICIAL | COMPLETADO | 9 | 8 | 1 | 24 | 0 |

El lote pasó por todos los estados: `EN_PROCESO` → `BRONZE_CARGADO` (02) → `STAGE_COMPLETADO` (03) → `GOLD_COMPLETADO` (05) → `COMPLETADO` (06).

## 2. Cuadre entre capas

| Lote | Bronze | Stage válidos | Stage rechazados | Válidos + Rechazados | Cuadre |
|---|---|---|---|---|---|
| 1 | 9 | 8 | 1 | 9 | OK |

## 3. Rechazos en Silver

| RawId | id_cliente | nombre | correo | CodigoMotivo | MotivoRechazo |
|---|---|---|---|---|---|
| 9 | C009 | Valeria Núñez Salas | valeria-sin-arroba.cr | CORREO_INVALIDO | Correo con formato inválido: "valeria-sin-arroba.cr". Debe tener un único @, un punto en el dominio y no contener espacios. |

## 4. Limpieza en Silver (caso C007)

| Campo | Valor en Bronze (crudo) | Valor en `stage.Cliente` / Gold |
|---|---|---|
| nombre | `␣␣Elena Gómez Arias␣␣` | `Elena Gómez Arias` |
| correo | `␣␣ELENA.GOMEZ@CORREO.CR␣␣` | `elena.gomez@correo.cr` |
| ciudad | `␣␣Guanacaste␣␣` | `Guanacaste` |
| segmento | `␣Oro␣` | `Oro` |

(`␣` representa un espacio.)

## 5. Gold después del Lote 1

### `gold.DimCliente` (8 clientes)

| ClienteKey | id_cliente | nombre | correo | ciudad_actual | ciudad_anterior | segmento | fecha_registro | fecha_actualizacion |
|---|---|---|---|---|---|---|---|---|
| 1 | C001 | Ana Morales Vega | ana.morales@correo.cr | San José | NULL | Estándar | 2024-01-15 | 2026-03-01 |
| 2 | C002 | Carlos Rojas Méndez | carlos.rojas@correomal.cr | Alajuela | NULL | Estándar | 2024-02-20 | 2026-03-01 |
| 3 | C003 | María Fernández Solís | maria.fernandez@correo.cr | Cartago | NULL | Bronce | 2024-03-10 | 2026-03-01 |
| 4 | C004 | Luis Castro Jiménez | luis.castro@correo.cr | Heredia | NULL | Plata | 2024-04-05 | 2026-03-01 |
| 5 | C005 | Sofía Herrera Vargas | sofia.herrera@correo.cr | Puntarenas | NULL | Plata | 2024-05-12 | 2026-03-01 |
| 6 | C006 | Diego Navarro Campos | diego.navarro@correo.cr | Limón | NULL | Estándar | 2024-06-18 | 2026-03-01 |
| 7 | C007 | Elena Gómez Arias | elena.gomez@correo.cr | Guanacaste | NULL | Oro | 2024-07-22 | 2026-03-01 |
| 8 | C008 | Andrés Ramírez Soto | andres.ramirez@correo.cr | San José | NULL | Oro | 2024-08-30 | 2026-03-01 |

### Resto de tablas Gold

| Tabla | Filas | Detalle |
|---|---|---|
| `gold.DimClienteSCD2` | 8 | Una versión por cliente, `FechaInicio = 2026-03-01`, `FechaFin = NULL`, `EsActual = 1` |
| `gold.DimClienteSCD6` | 8 | Una versión por cliente, `segmento_historico = segmento_actual`, `ciudad_anterior = NULL`, `EsActual = 1` |
| `gold.HistClienteSCD4` | 0 | Todavía no hay cambios que historiar |
| `gold.AuditoriaSCD0` | 0 | Todavía no hay intentos de cambio de `fecha_registro` |

## 6. Resumen automático de `07_consultas_verificacion.sql`

| # | Prueba | Esperado | Obtenido | Resultado |
|---|---|---|---|---|
| 1 | Lote 1: Bronze = 9 | 9 | 9 | PASA |
| 2 | Lote 1: válidos en stage = 8 | 8 | 8 | PASA |
| 3 | Lote 1: rechazado C009 por CORREO_INVALIDO | CORREO_INVALIDO | CORREO_INVALIDO | PASA |
| 4 | C007 limpio (correo en minúsculas sin espacios) | elena.gomez@correo.cr | elena.gomez@correo.cr | PASA |
| 5 | C001 fecha_registro intacta (SCD0) | 2024-01-15 | 2024-01-15 | PASA |
| 6 | Clientes con más de 1 vigente en SCD2 | 0 | 0 | PASA |
| 7 | Clientes con más de 1 vigente en SCD6 | 0 | 0 | PASA |
| 10 | DimCliente: 8 clientes | 8 | 8 | PASA |
| 11 | DimClienteSCD2: 8 versiones vigentes | 8 | 8 | PASA |
| 12 | DimClienteSCD6: 8 versiones vigentes | 8 | 8 | PASA |
| 13 | HistClienteSCD4 vacía | 0 | 0 | PASA |
| 14 | AuditoriaSCD0 vacía | 0 | 0 | PASA |

**12 de 12 pruebas PASA.**

## 7. Evidencias

| Archivo | Contenido |
|---|---|
| [`evidencias/01_carga_inicial_salida_scripts_02_a_06.txt`](evidencias/01_carga_inicial_salida_scripts_02_a_06.txt) | Mensajes y consultas de cierre de los scripts 02 a 06 |
| [`evidencias/02_carga_inicial_consultas_07.txt`](evidencias/02_carga_inicial_consultas_07.txt) | Resultado completo del script 07 |
| [`evidencias/03_carga_inicial_tablas_gold.txt`](evidencias/03_carga_inicial_tablas_gold.txt) | Contenido de las tablas Gold y de `stage.Cliente` |
