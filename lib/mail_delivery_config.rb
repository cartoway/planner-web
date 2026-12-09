# frozen_string_literal: true

# Resolves From + optional SMTP override per mail type (app / driver / destination).
# Order per field: typed reseller → typed ENV → app reseller → app ENV → global.
module MailDeliveryConfig
  MAIL_TYPES = %i[app driver destination].freeze
  SMTP_PERMIT_KEYS = %i[address port user_name password authentication enable_starttls provider].freeze

  module_function

  def for(mail_type, reseller: nil)
    type = normalize_type(mail_type)
    smtp, smtp_source = resolve_smtp_with_source(type, reseller)
    {
      from: resolve_from(type, reseller),
      smtp_settings: smtp,
      provider: resolve_provider(reseller, smtp_source: smtp_source)
    }
  end

  # Placeholders for the admin form (effective defaults for this type).
  # Credential hints are same-type only: filling address alone does not inherit parent creds.
  def defaults_for(mail_type, reseller: nil)
    type = normalize_type(mail_type)
    cfg = self.for(type, reseller: reseller)
    smtp = cfg[:smtp_settings] || SmtpEnvSettings.to_h
    creds = same_type_credential_hints(type, reseller)
    {
      from: cfg[:from],
      address: smtp[:address].to_s,
      port: smtp[:port].to_s,
      user_name: creds[:user_name],
      authentication: smtp[:authentication].to_s,
      enable_starttls: smtp[:enable_starttls] != false,
      provider: cfg[:provider].to_s,
      password_set: creds[:password_set]
    }
  end

  # True when cascade finds a typed/app SMTP (ENV or reseller) — not bare global SMTP_*.
  def typed_smtp?(mail_type, reseller: nil)
    resolve_smtp_with_source(normalize_type(mail_type), reseller).first.present?
  end

  def resolve_from(type, reseller)
    layers_for(type).each do |layer|
      from = dig_settings(reseller, layer, 'from').presence
      return from if from

      from = ENV.fetch("SMTP_FROM_#{layer.to_s.upcase}", nil).presence
      return from if from
    end

    Rails.application.config.default_from_mail.presence || SmtpEnvSettings.default_from
  end

  def resolve_smtp_with_source(type, reseller)
    layers_for(type).each do |layer|
      raw = dig_settings(reseller, layer, 'smtp')
      if raw.is_a?(Hash)
        decrypted = decrypt_smtp_password(raw)
        # Undecryptable enc:v1 password — skip layer so ENV/app fallback can win.
        unless decrypted.nil?
          built = SmtpEnvSettings.override(decrypted)
          return [built, layer] if built
        end
      end

      built = SmtpEnvSettings.override_from_env("SMTP_#{layer.to_s.upcase}_")
      return [built, layer] if built
    end

    [nil, nil]
  end

  def resolve_provider(reseller, smtp_source:)
    return SmtpEnvSettings.provider unless smtp_source

    smtp = dig_settings(reseller, smtp_source, 'smtp')
    reseller_provider = smtp.is_a?(Hash) ? smtp.with_indifferent_access[:provider].presence : nil
    return reseller_provider.to_sym if reseller_provider

    env_provider = ENV.fetch("SMTP_#{smtp_source.to_s.upcase}_PROVIDER", nil).presence
    return env_provider.to_sym if env_provider

    SmtpEnvSettings.provider
  end

  def layers_for(type)
    type == :app ? %i[app] : [type, :app]
  end

  def normalize_type(mail_type)
    type = mail_type.to_sym
    raise ArgumentError, "Unknown mail_type: #{mail_type.inspect}" unless MAIL_TYPES.include?(type)

    type
  end

  def dig_settings(reseller, type, key)
    return nil unless reseller

    type_settings = reseller.mail_settings_for(type)
    return nil unless type_settings

    type_settings[key.to_s]
  end

  # Returns Hash, or nil when ciphertext cannot be decrypted (skip layer on send path).
  def decrypt_smtp_password(raw)
    h = raw.stringify_keys
    password = h['password']
    return h if password.blank?
    return h.merge('password' => password) unless SecretCrypto.encrypted?(password)

    plain = SecretCrypto.decrypt_or_nil(password, purpose: SecretCrypto::RESELLER_SMTP_PASSWORD)
    return nil if plain.nil?

    h.merge('password' => plain)
  end

  def same_type_credential_hints(type, reseller)
    raw = dig_settings(reseller, type, 'smtp')
    if raw.is_a?(Hash)
      h = raw.stringify_keys
      password = h['password']
      password_set =
        if password.blank?
          false
        elsif SecretCrypto.encrypted?(password)
          SecretCrypto.decrypt_or_nil(password, purpose: SecretCrypto::RESELLER_SMTP_PASSWORD).present?
        else
          password.present?
        end
      return { user_name: h['user_name'].to_s, password_set: password_set }
    end

    prefix = "SMTP_#{type.to_s.upcase}_"
    {
      user_name: ENV.fetch("#{prefix}USER_NAME", nil).to_s,
      password_set: ENV["#{prefix}PASSWORD"].present?
    }
  end
  private_class_method :normalize_type, :dig_settings, :decrypt_smtp_password, :layers_for,
                       :resolve_from, :resolve_smtp_with_source, :resolve_provider,
                       :same_type_credential_hints
end
