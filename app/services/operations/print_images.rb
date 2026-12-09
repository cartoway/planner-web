# frozen_string_literal: true

require 'vips'

module Operations
  # Resize ActiveStorage images for print/PDF (shared by BL UI and export).
  module PrintImages
    MAX_EDGE = 880
    JPEG_QUALITY = 70
    # ~12% of 8-bit range — near-white / near-transparent signature margins.
    SIGNATURE_TRIM_THRESHOLD = 31

    module_function

    def embedded(attachment, resize: true, trim: false)
      bytes, content_type = if trim
                              signature_bytes(attachment, resize: resize)
                            else
                              bytes_for(attachment, resize: resize)
                            end
      {
        filename: attachment.blob.filename.to_s,
        url: "data:#{content_type};base64,#{Base64.strict_encode64(bytes)}"
      }
    end

    def embedded_signature(attachment, resize: true)
      embedded(attachment, resize: resize, trim: true)
    end

    def bytes_for(attachment, resize: true)
      blob = attachment.blob
      return [blob.download, blob.content_type] unless resize && attachment.variable?

      processed = attachment.variant(
        resize_to_limit: [MAX_EDGE, MAX_EDGE],
        format: :jpeg,
        saver: { quality: JPEG_QUALITY, strip: true }
      ).processed
      [processed.download, 'image/jpeg']
    rescue StandardError => e
      Rails.logger.warn("print image resize failed (#{e.class}): #{e.message}")
      [blob.download, blob.content_type]
    end

    def signature_bytes(attachment, resize: true)
      raw = attachment.blob.download
      trimmed = trim_image(raw, resize: resize)
      return trimmed if trimmed

      return [raw, attachment.blob.content_type] unless resize && attachment.variable?

      bytes_for(attachment, resize: resize)
    end

    def company_logo_data_uri(customer)
      uploader = customer.company_logo
      return if uploader.blank? || uploader.url.blank?

      path = uploader.respond_to?(:path) ? uploader.path : nil
      if path.present? && File.readable?(path)
        bytes = File.binread(path)
        type = uploader.content_type.presence || Marcel::MimeType.for(Pathname.new(path)) || 'image/png'
        return "data:#{type};base64,#{Base64.strict_encode64(bytes)}"
      end

      uploader.url
    rescue StandardError => e
      Rails.logger.warn("company logo embed failed (#{e.class}): #{e.message}")
      uploader.url
    end

    # Returns [bytes, content_type] or nil when libvips cannot trim.
    def trim_image(bytes, resize: true)
      image = Vips::Image.new_from_buffer(bytes, '')
      image = image.flatten(background: [255, 255, 255]) if image.has_alpha?
      left, top, width, height = image.find_trim(threshold: SIGNATURE_TRIM_THRESHOLD)
      image = image.crop(left, top, [width, 1].max, [height, 1].max)
      image = image.thumbnail_image(MAX_EDGE, height: MAX_EDGE, size: :down) if resize
      blob = image.write_to_buffer('.png')
      [blob, 'image/png']
    rescue StandardError => e
      Rails.logger.warn("print signature trim failed (#{e.class}): #{e.message}")
      nil
    end
    private_class_method :trim_image
  end
end
