# frozen_string_literal: true

require 'test_helper'

class PlanningStateCaptureJobTest < ActiveSupport::TestCase
  test 'YAML.load_dj deserializes a PlanningStateCaptureJob handler' do
    job = PlanningStateCaptureJob.new(
      4111,
      Time.zone.parse('2026-12-03 16:56:13'),
      'move',
      'individual',
      PlanningStateCaptureJob.compress_payload('routes' => []),
      'stops_size' => 49
    )

    restored = YAML.load_dj(job.to_yaml)

    assert_instance_of PlanningStateCaptureJob, restored
    assert_equal 4111, restored.planning_id
    assert_equal 'move', restored.trigger
    assert_equal({ 'routes' => [] }, PlanningStateCaptureJob.decompress_payload(restored.payload))
  end
end
