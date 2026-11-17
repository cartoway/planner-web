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
require 'sanitize'

class Reseller < ApplicationRecord
  MESSAGING_SECRET_KEYS = %w[api_key api_secret].freeze

  has_many :customers, inverse_of: :reseller, autosave: true, dependent: :delete_all
  has_many :roles, dependent: :destroy
  # Column remains default_role_id; name cannot be :default_role (conflicts with ActiveRecord::Base#default_role).
  belongs_to :new_user_default_role, class_name: 'Role', foreign_key: :default_role_id, optional: true
  belongs_to :default_driver_role, class_name: 'Role', optional: true
  belongs_to :default_profile, class_name: 'Profile', optional: true
  belongs_to :default_router, class_name: 'Router', optional: true

  after_commit :create_default_system_roles, on: :create

  nilify_blanks
  auto_strip_attributes :host, :name, :welcome_url, :help_url, :contact_url, :website_url
  validates :host, presence: true
  validates :name, presence: true
  validate :new_user_default_role_belongs_to_reseller
  validate :default_driver_role_belongs_to_reseller
  validate :default_profile_and_router_pair
  validate :default_router_in_default_profile
  validate :mail_settings_consistency

  mount_uploader :logo_large, Admin::LogoLargeUploader
  mount_uploader :logo_small, Admin::LogoSmallUploader
  mount_uploader :favicon, Admin::FaviconUploader

  before_save :encrypt_secrets
  after_save :invalidate_cache

  def help_search_url
    nil
  end

  # PNG/JPG path for app mail CID embeds. Skip SVG (clients ignore it).
  # Custom SVG-only logo → nil (never fall back to another brand's default).
  # No uploaded logo → default app/assets/images/logo.png when present.
  def email_logo_path
    had_uploaded_file = false
    [logo_small, logo_large].each do |uploader|
      next if uploader.blank? || uploader.file.blank?

      had_uploaded_file = true
      path = uploader.path
      next unless path && File.exist?(path)
      next if File.extname(path).downcase == '.svg'

      return path
    end
    return if had_uploaded_file

    fallback = Rails.root.join('app/assets/images/logo.png')
    fallback.to_s if File.exist?(fallback)
  end

  def mail_settings_for(mail_type)
    settings = mail_settings
    return nil unless settings.is_a?(Hash)

    type_settings = settings[mail_type.to_s]
    type_settings.is_a?(Hash) ? type_settings : nil
  end

  def mail_settings_password_present?(mail_type)
    mail_settings_for(mail_type)&.dig('smtp', 'password').present?
  end

  def messaging_secret_present?(service_name, key)
    messagings.is_a?(Hash) && messagings.dig(service_name.to_s, key.to_s).present?
  end

  # Drop blank leaves; blank password/api secrets keep previously stored ciphertext.
  def self.sanitize_mail_settings(raw, previous: {})
    return {} if raw.blank?

    previous = {} unless previous.is_a?(Hash)
    hash = raw.respond_to?(:to_unsafe_h) ? raw.to_unsafe_h : raw.to_h
    hash.each_with_object({}) do |(mail_type, settings), out|
      next unless settings.is_a?(Hash)

      settings = settings.stringify_keys
      cleaned = {}
      from = settings['from'].presence
      cleaned['from'] = from if from

      smtp_raw = settings['smtp']
      if smtp_raw.is_a?(Hash)
        smtp = smtp_raw.stringify_keys.each_with_object({}) do |(key, value), smtp_out|
          # Keep false (enable_starttls); blank? would drop it.
          next if value.nil? || value == ''

          smtp_out[key] = value
        end
        if smtp['address'].present?
          # Form must never submit ciphertext; strip fake enc:v1: so encrypt cannot skip.
          smtp.delete('password') if SecretCrypto.encrypted?(smtp['password'])

          if smtp['password'].blank?
            prev_smtp = previous.dig(mail_type.to_s, 'smtp')
            if prev_smtp.is_a?(Hash) && same_smtp_endpoint?(smtp, prev_smtp)
              previous_password = prev_smtp['password']
              smtp['password'] = previous_password if previous_password.present?
            end
          end
          cleaned['smtp'] = smtp
        end
      end

      out[mail_type.to_s] = cleaned if cleaned.present?
    end
  end

  def self.sanitize_messagings(raw, previous: {})
    return raw if raw.blank?

    previous = {} unless previous.is_a?(Hash)
    hash = raw.respond_to?(:to_unsafe_h) ? raw.to_unsafe_h : raw.to_h
    hash.each_with_object({}) do |(service_name, settings), out|
      next unless settings.is_a?(Hash)

      cleaned = settings.stringify_keys
      MESSAGING_SECRET_KEYS.each do |key|
        next if cleaned[key].present?

        previous_value = previous.dig(service_name.to_s, key)
        cleaned[key] = previous_value if previous_value.present?
      end
      out[service_name.to_s] = cleaned
    end
  end

  # Pre-fill profile / router on new customers when reseller defaults are configured.
  def apply_defaults_to_customer(customer)
    return customer unless customer.new_record?

    if customer.profile_id.blank? && default_profile_id.present?
      customer.profile_id = default_profile_id
    end

    if customer.router_id.blank? && default_router_id.present?
      customer.router_id = default_router_id
      customer.router_dimension = default_router_dimension if customer.router_dimension.blank?
    end

    customer
  end

  def default_router_dimension
    router = default_router
    return 'time' if router&.time?
    return 'distance' if router&.distance?

    'time'
  end

  private

  def self.same_smtp_endpoint?(smtp, previous_smtp)
    smtp['address'].to_s == previous_smtp['address'].to_s &&
      smtp['user_name'].to_s == previous_smtp['user_name'].to_s
  end
  private_class_method :same_smtp_endpoint?

  def encrypt_secrets
    if mail_settings.is_a?(Hash) && mail_settings.present?
      self.mail_settings = SecretCrypto.encrypt_keys(
        mail_settings,
        keys: %w[password],
        purpose: SecretCrypto::RESELLER_SMTP_PASSWORD
      )
    end
    return unless messagings.is_a?(Hash) && messagings.present?

    self.messagings = SecretCrypto.encrypt_keys(
      messagings,
      keys: MESSAGING_SECRET_KEYS,
      purpose: SecretCrypto::RESELLER_MESSAGING_SECRET
    )
  end

  def mail_settings_consistency
    return unless mail_settings.is_a?(Hash)

    mail_settings.each do |mail_type, settings|
      next unless settings.is_a?(Hash)

      smtp = settings['smtp']
      smtp = {} unless smtp.is_a?(Hash)

      # Accept From alone when cascade finds typed/app SMTP (reseller or ENV), not bare global.
      if settings['from'].present? && smtp['address'].blank? && !MailDeliveryConfig.typed_smtp?(mail_type, reseller: self)
        errors.add(:mail_settings, :smtp_required_for_custom_from, mail_type: mail_type)
      end

      next if smtp['address'].blank?

      port = smtp['port']
      if port.present?
        port_ok = port.to_s.match?(/\A\d+\z/) && port.to_i.between?(1, 65_535)
        errors.add(:mail_settings, :invalid_smtp_port, mail_type: mail_type) unless port_ok
      end

      provider = smtp['provider'].presence
      next unless provider
      next if MailTagHeaders::PROVIDERS.map(&:to_s).include?(provider.to_s)

      errors.add(:mail_settings, :invalid_smtp_provider, mail_type: mail_type)
    end
  end

  def create_default_system_roles
    return if @_default_system_roles_seeded

    succeeded = false
    begin
      @_default_system_roles_seeded = true
      permissions = Role.create_default_permissions_role_for!(self)
      driver = Role.create_default_driver_role_for!(self)
      updates = {}
      updates[:default_role_id] = permissions.id if permissions && default_role_id != permissions.id
      updates[:default_driver_role_id] = driver.id if driver && default_driver_role_id != driver.id
      update_columns(updates) if updates.any?
      # Keep only the two system roles on first create (drop callback/orphan extras).
      keep_ids = [permissions&.id, driver&.id].compact
      Role.where(reseller_id: id).where.not(id: keep_ids).delete_all if keep_ids.any?
      succeeded = true
    ensure
      @_default_system_roles_seeded = false unless succeeded
    end
  end

  def new_user_default_role_belongs_to_reseller
    return if default_role_id.blank?
    return if new_user_default_role&.reseller_id == id

    errors.add(:default_role_id, :invalid)
  end

  def default_driver_role_belongs_to_reseller
    return if default_driver_role_id.blank?
    return if default_driver_role&.reseller_id == id

    errors.add(:default_driver_role_id, :invalid)
  end

  def default_profile_and_router_pair
    profile_set = default_profile_id.present?
    router_set = default_router_id.present?
    return if profile_set == router_set

    errors.add(:base, :default_profile_and_router_mismatch)
  end

  def default_router_in_default_profile
    return if default_profile_id.blank? || default_router_id.blank?
    return if default_profile.routers.exists?(id: default_router_id)

    errors.add(:default_router_id, :invalid)
  end

  def invalidate_cache
    ResellerCacheService.invalidate(host)
  end
end
