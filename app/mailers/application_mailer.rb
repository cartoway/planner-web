class ApplicationMailer < ActionMailer::Base
  helper(EmailHelper)

  class_attribute :mail_type, instance_writer: false, default: :app

  layout 'mailer'

  after_action :add_provider_tags

  # rubocop:disable Style/SuperArguments -- must pass mutated headers, not the original args
  def mail(headers = {}, &)
    headers = headers.dup
    headers[:from] ||= mail_from(display_name: mail_display_name)
    unless headers.key?(:delivery_method_options)
      headers.merge!(mail_delivery_options)
    end
    super(headers, &)
  end
  # rubocop:enable Style/SuperArguments

  private

  def delivery_config
    @delivery_config ||= MailDeliveryConfig.for(self.class.mail_type, reseller: mail_reseller)
  end

  def mail_reseller
    @mail_reseller ||= @reseller || @customer&.reseller || @user&.customer&.reseller || @user&.reseller
  end

  # Opt-in: DestinationMailer sets @shipper_name; UserMailer overrides. Route keeps bare address.
  def mail_display_name
    @shipper_name.presence
  end

  def mail_from(display_name: nil)
    address = delivery_config[:from]
    display_name.present? ? "#{display_name} <#{address}>" : address
  end

  def mail_delivery_options
    settings = delivery_config[:smtp_settings]
    settings ? { delivery_method_options: settings } : {}
  end

  def add_provider_tags
    MailTagHeaders.apply!(message, provider_tags, provider: delivery_config[:provider] || self.class.smtp_provider)
  end

  def provider_tags
    tags = []
    tags << "mail_type:#{action_name}" if action_name.present?
    tags << "reseller_id:#{mail_reseller.id}" if mail_reseller
    tags << "customer_id:#{mail_customer_id}" if mail_customer_id
    tags
  end

  def mail_customer_id
    @customer&.id || @user&.customer_id
  end
end
