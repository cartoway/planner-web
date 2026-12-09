# frozen_string_literal: true

require 'test_helper'

class SecretCryptoTest < ActiveSupport::TestCase
  PURPOSE = SecretCrypto::RESELLER_SMTP_PASSWORD

  test 'encrypt then decrypt roundtrips and stores prefixed ciphertext' do
    cipher = SecretCrypto.encrypt('s3cret', purpose: PURPOSE)
    assert SecretCrypto.encrypted?(cipher)
    assert_equal 's3cret', SecretCrypto.decrypt(cipher, purpose: PURPOSE)
  end

  test 'decrypt leaves legacy plaintext unchanged' do
    assert_equal 'legacy', SecretCrypto.decrypt('legacy', purpose: PURPOSE)
  end

  test 'encrypt is idempotent on already encrypted values' do
    cipher = SecretCrypto.encrypt('s3cret', purpose: PURPOSE)
    assert_equal cipher, SecretCrypto.encrypt(cipher, purpose: PURPOSE)
  end

  test 'different purposes do not decrypt each other' do
    cipher = SecretCrypto.encrypt('s3cret', purpose: PURPOSE)
    assert_raises(ActiveSupport::MessageEncryptor::InvalidMessage) do
      SecretCrypto.decrypt(cipher, purpose: SecretCrypto::RESELLER_MESSAGING_SECRET)
    end
  end

  test 'decrypt_or_nil returns nil for ciphertext encrypted with another secret_key_base' do
    cipher = SecretCrypto.encrypt('s3cret', purpose: PURPOSE)
    other = ActiveSupport::KeyGenerator.new('other-secret-key-base').generate_key(PURPOSE, 32)
    SecretCrypto.stubs(:encryptor_for).with(PURPOSE).returns(ActiveSupport::MessageEncryptor.new(other))
    assert_nil SecretCrypto.decrypt_or_nil(cipher, purpose: PURPOSE)
  end

  test 'encrypt_keys and decrypt_keys walk nested hashes' do
    raw = {
      'vonage' => { 'api_key' => 'key', 'api_secret' => 'secret' },
      'sms_partner' => { 'api_key' => 'partner' }
    }
    encrypted = SecretCrypto.encrypt_keys(raw, keys: %w[api_secret], purpose: SecretCrypto::RESELLER_MESSAGING_SECRET)
    assert_equal 'key', encrypted.dig('vonage', 'api_key')
    assert SecretCrypto.encrypted?(encrypted.dig('vonage', 'api_secret'))
    assert_equal 'partner', encrypted.dig('sms_partner', 'api_key')

    decrypted = SecretCrypto.decrypt_keys(encrypted, keys: %w[api_secret], purpose: SecretCrypto::RESELLER_MESSAGING_SECRET)
    assert_equal 'secret', decrypted.dig('vonage', 'api_secret')
  end
end
