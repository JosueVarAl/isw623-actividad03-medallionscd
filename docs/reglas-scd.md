# Reglas de Dimensiones Lentamente Cambiantes (SCD) — Actividad 03

Este documento detalla las seis estrategias de **Dimensiones Lentamente Cambiantes (SCD)** aplicadas en la capa **Gold** (`04_crear_dimensiones_gold.sql`, `05_aplicar_scd0_scd1_scd2.sql` y `06_aplicar_scd3_scd4_scd6.sql`), la distinción entre clave de negocio y clave sustituta, el manejo de vigencias, las decisiones de diseño e idempotencia, y el comportamiento observado con los casos de prueba (`C001`–`C008`, `C010`, `C011`).

> Responsable de este documento y del script `sql/06_aplicar_scd3_scd4_scd6.sql`: **Integrante 4**.

---

## 1. Tabla comparativa de estrategias SCD implementadas

| Método | Nombre | Comportamiento | Tabla(s) en `gold` | Script | Atributo(s) evaluados | ¿Conserva historial? | Caso de prueba |
|---|---|---|---|---|---|---|---|
| **SCD0** | Fijo / Inmutable | El valor cargado inicialmente nunca se sobrescribe; si la fuente intenta cambiarlo, se ignora el cambio y se registra en auditoría. | `gold.DimCliente`, `gold.AuditoriaSCD0` | `05` | `fecha_registro` | No cambia (registra intento en auditoría) | `C001` |
| **SCD1** | Sobrescritura | El valor nuevo reemplaza directamente al anterior sin dejar rastro histórico. | `gold.DimCliente` | `05` | `correo`, `nombre` | No | `C002` |
| **SCD2** | Nueva fila con vigencia | Al cambiar el atributo rastreado, se cierra la versión vigente (`FechaFin`, `EsActual = 0`) y se inserta una nueva fila (`EsActual = 1`). | `gold.DimClienteSCD2` | `05` | `segmento` | Completo (todas las versiones en la misma dimensión) | `C003` |
| **SCD3** | Columna de valor anterior | Mantiene una sola fila por cliente con el valor actual y el valor inmediatamente anterior en columnas separadas. | `gold.DimCliente` | `06` | `ciudad_actual`, `ciudad_anterior` | Parcial (solo el cambio previo inmediato) | `C004` |
| **SCD4** | Tabla histórica separada | La dimensión principal conserva únicamente el estado actual y una tabla histórica independiente registra cada cambio. | `gold.DimCliente`, `gold.HistClienteSCD4` | `06` | `ciudad`, `segmento` | Completo (en tabla separada `HistClienteSCD4`) | `C005` |
| **SCD6** | Híbrido (1 + 2 + 3) | Combina versiones SCD2 (`segmento_historico`, vigencias), propagación SCD1 (`segmento_actual`, `correo_actual`, `ciudad_actual` en todas las versiones) y atributo previo SCD3 (`ciudad_anterior`). | `gold.DimClienteSCD6` | `06` | `segmento`, `ciudad`, `correo`, `nombre` | Completo + vista actual propagada + valor previo de ciudad | `C006` |

---

## 2. Clave de negocio vs. clave sustituta

En el modelo dimensional de `gold` se separan explícitamente ambas claves:

| Concepto | Columna(s) | Propósito en el proyecto |
|---|---|---|
| **Clave de negocio (*Natural / Business Key*)** | `id_cliente` (`VARCHAR(20)`) | Identifica al cliente en el sistema origen y en Silver (`stage.Cliente`). Puede repetirse múltiples veces en `gold.DimClienteSCD2` y `gold.DimClienteSCD6` (una vez por cada versión histórica del cliente). En `gold.DimCliente` es `UNIQUE` porque solo existe una fila actual por cliente. |
| **Clave sustituta (*Surrogate Key*)** | `ClienteKey` (`gold.DimCliente`), `ClienteSCD2Key` (`gold.DimClienteSCD2`), `ClienteSCD6Key` (`gold.DimClienteSCD6`) | Identificador `INT IDENTITY(1,1)` generado por la capa Gold. Cada versión histórica en SCD2 o SCD6 recibe una clave sustituta única e irrepetible, indispensable para que futuras tablas de hechos puedan apuntar a la versión exacta vigente cuando ocurrió una transacción. |

En `gold.HistClienteSCD4` se almacena tanto `ClienteKey` (clave foránea hacia `gold.DimCliente`) como `id_cliente` para facilitar las consultas de trazabilidad sin perder integridad referencial.

---

## 3. Manejo de vigencias (SCD2 y SCD6)

Las tablas versionadas (`gold.DimClienteSCD2` y `gold.DimClienteSCD6`) siguen exactamente la misma convención de intervalos cerrados-abiertos:

- **Versión vigente (`EsActual = 1`):**
  - `FechaInicio = s.fecha_actualizacion` (fecha del lote en que nació esa versión).
  - `FechaFin = NULL`.
  - Garantizada única por cliente mediante los índices filtrados únicos `UX_DimClienteSCD2_Actual` y `UX_DimClienteSCD6_Actual` (`WHERE EsActual = 1`).
- **Versión cerrada (`EsActual = 0`):**
  - Al producirse un cambio en `segmento` en un lote posterior, la fila vigente previa se cierra con `FechaFin = DATEADD(DAY, -1, s.fecha_actualizacion)` y `EsActual = 0`.
  - Ejemplo con Lote 1 (`2026-03-01`) y Lote 2 (`2026-03-15`): la versión inicial queda vigente del `2026-03-01` al `2026-03-14`, y la nueva versión inicia el `2026-03-15` con `FechaFin = NULL`. Así no hay traslapes ni huecos entre fechas.
- **Consulta histórica *point-in-time*:**
  Para obtener la versión vigente de un cliente en una fecha `@Fecha` cualquiera:
  ```sql
  SELECT id_cliente, segmento, FechaInicio, FechaFin
  FROM gold.DimClienteSCD2
  WHERE id_cliente = 'C003'
    AND FechaInicio <= @Fecha
    AND (FechaFin IS NULL OR FechaFin >= @Fecha);
  ```

---

## 4. Decisiones de diseño y orden de ejecución

### 4.1 Coordinación entre los scripts `05` y `06`

1. **`05_aplicar_scd0_scd1_scd2.sql` (`GOLD_COMPLETADO`):**
   - Inserta clientes nuevos en `gold.DimCliente` (`ciudad_anterior = NULL`) y `gold.DimClienteSCD2`.
   - Aplica **SCD0** (`fecha_registro` inmutable + alerta en `gold.AuditoriaSCD0`) y **SCD1** (`correo`, `nombre` en `gold.DimCliente`).
   - Aplica **SCD2** sobre `segmento` en `gold.DimClienteSCD2`.
   - **No modifica** `ciudad_actual`, `ciudad_anterior` ni `segmento` de clientes existentes en `gold.DimCliente`, preservando el estado previo para que el script `06` pueda detectarlo.
2. **`06_aplicar_scd3_scd4_scd6.sql` (`COMPLETADO`):**
   - Lee únicamente lotes en estado `GOLD_COMPLETADO` en orden ascendente de `LoteCargaId`.
   - **Orden obligatorio SCD4 → SCD3:** Primero inserta en `gold.HistClienteSCD4` leyendo `d.ciudad_actual` y `d.segmento` de `gold.DimCliente` **antes** de actualizarlos; inmediatamente después actualiza `ciudad_anterior`, `ciudad_actual` y `segmento` en `gold.DimCliente`. Si se actualizara `DimCliente` primero, se perdería el valor anterior necesario para `HistClienteSCD4`.
   - **Orden obligatorio en SCD6:**
     1. Capturar `ciudad_actual` y `ciudad_anterior` actuales en `#CambiosSegSCD6` para clientes cuyo `segmento_historico <> l.segmento`.
     2. Cerrar la versión vigente (`EsActual = 0`, `FechaFin = DATEADD(DAY, -1, fecha_actualizacion)`). Esto debe ocurrir **antes** de insertar la nueva fila `EsActual = 1` para no violar el índice filtrado único `UX_DimClienteSCD6_Actual`.
     3. Insertar las nuevas filas vigentes (clientes nuevos con `ciudad_anterior = NULL` y clientes con cambio de segmento conservando `ciudad_anterior` si la ciudad también cambió). `fecha_registro` se toma desde `gold.DimCliente` para respetar SCD0 en todas las tablas.
     4. Si un cliente cambió `correo`, `ciudad` o `nombre` **sin cambiar `segmento`** (`C002`, `C004`), actualizar en sitio la fila `EsActual = 1` sin generar una versión falsa.
     5. **Propagación SCD1 en SCD6:** Actualizar `segmento_actual`, `correo_actual`, `ciudad_actual` y `nombre` en todas las filas históricas (`EsActual = 0`) de los clientes del lote, manteniendo intacto `segmento_historico` en cada versión cerrada.

### 4.2 Evitar versiones falsas ante cargas sin cambios (`C008`)

Cuando un cliente reaparece en un lote posterior solo con una nueva `fecha_actualizacion` (`C008` pasa de `2026-03-01` a `2026-03-15` sin cambios en atributos de negocio), las condiciones `WHERE` comparan explícitamente los atributos de negocio (`<>`). En consecuencia:
- No se crean filas nuevas en `DimClienteSCD2` ni `DimClienteSCD6`.
- No se inserta en `HistClienteSCD4`.
- No se sobrescribe `ciudad_anterior` en `DimCliente` ni en `DimClienteSCD6`.

### 4.3 Controles de idempotencia en Gold (`05` y `06`)

| Control | Efecto al reprocesar |
|---|---|
| Máquina de estados en `etl.LoteCarga` | `05` solo procesa `STAGE_COMPLETADO` y `06` solo `GOLD_COMPLETADO`. Un lote ya en `COMPLETADO` o en `OMITIDO_DUPLICADO` / `ERROR` se omite sin tocar Gold ni inflar conteos. |
| `NOT EXISTS` + restricciones `UNIQUE` | `UQ_gold_AuditoriaSCD0_Lote_IdCliente` y `UQ_gold_HistClienteSCD4_Lote_IdCliente` impiden duplicar alertas SCD0 o registros históricos SCD4 para un mismo `(LoteCargaId, id_cliente)`. |
| Índices filtrados únicos | `UX_DimClienteSCD2_Actual` y `UX_DimClienteSCD6_Actual` (`WHERE EsActual = 1`) garantizan a nivel de motor que nunca existan dos versiones activas simultáneas para el mismo `id_cliente`. |
| Transacción explícita + `XACT_ABORT ON` | Si ocurre un fallo en medio de la ejecución de `06`, toda la transacción se revierte (`ROLLBACK TRAN`) y el lote queda marcado como `ERROR` en `etl.LoteCarga`. |

---

## 5. Casos de prueba verificados (`C001`–`C008`, `C010`, `C011`)

### 5.1 Resumen por caso de estudio

| `id_cliente` | Método demostrado | Estado inicial (Lote 1 — `2026-03-01`) | Dato entrante (Lote 2 — `2026-03-15`) | Resultado final esperado en Gold |
|---|---|---|---|---|
| **`C001`** | **SCD0** | `fecha_registro = 2024-01-15` | `fecha_registro = 2023-12-01` | `gold.DimCliente.fecha_registro` permanece **`2024-01-15`** (y se propaga así a SCD2/SCD6). `gold.AuditoriaSCD0` registra `ValorOriginal = 2024-01-15`, `ValorRecibido = 2023-12-01`. |
| **`C002`** | **SCD1** | `correo = carlos.rojas@correomal.cr` | `correo = carlos.rojas@empresa.cr` | Sobrescrito en `gold.DimCliente`, `DimClienteSCD2` y `DimClienteSCD6` (`correo_actual`) sin generar historial ni nueva versión. |
| **`C003`** | **SCD2** | `segmento = Bronce` | `segmento = Oro` | En `DimClienteSCD2` y `DimClienteSCD6`: versión `Bronce` cerrada (`FechaFin = 2026-03-14`, `EsActual = 0`) y nueva versión `Oro` (`FechaInicio = 2026-03-15`, `FechaFin = NULL`, `EsActual = 1`). Además `DimCliente.segmento = Oro` y `HistClienteSCD4` registra `Bronce → Oro`. |
| **`C004`** | **SCD3** | `ciudad = Heredia` | `ciudad = San José` | En `gold.DimCliente` y `gold.DimClienteSCD6`: `ciudad_actual = 'San José'`, `ciudad_anterior = 'Heredia'`, sin crear nueva versión en SCD2/SCD6. `HistClienteSCD4` registra `Heredia → San José`. |
| **`C005`** | **SCD4** | `ciudad = Puntarenas`, `segmento = Plata` | `ciudad = Alajuela`, `segmento = Oro` | `gold.DimCliente` conserva el estado actual (`Alajuela`, `ciudad_anterior = Puntarenas`, `Oro`) y `gold.HistClienteSCD4` guarda una fila separada (`Puntarenas → Alajuela`, `Plata → Oro`, `FechaCambio = 2026-03-15`). También versiona en SCD2 y SCD6 por cambio de `segmento`. |
| **`C006`** | **SCD6** | `correo = diego.navarro@correo.cr`, `ciudad = Limón`, `segmento = Estándar` | `correo = diego.navarro@nuevo.cr`, `ciudad = Heredia`, `segmento = VIP` | `gold.DimClienteSCD6` queda con **2 filas**: la histórica (`segmento_historico = 'Estándar'`, `FechaFin = 2026-03-14`, `EsActual = 0`, con `segmento_actual = 'VIP'`, `ciudad_actual = 'Heredia'` y `correo_actual = 'diego.navarro@nuevo.cr'` propagados) y la vigente (`segmento_historico = 'VIP'`, `segmento_actual = 'VIP'`, `ciudad_actual = 'Heredia'`, `ciudad_anterior = 'Limón'`, `correo_actual = 'diego.navarro@nuevo.cr'`, `FechaInicio = 2026-03-15`, `EsActual = 1`). |
| **`C007`** | Carga inicial limpia | `Guanacaste`, `Oro`, correo normalizado | *(no viene en Lote 2)* | Permanece sin cambios con 1 fila en `DimCliente`, `DimClienteSCD2` y `DimClienteSCD6`. |
| **`C008`** | Sin cambios de negocio | `San José`, `Oro`, `2026-03-01` | Mismos atributos, `fecha_actualizacion = 2026-03-15` | **Sin versiones falsas**: conserva 1 única fila en `DimClienteSCD2` y `DimClienteSCD6`, y 0 registros en `HistClienteSCD4`. |
| **`C010`, `C011`** | Clientes nuevos en Lote 2 | *(no existían)* | Ingresan en Lote 2 | Insertados como vigentes (`EsActual = 1`, `FechaInicio = 2026-03-15`, `ciudad_anterior = NULL`) en `DimCliente`, `DimClienteSCD2` y `DimClienteSCD6`. |

### 5.2 Conteos esperados en Gold tras Lote 1 y Lote 2

| Tabla | Tras Lote 1 (`INICIAL`) | Tras Lote 2 (`POSTERIOR`) | Tras reproceso Lote 2 (`OMITIDO_DUPLICADO`) |
|---|---:|---:|---:|
| `gold.DimCliente` | 8 | 10 | 10 *(sin cambios)* |
| `gold.AuditoriaSCD0` | 0 | 1 (`C001`) | 1 *(sin cambios)* |
| `gold.DimClienteSCD2` | 8 *(8 vigentes)* | 13 *(10 vigentes + 3 cerradas)* | 13 *(sin cambios)* |
| `gold.HistClienteSCD4` | 0 | 4 (`C003`–`C006`) | 4 *(sin cambios)* |
| `gold.DimClienteSCD6` | 8 *(8 vigentes)* | 13 *(10 vigentes + 3 cerradas)* | 13 *(sin cambios)* |
