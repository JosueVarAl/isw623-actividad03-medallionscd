# Evidencias

Salidas exportadas en texto de la corrida completa registrada en [`logs/ejecuciones.md`](../../logs/ejecuciones.md). Cada archivo contiene lo que devolvió SQL Server al ejecutar los scripts: mensajes (`PRINT`) y resultados de las consultas, con columnas separadas por `|`.

| Archivo | Fase | Contenido |
|---|---|---|
| `01_carga_inicial_salida_scripts_02_a_06.txt` | Lote 1 | Salida de los scripts 02, 03, 04, 05 y 06 |
| `02_carga_inicial_consultas_07.txt` | Lote 1 | Salida completa de `07_consultas_verificacion.sql` (12/12 PASA) |
| `03_carga_inicial_tablas_gold.txt` | Lote 1 | Contenido de `gold.*` y `stage.Cliente` |
| `04_carga_posterior_salida_scripts_02_a_06.txt` | Lote 2 | Salida de los scripts 02, 03, 05 y 06 |
| `05_carga_posterior_consultas_07.txt` | Lote 2 | Salida completa de `07_consultas_verificacion.sql` (28/28 PASA) |
| `06_carga_posterior_tablas_gold.txt` | Lote 2 | Contenido de `gold.*` y `stage.Cliente` |
| `07_reproceso_salida_scripts_02_a_06.txt` | Reproceso | Mensajes de idempotencia de 02, 03, 05 y 06 |
| `08_reproceso_conteos_antes_y_despues.txt` | Reproceso | Conteos por tabla y checksums antes y después |
| `09_reproceso_consultas_07.txt` | Reproceso | Salida completa de `07_consultas_verificacion.sql` (28/28 PASA) |

Las fechas de `etl.LoteCarga` están en UTC porque los scripts usan `SYSUTCDATETIME()`.
