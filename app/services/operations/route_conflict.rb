# frozen_string_literal: true

module Operations
  class RouteConflict < StandardError
    attr_reader :route_ids

    def initialize(route_ids)
      @route_ids = Array(route_ids)
      super(I18n.t('execution.route_conflict'))
    end
  end
end
