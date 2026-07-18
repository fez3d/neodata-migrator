#!/usr/bin/env ruby
# frozen_string_literal: true

# CLI: migra presupuestos Sinco ya exportados (o un .5WF) a Archivo de Intercambio Neodata.
#
# Uso:
#   ruby migrar.rb                  # usa extraccion/ y obras 66, 67
#   ruby migrar.rb 66
#   ruby migrar.rb --5wf "archivo.5WF" 66 67

require_relative "lib/migrador"

dir_extraccion = File.join(__dir__, "extraccion")
dir_salida = File.join(__dir__, "salida")
obras = []
ruta_5wf = nil

args = ARGV.dup
while (arg = args.shift)
  case arg
  when "--5wf"
    ruta_5wf = args.shift or abort("Falta ruta tras --5wf")
  when "--salida"
    dir_salida = args.shift or abort("Falta ruta tras --salida")
  else
    obras << arg
  end
end

if ruta_5wf
  puts "Extrayendo tablas de #{ruta_5wf}..."
  Migrador.extraer_tablas(ruta_5wf, dir_extraccion)
end

unless Dir.exist?(dir_extraccion) && File.file?(File.join(dir_extraccion, "OBRAS.csv"))
  abort "No hay extraccion/. Usa: ruby migrar.rb --5wf archivo.5WF [obra...]"
end

if obras.empty?
  disponibles = Migrador.listar_obras(dir_extraccion)
  # Si no se indican obras, toma las no-borrador.
  preferidas = %w[66 67]
  ids = disponibles.map { |o| o[:id] }
  obras = if preferidas.all? { |id| ids.include?(id) }
            preferidas
          else
            disponibles.reject { |o| o[:borrador] }.map { |o| o[:id] }
          end
  abort "No hay obras para migrar" if obras.empty?
end

Migrador.migrar(
  dir_extraccion: dir_extraccion,
  dir_salida: dir_salida,
  obras: obras
)
