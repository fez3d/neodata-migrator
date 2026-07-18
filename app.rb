# frozen_string_literal: true

require "sinatra"
require "fileutils"
require "securerandom"
require "digest"
require_relative "lib/migrador"

begin
  require "sinatra/reloader" if development?
rescue LoadError
  # sinatra-contrib opcional en producción
end

set :root, File.expand_path(__dir__)
set :views, File.join(settings.root, "views")
set :public_folder, File.join(settings.root, "public")
set :bind, "0.0.0.0"
set :port, Integer(ENV.fetch("PORT", "4567"))
set :show_exceptions, development?

TMP_ROOT = File.join(settings.root, "tmp", "jobs")
MAX_UPLOAD_BYTES = 50 * 1024 * 1024
# rack-session 2.x exige secreto >= 64 bytes. Render a veces genera uno más corto
# con generateValue; lo expandimos con SHA-512 (128 hex chars).
SESSION_SECRET = begin
  raw = ENV["SESSION_SECRET"].to_s
  raw = SecureRandom.hex(64) if raw.empty?
  raw.bytesize >= 64 ? raw : Digest::SHA512.hexdigest(raw)
end

enable :sessions
set :sessions, expire_after: 3600, secret: SESSION_SECRET, same_site: :lax

helpers do
  def job_dir(job_id)
    File.join(TMP_ROOT, job_id.to_s)
  end

  def limpiar_job(job_id)
    dir = job_dir(job_id)
    FileUtils.rm_rf(dir) if Dir.exist?(dir)
  end

end

before do
  FileUtils.mkdir_p(TMP_ROOT)
end

get "/" do
  @obras = session[:obras]
  @job_id = session[:job_id]
  @error = session.delete(:error)
  @aviso = session.delete(:aviso)
  erb :index
end

post "/upload" do
  archivo = params[:archivo]
  unless archivo && archivo[:tempfile] && archivo[:filename]
    session[:error] = "Selecciona un archivo .5WF"
    redirect "/"
  end

  nombre = archivo[:filename].to_s
  unless nombre.downcase.end_with?(".5wf")
    session[:error] = "El archivo debe tener extensión .5WF"
    redirect "/"
  end

  tempfile = archivo[:tempfile]
  size = tempfile.size
  if size.zero? || size > MAX_UPLOAD_BYTES
    session[:error] = "El archivo debe pesar entre 1 byte y 50 MB"
    redirect "/"
  end

  # Limpia job anterior de esta sesión.
  limpiar_job(session[:job_id]) if session[:job_id]

  job_id = SecureRandom.hex(8)
  base = job_dir(job_id)
  extraccion = File.join(base, "extraccion")
  FileUtils.mkdir_p(extraccion)

  ruta_5wf = File.join(base, "entrada.5WF")
  File.open(ruta_5wf, "wb") { |f| IO.copy_stream(tempfile, f) }

  begin
    Migrador.extraer_tablas(ruta_5wf, extraccion)
    obras = Migrador.listar_obras(extraccion)
    if obras.empty?
      limpiar_job(job_id)
      session[:error] = "No se encontraron obras en el archivo"
      redirect "/"
    end

    session[:job_id] = job_id
    session[:obras] = obras
    session[:aviso] = "Archivo leído: #{obras.size} obra(s). Elige cuáles migrar."
  rescue Migrador::Error => e
    limpiar_job(job_id)
    session[:error] = e.message
  rescue StandardError => e
    limpiar_job(job_id)
    session[:error] = "No se pudo leer el archivo: #{e.message}"
  end

  redirect "/"
end

post "/migrar" do
  job_id = session[:job_id]
  unless job_id && Dir.exist?(job_dir(job_id))
    session[:error] = "Primero sube un archivo .5WF"
    redirect "/"
  end

  seleccion = Array(params[:obras]).map(&:to_s).reject(&:empty?)
  if seleccion.empty?
    session[:error] = "Selecciona al menos una obra"
    redirect "/"
  end

  base = job_dir(job_id)
  extraccion = File.join(base, "extraccion")
  salida = File.join(base, "salida")
  FileUtils.mkdir_p(salida)

  begin
    rutas = Migrador.migrar(
      dir_extraccion: extraccion,
      dir_salida: salida,
      obras: seleccion,
      quiet: true
    )
    descarga = File.join(base, "migracion-neodata.zip")
    Migrador.empaquetar_descarga(rutas, descarga)

    # Envía el archivo y limpia el job al final.
    content = File.binread(descarga)
    nombre_dl = if rutas.size == 1
                  File.basename(rutas.first)
                else
                  "migracion-neodata.zip"
                end

    limpiar_job(job_id)
    session.delete(:job_id)
    session.delete(:obras)

    # Cookie para que el cliente sepa que la descarga ya salió
    # (el POST con attachment no recarga la página sola).
    token = params[:download_token].to_s
    token = SecureRandom.hex(8) if token.empty? || token.length > 80
    response.set_cookie(
      "neodata_download",
      value: token,
      path: "/",
      max_age: 120,
      same_site: :lax,
      http_only: false
    )

    content_type "application/zip"
    attachment nombre_dl
    content
  rescue Migrador::Error => e
    session[:error] = e.message
    redirect "/"
  rescue StandardError => e
    session[:error] = "Error al migrar: #{e.message}"
    redirect "/"
  end
end

post "/limpiar" do
  limpiar_job(session[:job_id]) if session[:job_id]
  session.delete(:job_id)
  session.delete(:obras)
  session[:aviso] = "Sesión limpiada. Puedes subir otro archivo."
  redirect "/"
end

# Arranque directo: ruby app.rb
run! if __FILE__ == $PROGRAM_NAME
