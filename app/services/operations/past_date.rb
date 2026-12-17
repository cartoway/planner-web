# frozen_string_literal: true

module Operations
  class PastDate < StandardError
    def initialize
      super(I18n.t('execution.past_date'))
    end
  end
end
