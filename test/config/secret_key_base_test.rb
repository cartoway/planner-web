# frozen_string_literal: true

require 'test_helper'

class SecretKeyBaseTest < ActiveSupport::TestCase
  test 'test environment has a secret_key_base for SecretCrypto' do
    assert Rails.application.secret_key_base.present?
    cipher = SecretCrypto.encrypt('ping', purpose: SecretCrypto::RESELLER_SMTP_PASSWORD)
    assert SecretCrypto.encrypted?(cipher)
    assert_equal 'ping', SecretCrypto.decrypt(cipher, purpose: SecretCrypto::RESELLER_SMTP_PASSWORD)
  end
end
