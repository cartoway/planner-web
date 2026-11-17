# Copyright © Mapotempo, 2015
#
# This file is part of Mapotempo.
#
# Mapotempo is free software. You can redistribute it and/or
# modify since you respect the terms of the GNU Affero General
# Public License as published by the Free Software Foundation,
# either version 3 of the License, or (at your option) any later version.
#
# Mapotempo is distributed in the hope that it will be useful, but WITHOUT
# ANY WARRANTY; without even the implied warranty of MERCHANTABILITY
# or FITNESS FOR A PARTICULAR PURPOSE.  See the Licenses for more details.
#
# You should have received a copy of the GNU Affero General Public License
# along with Mapotempo. If not, see:
# <http://www.gnu.org/licenses/agpl.html>
#
class Admin::ResellersController < ApplicationController
  load_and_authorize_resource
  before_action :set_reseller, only: [:edit, :update]

  def edit
  end

  def update
    if @reseller.update(reseller_params)
      active_service = params.dig(:reseller, :messagings, :active_service)

      messagings = @reseller.messagings || {}
      MESSAGING_SERVICES.each_key do |service_name|
        messagings[service_name] ||= {}
        messagings[service_name]['enable'] = (service_name == active_service)
      end

      @reseller.update!(messagings: messagings)

      respond_to do |format|
        format.html { redirect_to edit_admin_reseller_path(@reseller), notice: t('activerecord.successful.messages.updated', model: @reseller.class.model_name.human) }
      end
    else
      respond_to do |format|
        format.html { render action: 'edit' }
      end
    end
  end

  private

  def set_reseller
    @reseller = Reseller.find(params[:id])
  end

  def reseller_params
    unsafe_params = params.to_unsafe_h
    assign_default_profile_router_from_combined_param(unsafe_params['reseller']) if unsafe_params['reseller']

    smtp_keys = MailDeliveryConfig::SMTP_PERMIT_KEYS
    mail_settings_permit = MailDeliveryConfig::MAIL_TYPES.to_h { |type| [type, [:from, { smtp: smtp_keys }]] }

    p = ActionController::Parameters.new(unsafe_params).require(:reseller).permit(
      :host,
      :name,
      :application_name,
      :website_url,
      :welcome_url,
      :help_url,
      :contact_url,
      :subscription_url,
      :facebook_url,
      :twitter_url,
      :linkedin_url,
      :logo_large,
      :logo_small,
      :favicon,
      :url_protocol,
      :audience_url,
      :behavior_url,
      :customer_audience_url,
      :customer_behavior_url,
      :customer_dashboard_url,
      :extra_dashboard_url,
      :planning_dashboard_url,
      :default_role_id,
      :default_driver_role_id,
      :default_profile_id,
      :default_router_id,
      messagings: {
        vonage: [:api_key, :api_secret],
        sms_partner: [:api_key]
      },
      mail_settings: mail_settings_permit
    )
    p[:default_role_id] = nil if p[:default_role_id].blank?
    p[:default_driver_role_id] = nil if p[:default_driver_role_id].blank?
    p[:default_profile_id] = nil if p[:default_profile_id].blank?
    p[:default_router_id] = nil if p[:default_router_id].blank?
    if p[:mail_settings]
      p[:mail_settings] = Reseller.sanitize_mail_settings(p[:mail_settings], previous: @reseller.mail_settings)
    end
    if p[:messagings]
      p[:messagings] = Reseller.sanitize_messagings(p[:messagings], previous: @reseller.messagings)
    end
    p
  end

  def assign_default_profile_router_from_combined_param(reseller_params)
    combined = reseller_params['default_profile_router']
    if combined.present?
      profile_id, router_id, _dimension = combined.split('_', 3)
      reseller_params['default_profile_id'] = profile_id
      reseller_params['default_router_id'] = router_id
    elsif reseller_params.key?('default_profile_router')
      reseller_params['default_profile_id'] = nil
      reseller_params['default_router_id'] = nil
    end
    reseller_params.delete('default_profile_router')
  end
end
