require 'base64'
require 'digest'

class ImageUpload
  class Invalid < ArgumentError; end
  DEFAULT_MAX_BYTES = 10.megabytes

  FORMATS = {
    "\x89PNG\r\n\x1a\n".b => ['image/png', 'png'],
    "\xff\xd8\xff".b => ['image/jpeg', 'jpg'],
    'GIF87a'.b => ['image/gif', 'gif'],
    'GIF89a'.b => ['image/gif', 'gif']
  }.freeze

  attr_reader :bytes, :content_type, :data_url, :extension, :file_name, :file_hash

  def initialize(payload, max_bytes: DEFAULT_MAX_BYTES)
    unless payload.is_a?(Hash) || payload.is_a?(ActionController::Parameters)
      raise Invalid, 'La imagen debe incluir un nombre y su contenido.'
    end

    name = payload[:file_name]
    match = /\Adata:image\/[a-z0-9.+-]+;base64,([A-Za-z0-9+\/=]+)\z/i.match(payload[:base_64].to_s)
    raise Invalid, 'La imagen debe incluir un nombre y contenido Base64 válido.' unless name.is_a?(String) && name.present? && match

    encoded = match[1]
    raise Invalid, 'La imagen supera el tamaño máximo permitido.' if max_bytes && encoded.bytesize > 4 * ((max_bytes + 2) / 3)

    @bytes = Base64.strict_decode64(encoded)
    raise Invalid, 'La imagen supera el tamaño máximo permitido.' if max_bytes && bytes.bytesize > max_bytes

    format = FORMATS.find { |signature, _| bytes.start_with?(signature) }
    raise Invalid, 'El contenido de la imagen no corresponde a un formato admitido.' unless format

    @content_type, @extension = format.last
    @data_url = "data:#{content_type};base64,#{encoded}"
    @file_name = File.basename(name.tr('\\', '/')).sub(/\.(?:png|jpe?g|gif|svg)\z/i, '').parameterize.first(80).presence || 'imagen'
    @file_hash = Digest::SHA256.hexdigest(bytes)
  rescue ArgumentError => error
    raise if error.is_a?(Invalid)

    raise Invalid, 'La imagen contiene datos inválidos.'
  end

  def record_attributes(owner)
    {
      file_name: "#{owner.model_name.singular}-#{file_name}-#{file_hash}.#{extension}",
      base_64: data_url,
      file_hash: file_hash,
      origen_img: owner
    }
  end
end
