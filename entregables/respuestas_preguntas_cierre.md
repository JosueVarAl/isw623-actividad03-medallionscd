# Respuestas a las preguntas de cierre

Respuestas apoyadas en los datos reales de la corrida (ver `resultados_carga_posterior.md`) y en el código de los scripts `02` a `07`.

---

## 1. ¿Qué información se perdería si todos los atributos se trataran como SCD1?

SCD1 sobrescribe el valor y no guarda nada del anterior. Si todo fuera SCD1 se perdería:

| Se perdería | Ejemplo en nuestros datos | Dónde lo conservamos hoy |
|---|---|---|
| El valor anterior de los atributos con historia | C003 era **Bronce** hasta el 2026-03-14; con SCD1 solo quedaría **Oro** | `gold.DimClienteSCD2` (dos versiones) |
| Las fechas de vigencia: desde cuándo y hasta cuándo valió cada valor | No se podría responder "¿qué segmento tenía C003 el 2026-03-05?" | `FechaInicio` / `FechaFin` / `EsActual` |
| El valor previo inmediato | No sabríamos que C004 vivía en **Heredia** antes de **San José** | `ciudad_anterior` en `gold.DimCliente` (SCD3) |
| La bitácora de cambios | No quedaría registro de que C005 pasó de Puntarenas/Plata a Alajuela/Oro el 2026-03-15 | `gold.HistClienteSCD4` |
| La protección de datos que no deben cambiar | El `fecha_registro` de C001 se cambiaría a 2023-12-01 sin aviso | SCD0 + `gold.AuditoriaSCD0` |

Consecuencia práctica: los reportes históricos cambiarían de resultado cada vez que se carga un lote. Por ejemplo, las ventas de marzo de C003 se contarían como ventas de un cliente Oro aunque en ese momento era Bronce.

SCD1 sí tiene sentido para **correcciones** donde el valor viejo era un error y no tiene valor histórico, como el correo mal escrito de C002 (`correomal.cr` → `empresa.cr`).

---

## 2. ¿Qué consulta permitiría conocer el segmento de un cliente en una fecha pasada?

Se busca en la dimensión SCD2 la versión cuya vigencia contiene la fecha:

```sql
DECLARE @Fecha DATE = '2026-03-05';

SELECT id_cliente, segmento, FechaInicio, FechaFin
FROM gold.DimClienteSCD2
WHERE id_cliente = 'C003'
  AND FechaInicio <= @Fecha
  AND (FechaFin IS NULL OR FechaFin >= @Fecha);
```

Resultado: **Bronce** (versión 2026-03-01 a 2026-03-14). Con `@Fecha = '2026-03-20'` devuelve **Oro**.

Por qué funciona:
- Cada versión tiene un rango `[FechaInicio, FechaFin]` y los rangos no se traslapan: al cerrar una versión se pone `FechaFin = día anterior al cambio` (2026-03-14) y la nueva empieza el día del cambio (2026-03-15).
- La versión vigente tiene `FechaFin = NULL`, por eso la condición `FechaFin IS NULL OR ...`.
- Siempre devuelve como máximo una fila por cliente y fecha.

La misma consulta sirve sobre `gold.DimClienteSCD6` usando `segmento_historico`. No sirve sobre `gold.DimCliente`, porque esa tabla solo tiene el valor actual.

---

## 3. ¿Qué diferencia hay entre conservar versiones en la dimensión (SCD2) y guardar cambios en una tabla histórica separada (SCD4)?

| Aspecto | SCD2 · `gold.DimClienteSCD2` | SCD4 · `gold.DimCliente` + `gold.HistClienteSCD4` |
|---|---|---|
| Dónde vive la historia | En la misma dimensión: una fila por versión | En otra tabla; la dimensión solo tiene el estado actual |
| Filas por cliente | Varias (C003 tiene 2) | Una en la dimensión (C005 tiene 1) + una por cambio en el historial |
| Clave | Clave sustituta por versión (`ClienteSCD2Key`) | Una sola `ClienteKey`, referenciada desde el historial |
| Consultar el estado actual | Hay que filtrar `WHERE EsActual = 1` | Directo, la dimensión ya es el estado actual |
| Consultar el pasado | Directo, con el rango de fechas | Hay que ir a la tabla histórica |
| Relación con hechos | Cada hecho apunta a la versión vigente en su fecha, así el reporte histórico sale solo | Los hechos apuntan al cliente actual; el pasado se reconstruye con el historial |
| Tamaño de la dimensión | Crece con cada cambio | Se mantiene pequeña |
| Cuándo conviene | Cuando los análisis necesitan "cómo era en ese momento" | Cuando casi siempre se consulta el estado actual y los cambios son frecuentes o solo se necesitan como auditoría |

En nuestros datos: C003 en SCD2 tiene dos filas (Bronce cerrada y Oro vigente). C005 en SCD4 tiene una sola fila en `DimCliente` (Alajuela/Oro) y una fila en `HistClienteSCD4` con el antes y el después (Puntarenas/Plata → Alajuela/Oro).

---

## 4. ¿Qué controles evitan volver a cargar dos veces el mismo lote?

Hay controles en cada capa, así que aunque uno fallara, los demás impiden duplicar:

| Capa | Control | Dónde | Qué evita |
|---|---|---|---|
| Control | `etl.LoteCarga` registra cada archivo con su estado | `01` | Saber qué se cargó, cuándo y con qué resultado |
| Bronze | Si el `NombreArchivo` ya tiene un lote en estado `BRONZE_CARGADO`, `STAGE_COMPLETADO`, `GOLD_COMPLETADO` o `COMPLETADO`, no se ejecuta el `BULK INSERT` y se registra un lote `OMITIDO_DUPLICADO` | `02` (`etl.usp_CargarArchivoABronze`) | Que el mismo CSV entre dos veces a `bronze.ClienteRaw` |
| Bronze | La inserción a Bronze y el cambio de estado van en una transacción; si falla, el lote queda `ERROR` | `02` | Lotes a medio cargar que parezcan completos |
| Silver | Cada script solo procesa lotes en su estado de entrada (`BRONZE_CARGADO` → `STAGE_COMPLETADO` → `GOLD_COMPLETADO` → `COMPLETADO`) e ignora `OMITIDO_DUPLICADO` y `ERROR` | `03`, `05`, `06` | Reaplicar un lote ya procesado |
| Silver | `UNIQUE (LoteCargaId, id_cliente)` en `stage.Cliente` y `UNIQUE (LoteCargaId, RawId)` en `stage.ClienteRechazado`, más `NOT EXISTS` antes de insertar | `01`, `03` | Duplicar filas válidas o rechazos |
| Silver | `ROW_NUMBER()` por `id_cliente` dentro del lote; la repetición va a rechazos como `DUPLICADO_EN_LOTE` | `03` | Que un cliente repetido en el mismo archivo (C011) entre dos veces |
| Gold | `NOT EXISTS` y comparaciones `<>` antes de insertar o actualizar | `05`, `06` | Crear versiones o historial sin un cambio real (C008) |
| Gold | `UNIQUE (LoteCargaId, id_cliente)` en `gold.AuditoriaSCD0` y `gold.HistClienteSCD4` | `04` | Duplicar alertas o historial al reprocesar |
| Gold | Índices únicos filtrados `WHERE EsActual = 1` en `DimClienteSCD2` y `DimClienteSCD6` | `04` | Que un cliente tenga dos versiones vigentes; si algo lo intentara, SQL Server lanza error |

Prueba realizada: al volver a ejecutar el Lote 2 se registró el LoteCargaId 3 como `OMITIDO_DUPLICADO`, los scripts 03, 05 y 06 respondieron "nada que hacer", Bronze siguió en 22 filas y todas las tablas quedaron con los mismos conteos y checksums.

Un detalle para mencionar si preguntan: el control de `02` es por **nombre de archivo**. Si llegara el mismo contenido con otro nombre, Bronze lo aceptaría como un lote nuevo. Una mejora sería guardar un hash del contenido del archivo (por ejemplo con `HASHBYTES`) y compararlo además del nombre.
