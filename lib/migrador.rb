# frozen_string_literal: true

require "csv"
require "caxlsx"
require "zip"
require "date"
require "stringio"
require "fileutils"
require "open3"

# Migración Sinco (.5WF / Access) → Archivo de Intercambio Neodata PU Win+.
module Migrador
  ROOT = File.expand_path("..", __dir__)
  DEFAULT_PLANTILLA = File.join(ROOT, "plantilla")
  EXCEL_EPOCH = Date.new(1899, 12, 30)

  class Error < StandardError; end

  module_function

  def extraer_tablas(ruta_5wf, dir_extraccion)
    raise Error, "No existe el archivo: #{ruta_5wf}" unless File.file?(ruta_5wf)

    FileUtils.mkdir_p(dir_extraccion)
    tablas, status = Open3.capture2e("mdb-tables", "-1", ruta_5wf)
    raise Error, "mdb-tables falló: #{tablas}" unless status.success?

    listas = tablas.lines.map(&:strip).reject(&:empty?)
    raise Error, "El archivo no parece una base Sinco/Access válida (sin tablas)" if listas.empty?

    listas.each do |tabla|
      out = File.join(dir_extraccion, "#{tabla}.csv")
      stdout, stderr, st = Open3.capture3(
        "mdb-export", "-D", "%Y-%m-%d %H:%M:%S", ruta_5wf, tabla
      )
      raise Error, "mdb-export #{tabla}: #{stderr}" unless st.success?

      File.binwrite(out, stdout)
    end
    listas
  end

  # [{ id:, nombre:, conceptos:, borrador: }, ...]
  def listar_obras(dir_extraccion)
    obras = leer_csv(dir_extraccion, "OBRAS")
    presups = leer_csv(dir_extraccion, "PRESUPS")
    conteo = Hash.new(0)
    presups.each { |r| conteo[r["OBRA"]] += 1 }

    obras.map do |r|
      id = r["OBRA"].to_s
      nombre = (r["NOMBREOBRA"] || "").strip
      nombre = "Obra #{id}" if nombre.empty?
      {
        id: id,
        nombre: nombre,
        conceptos: conteo[id],
        borrador: nombre.downcase.include?("borrador") || conteo[id].zero?
      }
    end
  end

  # Genera zips de intercambio. Devuelve rutas absolutas de los zips creados.
  def migrar(dir_extraccion:, dir_salida:, obras:, plantilla: DEFAULT_PLANTILLA, quiet: false)
    raise Error, "Falta carpeta de extracción: #{dir_extraccion}" unless Dir.exist?(dir_extraccion)
    raise Error, "Falta plantilla: #{plantilla}" unless Dir.exist?(plantilla)
    raise Error, "Indica al menos una obra" if obras.nil? || obras.empty?

    FileUtils.mkdir_p(dir_salida)
    datos = DatosSinco.new(dir_extraccion)
    presups = leer_csv(dir_extraccion, "PRESUPS")
    partidas_tabla = leer_csv(dir_extraccion, "PARTIDAS")
    obras_tabla = leer_csv(dir_extraccion, "OBRAS")

    rutas = []
    obras.each do |obra_id|
      rutas << generar_obra(
        datos, obra_id.to_s, presups, partidas_tabla, obras_tabla,
        dir_salida: dir_salida, plantilla: plantilla, quiet: quiet
      )
    end
    rutas
  end

  # Empaqueta varios zips en uno solo para descarga web.
  def empaquetar_descarga(rutas_zip, ruta_destino)
    FileUtils.mkdir_p(File.dirname(ruta_destino))
    File.delete(ruta_destino) if File.exist?(ruta_destino)
    if rutas_zip.size == 1
      FileUtils.cp(rutas_zip.first, ruta_destino)
    else
      Zip::OutputStream.open(ruta_destino) do |zos|
        rutas_zip.each do |ruta|
          zos.put_next_entry(File.basename(ruta))
          zos.write(File.binread(ruta))
        end
      end
    end
    ruta_destino
  end

  def leer_csv(dir, nombre)
    path = File.join(dir, "#{nombre}.csv")
    raise Error, "Falta tabla #{nombre}.csv" unless File.file?(path)

    CSV.read(path, headers: true, encoding: "UTF-8")
  end

  def num(valor)
    return 0.0 if valor.nil? || valor.strip.empty?

    Float(valor)
  rescue ArgumentError
    0.0
  end

  def tipo_neodata(fila_concepto, es_matriz)
    return 4 if es_matriz

    case fila_concepto&.fetch("TIPO", nil)
    when "2", "8" then 2
    when "3"      then 3
    else               1
    end
  end

  def leer_plantilla_csv(plantilla, nombre)
    CSV.read(File.join(plantilla, nombre), encoding: "UTF-8")
  end

  def celda_plantilla(filas, clave, valor)
    fila = filas.find { |f| f[0] == clave }
    fila[2] = valor if fila
  end

  def numerico_si_aplica(texto)
    return texto unless texto.is_a?(String)
    return texto if texto.strip.empty?

    Float(texto)
  rescue ArgumentError
    texto
  end

  class DatosSinco
    attr_reader :conceptos, :matrices, :descripciones

    def initialize(dir_extraccion)
      @conceptos = {}
      Migrador.leer_csv(dir_extraccion, "CONCEPTO").each { |r| @conceptos[r["CONCEPTO"]] = r }

      @matrices = Hash.new { |h, k| h[k] = [] }
      Migrador.leer_csv(dir_extraccion, "MATRICES").each { |r| @matrices[r["MATRIZ"]] << r }
      @matrices.default_proc = nil

      @descripciones = Hash.new { |h, k| h[k] = +"" }
      Migrador.leer_csv(dir_extraccion, "DESCRIP").each do |r|
        @descripciones[r["CONCEPTO"]] << (r["DESCRIPCIO"] || "")
      end
      @descripciones.default_proc = nil
      @descripciones.transform_values! { |t| t.gsub("ì\n", "").gsub(/\s+/, " ").strip }

      @costo_cache = {}
    end

    def matriz?(clave) = @matrices.key?(clave) && !@matrices[clave].empty?

    def costo(clave)
      @costo_cache[clave] ||= if matriz?(clave)
        @matrices[clave].sum { |r| Migrador.num(r["CANTIDAD"]) * costo(r["CONCEPTO"]) }
      else
        Migrador.num(@conceptos.dig(clave, "COSTO"))
      end
    end

    def cierre(claves_iniciales)
      vistos = {}
      apus = []
      hojas = []
      pila = claves_iniciales.uniq.reverse
      until pila.empty?
        clave = pila.pop
        next if vistos[clave]

        vistos[clave] = true
        if matriz?(clave)
          apus << clave
          @matrices[clave].reverse_each { |r| pila << r["CONCEPTO"] }
        else
          hojas << clave
        end
      end
      [apus, hojas]
    end

    def descripcion_larga(clave)
      d = @descripciones[clave]
      d.nil? || d.empty? ? nil : d
    end
  end

  def generar_obra(datos, obra_id, presups, partidas_tabla, obras_tabla,
                   dir_salida:, plantilla:, quiet: false)
    obra_info = obras_tabla.find { |r| r["OBRA"] == obra_id }
    nombre_obra = (obra_info&.fetch("NOMBREOBRA", nil) || "OBRA #{obra_id}").strip
    nombre_archivo = nombre_obra.gsub(/[^0-9A-Za-z ÁÉÍÓÚÑáéíóúñ_-]/, "").gsub(/\s+/, "_")
    nombre_archivo = "obra_#{obra_id}" if nombre_archivo.empty?

    renglones = presups.select { |r| r["OBRA"] == obra_id }
    raise Error, "La obra #{obra_id} no tiene renglones en PRESUPS" if renglones.empty?

    apus, hojas = datos.cierre(renglones.map { |r| r["CONCEPTO"] })

    nombres_partida = {}
    partidas_tabla.each do |r|
      nombres_partida[r["PARTIDA"]] = r["NOMPARTIDA"] if r["OBRA"] == obra_id
    end
    claves_partida = renglones.map { |r| r["PARTIDA"] }.uniq.sort

    hoy_serial = (Date.today - EXCEL_EPOCH).to_i

    catalogo = []
    unidades = {}
    (hojas + apus).each do |clave|
      fila = datos.conceptos[clave]
      warn "AVISO: #{clave} no existe en CONCEPTO; se omite del catálogo" if fila.nil? && !quiet
      es_matriz = apus.include?(clave)
      tipo = tipo_neodata(fila, es_matriz)
      unidad = fila&.fetch("UNIDAD", nil).to_s.strip
      unidad = "PZA" if unidad.empty?
      unidades[unidad] ||= true
      corta_base = (fila&.fetch("NOM_CORTO", nil) || fila&.fetch("NOM_LARGO", nil) || clave).to_s.strip
      corta_base = clave if corta_base.empty?
      corta = corta_base[0, 40]
      larga = datos.descripcion_larga(clave) ||
              (fila&.fetch("NOM_LARGO", nil) || corta_base).to_s.strip
      larga = corta_base if larga.empty?
      catalogo << [
        clave, larga, corta, unidad, tipo, "", 0, 0, 0,
        "", "", "", "", 0, "", 0, 0,
        datos.costo(clave).round(6), hoy_serial
      ]
    end

    filas_matrices = []
    apus.each do |apu|
      datos.matrices[apu].each_with_index do |r, i|
        filas_matrices << [apu, r["CONCEPTO"], i + 1, "*", num(r["CANTIDAD"]), ""]
      end
    end

    filas_partidas = []
    renglon_partida = 0
    claves_partida.each do |clave|
      padre = clave.include?(".") ? clave.rpartition(".").first : ""
      padre = "" unless claves_partida.include?(padre)
      renglon_partida += 10
      nombre = (nombres_partida[clave] || "").strip
      nombre = "PARTIDA #{clave}" if nombre.empty?
      filas_partidas << [padre, clave, clave, renglon_partida, nombre, nombre, 1, 1, 0, 0]
    end

    filas_presup = []
    control = 0
    renglon_por_partida = Hash.new(0)
    renglones.sort_by { |r| [r["PARTIDA"], num(r["ORDEN"])] }.each do |r|
      clave = r["CONCEPTO"]
      control += 1
      renglon_por_partida[r["PARTIDA"]] += 10
      cantidad = num(r["CANT_PRES"])
      costo = datos.costo(clave).round(6)
      filas_presup << [
        r["PARTIDA"], r["PARTIDA"], clave, control, renglon_por_partida[r["PARTIDA"]],
        cantidad, cantidad, 0, 0, "", "", costo, costo
      ]
    end

    filas_mo = []
    hojas.each do |clave|
      fila = datos.conceptos[clave]
      next unless fila && tipo_neodata(fila, false) == 2

      salario = num(fila["COSTO"])
      filas_mo << [clave, salario, 1, salario, 1, salario, 0, 0, 0, 0, 1]
    end

    campos = leer_plantilla_csv(plantilla, "n_campos_generales.csv")
    celda_plantilla(campos, "razonsocial", (obra_info&.fetch("LINHEAD1", nil) || "").to_s.strip)
    celda_plantilla(campos, "nombrecliente", "")
    celda_plantilla(campos, "codigodelaobra", obra_id)
    celda_plantilla(campos, "nombredelaobra", nombre_obra)
    porcentajes = leer_plantilla_csv(plantilla, "porcentajes_ch.csv")

    paquete = Axlsx::Package.new
    paquete.use_shared_strings = true
    wb = paquete.workbook

    wb.add_worksheet(name: "N_Campos Generales") do |hoja|
      campos.each do |f|
        hoja.add_row(Array.new(4) { |i| numerico_si_aplica(f[i]) })
      end
    end
    wb.add_worksheet(name: "PorcentajesCh") do |hoja|
      porcentajes.each { |f| hoja.add_row f.map { |c| numerico_si_aplica(c) } }
    end

    tipos_catalogo = [:string, :string, :string, :string, :integer, :string, :integer,
                      :float, :integer, :string, :string, :string, :string, :integer,
                      :string, :integer, :integer, :float, :integer]
    tipos_presup = [:string, :string, :string, :integer, :integer, :float, :float,
                    :integer, :integer, :string, :string, :float, :float]
    tipos_partidas = [:string, :string, :string, :integer, :string, :string,
                      :integer, :integer, :integer, :integer]
    tipos_matrices = [:string, :string, :integer, :string, :float, :string]
    tipos_mo = [:string] + [:float] * 9 + [:integer]

    wb.add_worksheet(name: "CatalogoGeneral") do |hoja|
      hoja.add_row %w[Codigo] + ["Descripcion completa", "Descripcion", "Unidad", "Tipo",
                                 "Familia", "Agrupador", "%", "Tipo %", "Proveedor", "FichaTecnica",
                                 "Referencia", "CodigoSap", "InsumoDescontinuado", "Procedimiento",
                                 "InsumoIntegrado", "EsCostoHorario", "Costo0", "Fecha0"]
      catalogo.each { |f| hoja.add_row f, types: tipos_catalogo }
    end
    wb.add_worksheet(name: "Unidades") do |hoja|
      hoja.add_row %w[Unidad Descripcion]
      unidades.keys.sort.each { |u| hoja.add_row [u, "Sin descripción"], types: [:string, :string] }
    end
    wb.add_worksheet(name: "Presupuesto") do |hoja|
      hoja.add_row %w[PartidaWBS Partida Codigo Control Renglon Cantidad CantidadTotal
                      IndirectoEspecial PorcentajeIndirectoEspecial CodigoAuxiliar
                      DescripcionAuxiliar Costo0 precio0]
      filas_presup.each { |f| hoja.add_row f, types: tipos_presup }
    end
    wb.add_worksheet(name: "Partidas") do |hoja|
      hoja.add_row %w[PadreWbs PartidaWbs Partida Renglon DescripcionPartida
                      DescripcionPartidaLarga MetrosCuadrados Cantidad Costo0 Precio0]
      filas_partidas.each { |f| hoja.add_row f, types: tipos_partidas }
    end
    wb.add_worksheet(name: "Matrices") do |hoja|
      hoja.add_row ["CodigoM", "CodigoI", "Renglon", "/", "Cantidad", "Expresion"]
      filas_matrices.each { |f| hoja.add_row f, types: tipos_matrices }
    end
    wb.add_worksheet(name: "DetalleManoObra") do |hoja|
      hoja.add_row %w[Codigo SalarioBaseM0 FasarM0 SalarioRealM0 FactorSalarioIntegradoM0
                      SalarioIntegradoM0 ViaticosM0 AlimentacionYHospedajeM0 GastosDeSepelioM0
                      OtrasPrestacionesM0 TipoFasarM0]
      filas_mo.each { |f| hoja.add_row f, types: tipos_mo }
    end

    ruta_nombres = File.join(plantilla, "defined_names.tsv")
    raise Error, "Falta plantilla de rangos con nombre: #{ruta_nombres}" unless File.exist?(ruta_nombres)

    File.foreach(ruta_nombres, encoding: "UTF-8") do |linea|
      nombre, formula = linea.strip.split("\t", 2)
      next if nombre.nil? || formula.nil? || nombre.empty?

      wb.add_defined_name(formula, name: nombre)
    end
    raise Error, "No se agregó ningún definedName" if wb.defined_names.size.zero?

    ruta_zip = File.join(dir_salida, "#{nombre_archivo}.zip")
    File.delete(ruta_zip) if File.exist?(ruta_zip)
    xlsx_bytes = paquete.to_stream.read
    nombre_xlsx = "#{nombre_archivo}Xn_Presupuesto.xlsx"

    dn_en_xlsx = begin
      zx = Zip::File.open_buffer(StringIO.new(xlsx_bytes))
      zx.read("xl/workbook.xml").scan(/<definedName /).size
    ensure
      zx&.close
    end
    raise Error, "El xlsx no contiene definedNames" if dn_en_xlsx.zero?

    Zip::OutputStream.open(ruta_zip) do |zos|
      zos.put_next_entry(nombre_xlsx)
      zos.write(xlsx_bytes)
    end
    inner = Zip::File.open(ruta_zip) { |z| z.read(nombre_xlsx) }
    raise Error, "El zip exterior alteró el xlsx" if inner != xlsx_bytes

    unless quiet
      total = filas_presup.sum { |f| f[5] * f[12] }
      puts "Obra #{obra_id} (#{nombre_obra}):"
      puts "  #{filas_presup.size} conceptos, #{filas_partidas.size} partidas, #{apus.size} matrices"
      puts "  Total cantidad × costo = $#{format('%.2f', total)}"
      puts "  -> #{ruta_zip}"
    end

    ruta_zip
  end
  module_function :generar_obra
end
