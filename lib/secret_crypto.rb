# frozen_string_literal: true

# Encrypts third-party secrets at rest (SMTP passwords, API keys, …).
# Uses ActiveSupport::MessageEncryptor keyed from secret_key_base — no extra gem.
#
# Each call site passes a stable +purpose+ so keys stay compartmentalized.
# Legacy plaintext values decrypt as-is (no prefix) until re-saved.
module SecretCrypto
  PREFIX = 'enc:v1:'

  # Stable key-derivation purposes (do not rename once data is encrypted).
  RESELLER_SMTP_PASSWORD = 'reseller.mail_settings.smtp.password'
  RESELLER_MESSAGING_SECRET = 'reseller.messagings.secret'

  module_function

  def encrypt(plain, purpose:)
    return plain if plain.blank? || encrypted?(plain)

    PREFIX + encryptor_for(purpose).encrypt_and_sign(plain.to_s)
  end

  # Raises ActiveSupport::MessageEncryptor::InvalidMessage on bad ciphertext / wrong key.
  def decrypt(value, purpose:)
    return value if value.blank?
    return value unless encrypted?(value)

    encryptor_for(purpose).decrypt_and_verify(value.to_s.delete_prefix(PREFIX))
  end

  # Soft decrypt for display/admin paths that must not 500 on rotated SECRET_KEY_BASE.
  def decrypt_or_nil(value, purpose:)
    decrypt(value, purpose: purpose)
  rescue ActiveSupport::MessageEncryptor::InvalidMessage
    Rails.logger.warn("SecretCrypto.decrypt_or_nil failed purpose=#{purpose}")
    nil
  end

  def encrypted?(value)
    value.to_s.start_with?(PREFIX)
  end

  # Encrypt listed leaf keys in a nested Hash (string/symbol keys). Returns a new Hash.
  def encrypt_keys(hash, keys:, purpose:)
    transform_keys(hash, keys: keys) { |value| encrypt(value, purpose: purpose) }
  end

  # Decrypt listed leaf keys in a nested Hash. Returns a new Hash.
  def decrypt_keys(hash, keys:, purpose:)
    transform_keys(hash, keys: keys) { |value| decrypt(value, purpose: purpose) }
  end

  def encryptor_for(purpose)
    raise ArgumentError, 'purpose is required' if purpose.blank?

    encryptors[purpose.to_s] ||= begin
      key = Rails.application.key_generator.generate_key(purpose.to_s, 32)
      ActiveSupport::MessageEncryptor.new(key)
    end
  end
  private_class_method :encryptor_for

  def encryptors
    @encryptors ||= {}
  end
  private_class_method :encryptors

  def transform_keys(hash, keys:)
    return hash unless hash.is_a?(Hash)

    key_set = keys.map(&:to_s)
    hash.each_with_object({}) do |(key, value), out|
      key_s = key.to_s
      out[key_s] = if key_set.include?(key_s)
                     yield(value)
                   elsif value.is_a?(Hash)
                     transform_keys(value, keys: keys) { |nested| yield(nested) }
                   else
                     value
                   end
    end
  end
  private_class_method :transform_keys
end
