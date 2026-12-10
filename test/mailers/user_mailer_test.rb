require 'test_helper'

class UserMailerTest < ActionMailer::TestCase

  test 'should send password email' do
    user_one = users(:user_one)
    reseller_name = user_one.customer.reseller&.name
    email = UserMailer.password_message(user_one, I18n.locale)

    assert_emails 1 do
      email.deliver_now
    end

    assert_equal ['u1@plop.com'], email.to
    assert_equal I18n.t('user_mailer.password.subject', name: reseller_name), email.subject
    html = html_of(email)
    assert_includes html, EmailHelper::V2[:primary]
    assert_includes html, "background-color: #{EmailHelper::V2[:primary]}"
    assert_includes html, 'Montserrat'
    assert_includes html, 'text-align: center;'
    refute_includes html, '#13b0ca'
  end

  test 'password email includes mail_type reseller_id and customer_id tags' do
    user_one = users(:user_one)
    email = UserMailer.password_message(user_one, I18n.locale)
    tags = JSON.parse(email['X-SIB-API'].to_s).fetch('tags')

    assert_includes tags, 'mail_type:password_message'
    assert_includes tags, "reseller_id:#{user_one.customer.reseller_id}"
    assert_includes tags, "customer_id:#{user_one.customer_id}"
  end

  test 'should send password email with uploaded image' do
    user_one = users(:user_one)
    reseller = user_one.customer.reseller
    reseller_name = user_one.customer.reseller&.name

    custom = Rails.root.join('tmp/reseller_brand_logo.png')
    FileUtils.mkdir_p(custom.dirname)
    payload = File.binread(Rails.root.join('test/fixtures/logo/logo.png')).dup
    payload[-1] = (payload[-1].ord ^ 0xff).chr
    File.binwrite(custom, payload)
    fallback = File.binread(Rails.root.join('app/assets/images/logo.png'))

    reseller.logo_large = Rack::Test::UploadedFile.new(custom, 'image/png')
    reseller.save!

    email = UserMailer.password_message(user_one, I18n.locale)

    assert_emails 1 do
      email.deliver_now
    end

    assert_equal ['u1@plop.com'], email.to
    assert_equal I18n.t('user_mailer.password.subject', name: reseller_name), email.subject

    logo = cid_attachment(email, 'reseller_brand_logo.png')
    assert logo, 'uploaded logo should be inlined as CID'
    assert_equal payload, logo.body.decoded
    refute_equal fallback, logo.body.decoded
    assert_includes html_of(email), logo.url
  end

  test 'should send connection email' do
    user_one = users(:user_one)
    reseller_name = user_one.customer.reseller&.name
    email = UserMailer.connection_message(user_one, I18n.locale)

    assert_emails 1 do
      email.deliver_now
    end

    assert_equal ['u1@plop.com'], email.to
    assert_equal I18n.t('user_mailer.connection.subject', name: reseller_name), email.subject
  end

  test 'should ensure data validity for automation_dispatcher method' do
    user_one = users(:user_one)
    user_one.customer.reseller.help_url = 'https://cartoway.com/{LG}/help-center'
    user_one.customer.reseller.contact_url = 'https://cartoway.com/{LG}/help-center'

    raw_subjects = %w[accompanying_team features advanced_options]

    emails = [
      UserMailer.automation_dispatcher(user_one, I18n.locale, raw_subjects[0]),
      UserMailer.automation_dispatcher(user_one, I18n.locale, raw_subjects[1]),
      UserMailer.automation_dispatcher(user_one, I18n.locale, raw_subjects[2])
    ]

    assert_emails emails.size do
      emails.each_with_index { |email_delegate, index|
        email_delegate.deliver_now
        assert_equal I18n.t("user_mailer.#{ raw_subjects[index] }.panels_header"), email_delegate.subject
      }
    end

    # Instance_values get access to the Instantiate classes : UserMailer
    # fields is an array of objects like : Mail::Header, Mail::From etc.
    # the [1] is the Mail:From from which we get the full value (not only the email): MySuperComanyName <myroot@root.fr>
    from_value = emails[0].instance_values['header'].fields[1].value
    from_base = "#{user_one.customer.reseller&.name} <#{Rails.application.config.default_from_mail}>"

    assert_equal from_base, from_value

    user_one.customer.reseller.help_url = nil
    user_one.customer.reseller.contact_url = nil
  end

  test 'should send an email trough rake task' do
    ensure_mail_automation_task_once!

    user = users(:user_three)
    creation_date = user.created_at

    user.update_columns(created_at: (Time.zone.today - 9.days).in_time_zone.beginning_of_day)
    user.customer.reseller.update_columns(
      contact_url: 'https://cartoway.com/{LG}/contact-support/',
      help_url: 'https://cartoway.com/{LG}/help-center'
    )

    assert_emails 1 do
      Rake::Task['mail:automation'].reenable
      Rake::Task['mail:automation'].invoke
    end

    assert_equal I18n.t('user_mailer.accompanying.title'), ActionMailer::Base.deliveries.last.subject
  ensure
    users(:user_three).update_columns(created_at: creation_date) if defined?(creation_date) && creation_date
    resellers(:reseller_two).update_columns(help_url: nil, contact_url: nil)
    Rake::Task['mail:automation'].reenable if Rake::Task.task_defined?('mail:automation')
  end

  test 'embeds default logo and linkedin icon as cid attachments' do
    user_one = users(:user_one)
    reseller = user_one.customer.reseller
    reseller.update!(
      help_url: 'https://cartoway.com/{LG}/help-center',
      contact_url: 'https://cartoway.com/{LG}/help-center',
      linkedin_url: 'https://www.linkedin.com/company/cartoway'
    )

    email = UserMailer.automation_dispatcher(user_one, I18n.locale, 'accompanying_team').deliver_now

    logo = cid_attachment(email, 'logo.png')
    linkedin = cid_attachment(email, 'icon_linkedin.png')
    assert logo, 'fallback logo.png should be inlined'
    assert linkedin, 'linkedin icon should be inlined'
    html = html_of(email)
    assert_includes html, logo.url
    assert_includes html, linkedin.url
    # Header + footer both render social links → same CID reused, not duplicated bytes beyond one part.
    assert_equal 1, email.attachments.count { |a| a.filename.end_with?('icon_linkedin.png') }
  end

  test 'svg-only reseller logo is omitted from mail' do
    user_one = users(:user_one)
    reseller = user_one.customer.reseller
    reseller.logo_large = Rack::Test::UploadedFile.new(
      Rails.root.join('app/assets/images/logo.svg'),
      'image/svg+xml'
    )
    reseller.save!

    email = UserMailer.password_message(user_one, I18n.locale).deliver_now
    assert_nil cid_attachment(email, 'logo.png')
    assert_nil cid_attachment(email, 'logo.svg')
  end

  test "should use the resller data in email links" do
    user = users(:user_one)
    user.customer.reseller.help_url = 'https://cartoway.com/{LG}/help-center'
    user.customer.reseller.contact_url = 'https://cartoway.com/{LG}/help-center'

    %w(host url_protocol).each do |prop|
      email = UserMailer.automation_dispatcher(user, :fr, 'features').deliver_now
      matches = email.body.encoded.to_s.scan(/#{user.customer.reseller.send(prop)}/)
      assert_not matches.blank?
    end
  end

  private

  def html_of(email)
    email.html_part ? email.html_part.body.to_s : email.body.to_s
  end

  def cid_attachment(email, basename)
    email.attachments.find { |a| a.filename == basename || a.filename.end_with?("_#{basename}") || a.filename.end_with?(basename) }
  end

  # load_tasks appends actions on each call; another test may have loaded them already.
  def ensure_mail_automation_task_once!
    Rails.application.load_tasks unless Rake::Task.task_defined?('mail:automation')
    task = Rake::Task['mail:automation']
    task.actions.replace([task.actions.last]) if task.actions.size > 1
  end
end
