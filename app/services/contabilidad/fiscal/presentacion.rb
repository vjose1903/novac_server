require 'base64'
require 'digest'

module Contabilidad
  module Fiscal
    class Presentacion
      MAX_ACUSE = 5.megabytes

      def registrar!(declaracion:, formato:, fecha:, referencia:, huella_archivo:, acuse_base64:, actor:)
        raise Error, 'Se requiere un usuario.' unless actor&.persisted?
        fecha = Date.iso8601(fecha.to_s)
        referencia = referencia.to_s.strip
        raise Error, 'Indique fecha y referencia de presentación válidas.' if fecha > Date.current || referencia.blank? || referencia.length > 200
        raise Error, 'El acuse PDF supera el tamaño permitido.' if acuse_base64.to_s.bytesize > ((MAX_ACUSE + 2) / 3) * 4
        acuse = Base64.strict_decode64(acuse_base64.to_s)
        raise Error, 'Se requiere un acuse PDF válido de hasta 5 MB.' unless pdf_basico?(acuse)
        archivo, = Declaracion.new.archivo_historico!(declaracion: declaracion, formato: formato)
        hash_archivo = Digest::SHA256.hexdigest(archivo)
        raise Error, 'La huella del archivo no coincide con la versión declarada.' unless huella_archivo == hash_archivo
        hash_acuse = Digest::SHA256.hexdigest(acuse)
        PresentacionFiscal.transaction do
          declaracion.lock!
          anterior = PresentacionFiscal.find_by(declaracion_fiscal: declaracion, formato: formato)
          if anterior
            raise Error, 'Esta versión ya tiene otro acuse registrado.' unless anterior.fecha_presentacion == fecha &&
              anterior.referencia == referencia && anterior.huella_archivo == hash_archivo && anterior.huella_acuse == hash_acuse
            next anterior
          end
          PresentacionFiscal.create!(declaracion_fiscal: declaracion, formato: formato, fecha_presentacion: fecha,
            referencia: referencia, huella_declaracion: declaracion.huella, huella_archivo: hash_archivo,
            archivo: archivo, huella_acuse: hash_acuse, acuse_pdf: acuse, actor: actor)
        end
      rescue ArgumentError, Date::Error
        raise Error, 'Fecha o archivo de acuse inválido.'
      end

      private

      # Comprobación de estructura mínima; la autenticidad requiere revisión humana.
      def pdf_basico?(archivo)
        return false if archivo.bytesize > MAX_ACUSE || !archivo.match?(/\A%PDF-(?:1\.[0-7]|2\.0)(?:\r?\n)/n)
        final = archivo.match(/startxref\s+(\d+)\s+%%EOF\s*\z/n)
        return false unless final

        offset = final[1].to_i
        return false unless offset.positive? && offset < final.begin(0)

        referencia = archivo.byteslice(offset, 80)
        referencia.start_with?('xref') || referencia.match?(/\A\d+\s+\d+\s+obj\b/n)
      end
    end
  end
end
