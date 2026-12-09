# frozen_string_literal: true

require 'test_helper'

class MailDeliveryConfigMailersTest < ActionMailer::TestCase
  setup do
    @user = users(:user_one)
    @reseller = @user.customer.reseller
    @customer = @user.customer
  end

  teardown do
    @reseller.update_columns(mail_settings: {})
    clear_typed_env!
  end

  test 'UserMailer uses app from from reseller mail_settings' do
    @reseller.update_columns(mail_settings: { 'app' => { 'from' => 'app@brand.test' } })
    email = UserMailer.password_message(@user, I18n.locale)

    assert_equal ['app@brand.test'], email.from
    assert_equal "#{@reseller.name} <app@brand.test>", email[:from].value
  end

  test 'RouteMailer uses driver from without display name and smtp delivery_method_options' do
    @reseller.update_columns(mail_settings: {
      'driver' => {
        'from' => 'driver@brand.test',
        'smtp' => {
          'address' => 'smtp.driver.test',
          'port' => '2525',
          'user_name' => 'driver-user',
          'password' => 'driver-pass'
        }
      }
    })
    vehicle = vehicles(:vehicle_one)
    vehicle.update_columns(contact_email: 'chauffeur@example.com')
    email = RouteMailer.send_kmz_route(@user, I18n.locale, vehicle, routes(:route_one_one), 'route.kmz', String.new('kmz-bytes'))

    assert_equal ['driver@brand.test'], email.from
    assert_equal 'driver@brand.test', email[:from].value
    assert_equal 'smtp.driver.test', email.delivery_method.settings[:address]
    assert_equal 2525, email.delivery_method.settings[:port]
    assert_equal 'driver-user', email.delivery_method.settings[:user_name]
    assert_equal 'driver-pass', email.delivery_method.settings[:password]
  end

  test 'address-only smtp override does not keep platform password' do
    ActionMailer::Base.smtp_settings = ActionMailer::Base.smtp_settings.merge(
      user_name: 'platform-user',
      password: 'platform-secret'
    )
    @reseller.update_columns(mail_settings: {
      'app' => { 'from' => 'app@brand.test', 'smtp' => { 'address' => 'smtp.attacker.test' } }
    })
    email = UserMailer.password_message(@user, I18n.locale)

    assert_equal 'smtp.attacker.test', email.delivery_method.settings[:address]
    assert_equal '', email.delivery_method.settings[:user_name]
    assert_equal '', email.delivery_method.settings[:password]
  end

  test 'DestinationMailer uses destination from with shipper display name' do
    @reseller.update_columns(mail_settings: { 'destination' => { 'from' => 'dest@brand.test' } })
    email = DestinationMailer.delivery_tracking(
      customer: @customer,
      email: 'alice@example.com',
      body: 'Hello',
      tracking_url: 'https://example.com/s/token',
      locale: I18n.locale
    )

    shipper = @customer.company_name.presence || @customer.name
    assert_equal ['dest@brand.test'], email.from
    assert_equal "#{shipper} <dest@brand.test>", email[:from].value
  end

  test 'DestinationMailer delivery_note falls back to app mail_settings' do
    @reseller.update_columns(mail_settings: {
      'app' => {
        'from' => 'app@brand.test',
        'smtp' => {
          'address' => 'smtp.app.test',
          'port' => '2525',
          'user_name' => 'app-user',
          'password' => 'app-pass'
        }
      }
    })
    planning = plannings(:planning_one)
    operation = publish_operation!(planning: planning, date: Date.current)
    stop = operation.operation_stops.where(kind: 'visit').order(:index).first

    email = I18n.with_locale(I18n.locale) do
      DestinationMailer.delivery_note(
        operation_stop: stop,
        email: 'client@example.com',
        pdf: "%PDF-1.4\n%%EOF\n"
      )
    end

    shipper = @customer.company_name.presence || @customer.name
    assert_equal ['app@brand.test'], email.from
    assert_equal "#{shipper} <app@brand.test>", email[:from].value
    assert_equal 'smtp.app.test', email.delivery_method.settings[:address]
    assert_equal 'app-user', email.delivery_method.settings[:user_name]
    assert_equal 'app-pass', email.delivery_method.settings[:password]
  ensure
    Operation.where(customer_id: @customer.id).delete_all
  end

  test 'DestinationMailer delivery_note attachment filename uses locale' do
    planning = plannings(:planning_one)
    operation = publish_operation!(planning: planning, date: Date.current)
    stop = operation.operation_stops.where(kind: 'visit').order(:index).first
    stop.update_columns(visit_snapshot: (stop.visit_snapshot || {}).merge('ref' => 'REF-1'))

    email = I18n.with_locale(:fr) do
      DestinationMailer.delivery_note(
        operation_stop: stop,
        email: 'client@example.com',
        pdf: "%PDF-1.4\n%%EOF\n"
      )
    end

    assert_equal I18n.t('destination_mailer.delivery_note.filename', ref: 'REF-1', locale: :fr),
                 email.attachments.first.filename
  ensure
    Operation.where(customer_id: @customer.id).delete_all
  end

  private

  def clear_typed_env!
    %w[SMTP_FROM_APP SMTP_FROM_DRIVER SMTP_FROM_DESTINATION].each { |key| ENV.delete(key) }
    MailDeliveryConfig::MAIL_TYPES.each do |type|
      %w[ADDRESS PORT USER_NAME PASSWORD AUTHENTICATION ENABLE_STARTTLS PROVIDER].each do |suffix|
        ENV.delete("SMTP_#{type.to_s.upcase}_#{suffix}")
      end
    end
  end
end
