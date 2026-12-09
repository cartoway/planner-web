# frozen_string_literal: true

require 'test_helper'

class MailDeliveryConfigTest < ActiveSupport::TestCase
  setup do
    @reseller = resellers(:reseller_one)
  end

  test 'from falls back to application default_from_mail' do
    clear_typed_from_env!
    @reseller.update_columns(mail_settings: {})
    assert_equal Rails.application.config.default_from_mail, MailDeliveryConfig.for(:app, reseller: @reseller)[:from]
  end

  test 'from uses typed ENV before global default' do
    with_env('SMTP_FROM_DRIVER' => 'driver@example.com') do
      @reseller.update_columns(mail_settings: {})
      assert_equal 'driver@example.com', MailDeliveryConfig.for(:driver, reseller: @reseller)[:from]
      assert_equal Rails.application.config.default_from_mail, MailDeliveryConfig.for(:app, reseller: @reseller)[:from]
    end
  end

  test 'from uses reseller settings over ENV' do
    with_env('SMTP_FROM_DESTINATION' => 'env@example.com') do
      @reseller.update_columns(mail_settings: {
        'destination' => { 'from' => 'reseller@example.com' }
      })
      assert_equal 'reseller@example.com', MailDeliveryConfig.for(:destination, reseller: @reseller)[:from]
    end
  end

  test 'smtp_settings is nil when no typed override' do
    with_env('SMTP_ADDRESS' => 'smtp.global.test') do
      clear_typed_smtp_env!
      @reseller.update_columns(mail_settings: {})
      assert_nil MailDeliveryConfig.for(:app, reseller: @reseller)[:smtp_settings]
    end
  end

  test 'smtp_settings uses typed ENV when ADDRESS is set' do
    with_env(
      'SMTP_APP_ADDRESS' => 'smtp.app.test',
      'SMTP_APP_PORT' => '2525',
      'SMTP_APP_USER_NAME' => 'app-user',
      'SMTP_APP_PASSWORD' => 'secret',
      'SMTP_APP_PROVIDER' => 'brevo'
    ) do
      @reseller.update_columns(mail_settings: {})
      cfg = MailDeliveryConfig.for(:app, reseller: @reseller)
      assert_equal 'smtp.app.test', cfg[:smtp_settings][:address]
      assert_equal 2525, cfg[:smtp_settings][:port]
      assert_equal 'app-user', cfg[:smtp_settings][:user_name]
      assert_equal 'secret', cfg[:smtp_settings][:password]
      assert_equal :brevo, cfg[:provider]
    end
  end

  test 'smtp override without credentials sets blank user_name and password' do
    @reseller.update_columns(mail_settings: {
      'app' => { 'smtp' => { 'address' => 'smtp.only-address.test', 'enable_starttls' => false } }
    })
    cfg = MailDeliveryConfig.for(:app, reseller: @reseller)
    assert_equal 'smtp.only-address.test', cfg[:smtp_settings][:address]
    assert_equal false, cfg[:smtp_settings][:enable_starttls]
    assert_equal '', cfg[:smtp_settings][:user_name]
    assert_equal '', cfg[:smtp_settings][:password]
  end

  test 'defaults_for credential hints stay same-type (no app password leak into driver placeholders)' do
    @reseller.update_columns(mail_settings: {
      'app' => {
        'smtp' => { 'address' => 'smtp.app.test', 'user_name' => 'app-user', 'password' => 'app-pass' }
      }
    })
    defaults = MailDeliveryConfig.defaults_for(:driver, reseller: @reseller)
    assert_equal 'smtp.app.test', defaults[:address]
    assert_equal '', defaults[:user_name]
    refute defaults[:password_set]
  end

  test 'typed_smtp? is true for app ENV and false without typed or reseller smtp' do
    clear_typed_smtp_env!
    @reseller.update_columns(mail_settings: {})
    refute MailDeliveryConfig.typed_smtp?(:app, reseller: @reseller)

    with_env('SMTP_APP_ADDRESS' => 'smtp.app.env') do
      assert MailDeliveryConfig.typed_smtp?(:app, reseller: @reseller)
      assert MailDeliveryConfig.typed_smtp?(:driver, reseller: @reseller)
    end
  end

  test 'typed_smtp? and for tolerate invalid reseller port without raising' do
    clear_typed_smtp_env!
    @reseller.update_columns(mail_settings: {
      'app' => { 'smtp' => { 'address' => 'smtp.test', 'port' => 'bad' } }
    })
    assert MailDeliveryConfig.typed_smtp?(:app, reseller: @reseller)
    assert_equal 587, MailDeliveryConfig.for(:app, reseller: @reseller)[:smtp_settings][:port]
  end

  test 'smtp_settings uses reseller over typed ENV and decrypts password' do
    with_env('SMTP_DRIVER_ADDRESS' => 'smtp.env.test') do
      @reseller.update!(mail_settings: {
        'driver' => {
          'from' => 'driver@brand.test',
          'smtp' => {
            'address' => 'smtp.reseller.test',
            'user_name' => 'r-user',
            'password' => 'r-pass',
            'provider' => 'mailgun'
          }
        }
      })
      stored = @reseller.reload.mail_settings.dig('driver', 'smtp', 'password')
      assert SecretCrypto.encrypted?(stored)
      refute_equal 'r-pass', stored

      cfg = MailDeliveryConfig.for(:driver, reseller: @reseller)
      assert_equal 'smtp.reseller.test', cfg[:smtp_settings][:address]
      assert_equal 'r-pass', cfg[:smtp_settings][:password]
      assert_equal :mailgun, cfg[:provider]
    end
  end

  test 'smtp without address is ignored' do
    @reseller.update_columns(mail_settings: {
      'app' => { 'smtp' => { 'user_name' => 'orphan' } }
    })
    assert_nil MailDeliveryConfig.for(:app, reseller: @reseller)[:smtp_settings]
  end

  test 'defaults_for exposes ENV or global placeholders without reseller' do
    with_env(
      'SMTP_FROM_APP' => 'app@env.test',
      'SMTP_APP_USER_NAME' => 'app-user',
      'SMTP_APP_PASSWORD' => 'app-secret',
      'SMTP_ADDRESS' => 'smtp.global.test',
      'SMTP_PORT' => '465',
      'SMTP_AUTHENTICATION' => 'login',
      'SMTP_PROVIDER' => 'brevo'
    ) do
      defaults = MailDeliveryConfig.defaults_for(:app)
      assert_equal 'app@env.test', defaults[:from]
      assert_equal 'smtp.global.test', defaults[:address]
      assert_equal '465', defaults[:port]
      assert_equal 'app-user', defaults[:user_name]
      assert_equal 'login', defaults[:authentication]
      assert_equal 'brevo', defaults[:provider]
      assert defaults[:password_set]
    end
  end

  test 'driver and destination fall back to app reseller settings' do
    @reseller.update!(mail_settings: {
      'app' => {
        'from' => 'app@brand.test',
        'smtp' => {
          'address' => 'smtp.app.test',
          'user_name' => 'app-user',
          'password' => 'app-pass',
          'provider' => 'brevo'
        }
      }
    })

    %i[driver destination].each do |mail_type|
      cfg = MailDeliveryConfig.for(mail_type, reseller: @reseller)
      assert_equal 'app@brand.test', cfg[:from], mail_type
      assert_equal 'smtp.app.test', cfg[:smtp_settings][:address], mail_type
      assert_equal 'app-pass', cfg[:smtp_settings][:password], mail_type
      assert_equal :brevo, cfg[:provider], mail_type
    end
  end

  test 'driver settings override app fallback' do
    @reseller.update!(mail_settings: {
      'app' => {
        'from' => 'app@brand.test',
        'smtp' => { 'address' => 'smtp.app.test', 'password' => 'app-pass', 'provider' => 'brevo' }
      },
      'driver' => {
        'from' => 'driver@brand.test',
        'smtp' => { 'address' => 'smtp.driver.test', 'password' => 'driver-pass', 'provider' => 'mailgun' }
      }
    })

    cfg = MailDeliveryConfig.for(:driver, reseller: @reseller)
    assert_equal 'driver@brand.test', cfg[:from]
    assert_equal 'smtp.driver.test', cfg[:smtp_settings][:address]
    assert_equal 'driver-pass', cfg[:smtp_settings][:password]
    assert_equal :mailgun, cfg[:provider]

    destination = MailDeliveryConfig.for(:destination, reseller: @reseller)
    assert_equal 'app@brand.test', destination[:from]
    assert_equal 'smtp.app.test', destination[:smtp_settings][:address]
  end

  test 'driver falls back to app ENV when typed driver ENV is absent' do
    with_env(
      'SMTP_FROM_APP' => 'app@env.test',
      'SMTP_APP_ADDRESS' => 'smtp.app.env',
      'SMTP_APP_PROVIDER' => 'sendgrid'
    ) do
      @reseller.update_columns(mail_settings: {})
      cfg = MailDeliveryConfig.for(:driver, reseller: @reseller)
      assert_equal 'app@env.test', cfg[:from]
      assert_equal 'smtp.app.env', cfg[:smtp_settings][:address]
      assert_equal :sendgrid, cfg[:provider]
    end
  end

  test 'undecryptable reseller smtp password skips layer and falls back to app ENV' do
    with_env(
      'SMTP_APP_ADDRESS' => 'smtp.app.env',
      'SMTP_APP_PASSWORD' => 'env-pass',
      'SMTP_APP_PROVIDER' => 'sendgrid'
    ) do
      bad_cipher = 'enc:v1:not-a-valid-message-encryptor-payload'
      @reseller.update_columns(mail_settings: {
        'destination' => {
          'smtp' => { 'address' => 'smtp.broken.test', 'password' => bad_cipher }
        }
      })
      cfg = MailDeliveryConfig.for(:destination, reseller: @reseller)
      assert_equal 'smtp.app.env', cfg[:smtp_settings][:address]
      assert_equal 'env-pass', cfg[:smtp_settings][:password]
      assert_equal :sendgrid, cfg[:provider]
    end
  end

  private

  def clear_typed_from_env!
    %w[SMTP_FROM_APP SMTP_FROM_DRIVER SMTP_FROM_DESTINATION].each { |key| ENV.delete(key) }
  end

  def clear_typed_smtp_env!
    MailDeliveryConfig::MAIL_TYPES.each do |type|
      %w[ADDRESS PORT USER_NAME PASSWORD AUTHENTICATION ENABLE_STARTTLS PROVIDER].each do |suffix|
        ENV.delete("SMTP_#{type.to_s.upcase}_#{suffix}")
      end
    end
  end

  def with_env(vars)
    previous = vars.keys.index_with { |key| ENV.fetch(key, nil) }
    clear_typed_from_env!
    clear_typed_smtp_env!
    vars.each { |key, value| ENV[key] = value }
    yield
  ensure
    previous.each do |key, value|
      value.nil? ? ENV.delete(key) : ENV[key] = value
    end
  end
end
