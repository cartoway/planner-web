# frozen_string_literal: true

require 'value_to_boolean'

module DeliverDemo
  # 3 s per wall-clock tick; with 100 m/tick the map stays readable during demos.
  DELAY = 3.seconds

  module_function

  def enabled?(customer)
    enableds = customer&.device&.enableds
    return false unless enableds&.key?(:deliver)

    ValueToBoolean.value_to_boolean(customer.devices.dig(:deliver, :demo))
  end
end
