# frozen_string_literal: true

class DestinationMailer < ApplicationMailer
  self.mail_type = :destination
  layout false

  # ActionMailer passes kwargs as one Hash under Ruby 3.2+ (not as real keywords).
  def delivery_tracking(attrs = {})
    customer = attrs.fetch(:customer)
    email = attrs.fetch(:email)
    body = attrs.fetch(:body)
    tracking_url = attrs.fetch(:tracking_url)
    locale = attrs[:locale]

    @customer = customer
    @reseller = customer.reseller
    # Templates/locales often store literal "\n"; normalize before simple_format.
    @body = body.to_s.gsub('\\n', "\n")
    @tracking_url = tracking_url
    @shipper_name = customer.company_name.presence || customer.name
    @logo_url = inline_company_logo_url(customer)
    I18n.with_locale(locale.presence || I18n.locale) do
      mail to: EmailListFormat.split(email),
           subject: t('destination_mailer.delivery_tracking.subject', shipper: @shipper_name)
    end
  end

  def delivery_note(attrs = {})
    operation_stop = attrs.fetch(:operation_stop)
    email = attrs.fetch(:email)
    pdf = attrs.fetch(:pdf)
    operation = operation_stop.operation_route.operation
    customer = operation.customer

    @customer = customer
    @reseller = customer.reseller
    @shipper_name = customer.company_name.presence || customer.name
    @operation_date = operation.date
    @stop_name = operation_stop.name
    @logo_url = inline_company_logo_url(customer)
    # Locale is set by the caller (SendDeliveryNoteEmail / tests via I18n.with_locale).
    attachments[pdf_filename(operation_stop)] = {
      mime_type: 'application/pdf',
      transfer_encoding: :binary,
      content: pdf.to_s.b
    }
    mail to: EmailListFormat.split(email),
         subject: t('destination_mailer.delivery_note.subject', shipper: @shipper_name)
  end

  private

  def pdf_filename(stop)
    ref = stop.visit_snapshot&.[]('ref').presence ||
          stop.destination_snapshot&.[]('ref').presence ||
          stop.id
    safe = ref.to_s.gsub(/[^\w.\-]+/, '_')
    I18n.t('destination_mailer.delivery_note.filename', ref: safe)
  end

  # Embed the logo as a CID attachment so clients do not need a public host (localhost fails).
  # Skip SVG: most email clients will not render it.
  def inline_company_logo_url(customer)
    uploader = customer.company_logo
    return if uploader.blank? || uploader.file.blank?

    path = uploader.path
    return unless path && File.exist?(path)

    ext = File.extname(path).downcase
    return if ext == '.svg'

    filename = "company_logo#{ext.presence || '.png'}"
    attachments.inline[filename] = {
      mime_type: uploader.content_type.presence || "image/#{ext.delete_prefix('.')}",
      content: File.binread(path)
    }
    attachments[filename].url
  end
end
