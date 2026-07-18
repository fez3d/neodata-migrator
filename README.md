# Sinco → Neodata

Migrador de presupuestos **Sinco** (archivo `.5WF` / Access) a **Archivo de Intercambio Neodata** (PU Win+).

**App en línea:** [https://sinco-neodata-migrator.onrender.com/](https://sinco-neodata-migrator.onrender.com/)

Uso personal: CLI o web. **Sin base de datos.** Los archivos subidos se borran tras la descarga. El plan free de Render se duerme tras inactividad; la primera carga puede tardar ~30–60 s.

## Requisitos locales

- Ruby 3.2+ (probado con 3.4.5)
- [mdbtools](https://github.com/mdbtools/mdbtools): `brew install mdbtools`
- Gems: `bundle install`

## CLI

```bash
# Desde un .5WF (elige obras por id, o omite para tomar las no-borrador)
ruby migrar.rb --5wf "presupuesto.5WF" 66 67

# Desde CSVs ya exportados en extraccion/
ruby migrar.rb 66
```

Los zips quedan en `salida/`.

## Web (localhost)

```bash
bundle install
export SESSION_SECRET="$(openssl rand -hex 64)"   # opcional en local; >= 64 bytes en producción
bundle exec puma -p 4567
# o: ruby app.rb
```

Abre [http://localhost:4567](http://localhost:4567), sube el `.5WF`, elige obras y descarga el zip. **Sin contraseña:** cualquiera con la URL puede usarla.

## Deploy gratis en Render

Instancia actual: [sinco-neodata-migrator.onrender.com](https://sinco-neodata-migrator.onrender.com/).

Hace falta un servidor (no sirve Vercel/Pages): la app usa `mdbtools` + Ruby. El plan **free** de Render se duerme tras inactividad (~15 min); la primera petición puede tardar ~30–60 s.

### Opción A — Blueprint (recomendada)

1. Sube este repo a GitHub (privado está bien).
2. Entra a [render.com](https://render.com) → **New** → **Blueprint**.
3. Conecta el repo. Detectará [`render.yaml`](render.yaml).
4. Deploy. Abre la URL pública (cualquiera puede usarla, sin login).

### Opción B — Manual

1. **New** → **Web Service** → conecta el repo.
2. Runtime: **Docker**.
3. Plan: **Free**.
4. Variables de entorno:
   - `SESSION_SECRET` = salida de `openssl rand -hex 64` (o déjalo al Blueprint; la app amplía secretos cortos)
   - `RACK_ENV` = `production`
5. Create Web Service.

### Notas del plan free

- Se apaga solo; no cobra por estar dormido.
- Límite de tamaño de upload: conviene archivos &lt; 50 MB (ya validado en la app).
- La app es pública: cualquiera con el enlace puede subir archivos.

## Flujo técnico

1. `mdb-export` vuelca las tablas del `.5WF` a CSV
2. Se filtran insumos/matrices del presupuesto de la obra elegida
3. Se genera un `.xlsx` con las 8 hojas del formato de intercambio + 99 `definedNames`
4. Se comprime como `<Obra>Xn_Presupuesto.xlsx` dentro de un `.zip`

## Notas Neodata

- `Descripcion` máximo **40** caracteres; el resto va en `Descripcion completa`
- Importar en Neodata: **Importar/Exportar → Recibir archivo de intercambio**, luego **F10**
