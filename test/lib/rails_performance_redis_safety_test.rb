# frozen_string_literal: true

require 'test_helper'

class RailsPerformanceRedisSafetyTest < ActiveSupport::TestCase
  test 'save_to_redis reconnects once on closed stream then succeeds' do
    calls = 0
    redis = Object.new
    redis.define_singleton_method(:set) do |*_args|
      calls += 1
      raise IOError, 'closed stream' if calls == 1

      'OK'
    end
    redis.define_singleton_method(:disconnect!) { nil }

    previous = RailsPerformance.redis
    RailsPerformance.redis = redis

    assert_nothing_raised do
      RailsPerformance::Utils.save_to_redis('test|key', {duration: 1}, 60)
    end
    assert_equal 2, calls
  ensure
    RailsPerformance.redis = previous
  end

  test 'save_to_redis does not raise when redis stays broken' do
    redis = Object.new
    redis.define_singleton_method(:set) { |*_args| raise IOError, 'closed stream' }
    redis.define_singleton_method(:disconnect!) { nil }

    previous = RailsPerformance.redis
    RailsPerformance.redis = redis

    assert_nothing_raised do
      RailsPerformance::Utils.save_to_redis('test|key', {duration: 1}, 60)
    end
  ensure
    RailsPerformance.redis = previous
  end
end
