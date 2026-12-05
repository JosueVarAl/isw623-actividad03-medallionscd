# Actividad 03: ETL con Arquitectura Medallion y Dimensiones Lentamente Cambiantes (SCD)

Laboratorio práctico colaborativo del curso **ISW-623 (Bases de Datos Avanzadas)** implementado en **Microsoft SQL Server (T-SQL)**.

El proyecto implementa un flujo ETL con arquitectura Medallion (**Bronze → Silver (`stage`) → Gold**) más un esquema de control (**`etl`**) para procesar cargas diarias de clientes y demostrar las seis estrategias de dimensiones lentamente cambiantes: **SCD0, SCD1, SCD2, SCD3, SCD4 y SCD6**.

---

## Arquitectura en SQL Server

| Capa Medallion | Esquema | Tablas principales | Responsabilidad |
|---|---|---|---|
| **Control** | `etl` | `etl.LoteCarga` | Control de lotes, archivos ingeridos, estados, conteos e idempotencia. |
| **Bronze** | `bronze` | `bronze.ClienteRaw` | Ingesta cruda (solo texto) + metadatos (`LoteCargaId`, `ArchivoOrigen`, `FechaIngesta`). Solo inserción (no sobrescribe lotes previos). |
| **Silver** | `stage` | `stage.Cliente`, `stage.ClienteRechazado` | Limpieza, normalización de tipos, deduplicación por `id_cliente` y registro de rechazos con motivo. |
| **Gold** | `gold` | `gold.DimCliente`, `gold.DimClienteSCD2`, `gold.HistClienteSCD4`, `gold.DimClienteSCD6` | Modelo dimensional analítico con aplicación de SCD0, SCD1, SCD2, SCD3, SCD4 y SCD6. |

---

## Estructura del proyecto

```text
isw623-actividad03-medallionscd/
├── README.md
├── docs/
│   ├── arquitectura-medallion.md
│   ├── reglas-scd.md
│   └── diagrama-flujo.png
├── data/
│   └── source/
│       ├── clientes_lote_inicial.csv
│       └── clientes_lote_posterior.csv
├── sql/
│   ├── 00_crear_base_datos_y_esquemas.sql
│   ├── 01_crear_tablas_bronze_stage.sql
│   ├── 02_cargar_archivos_a_bronze.sql
│   ├── 03_transformar_y_validar_stage.sql
│   ├── 04_crear_dimensiones_gold.sql
│   ├── 05_aplicar_scd0_scd1_scd2.sql
│   ├── 06_aplicar_scd3_scd4_scd6.sql
│   └── 07_consultas_verificacion.sql
├── logs/
│   └── ejecuciones.md
└── entregables/
    ├── resultados_carga_inicial.md
    ├── resultados_carga_posterior.md
    └── evidencias/
```

---

## Preparación de los archivos CSV (ruta accesible para SQL Server)

Los archivos fuente se encuentran en `data/source/`:
- `clientes_lote_inicial.csv` (9 registros crudos: 8 válidos —incluyendo uno con espacios y mayúsculas para normalizar— y 1 inválido por correo mal formado).
- `clientes_lote_posterior.csv` (13 registros crudos: cambios dirigidos para SCD0, SCD1, SCD2, SCD3, SCD4 y SCD6, 1 cliente sin cambios, 2 clientes nuevos, 1 duplicado en el mismo lote y 3 registros inválidos).

Para que `BULK INSERT` pueda leer los archivos, la ruta debe ser accesible para la cuenta del servicio de **SQL Server**:

- **Windows (SSMS / SQL Server local):** copie la carpeta `data/source/` a una ruta sin restricciones de perfil de usuario, por ejemplo:
  `C:\actividad-03-medallion-scd\data\source\`
  *(Verifique que el usuario de servicio `NT SERVICE\MSSQLSERVER` o `NT SERVICE\MSSQL$SQLEXPRESS` tenga permiso de lectura).*
- **Linux / Docker (`mcr.microsoft.com/mssql/server`):** monte o copie `data/source/` dentro del contenedor, por ejemplo:
  `/var/opt/mssql/data/source/`
- **Alternativa:** también puede importar los CSV mediante el **Import Flat File / Import Data Wizard** de SSMS hacia una tabla temporal e insertar en `bronze.ClienteRaw` con el `LoteCargaId` correspondiente.

---

## Orden de ejecución de scripts

### Fase 1 — Creación de infraestructura y carga inicial (Lote 1)
1. Ejecutar `sql/00_crear_base_datos_y_esquemas.sql` → crea la base `Actividad03_MedallionSCD` y los esquemas `etl`, `bronze`, `stage` y `gold`.
2. Ejecutar `sql/01_crear_tablas_bronze_stage.sql` → crea `etl.LoteCarga`, `bronze.ClienteRaw`, `stage.Cliente` y `stage.ClienteRechazado`.
3. Editar `@RutaDirectorio` en `sql/02_cargar_archivos_a_bronze.sql`, dejar `@LoteAEjecutar = 'INICIAL'` y ejecutar → carga `clientes_lote_inicial.csv` en `bronze.ClienteRaw`.
4. Ejecutar `sql/03_transformar_y_validar_stage.sql` → depura y valida el Lote 1 hacia `stage.Cliente` y `stage.ClienteRechazado`.
5. Ejecutar `sql/04_crear_dimensiones_gold.sql` → crea las tablas dimensionales e históricas en `gold`.
6. Ejecutar `sql/05_aplicar_scd0_scd1_scd2.sql` → carga inicial en Gold para SCD0, SCD1 y SCD2.
7. Ejecutar `sql/06_aplicar_scd3_scd4_scd6.sql` → carga inicial en Gold para SCD3, SCD4 y SCD6.
8. Ejecutar `sql/07_consultas_verificacion.sql` → verificar y guardar evidencias del Lote 1 (`entregables/resultados_carga_inicial.md`).

### Fase 2 — Carga posterior (Lote 2)
1. En `sql/02_cargar_archivos_a_bronze.sql`, cambiar `@LoteAEjecutar = 'POSTERIOR'` y ejecutar → carga `clientes_lote_posterior.csv` sin sobrescribir el Lote 1.
2. Ejecutar `sql/03_transformar_y_validar_stage.sql` → procesa el Lote 2 hacia Silver (9 válidos, 4 rechazados).
3. Ejecutar `sql/05_aplicar_scd0_scd1_scd2.sql` → aplica SCD0, SCD1 y SCD2 del Lote 2.
4. Ejecutar `sql/06_aplicar_scd3_scd4_scd6.sql` → aplica SCD3, SCD4 y SCD6 del Lote 2.
5. Ejecutar `sql/07_consultas_verificacion.sql` → verificar y guardar evidencias del Lote 2 (`entregables/resultados_carga_posterior.md`).

### Fase 3 — Prueba de idempotencia (reproceso)
1. Volver a ejecutar `sql/02_cargar_archivos_a_bronze.sql` con `@LoteAEjecutar = 'POSTERIOR'` y re-ejecutar `03`, `05`, `06` y `07`.
2. Confirmar que `etl.LoteCarga` registra `OMITIDO_DUPLICADO`, que `bronze.ClienteRaw` conserva exactamente 22 filas (9 + 13) y que no se generan filas ni versiones duplicadas en Silver ni en Gold.

---

## Resumen de reglas SCD aplicadas

| Método | Atributo(s) | Comportamiento esperado | Caso de prueba (`id_cliente`) |
|---|---|---|---|
| **SCD0** | `fecha_registro` | No se modifica una vez cargado; intento de cambio se detecta y reporta. | `C001` (`2024-01-15` intenta cambiar a `2023-12-01`) |
| **SCD1** | `correo` | Se sobrescribe el valor actual sin conservar historial. | `C002` (`carlos.rojas@correomal.cr` → `carlos.rojas@empresa.cr`) |
| **SCD2** | `segmento` | Se cierra la versión anterior (`FechaFin`, `EsActual = 0`) y se inserta nueva versión. | `C003` (`Bronce` → `Oro`) |
| **SCD3** | `ciudad` | Conserva `ciudad_actual` y `ciudad_anterior`. | `C004` (`Heredia` → `San José`) |
| **SCD4** | `ciudad`, `segmento` | Dimensión con estado actual + tabla histórica separada `gold.HistClienteSCD4`. | `C005` (`Puntarenas/Plata` → `Alajuela/Oro`) |
| **SCD6** | `segmento`, `ciudad`, `correo` | Híbrido SCD1 + SCD2 + SCD3 con versiones, valor actual y valor previo. | `C006` (`Estándar/Limón` → `VIP/Heredia` + nuevo correo) |
