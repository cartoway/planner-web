# frozen_string_literal: true

module EmailHelper
  # Mirrors app/assets/stylesheets/_variables.scss (email cannot load SCSS).
  V2 = {
    primary: '#25417c',
    text: '#333333',
    muted: '#6c757d',
    canvas: '#f3f6fe',
    white: '#ffffff',
    border: '#bdc3c4',
    font: "'Montserrat', Helvetica, Arial, sans-serif"
  }.freeze

  NETWORK_ICON_FILES = {
    facebook: 'icon_facebook.png',
    linkedin: 'icon_linkedin.png',
    twitter: 'icon_twitter.png'
  }.freeze

  # Embed as CID: Gmail blocks data: URIs / SVG and cannot fetch localhost hosts.
  def email_image_tag(path, **)
    absolute = Pathname(path)
    return unless absolute.file?

    ext = absolute.extname.downcase
    return if ext == '.svg'

    cid_name = email_cid_name(absolute)
    unless attachments[cid_name]
      mime = Marcel::MimeType.for(absolute).presence || "image/#{ext.delete_prefix('.')}"
      mime = 'image/jpeg' if mime == 'image/jpg'
      attachments.inline[cid_name] = {
        mime_type: mime,
        content: File.binread(absolute)
      }
    end

    image_tag(attachments[cid_name].url, **)
  end

  def email_reseller_logo_tag(reseller, **)
    path = reseller.email_logo_path
    return if path.nil?

    email_image_tag(path, **)
  end

  def email_network_icon_tag(network, **)
    file = NETWORK_ICON_FILES[network.to_sym]
    return if file.nil?

    email_image_tag(Rails.root.join('app/assets/images', file), **)
  end

  # Filled primary CTA matching v2 `.btn-primary` (border-radius 3px, #25417c).
  def email_primary_button_tag(href, label, width: '155')
    style = [
      'margin-bottom: 15px',
      'padding: 5px 16px',
      'font-weight: 600',
      "color: #{V2[:white]}",
      "background-color: #{V2[:primary]}",
      "border: 1px solid #{V2[:primary]}",
      'border-radius: 3px',
      'display: inline-block',
      "font-family: #{V2[:font]}",
      'font-size: 14px',
      'line-height: 45px',
      'text-align: center',
      'text-decoration: none',
      "width: #{width}px",
      '-webkit-text-size-adjust: none'
    ].join(';')

    content_tag(:a, label, href: href, target: '_blank', class: 'button-mobile', style: style)
  end

  def panel_url_for(mail_type, panel_name)
    Rails.application.config.automation[:parameters][mail_type][:image_links][panel_name]
  end

  private

  def email_cid_name(absolute)
    digest = Digest::SHA256.hexdigest(absolute.to_s)[0, 8]
    "#{digest}_#{absolute.basename}"
  end
end
