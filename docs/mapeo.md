# Mapeo Sinco (.5WF) → Archivo de Intercambio Neodata PU Win+

## Fuente (tablas Access exportadas en `extraccion/`)

| Tabla Sinco | Contenido | Uso |
|---|---|---|
| `OBRAS` | Datos generales de cada obra (66 = OFICINAS, 67 = SUCURSAL) | Hoja `N_Campos Generales` |
| `PRESUPS` | Renglones del presupuesto por obra (OBRA, PARTIDA, CONCEPTO, CANT_PRES, PUNIT) | Hoja `Presupuesto` |
| `PARTIDAS` | Partidas por obra (PARTIDA, NOMPARTIDA) | Hoja `Partidas` |
| `CONCEPTO` | Catálogo maestro: insumos, básicos, matrices (14,616 registros) | Hoja `CatalogoGeneral` |
| `MATRICES` | Composición de cada matriz (MATRIZ, CONCEPTO, CANTIDAD) | Hoja `Matrices` |
| `DESCRIP` | Descripciones largas en fragmentos de ~45 caracteres | Columna `Descripcion completa` |

Solo se migra el cierre transitivo de los conceptos del presupuesto de la obra
elegida: sus matrices, los básicos que estas usan (recursivo) y los insumos hoja.

## Tipos de concepto

| TIPO Sinco | Significado | Tipo Neodata | Notas |
|---|---|---|---|
| 1 | Material | 1 | Costo directo |
| 2 | Mano de obra | 2 | Genera renglón en `DetalleManoObra` con FASAR=1 y salario real = COSTO (el costo en Sinco ya trae el FSR aplicado: la matriz multiplica el COSTO directamente) |
| 3 | Equipo/herramienta (H-M) | 3 | Costo fijo por hora (`EsCostoHorario`=0); Sinco no usa herramienta %MO en estas obras |
| 4 | Básico (mortero, cimbra…) | 4 | Con su matriz; Neodata lo trata como matriz anidada |
| 5 | Concepto / APU | 4 | Con su matriz |
| 6 | Subcontrato | 1 (si es hoja) / 4 (si tiene matriz) | No aparece en las obras 66/67 |
| 8 | Cuadrilla | 2 (si es hoja) / 4 (si tiene matriz) | No aparece en las obras 66/67 |

## Reglas clave

- **Costos**: verificado que el costo de cada APU se reproduce con
  `costo(APU) = Σ cantidad × costo(hijo)` usando `CONCEPTO.COSTO` de los insumos hoja
  (256 de 262 conceptos cuadran centavo a centavo con el costo almacenado; los 6
  restantes tienen COSTO almacenado desactualizado y se toma el recalculado).
- **Cantidades del presupuesto**: se copian tal cual del `.5WF` (`CANT_PRES`, casi todas 0
  por decisión del usuario: el presupuesto real se capturará después).
- **Descripciones**: Neodata limita `Descripcion` a **40 caracteres** (se toma
  `NOM_CORTO` truncado). El texto largo va en `Descripcion completa` (desde `DESCRIP`
  o `NOM_LARGO`). `DESCRIP` guarda fragmentos con marcador `ì\n` que se reconstruyen.
- **Partidas**: si la clave tiene punto y su padre existe (ej. `12.1` con `12`), se anida
  vía `PadreWbs`; si no, va como partida de primer nivel.
- **Unidades**: se emite el catálogo de unidades usadas por los conceptos migrados.
- **`PorcentajesCh` y `N_Campos Generales`**: se copian de la plantilla de referencia
  (`plantilla/`), personalizando razón social, cliente y nombre de obra.

## Salida

Por cada obra: `salida/<OBRA>.zip` que contiene `<OBRA>Xn_Presupuesto.xlsx` con las
8 hojas en este orden exacto: `N_Campos Generales`, `PorcentajesCh`, `CatalogoGeneral`,
`Unidades`, `Presupuesto`, `Partidas`, `Matrices`, `DetalleManoObra`.

El workbook debe incluir los 99 `definedNames` (rangos con nombre) de
`plantilla/defined_names.tsv`, apuntando a celdas de `N_Campos Generales` y
`PorcentajesCh`. Sin ellos Neodata falla con "invalid range reference".
