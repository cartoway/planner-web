# frozen_string_literal: true

require 'test_helper'

class ResellerTest < ActiveSupport::TestCase
  setup do
    @reseller = resellers(:reseller_one)
  end

  test 'email_logo_path falls back to default png when no upload' do
    assert_nil @reseller.logo_small.url
    assert_nil @reseller.logo_large.url
    path = @reseller.email_logo_path
    assert path
    assert_equal 'logo.png', File.basename(path)
    assert File.exist?(path)
  end

  test 'email_logo_path prefers uploaded png over default' do
    custom = Rails.root.join('tmp/reseller_brand_logo.png')
    FileUtils.mkdir_p(custom.dirname)
    payload = File.binread(Rails.root.join('test/fixtures/logo/logo.png')).dup
    payload[-1] = (payload[-1].ord ^ 0xff).chr
    File.binwrite(custom, payload)

    @reseller.logo_large = Rack::Test::UploadedFile.new(custom, 'image/png')
    @reseller.save!

    path = @reseller.email_logo_path
    assert_equal payload, File.binread(path)
    assert_includes File.basename(path), 'reseller_brand_logo'
  end

  test 'email_logo_path returns nil for svg-only upload' do
    @reseller.logo_large = Rack::Test::UploadedFile.new(
      Rails.root.join('app/assets/images/logo.svg'),
      'image/svg+xml'
    )
    @reseller.save!

    assert_nil @reseller.email_logo_path
  end

  test 'encrypts smtp passwords in mail_settings on save' do
    @reseller.update!(mail_settings: {
      'app' => {
        'from' => 'app@brand.test',
        'smtp' => {
          'address' => 'smtp.brand.test',
          'password' => 'plain-secret'
        }
      }
    })
    cipher = @reseller.reload.mail_settings.dig('app', 'smtp', 'password')
    assert SecretCrypto.encrypted?(cipher)
    assert_equal 'plain-secret', SecretCrypto.decrypt(cipher, purpose: SecretCrypto::RESELLER_SMTP_PASSWORD)
  end

  test 'custom from without smtp address is invalid' do
    %w[SMTP_APP_ADDRESS SMTP_DRIVER_ADDRESS SMTP_DESTINATION_ADDRESS].each { |k| ENV.delete(k) }
    @reseller.mail_settings = { 'app' => { 'from' => 'custom@brand.test' } }
    refute @reseller.valid?
    assert @reseller.errors[:mail_settings].any?
  end

  test 'driver custom from is valid when app smtp is present' do
    @reseller.mail_settings = {
      'app' => { 'smtp' => { 'address' => 'smtp.app.test' } },
      'driver' => { 'from' => 'driver@brand.test' }
    }
    assert @reseller.valid?
  end

  test 'custom from is valid when typed SMTP ENV is present' do
    ENV['SMTP_APP_ADDRESS'] = 'smtp.app.env'
    @reseller.mail_settings = { 'app' => { 'from' => 'custom@brand.test' } }
    assert @reseller.valid?
  ensure
    ENV.delete('SMTP_APP_ADDRESS')
  end

  test 'invalid smtp port rejects non-decimal values' do
    @reseller.mail_settings = {
      'app' => { 'from' => 'a@b.test', 'smtp' => { 'address' => 'smtp.test', 'port' => '0x1F' } }
    }
    refute @reseller.valid?
    assert @reseller.errors[:mail_settings].any?
  end

  test 'sanitize_mail_settings keeps enable_starttls false' do
    sanitized = Reseller.sanitize_mail_settings(
      { 'app' => { 'smtp' => { 'address' => 'smtp.test', 'enable_starttls' => false } } },
      previous: {}
    )
    assert_equal false, sanitized.dig('app', 'smtp', 'enable_starttls')
  end

  test 'sanitize_mail_settings keeps previous password when blank' do
    previous = {
      'app' => {
        'from' => 'app@brand.test',
        'smtp' => { 'address' => 'smtp.brand.test', 'user_name' => 'u', 'password' => 'enc:v1:keep-me' }
      }
    }
    sanitized = Reseller.sanitize_mail_settings(
      { 'app' => { 'from' => 'app@brand.test', 'smtp' => { 'address' => 'smtp.brand.test', 'user_name' => 'u', 'password' => '' } } },
      previous: previous
    )
    assert_equal 'enc:v1:keep-me', sanitized.dig('app', 'smtp', 'password')
  end

  test 'sanitize_mail_settings drops previous password when address changes' do
    previous = {
      'app' => { 'smtp' => { 'address' => 'smtp.old.test', 'user_name' => 'u', 'password' => 'enc:v1:secret' } }
    }
    sanitized = Reseller.sanitize_mail_settings(
      { 'app' => { 'smtp' => { 'address' => 'smtp.new.test', 'user_name' => 'u', 'password' => '' } } },
      previous: previous
    )
    assert_nil sanitized.dig('app', 'smtp', 'password')
  end

  test 'sanitize_mail_settings strips fake enc:v1 password from form' do
    sanitized = Reseller.sanitize_mail_settings(
      { 'app' => { 'smtp' => { 'address' => 'smtp.test', 'password' => 'enc:v1:not-real' } } },
      previous: {}
    )
    assert_nil sanitized.dig('app', 'smtp', 'password')
  end

  test 'mail_settings_password_present? is true only when stored' do
    refute @reseller.mail_settings_password_present?(:app)
    @reseller.update_columns(mail_settings: {
      'app' => { 'smtp' => { 'address' => 'smtp.test', 'password' => 'enc:v1:x' } }
    })
    assert @reseller.mail_settings_password_present?(:app)
  end

  test 'sanitize_mail_settings drops smtp without address' do
    sanitized = Reseller.sanitize_mail_settings(
      { 'app' => { 'from' => 'app@brand.test', 'smtp' => { 'user_name' => 'orphan' } } },
      previous: {}
    )
    assert_equal({ 'app' => { 'from' => 'app@brand.test' } }, sanitized)
  end

  test 'encrypts messaging secrets on save' do
    @reseller.update!(messagings: {
      'vonage' => { 'enable' => true, 'api_key' => 'key', 'api_secret' => 'secret' }
    })
    stored = @reseller.reload.messagings['vonage']
    assert SecretCrypto.encrypted?(stored['api_key'])
    assert SecretCrypto.encrypted?(stored['api_secret'])
  end

  test 'creates default permissions and driver roles on create' do
    host = "reseller-test-#{SecureRandom.hex(6)}.example.test"
    reseller = Reseller.create!(host: host, name: 'New reseller for role test')
    assert_equal 2, reseller.reload.roles.count

    role = reseller.roles.find_by!(ref: Role.default_permissions_role_ref)
    assert_equal Role.default_permissions_role_ref, role.ref
    assert_equal role.id, reseller.reload.default_role_id
    assert_equal I18n.t('admin.roles.default_permissions_role_name'), role.name
    assert_equal Role.default_new_reseller_role_icon, role.icon
    assert_equal(
      Preferences::Catalog.baseline_role_planning_toolbar_json,
      role.planning_toolbar
    )
    assert_equal(
      Preferences::Catalog.baseline_role_spaces_json,
      role.spaces
    )

    driver = reseller.roles.find_by!(ref: Role.default_driver_role_ref)
    assert_equal driver.id, reseller.default_driver_role_id
    assert_equal 'Default driver', driver.name
    assert_equal Role.default_driver_role_icon, driver.icon
    assert driver.spaces['operations_mobile']['usable']
    refute Preferences::Catalog::WEB_SPACE_KEYS.any? { |key| driver.spaces.dig(key, 'usable') }
    assert_equal OperationsMobile.driver_default['capabilities'], driver.operations_mobile['capabilities']

    reseller_id = reseller.id
    assert_difference(-> { Role.where(reseller_id: reseller_id).count }, -2) do
      reseller.destroy!
    end
  end

  test 'create_default_permissions_role_for! is idempotent' do
    host = "reseller-idem-#{SecureRandom.hex(6)}.example.test"
    reseller = Reseller.create!(host: host, name: 'Idempotent role test')
    assert_equal 2, reseller.reload.roles.count

    reseller.reload

    assert_no_difference(-> { reseller.roles.count }) do
      Role.create_default_permissions_role_for!(reseller)
      Role.create_default_driver_role_for!(reseller)
    end

    reseller_id = reseller.id
    assert_difference(-> { Role.where(reseller_id: reseller_id).count }, -2) do
      reseller.destroy!
    end
  end

  test 'create_default_system_roles callback stays idempotent when invoked twice' do
    host = "reseller-dup-cb-#{SecureRandom.hex(6)}.example.test"
    reseller = Reseller.create!(host: host, name: 'Duplicate callback test')
    assert_equal 2, reseller.reload.roles.count

    assert_no_difference(-> { reseller.roles.count }) do
      reseller.send(:create_default_system_roles)
    end

    assert_equal 2, reseller.reload.roles.count
    reseller.destroy!
  end

  test 'allows several roles with no ref for the same reseller' do
    reseller = @reseller
    ops = Preferences::Catalog.normalize_planning_toolbar({})
    spaces = Preferences::Catalog.normalize_spaces({})
    Role.create!(
      reseller: reseller,
      name: "Sans ref A #{SecureRandom.hex(4)}",
      ref: nil,
      planning_toolbar: ops,
      spaces: spaces
    )
    role_b = Role.create!(
      reseller: reseller,
      name: "Sans ref B #{SecureRandom.hex(4)}",
      ref: '',
      planning_toolbar: ops,
      spaces: spaces
    )
    assert_nil role_b.ref
    assert role_b.persisted?
  end

  test 'can add a second role using no_role catalog seeds (same pattern as db/seeds.rb)' do
    host = "reseller-seed-role-#{SecureRandom.hex(6)}.example.test"
    reseller = Reseller.create!(host: host, name: 'Extra role reseller')

    assert_equal 2, reseller.roles.count

    Role.create!(
      reseller: reseller,
      name: 'Secondary seed role',
      ref: "seed_extra_#{SecureRandom.hex(4)}",
      planning_toolbar: Preferences::Catalog.normalize_planning_toolbar(Preferences::Catalog.no_role_planning_toolbar_seed_hash),
      spaces: Preferences::Catalog.normalize_spaces(Preferences::Catalog.no_role_spaces_seed_hash)
    )

    assert_equal 3, reseller.roles.count
  end

  test 'should call invalidate cache after update' do
    ResellerCacheService.expects(:invalidate).once.with(@reseller.host)
    @reseller.update!(name: 'New Name')
  end

  test 'default profile and router must be set together' do
    @reseller.default_profile_id = profiles(:profile_one).id
    assert_not @reseller.valid?
    assert_includes @reseller.errors[:base], I18n.t('activerecord.errors.models.reseller.default_profile_and_router_mismatch')
  end

  test 'default router must belong to default profile' do
    @reseller.assign_attributes(
      default_profile_id: profiles(:profile_one).id,
      default_router_id: routers(:router_two).id
    )
    assert_not @reseller.valid?
    assert_includes @reseller.errors[:default_router_id], I18n.t('activerecord.errors.models.reseller.attributes.default_router_id.invalid')
  end

  test 'apply_defaults_to_customer sets profile and router from reseller' do
    profile = profiles(:profile_one)
    router = routers(:router_one)
    @reseller.update!(
      default_profile_id: profile.id,
      default_router_id: router.id
    )
    customer = @reseller.customers.build
    customer.valid?

    assert_equal profile.id, customer.profile_id
    assert_equal router.id, customer.router_id
    assert_equal 'time', customer.router_dimension
  end

  test 'default_permissions_role_ref raises when default_role.ref is missing or blank in config' do
    Role.stubs(:default_role_yaml_hash).returns({})
    error = assert_raises(ArgumentError) { Role.default_permissions_role_ref }
    assert_equal I18n.t('activerecord.errors.models.role.default_role_config_missing_ref'), error.message
  ensure
    Role.unstub(:default_role_yaml_hash)
  end
end
