# frozen_string_literal: true

# Classic SMTP settings from ENV (with safe local defaults).
# +override+ builds a partial SMTP hash for typed/reseller overrides (nil without address).
module SmtpEnvSettings
  DEFAULTS = {
    port: 587,
    authentication: 'plain',
    enable_starttls: true,
    open_timeout: 5,
    read_timeout: 5
  }.freeze

  module_function

  def to_h
    {
      # Compose often injects SMTP_*=${SMTP_*:-} as "" when unset; treat blank as missing.
      address: (ENV['SMTP_ADDRESS'].presence || 'smtp.example.com').to_s.strip,
      port: Integer(ENV['SMTP_PORT'].presence || DEFAULTS[:port]),
      user_name: (ENV['SMTP_USER_NAME'].presence || 'robot@example.com').to_s.strip,
      password: ENV['SMTP_PASSWORD'].to_s,
      authentication: ENV['SMTP_AUTHENTICATION'].presence || DEFAULTS[:authentication],
      enable_starttls: parse_bool(ENV.fetch('SMTP_ENABLE_STARTTLS', nil), default: DEFAULTS[:enable_starttls]),
      open_timeout: Integer(ENV['SMTP_OPEN_TIMEOUT'].presence || DEFAULTS[:open_timeout]),
      read_timeout: Integer(ENV['SMTP_READ_TIMEOUT'].presence || DEFAULTS[:read_timeout])
    }
  end

  # Partial override for ActionMailer delivery_method_options.
  # Always sets user_name/password (possibly "") so merge cannot reuse platform credentials
  # when only address is overridden (exfil / spoof risk).
  def override(raw)
    return nil unless raw.is_a?(Hash)

    h = raw.with_indifferent_access
    address = h[:address].to_s.strip.presence
    return nil unless address

    {
      address: address,
      port: safe_int(h[:port], DEFAULTS[:port]),
      authentication: h[:authentication].presence || DEFAULTS[:authentication],
      enable_starttls: parse_bool(h.key?(:enable_starttls) ? h[:enable_starttls] : nil, default: DEFAULTS[:enable_starttls]),
      open_timeout: safe_int(h[:open_timeout].presence || ENV.fetch('SMTP_OPEN_TIMEOUT', nil), DEFAULTS[:open_timeout]),
      read_timeout: safe_int(h[:read_timeout].presence || ENV.fetch('SMTP_READ_TIMEOUT', nil), DEFAULTS[:read_timeout]),
      user_name: h[:user_name].to_s.strip,
      password: h[:password].to_s
    }
  end

  def override_from_env(prefix)
    override(
      address: ENV.fetch("#{prefix}ADDRESS", nil),
      port: ENV.fetch("#{prefix}PORT", nil),
      user_name: ENV.fetch("#{prefix}USER_NAME", nil),
      password: ENV.fetch("#{prefix}PASSWORD", nil),
      authentication: ENV.fetch("#{prefix}AUTHENTICATION", nil),
      enable_starttls: ENV.key?("#{prefix}ENABLE_STARTTLS") ? ENV.fetch("#{prefix}ENABLE_STARTTLS", nil) : nil
    )
  end

  def provider
    ENV['SMTP_PROVIDER'].presence&.to_sym
  end

  def default_from
    ENV['SMTP_DEFAULT_FROM'].presence || 'root@localhost'
  end

  # :smtp (default) | :letter_opener_web | :letter_opener | :test
  # letter_opener → letter_opener_web in containers (no local browser to open).
  def delivery_method
    raw = ENV['SMTP_DELIVERY_METHOD'].presence || 'smtp'
    raw = 'letter_opener_web' if raw == 'letter_opener'
    raw.to_sym
  end

  def parse_bool(value, default:)
    return default if value.nil? || (value.respond_to?(:empty?) && value.empty? && value != false)

    ActiveModel::Type::Boolean.new.cast(value)
  end

  def safe_int(value, default)
    raw = (value.presence || default).to_s
    return default unless raw.match?(/\A\d+\z/)

    Integer(raw)
  end
  private_class_method :parse_bool, :safe_int
end
