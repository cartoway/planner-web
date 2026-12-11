# frozen_string_literal: true

require 'test_helper'

class RouteMailerTest < ActionMailer::TestCase
  test 'send_kmz_route uses mailer-card envelope' do
    user = users(:user_one)
    vehicle = vehicles(:vehicle_one)
    vehicle.update_columns(contact_email: 'chauffeur@example.com')
    email = RouteMailer.send_kmz_route(
      user, I18n.locale, vehicle, routes(:route_one_one), 'route.kmz', String.new('kmz-bytes')
    )
    html = html_of(email)

    assert_includes html, 'mailer-card'
    assert_includes html, EmailHelper::V2[:canvas]
    assert_includes html, I18n.t('route_mailer.send_kmz_route.title')
  end

  test 'send_operation_route uses mailer-card and primary CTA' do
    planning = plannings(:planning_one)
    begin
      operation = publish_operation!(planning: planning, name: 'Mail Tour')
      operation_route = operation.operation_routes.planned.where.not(vehicle_id: nil).first
      assert operation_route

      email = RouteMailer.send_operation_route(
        planning.customer, I18n.locale, 'chauffeur@example.com', operation_route
      )
      html = html_of(email)

      assert_includes html, 'mailer-card'
      assert_includes html, "background-color: #{EmailHelper::V2[:primary]}"
      assert_includes html, I18n.t('route_mailer.send_driver_route.cta')
    ensure
      Operation.where(customer_id: planning.customer_id).delete_all
    end
  end

  test 'send_computed_ics_route uses mailer-card CTA and feed URL' do
    user = users(:user_one)
    reseller = user.customer.reseller
    route = routes(:route_one_one)
    vehicle = vehicles(:vehicle_one)
    path = "/api/0.1/routes/#{route.id}.ics?api_key=test-key"
    infos = [{
      vehicle: vehicle,
      routes: [{ route: route, url: path }]
    }]

    email = RouteMailer.send_computed_ics_route(user, I18n.locale, 'agenda@example.com', infos)
    html = html_of(email)
    absolute = "#{reseller.url_protocol}://#{reseller.host}#{path}"

    assert_includes html, 'mailer-card'
    assert_includes html, "background-color: #{EmailHelper::V2[:primary]}"
    assert_includes html, I18n.t('route_mailer.send_computed_ics_route.cta')
    assert_includes html, absolute
    assert_includes html, I18n.t('route_mailer.send_computed_ics_route.feed_url', url: absolute)
  end

  private

  def html_of(email)
    email.html_part ? email.html_part.body.to_s : email.body.to_s
  end
end
