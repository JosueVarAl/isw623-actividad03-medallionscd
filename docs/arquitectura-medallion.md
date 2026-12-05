# Arquitectura Medallion — Actividad 03

Este documento describe cómo fluye la información de clientes desde los archivos CSV hasta las dimensiones analíticas, qué responsabilidad tiene cada capa y qué reglas de limpieza, validación y deduplicación se aplican en la capa Silver (`stage`).

> Responsable de este documento y del script `sql/03_transformar_y_validar_stage.sql`: **Integrante 2**.

---

## 1. Visión general

```text
 data/source/*.csv
        │  BULK INSERT (02)
        ▼
 ┌───────────────────┐   ┌────────────────────────────────────────────┐
 │ BRONZE            │   │ ETL (control transversal)                  │
 │ bronze.ClienteRaw │◄──┤ etl.LoteCarga: lote, archivo, fechas,      │
 └────────┬──────────┘   │ estado y conteos por capa                  │
          │ limpieza +   └────────────────────────────────────────────┘
          │ validación (03)                     ▲ actualizan estado/conteos
          ▼                                     │ (02, 03, 05, 06)
 ┌──────────────────────────────────────────┐   │
 │ SILVER (esquema stage)                   │───┘
 │ stage.Cliente           (válidos)        │
 │ stage.ClienteRechazado  (inválidos+motivo)│
 └────────┬─────────────────────────────────┘
          │ reglas SCD (05, 06)
          ▼
 ┌──────────────────────────────────────────┐
 │ GOLD                                     │
 │ gold.DimCliente      (SCD0, SCD1, SCD3)  │
 │ gold.AuditoriaSCD0   (intentos SCD0)     │
 │ gold.DimClienteSCD2  (versiones segmento)│
 │ gold.HistClienteSCD4 (historial aparte)  │
 │ gold.DimClienteSCD6  (híbrido 1+2+3)     │
 └────────┬─────────────────────────────────┘
          ▼
   Consultas de verificación (07)
```

Recorrido: **archivo CSV → `bronze.ClienteRaw` → `stage.Cliente` / `stage.ClienteRechazado` → dimensiones `gold` → consultas de verificación**.

---

## 2. Capas y responsabilidades

| Capa | Esquema | Objetos | Qué hace | Qué **no** hace |
|---|---|---|---|---|
| Control | `etl` | `etl.LoteCarga`, procedimientos `etl.usp_*` | Registra cada lote (archivo, tipo, fechas, estado, conteos) y evita cargar dos veces el mismo archivo. | No guarda datos de clientes. |
| Bronze | `bronze` | `bronze.ClienteRaw` | Guarda el CSV tal cual llegó (todo como texto) con `LoteCargaId`, `ArchivoOrigen` y `FechaIngesta`. Solo inserta: nunca actualiza ni borra lotes previos. | No limpia, no valida, no aplica SCD. |
| Silver | `stage` | `stage.Cliente`, `stage.ClienteRechazado` | Limpia, tipa, valida y deduplica. Separa válidos de rechazados, siempre asociados al lote y a la fila cruda (`RawId`). | No aplica reglas de historial (SCD). |
| Gold | `gold` | `DimCliente`, `AuditoriaSCD0`, `DimClienteSCD2`, `HistClienteSCD4`, `DimClienteSCD6` | Publica el modelo dimensional y aplica SCD0, SCD1, SCD2, SCD3, SCD4 y SCD6 a partir de `stage.Cliente`. | No lee directamente de Bronze. |

### Ciclo de vida de un lote (`etl.LoteCarga.Estado`)

```text
EN_PROCESO ──(02)──► BRONZE_CARGADO ──(03)──► STAGE_COMPLETADO ──(05)──► GOLD_COMPLETADO ──(06)──► COMPLETADO
     │                                                                                      
     └── error en cualquier paso ──► ERROR
Archivo ya cargado antes ──(02)──► OMITIDO_DUPLICADO (no toca Bronze)
```

Cada script toma solo los lotes en el estado que le corresponde e ignora `OMITIDO_DUPLICADO` y `ERROR`.

---

## 3. Capa Silver en detalle (`sql/03_transformar_y_validar_stage.sql`)

El script crea y ejecuta `etl.usp_TransformarYValidarStage @LoteCargaId INT = NULL`:

- **Sin parámetro:** procesa en orden ascendente todos los lotes con `Estado = 'BRONZE_CARGADO'`.
- **Con parámetro:** procesa solo ese lote (útil para reprocesar y demostrar idempotencia). Si el lote está en `EN_PROCESO`, `ERROR` u `OMITIDO_DUPLICADO`, lo omite con un mensaje.

### 3.1 Limpieza y normalización

Se aplica sobre una copia temporal; **Bronze nunca se modifica**.

| Campo | Transformación |
|---|---|
| Todos los campos de texto | `TRIM` de espacios, tabulaciones (`CHAR(9)`), saltos de línea (`CHAR(10)`, `CHAR(13)`) y espacio no separable (`NCHAR(160)`). Una cadena vacía se convierte en `NULL`. |
| `id_cliente` | `UPPER(...)` → clave de negocio uniforme (`c001` y `C001` son el mismo cliente). |
| `correo` | `LOWER(...)` → `  ELENA.GOMEZ@CORREO.CR  ` queda `elena.gomez@correo.cr`. |
| `fecha_registro`, `fecha_actualizacion` | `TRY_CONVERT(DATE, valor, 23)` (formato ISO `yyyy-mm-dd`). Si no convierte, queda `NULL` y la fila se rechaza. |

### 3.2 Reglas de validación

Cada fila se evalúa en este orden y se le asigna **el primer motivo que falle** (una fila rechazada tiene un único `CodigoMotivo`):

| # | `CodigoMotivo` | Regla | Caso en los datos |
|---|---|---|---|
| 1 | `ID_CLIENTE_VACIO` | `id_cliente` nulo o vacío tras limpiar. | Lote 2: fila `Cliente Sin ID` |
| 2 | `NOMBRE_VACIO` | `nombre` nulo o vacío. | Lote 2: `C012` |
| 3 | `CORREO_INVALIDO` | Correo nulo/vacío, sin `@` o con más de uno, sin `.` después de `@`, o con espacios internos (patrón `%_@_%._%`). | Lote 1: `C009` (`valeria-sin-arroba.cr`) |
| 4 | `CAMPO_REQUERIDO_VACIO` | `ciudad` o `segmento` nulo o vacío. | — |
| 5 | `FECHA_INVALIDA` | `fecha_registro` o `fecha_actualizacion` no convertible a fecha ISO. | Lote 2: `C013` (`fecha-invalida`) |
| 6 | `FECHAS_INCONSISTENTES` | `fecha_registro` posterior a `fecha_actualizacion`. | — (control adicional) |
| 7 | `LONGITUD_EXCEDIDA` | Algún valor supera el tamaño de su columna en `stage.Cliente` (evita truncamientos o errores de inserción). | — (control adicional) |
| 8 | `DUPLICADO_EN_LOTE` | `id_cliente` repetido dentro del mismo lote (ver 3.3). | Lote 2: segunda aparición de `C011` |

### 3.3 Deduplicación

Entre las filas que **sí** pasaron las reglas 1–7 se calcula:

```sql
ROW_NUMBER() OVER (PARTITION BY LoteCargaId, id_cliente ORDER BY RawId ASC)
```

- `rn = 1` (primera aparición en el archivo) → va a `stage.Cliente`.
- `rn > 1` → va a `stage.ClienteRechazado` con `DUPLICADO_EN_LOTE` y un motivo que indica qué `RawId` se conservó.

Así se cumple la restricción `UQ_stage_Cliente_Lote_IdCliente (LoteCargaId, id_cliente)`: **una fila válida por cliente y por lote**. Que un cliente aparezca en lotes distintos no es duplicado: es un cambio que Gold evaluará con las reglas SCD.

### 3.4 Manejo de rechazos

`stage.ClienteRechazado` guarda, para cada fila rechazada:

- `LoteCargaId` y `RawId` → trazabilidad hasta la fila exacta en Bronze.
- Los **valores crudos originales** (sin limpiar), para poder ver qué llegó realmente.
- `CodigoMotivo` (código corto para agrupar y contar) y `MotivoRechazo` (texto descriptivo con el valor problemático).

Los rechazados **no avanzan a Gold**. Si la fuente corrige el dato, debe llegar en un nuevo archivo/lote.

### 3.5 Actualización del control del lote

Al terminar, en `etl.LoteCarga`:

- `RegistrosStageValidos` y `RegistrosStageRechazados` se **recalculan con `COUNT(*)`** desde las tablas (no se suman), por lo que un reproceso no infla los conteos.
- `Estado` pasa de `BRONZE_CARGADO` a `STAGE_COMPLETADO` (si el lote ya estaba en una etapa posterior, no se retrocede).
- `Observaciones` resume el cuadre `Bronze = Válidos + Rechazados` y el detalle por motivo, p. ej.: `Silver completado. Bronze=13, Válidos=9, Rechazados=4 (cuadre OK). Motivos: DUPLICADO_EN_LOTE=1, FECHA_INVALIDA=1, ID_CLIENTE_VACIO=1, NOMBRE_VACIO=1.`
- Si ocurre un error, la transacción se revierte, el lote queda en `ERROR` con el mensaje y el error se relanza.

### 3.6 Idempotencia en Silver

| Control | Efecto |
|---|---|
| Solo procesa lotes `BRONZE_CARGADO` (modo automático) | Un lote ya procesado no se vuelve a tomar. |
| `NOT EXISTS` por `(LoteCargaId, id_cliente)` al insertar en `stage.Cliente` | Reprocesar no duplica válidos ni choca con la restricción `UNIQUE`. |
| `NOT EXISTS` por `(LoteCargaId, RawId)` al insertar en `stage.ClienteRechazado` | Reprocesar no duplica rechazos. |
| Conteos recalculados, no acumulados | Los números de `etl.LoteCarga` siguen siendo correctos tras un reproceso. |
| Deduplicación determinista (`ORDER BY RawId`) | Cada ejecución elige siempre la misma fila como válida. |

---

## 4. Resultados esperados en Silver

| Lote | Archivo | Bronze | `stage.Cliente` | `stage.ClienteRechazado` | Rechazos |
|---|---|---:|---:|---:|---|
| 1 | `clientes_lote_inicial.csv` | 9 | 8 (`C001`–`C008`) | 1 | `C009` → `CORREO_INVALIDO` |
| 2 | `clientes_lote_posterior.csv` | 13 | 9 (`C001`–`C006`, `C008`, `C010`, `C011`) | 4 | `C011` dup → `DUPLICADO_EN_LOTE`; `C012` → `NOMBRE_VACIO`; `C013` → `FECHA_INVALIDA`; sin id → `ID_CLIENTE_VACIO` |
| Reproceso lote 2 | (mismo archivo) | 0 (`OMITIDO_DUPLICADO`) | sin cambios | sin cambios | — |

Ejemplos de limpieza visibles en `stage.Cliente`: `C007` (`Elena Gómez Arias`, `elena.gomez@correo.cr`, `Guanacaste`, `Oro`) y `C010` (`Mateo Chaves Alpízar`).

---

## 5. Paso a Gold

Gold lee **solo** de `stage.Cliente` del lote en curso (estado `STAGE_COMPLETADO`), usando `id_cliente` como clave de negocio. Allí se aplican las reglas SCD descritas en [`reglas-scd.md`](reglas-scd.md):

- `05_aplicar_scd0_scd1_scd2.sql`: SCD0 (`fecha_registro`), SCD1 (`correo`), SCD2 (`segmento`) → estado `GOLD_COMPLETADO`.
- `06_aplicar_scd3_scd4_scd6.sql`: SCD3 (`ciudad`), SCD4 (historial separado), SCD6 (híbrido) → estado `COMPLETADO`.
