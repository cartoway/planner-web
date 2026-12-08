# frozen_string_literal: true

# Signed cookies, MessageEncryptors (SecretCrypto), JWT vehicle tokens, etc.
# Changing SECRET_KEY_BASE invalidates sessions and encrypted reseller secrets.
# Set it in the repo-root .env (see .env.template).

key = ENV['SECRET_KEY_BASE'].presence

if Rails.env.production?
  raise 'SECRET_KEY_BASE is required — set it in .env' if key.blank?

  Planner::Application.config.secret_key_base = key
elsif Rails.env.test?
  Planner::Application.config.secret_key_base = key || 'test'
elsif key
  # development: prefer .env when set; otherwise Rails tmp/local secret
  Planner::Application.config.secret_key_base = key
end
