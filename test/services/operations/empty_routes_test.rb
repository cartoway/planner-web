# frozen_string_literal: true

require 'test_helper'

class OperationsEmptyRoutesTest < ActiveSupport::TestCase
  test 'EmptyRoutes is autoloadable without loading PublishFromPlanning first' do
    assert_equal StandardError, Operations::EmptyRoutes.superclass
  end
end
