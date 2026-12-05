# Resultados de la carga posterior (Lote 2) y del reproceso

Archivo: `data/source/clientes_lote_posterior.csv` · `LoteCargaId = 2` · `TipoLote = POSTERIOR`
Scripts ejecutados: `02` (`@LoteAEjecutar = 'POSTERIOR'`), `03`, `05`, `06` y `07`. Después, reproceso del mismo archivo (`02`, `03`, `05`, `06`, `07`).
Detalle de la corrida en [`logs/ejecuciones.md`](../logs/ejecuciones.md).

## 1. Control de lotes (`etl.LoteCarga`)

| LoteCargaId | NombreArchivo | TipoLote | Estado | Bronze | Válidos | Rechazados | Gold insertados | Gold actualizados |
|---|---|---|---|---|---|---|---|---|
| 1 | clientes_lote_inicial.csv | INICIAL | COMPLETADO | 9 | 8 | 1 | 24 | 0 |
| 2 | clientes_lote_posterior.csv | POSTERIOR | COMPLETADO | 13 | 9 | 4 | 16 | 19 |
| 3 | clientes_lote_posterior.csv | POSTERIOR | OMITIDO_DUPLICADO | 0 | 0 | 0 | 0 | 0 |

El LoteCargaId 3 es el intento de reproceso: quedó registrado con la observación *"Carga omitida por control de idempotencia: el archivo ya fue cargado en LoteCargaId = 2."* y no agregó filas en Bronze.

## 2. Cuadre entre capas

| Lote | Bronze | Stage válidos | Stage rechazados | Válidos + Rechazados | Cuadre |
|---|---|---|---|---|---|
| 1 | 9 | 8 | 1 | 9 | OK |
| 2 | 13 | 9 | 4 | 13 | OK |
| **Total** | **22** | **17** | **5** | **22** | OK |

## 3. Rechazos en Silver (Lote 2)

| RawId | id_cliente | nombre | correo | CodigoMotivo | MotivoRechazo |
|---|---|---|---|---|---|
| 19 | C011 | Camila Segura Mora | camila.duplicado@correo.cr | DUPLICADO_EN_LOTE | id_cliente C011 repetido en el mismo lote. Se conservó la primera aparición (RawId = 18). |
| 20 | C012 | (vacío) | sin.nombre@correo.cr | NOMBRE_VACIO | El campo nombre es obligatorio y viene nulo o vacío (id_cliente = C012). |
| 21 | C013 | Jorge Brenes León | jorge.brenes@correo.cr | FECHA_INVALIDA | Fecha no válida (formato esperado yyyy-mm-dd). fecha_registro = "fecha-invalida", fecha_actualizacion = "2026-03-15". |
| 22 | (vacío) | Cliente Sin ID | sin.id@correo.cr | ID_CLIENTE_VACIO | El campo id_cliente es obligatorio y viene nulo o vacío. |

## 4. Demostración de cada SCD

### SCD0 · C001 · `fecha_registro`

| Tabla | Dato | Valor |
|---|---|---|
| `gold.DimCliente` | fecha_registro | **2024-01-15** (sin cambio) |
| `stage.Cliente` (Lote 2) | fecha_registro recibida | 2023-12-01 |
| `gold.AuditoriaSCD0` | LoteCargaId / ValorOriginal / ValorRecibido | 2 / 2024-01-15 / 2023-12-01 |
| `gold.AuditoriaSCD0` | Observacion | Intento de cambio sobre atributo SCD0 fecha_registro rechazado: se conserva 2024-01-15 y se ignora el valor recibido 2023-12-01. |

### SCD1 · C002 · `correo`

| Origen | Correo |
|---|---|
| `stage.Cliente` Lote 1 | carlos.rojas@correomal.cr |
| `stage.Cliente` Lote 2 | carlos.rojas@empresa.cr |
| `gold.DimCliente` (1 sola fila) | **carlos.rojas@empresa.cr** |

En Gold no queda rastro del correo anterior: se sobrescribió.

### SCD2 · C003 · `segmento` (`gold.DimClienteSCD2`)

| ClienteSCD2Key | segmento | FechaInicio | FechaFin | EsActual | LoteCargaId |
|---|---|---|---|---|---|
| 3 | Bronce | 2026-03-01 | 2026-03-14 | 0 | 1 |
| 9 | Oro | 2026-03-15 | NULL | 1 | 2 |

Consulta histórica por fecha (`FechaInicio <= @Fecha AND (FechaFin IS NULL OR FechaFin >= @Fecha)`):

| Fecha consultada | Segmento de C003 |
|---|---|
| 2026-03-05 | Bronce |
| 2026-03-14 | Bronce |
| 2026-03-15 | Oro |
| 2026-03-20 | Oro |

### SCD3 · C004 · `ciudad` (`gold.DimCliente`)

| id_cliente | ciudad_actual | ciudad_anterior |
|---|---|---|
| C004 | San José | Heredia |

### SCD4 · C005 · `ciudad` y `segmento`

Estado actual en `gold.DimCliente`:

| id_cliente | ciudad_actual | segmento |
|---|---|---|
| C005 | Alajuela | Oro |

Historial separado en `gold.HistClienteSCD4`:

| id_cliente | ciudad_anterior | ciudad_nueva | segmento_anterior | segmento_nuevo | FechaCambio | LoteCargaId |
|---|---|---|---|---|---|---|
| C005 | Puntarenas | Alajuela | Plata | Oro | 2026-03-15 | 2 |

La tabla histórica también registró los otros clientes que cambiaron ciudad o segmento en el Lote 2 (la regla es "cambia ciudad **o** segmento"):

| HistClienteSCD4Id | id_cliente | ciudad_anterior → ciudad_nueva | segmento_anterior → segmento_nuevo |
|---|---|---|---|
| 1 | C003 | Cartago → Cartago | Bronce → Oro |
| 2 | C004 | Heredia → San José | Plata → Plata |
| 3 | C005 | Puntarenas → Alajuela | Plata → Oro |
| 4 | C006 | Limón → Heredia | Estándar → VIP |

### SCD6 · C006 · híbrido (`gold.DimClienteSCD6`)

| ClienteSCD6Key | segmento_historico | segmento_actual | correo_actual | ciudad_actual | ciudad_anterior | FechaInicio | FechaFin | EsActual |
|---|---|---|---|---|---|---|---|---|
| 6 | Estándar | VIP | diego.navarro@nuevo.cr | Heredia | NULL | 2026-03-01 | 2026-03-14 | 0 |
| 11 | VIP | VIP | diego.navarro@nuevo.cr | Heredia | Limón | 2026-03-15 | NULL | 1 |

- **Tipo 2:** `segmento_historico` conserva Estándar en la versión cerrada y VIP en la vigente.
- **Tipo 1:** `segmento_actual`, `correo_actual` y `ciudad_actual` se propagaron también a la versión cerrada.
- **Tipo 3:** la versión vigente guarda `ciudad_anterior = Limón`.

## 5. Clientes nuevos y sin cambios

| id_cliente | Caso | Filas DimCliente | Versiones SCD2 | Versiones SCD6 | Filas HistSCD4 | Observación |
|---|---|---|---|---|---|---|
| C007 | Limpieza (Lote 1) | 1 | 1 | 1 | 0 | `[Elena Gómez Arias]`, `elena.gomez@correo.cr` |
| C008 | Sin cambios de negocio | 1 | 1 | 1 | 0 | No se crearon versiones falsas; `fecha_actualizacion` en Gold se mantiene en 2026-03-01 |
| C010 | Nuevo | 1 | 1 | 1 | 0 | Nombre limpio: `[Mateo Chaves Alpízar]` |
| C011 | Nuevo con duplicado | 1 | 1 | 1 | 0 | Entró la primera aparición (`camila.segura@correo.cr`); la segunda quedó rechazada |

## 6. Gold después del Lote 2

### `gold.DimCliente` (10 clientes)

| ClienteKey | id_cliente | correo | ciudad_actual | ciudad_anterior | segmento | fecha_registro | fecha_actualizacion | LoteCargaIdUltimo |
|---|---|---|---|---|---|---|---|---|
| 1 | C001 | ana.morales@correo.cr | San José | NULL | Estándar | 2024-01-15 | 2026-03-01 | 1 |
| 2 | C002 | carlos.rojas@empresa.cr | Alajuela | NULL | Estándar | 2024-02-20 | 2026-03-15 | 2 |
| 3 | C003 | maria.fernandez@correo.cr | Cartago | NULL | Oro | 2024-03-10 | 2026-03-15 | 2 |
| 4 | C004 | luis.castro@correo.cr | San José | Heredia | Plata | 2024-04-05 | 2026-03-15 | 2 |
| 5 | C005 | sofia.herrera@correo.cr | Alajuela | Puntarenas | Oro | 2024-05-12 | 2026-03-15 | 2 |
| 6 | C006 | diego.navarro@nuevo.cr | Heredia | Limón | VIP | 2024-06-18 | 2026-03-15 | 2 |
| 7 | C007 | elena.gomez@correo.cr | Guanacaste | NULL | Oro | 2024-07-22 | 2026-03-01 | 1 |
| 8 | C008 | andres.ramirez@correo.cr | San José | NULL | Oro | 2024-08-30 | 2026-03-01 | 1 |
| 9 | C010 | mateo.chaves@correo.cr | Cartago | NULL | Bronce | 2026-03-15 | 2026-03-15 | 2 |
| 10 | C011 | camila.segura@correo.cr | Heredia | NULL | Plata | 2026-03-15 | 2026-03-15 | 2 |

### Totales por tabla

| Tabla | Filas | Clientes distintos | Versiones vigentes |
|---|---|---|---|
| `gold.DimCliente` | 10 | 10 | 10 |
| `gold.DimClienteSCD2` | 13 | 10 | 10 |
| `gold.DimClienteSCD6` | 13 | 10 | 10 |
| `gold.HistClienteSCD4` | 4 | 4 | — |
| `gold.AuditoriaSCD0` | 1 | 1 | — |

Clientes con más de una versión vigente: **0** en `DimClienteSCD2` y **0** en `DimClienteSCD6`. Versiones con vigencias incoherentes: **0**.

## 7. Prueba de reproceso del Lote 2

| Script | Resultado |
|---|---|
| 02 | Archivo ya cargado: se registró el LoteCargaId 3 como `OMITIDO_DUPLICADO` y Bronze siguió en 22 filas |
| 03 | No hay lotes `BRONZE_CARGADO` pendientes: nada que hacer |
| 05 | No hay lotes `STAGE_COMPLETADO` pendientes: nada que hacer |
| 06 | No hay lotes `GOLD_COMPLETADO` pendientes: nada que hacer |

Todas las tablas tienen exactamente las mismas filas y los mismos checksums antes y después del reproceso (ver [`evidencias/08_reproceso_conteos_antes_y_despues.txt`](evidencias/08_reproceso_conteos_antes_y_despues.txt)).

## 8. Resumen automático de `07_consultas_verificacion.sql`

| # | Prueba | Esperado | Obtenido | Resultado |
|---|---|---|---|---|
| 1 | Lote 1: Bronze = 9 | 9 | 9 | PASA |
| 2 | Lote 1: válidos en stage = 8 | 8 | 8 | PASA |
| 3 | Lote 1: rechazado C009 por CORREO_INVALIDO | CORREO_INVALIDO | CORREO_INVALIDO | PASA |
| 4 | C007 limpio (correo en minúsculas sin espacios) | elena.gomez@correo.cr | elena.gomez@correo.cr | PASA |
| 5 | C001 fecha_registro intacta (SCD0) | 2024-01-15 | 2024-01-15 | PASA |
| 6 | Clientes con más de 1 vigente en SCD2 | 0 | 0 | PASA |
| 7 | Clientes con más de 1 vigente en SCD6 | 0 | 0 | PASA |
| 20 | Bronze acumulado = 22 (9 + 13) | 22 | 22 | PASA |
| 21 | Lote 2: válidos en stage = 9 | 9 | 9 | PASA |
| 22 | Lote 2: rechazados en stage = 4 | 4 | 4 | PASA |
| 23 | SCD0: intento de C001 auditado (valor recibido) | 2023-12-01 | 2023-12-01 | PASA |
| 24 | SCD1: correo de C002 | carlos.rojas@empresa.cr | carlos.rojas@empresa.cr | PASA |
| 25 | SCD2: versiones de C003 | 2 | 2 | PASA |
| 26 | SCD2: segmento de C003 el 2026-03-05 | Bronce | Bronce | PASA |
| 27 | SCD2: segmento vigente de C003 | Oro | Oro | PASA |
| 28 | SCD3: C004 ciudad_actual / ciudad_anterior | San José / Heredia | San José / Heredia | PASA |
| 29 | SCD4: C005 estado actual | Alajuela / Oro | Alajuela / Oro | PASA |
| 30 | SCD4: C005 historial separado | Puntarenas->Alajuela, Plata->Oro | Puntarenas->Alajuela, Plata->Oro | PASA |
| 31 | SCD6: versiones de C006 | 2 | 2 | PASA |
| 32 | SCD6: filas de C006 con segmento_actual = VIP | 2 | 2 | PASA |
| 33 | SCD6: C006 vigente ciudad_actual / ciudad_anterior | Heredia / Limón | Heredia / Limón | PASA |
| 34 | C008 sin versiones falsas (SCD2 + SCD6 + HistSCD4) | 1 + 1 + 0 | 1 + 1 + 0 | PASA |
| 35 | C010 y C011 insertados en DimCliente | 2 | 2 | PASA |
| 36 | C011: correo de la primera aparición | camila.segura@correo.cr | camila.segura@correo.cr | PASA |
| 37 | DimCliente: 10 clientes | 10 | 10 | PASA |
| 38 | DimClienteSCD2: 13 filas (10 vigentes + 3 cerradas) | 13 | 13 | PASA |
| 39 | DimClienteSCD6: 13 filas (10 vigentes + 3 cerradas) | 13 | 13 | PASA |
| 40 | Cada archivo cargado una sola vez en Bronze | 1 | 1 | PASA |

**28 de 28 pruebas PASA**, tanto después del Lote 2 como después del reproceso.

## 9. Evidencias

| Archivo | Contenido |
|---|---|
| [`evidencias/04_carga_posterior_salida_scripts_02_a_06.txt`](evidencias/04_carga_posterior_salida_scripts_02_a_06.txt) | Mensajes y consultas de cierre de los scripts 02 a 06 para el Lote 2 |
| [`evidencias/05_carga_posterior_consultas_07.txt`](evidencias/05_carga_posterior_consultas_07.txt) | Resultado completo del script 07 después del Lote 2 |
| [`evidencias/06_carga_posterior_tablas_gold.txt`](evidencias/06_carga_posterior_tablas_gold.txt) | Contenido de las tablas Gold y de `stage.Cliente` después del Lote 2 |
| [`evidencias/07_reproceso_salida_scripts_02_a_06.txt`](evidencias/07_reproceso_salida_scripts_02_a_06.txt) | Mensajes de idempotencia del reproceso |
| [`evidencias/08_reproceso_conteos_antes_y_despues.txt`](evidencias/08_reproceso_conteos_antes_y_despues.txt) | Conteos y checksums antes y después del reproceso |
| [`evidencias/09_reproceso_consultas_07.txt`](evidencias/09_reproceso_consultas_07.txt) | Resultado completo del script 07 después del reproceso |
