class RouteMailer < ApplicationMailer
  self.mail_type = :driver

  def send_kmz_route(user, locale, vehicle, route, filename, attachment)
    I18n.with_locale(locale) do
      @user = user
      @reseller = user.customer.reseller
      @home_link = @reseller.url_protocol + '://' + @reseller.host
      @name = user.customer.reseller.name # To deprecate
      @title = I18n.t('route_mailer.send_kmz_route.title')
      attachments[filename] = { transfer_encoding: :binary, content: attachment.force_encoding('BINARY') }
      mail to: EmailListFormat.split(vehicle.contact_email), subject: "[#{user.customer.reseller.name}] #{filename}" do |format|
        format.html { render 'route_mailer/send_kmz_route', locals: { vehicle: vehicle, route: route } }
      end
    end
  end

  def send_computed_ics_route(user, locale, email, vehicles)
    I18n.with_locale(locale) do
      @user = user
      @reseller = user.customer.reseller
      @home_link = @reseller.url_protocol + '://' + @reseller.host
      @name = user.customer.reseller.name # To deprecate
      @title = I18n.t('route_mailer.send_computed_ics_route.title')
      mail to: EmailListFormat.split(email), subject: "[#{user.customer.reseller.name}] Export Planning iCalendar" do |format|
        format.html { render 'route_mailer/send_computed_ics_route', locals: { user: user, infos: vehicles } }
      end
    end
  end

  def send_operation_route(customer, locale, email, operation_route)
    @customer = customer
    @reseller = customer.reseller
    @home_link = @reseller.url_protocol + '://' + @reseller.host
    operation = operation_route.operation
    I18n.with_locale(locale) do
      date = operation.date
      name = operation_route.vehicle_name
      @title = "#{I18n.t('route_mailer.send_driver_route.title')} #{date ? '- ' : ''}#{date}"
      mail to: EmailListFormat.split(email), subject: "[#{name}] #{t('route_mailer.send_driver_route.subject')} #{date ? '- ' : ''}#{date}" do |format|
        format.html {
          render 'route_mailer/send_driver_route', locals: {
            customer: customer,
            route: nil,
            vehicle_name: name,
            planning_name: operation.name,
            planning_date: date,
            mobile_url: Operations::MobileUrl.long_for(operation_route)
          }
        }
      end
    end
  end
end
