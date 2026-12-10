RailsPerformance.setup do |config|
  config.redis = Redis.new(url: "redis://redis-cache:6379/1")
  config.duration = 4.hours
  config.enabled = !Rails.env.test?
  config.home_link = nil
  config.ignored_endpoints = ['Devise::SessionsController#new']
  config.ignored_paths = ['/rails/performance', '/up']
end

# rails_performance DJ plugin saves metrics in an around(:invoke_job) ensure.
# A stale Redis socket (IOError: closed stream) must not fail the job after work
# already ran — that caused duplicate password emails via Delayed Job retry.
class RailsPerformance::Utils
  class << self
    alias save_to_redis_without_safe save_to_redis

    def save_to_redis(key, value, expire = RailsPerformance.duration.to_i)
      save_to_redis_without_safe(key, value, expire)
    rescue Errno::EPIPE, Errno::ECONNRESET, IOError, Redis::BaseConnectionError
      begin
        RailsPerformance.redis.disconnect!
        save_to_redis_without_safe(key, value, expire)
      rescue StandardError => e
        Rails.logger.warn("RailsPerformance save_to_redis skipped: #{e.class}: #{e.message}")
      end
    end
  end
end

# Monkey patch, to log in JSON format
if ENV['LOG_FORMAT'] == 'json'
  module RailsPerformance
    module Extensions
      class ResourceMonitor
        def store_data(data)
          ::Rails.logger.info("RailsPerformance", server: server_id, context: context, role: role, data: data)

          now = RailsPerformance::Utils.time
          now = now.change(sec: 0, usec: 0)
          RailsPerformance::Models::ResourceRecord.new(
            server: server_id,
            context: context,
            role: role,
            datetime: now.strftime(RailsPerformance::FORMAT),
            datetimei: now.to_i,
            json: data
          ).save
        end
      end
    end
  end
end
