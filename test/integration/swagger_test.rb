require 'test_helper'

class SwaggerTest < ActionDispatch::IntegrationTest

  test 'should get swagger api doc' do
    get '/api/0.1/swagger_doc'

    assert_response :success

    content = JSON.parse(response.body, {:symbolize_names => true})
    assert_kind_of Hash, content
    assert_equal 'API', content[:info][:title]
  end

  test 'v0.1 swagger documents conventions, core entities and operations' do
    get '/api/0.1/swagger_doc'
    assert_response :success

    content = JSON.parse(response.body, symbolize_names: true)
    description = content.dig(:info, :description).to_s

    assert_includes description, 'Api-Key'
    assert_includes description, 'ref:'
    assert_includes description, '/jobs/'
    assert_includes description, 'getting-started.md'
    assert_includes description, 'succeeded'
    assert_includes description, 'openapi.json'

    destination = swagger_definition(content, 'V01_Destination')
    assert destination, 'V01_Destination definition missing'
    %i[ref lat visits].each do |field|
      assert destination[:properties][field][:description].present?, "V01_Destination.#{field} should have a description"
    end

    visit = swagger_definition(content, 'V01_Visit')
    assert visit, 'V01_Visit definition missing'
    assert visit[:properties][:force_position][:description].present?, 'V01_Visit.force_position should have a description'
    refute visit[:properties].key?(:quantity)
    refute visit[:properties].key?(:open1)

    operation_ids = content[:paths].values.flat_map { |path|
      path.values.filter_map { |op| op[:operationId] if op.is_a?(Hash) }
    }
    assert_includes operation_ids, 'getDestinations'
    assert_includes operation_ids, 'optimizeRoutes'
  end

  test 'createPlanning and updatePlanning document zoning_ids as form array params' do
    get '/api/0.1/swagger_doc'
    assert_response :success

    content = JSON.parse(response.body, symbolize_names: true)
    %w[createPlanning updatePlanning].each do |operation_id|
      operation = content[:paths].values.flat_map { |path|
        path.values.select { |op| op.is_a?(Hash) && op[:operationId] == operation_id }
      }.first
      assert operation, "#{operation_id} missing from swagger"

      zoning = Array(operation[:parameters]).find { |p| p[:name].to_s == 'zoning_ids[]' }
      assert zoning, "#{operation_id} should document zoning_ids[]"
      assert_equal 'form', zoning[:in].to_s
      assert_equal 'array', zoning[:type].to_s

      tag = Array(operation[:parameters]).find { |p| p[:name].to_s == 'tag_ids[]' }
      assert tag, "#{operation_id} should document tag_ids[]"
      assert_equal 'form', tag[:in].to_s
    end
  end

  test 'getting started and samples document the happy path' do
    get '/api/0.1/getting-started.md'
    assert_response :success
    body = response.body.force_encoding('UTF-8')
    assert_includes body, '## Happy path'
    assert_includes body, '## Pitfalls'
    assert_includes body, 'status: "succeeded"'
    assert_includes body, 'Accept-Language: en'
    assert_includes body, 'horaire début 1'
    assert_includes body, 'GET /plannings/:id/routes.json'
    assert_includes body, 'openapi.json'
    assert_includes body, 'scope=happy_path'
    assert_includes body, '/api/100'

    php = Rails.root.join('public/api/0.1/examples/php/example.php').read
    refute_match(/"quantity"\s*:/, php)
    assert_includes php, "'delivery'"
    assert_includes php, 'Api-Key'

    ruby = Rails.root.join('public/api/0.1/examples/ruby/example.rb').read
    refute_match(/quantity:\s*1/, ruby)
    assert_includes ruby, 'delivery:'
    assert_includes ruby, 'Api-Key'

    assert_includes body, 'embed_tokens'
    assert_includes body, 'Planner-API-0.1.collection.json'
    assert_includes body, 'Model-simpel.svg'
    assert_includes body, '## Optimizer'
    assert_includes body, '## Zoning'
    assert_includes body, 'does **not** accept `zoning_ids`'
    refute_includes body, 'apply_zonings.json?zoning_ids='
  end

  test 'simplified domain model svg is served under the api docs path' do
    get '/api/0.1/Model-simpel.svg'
    assert_response :success
    assert_match %r{\Aimage/svg\+xml}, response.media_type
    assert_includes response.body, '<svg'
    assert_includes response.body, 'Simplified domain model'
  end

  test 'postman collection covers the happy path' do
    get '/api/0.1/examples/postman/Planner-API-0.1.collection.json'
    assert_response :success
    collection = JSON.parse(response.body)
    assert_equal 'https://schema.getpostman.com/json/collection/v2.1.0/collection.json', collection.dig('info', 'schema')
    assert_equal 'apikey', collection.dig('auth', 'type')

    urls = flatten_postman_urls(collection['item'])
    %w[/deliverable_units.json /vehicles.json /destinations.json /plannings.json /optimize.json /jobs/ /routes.json /embed_tokens.json /api-web/0.1/plannings/].each do |fragment|
      assert urls.any? { |u| u.include?(fragment) }, "Postman collection missing #{fragment}"
    end

    env = JSON.parse(Rails.root.join('public/api/0.1/examples/postman/Planner-API-0.1.environment.json').read)
    keys = env['values'].map { |v| v['key'] }
    assert_includes keys, 'base'
    assert_includes keys, 'api_key'
    assert_includes keys, 'embed_token'
    assert_includes keys, 'embed_origin'
    base = env['values'].find { |v| v['key'] == 'base' }['value']
    %w[development production].each do |env_name|
      config = Rails.root.join("config/environments/#{env_name}.rb").read
      swagger_base = config[/swagger_docs_base_path = ['"]([^'"]+)['"]/, 1]
      assert swagger_base, "swagger_docs_base_path missing in #{env_name}.rb"
      assert_equal swagger_base.chomp('/'), base, "Postman base should match swagger_docs_base_path in #{env_name}.rb"
    end
  end

  test 'should get version 100 swagger api doc' do
    get '/api/100/swagger_doc'

    assert_response :success

    content = JSON.parse(response.body, {:symbolize_names => true})
    assert_kind_of Hash, content
    assert_equal 'API', content[:info][:title]
    description = content.dig(:info, :description).to_s
    assert_includes description, 'openapi.json'
    assert_includes description, '0.1'
  end

  test 'should get OpenAPI 3 for 0.1' do
    get '/api/0.1/openapi.json'
    assert_response :success

    content = JSON.parse(response.body, symbolize_names: true)
    assert_equal '3.0.3', content[:openapi]
    refute content.key?(:swagger)
    assert content.dig(:components, :schemas).present?
    assert content[:paths].keys.any? { |path| path.to_s.include?('destinations') }
    assert content.dig(:servers, 0, :url).present?
    refute_match(%r{/\z}, content.dig(:servers, 0, :url).to_s)
    assert_match(%r{/api\z}, content.dig(:servers, 0, :url).to_s)
    assert_includes content.dig(:servers, 0, :url).to_s, request.host
    destination_op = content[:paths].values.find { |item| item[:get] && item[:get][:operationId].to_s.include?('getDestinations') }
    assert destination_op, 'getDestinations missing from OpenAPI 3'
    assert_includes destination_op[:get][:tags], 'core'
    assert_includes destination_op[:get][:tags], 'happy_path'
    tag_names = Array(content[:tags]).map { |t| t[:name] }
    assert_includes tag_names, 'happy_path'
    assert_includes tag_names, 'core'
    assert_includes tag_names, 'admin'
    assert_includes tag_names, 'devices'
  end

  test 'OpenAPI 3 scope core drops admin and devices' do
    get '/api/0.1/openapi.json?scope=core'
    assert_response :success

    content = JSON.parse(response.body, symbolize_names: true)
    paths = content[:paths].keys.map(&:to_s)
    assert paths.any? { |path| path.include?('destinations') }
    assert paths.any? { |path| path.include?('/operations') }
    refute paths.any? { |path| path.include?('/devices/') }
    refute paths.any? { |path| path.match?(%r{/customers(\.json|/|\z)}) }
    refute paths.any? { |path| path.include?('update_stops_status') }
    tag_names = Array(content[:tags]).map { |t| t[:name] }
    assert_includes tag_names, 'core'
    refute_includes tag_names, 'admin'
    refute_includes tag_names, 'devices'
  end

  test 'OpenAPI 3 scope happy_path keeps the getting-started operations' do
    get '/api/0.1/openapi.json?scope=happy_path'
    assert_response :success

    content = JSON.parse(response.body, symbolize_names: true)
    operation_ids = content[:paths].values.flat_map { |item|
      item.each_value.filter_map { |op| op[:operationId] if op.is_a?(Hash) }
    }
    %w[
      getDeliverableUnits getVehicles getDestinations createDestination createPlanning
      optimizeRoutes getJob getRoutes publishOperation getOperation postOperationStopStatus
    ].each do |id|
      assert_includes operation_ids, id
    end
    refute_includes operation_ids, 'getZonings'
    refute_includes operation_ids, 'createTag'
    refute_includes operation_ids, 'updateStopsStatus'
    paths = content[:paths].keys.map(&:to_s)
    refute paths.any? { |path| path.include?('/devices/') }
    refute paths.any? { |path| path.include?('update_stops_status') }
    tag_names = Array(content[:tags]).map { |t| t[:name] }
    assert_includes tag_names, 'happy_path'
    refute_includes tag_names, 'admin'
    refute_includes tag_names, 'devices'
  end

  test 'should get OpenAPI 3 for 100' do
    get '/api/100/openapi.json'
    assert_response :success

    content = JSON.parse(response.body, symbolize_names: true)
    assert_equal '3.0.3', content[:openapi]
    refute content.key?(:swagger)
    assert content.dig(:components, :schemas).present?
    assert content[:paths].keys.any? { |path| path.to_s.include?('destinations') }
  end

  private

  def swagger_definition(content, name)
    defs = content[:definitions] || content[:components] && content[:components][:schemas]
    return unless defs

    defs[name.to_sym] || defs.values.find { |schema| schema[:title].to_s.end_with?(name.delete_prefix('V01_')) }
  end

  def flatten_postman_urls(items)
    Array(items).flat_map do |item|
      if item['item']
        flatten_postman_urls(item['item'])
      else
        url = item.dig('request', 'url')
        [url.is_a?(Hash) ? url['raw'] : url]
      end
    end.compact
  end
end
