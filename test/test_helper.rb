require_relative 'simplecov_setup'
SimplecovSetup.start!

ENV['RAILS_ENV'] ||= 'test'
require File.expand_path('../../config/environment', __FILE__)
require 'rails/test_help'
require 'webmock/minitest'
require 'mocha/minitest'

# Backend CI skips yarn/webpack (SKIP_WEBPACK=1). Layouts still call pack tags —
# stub them so missing public/packs does not raise MissingEntryError.
if ENV['SKIP_WEBPACK'] == '1'
  module Webpacker
    module Helper
      def javascript_pack_tag(*)
        ''.html_safe
      end

      def stylesheet_pack_tag(*)
        ''.html_safe
      end
    end
  end
end

# lib/sopac is not required at boot (only lib/devices/sopac.rb is); load it for tests.
Dir[Rails.root.join('lib/sopac/**/*.rb')].each do |file|
  absolute = File.expand_path(file)
  require absolute unless $".include?(absolute)
end

# WebMock.allow_net_connect!
WebMock.disable_net_connect!

require 'html_validation'
#PageValidations::HTMLValidation.show_warnings = false

require "minitest/reporters"
Minitest::Reporters.use! [
  Minitest::Reporters::ProgressReporter.new
  #Minitest::Reporters::HtmlReporter.new # create html reporte with many more informations
]

class ActiveSupport::TestCase
  ActiveRecord::Migration.check_pending!

  # Wrap each test in a transaction and rollback (fast). Opt out per class when a test must
  # commit and be visible on another DB connection (see NonTransactionalFixtures).
  self.use_transactional_tests = true

  # Setup all fixtures in test/fixtures/*.yml for all tests in alphabetical order.
  #
  # Note: You'll currently still have to declare fixtures explicitly in integration tests
  # -- they do not yet inherit this setting
  fixtures :all

  # Add more helper methods to be used by all tests here...
  # Associate delayed job class to customer
  set_fixture_class delayed_jobs: Delayed::Backend::ActiveRecord::Job
  # Associate route_data fixture files to RouteData model
  set_fixture_class route_data: RouteData
  set_fixture_class route_data_start: RouteData
  set_fixture_class route_data_stop: RouteData

  # Rest type is locked on the vehicle usage set. skip_callbacks keeps existing StopRests.
  def enable_regulatory_rest!(vehicle_usage, duration: 45.minutes.to_i, lapse: 6.hours.to_i, skip_callbacks: false)
    set = vehicle_usage.vehicle_usage_set
    attrs = {
      rest_start: nil,
      rest_stop: nil,
      rest_duration: duration,
      rest_lapse: lapse,
      store_rest_id: nil
    }
    if skip_callbacks
      set.update_columns(attrs)
      vehicle_usage.update_columns(attrs)
    else
      set.vehicle_usages.each do |usage|
        usage.update_columns(rest_start: nil, rest_stop: nil, rest_duration: nil, rest_lapse: nil, store_rest_id: nil)
      end
      set.update!(attrs)
    end
    vehicle_usage.reload
  end

  # use_transactional_tests is false — leftover open operations cause RouteConflict on publish.
  # Pass clear: false when intentionally stacking another operation for the same customer.
  def publish_operation!(planning = nil, clear: true, **kwargs)
    planning ||= kwargs.delete(:planning)
    raise ArgumentError, 'planning required' if planning.blank?

    Operation.where(customer_id: planning.customer_id).delete_all if clear
    Operations::PublishFromPlanning.call(planning: planning, **kwargs)
  end

  # Sync counter cache columns when tests bypass ActiveRecord callbacks (delete_all, SQL).
  def sync_customer_counters!(customer = nil)
    scope = customer ? Customer.where(id: customer.id) : Customer.all
    scope.find_each do |record|
      Customer.where(id: record.id).update_all(
        destinations_count: record.destinations.count,
        visits_count: Visit.joins(:destination).where(destinations: { customer_id: record.id }).count,
        plannings_count: record.plannings.count,
        vehicles_count: record.vehicles.count
      )
    end
  end

  # Prefer I18n.with_locale in tests; use setup/teardown-do (not def) so child callbacks aren't overwritten.
  # French is required for comma-decimal casting (CoerceFloatString / LocalizedAttr).
  setup do
    I18n.locale = I18n.default_locale = :fr
  end

  teardown do
    locales = [I18n.locale, I18n.default_locale]
    I18n.locale = I18n.default_locale = :fr
    assert_equal %i[fr fr], locales, "I18n locale leaked after #{self.class.name}##{method_name}" if passed?
  end

  # Sets locale + default_locale (date/number parsing often reads default_locale).
  def with_test_locale(locale)
    previous_default = I18n.default_locale
    I18n.default_locale = locale
    I18n.with_locale(locale) { yield }
  ensure
    I18n.default_locale = previous_default
  end

  def setup
    uri_template = Addressable::Template.new('gpp3-wxs.ign.fr/{api_key}/geoportail/ols')
    @stub_GeocodeRequest = stub_request(:post, uri_template).with { |request|
      request.body.include?("methodName='GeocodeRequest'")
    }.to_return(File.new(File.expand_path('../', __FILE__) + '/fixtures/gpp3-wxs.ign.fr/GeocodeRequest.xml').read)

    uri_template = Addressable::Template.new('gpp3-wxs.ign.fr/{api_key}/geoportail/ols')
    @stub_LocationUtilityService = stub_request(:post, uri_template).with { |request|
      request.body.include?("methodName='LocationUtilityService'")
    }.to_return(File.new(File.expand_path('../', __FILE__) + '/fixtures/gpp3-wxs.ign.fr/LocationUtilityService.xml').read)

    @stub_GeocodePlanner = stub_request(:get, %r{/0.1/geocode.json}).with(:query => hash_including({})).
      to_return(File.new(File.expand_path('../', __FILE__) + '/fixtures/geocoder/geocode.json').read)

    @stub_GeocodeComplete = stub_request(:patch, %r{/0.1/geocode.json}).with(:query => hash_including({})).
      to_return(File.new(File.expand_path('../', __FILE__) + '/fixtures/geocoder/geocode_complete.json').read)

    @stub_Analytics = stub_request(:post, %r{analytics}).to_return(status: 200)

    def (Planner::Application.config.geocoder).code_bulk(addresses)
      addresses.map{ |a| {lat: 1, lng: 1, quality: 'street', accuracy: 0.9} }
    end
  end

  def teardown
    remove_request_stub(@stub_GeocodeRequest)
    remove_request_stub(@stub_LocationUtilityService)
    remove_request_stub(@stub_GeocodePlanner)
    remove_request_stub(@stub_GeocodeComplete)
    remove_request_stub(@stub_Analytics)
  end

  # Attach or clear the customer's OptimizerJob for [:during_optimization, nil] loops.
  def apply_job_optimizer_mode!(mode, planning = nil)
    planning ||= @planning || @route&.planning || @stop&.route&.planning
    customer = planning.customer
    if mode.nil?
      customer.update(job_optimizer_id: nil)
    else
      job = delayed_jobs(:job_optimizer)
      job.update!(handler: "planning_id: #{planning.id}")
      customer.update!(job_optimizer: job)
    end
  end

  def assert_valid(response)
    #    html_validation = PageValidations::HTMLValidation.new
    #    validation = html_validation.validation(response.body, response.to_s)
    #    assert validation.valid?, validation.exceptions
  end

  # Count SQL statements matching pattern while yielding.
  def count_queries(pattern)
    count = 0
    callback = lambda do |_name, _start, _finish, _id, payload|
      next if payload[:name] == 'SCHEMA' || payload[:cached]
      next if payload[:sql].match?(/\A\s*(BEGIN|COMMIT|SAVEPOINT|RELEASE|ROLLBACK)/i)

      count += 1 if payload[:sql].match?(pattern)
    end
    ActiveSupport::Notifications.subscribed(callback, 'sql.active_record') { yield }
    count
  end

  def without_loading(klass, options = {})
    begin
      # TODO: find another way to transmit options
      raise "without_loading cannot be used inside another without_loading block and different options" unless $_options.nil? || $_options == options
      $_options = options
      klass.class_eval do
        after_initialize :after_init
        def after_init
          raise "#{self.class.name} should not be loaded" if $_options[:if].nil? || $_options[:if].call(self)
        end
      end

      yield
    ensure
      klass.class_eval do
        def after_init
        end
      end
      $_options = nil
    end
  end
end

class ActionController::TestCase
  include Devise::Test::ControllerHelpers

  def enable_layout_v2!(user = users(:user_one))
    user.apply_self_service_display_ui!(
      headers_params: { destinations_index: Preferences::Catalog::Headers::DESTINATIONS_INDEX_V2 }
    )
    user.save!
  end

  def enable_layout_legacy!(user = users(:user_one))
    user.apply_self_service_display_ui!(
      headers_params: { destinations_index: Preferences::Catalog::Headers::DESTINATIONS_INDEX_LEGACY }
    )
    user.save!
  end
end

def suppress_output
  begin
    original_stderr = $stderr.clone
    original_stdout = $stdout.clone
    $stderr.reopen(File.new('/dev/null', 'w'))
    $stdout.reopen(File.new('/dev/null', 'w'))
    retval = yield
  rescue Exception => e
    $stdout.reopen(original_stdout)
    $stderr.reopen(original_stderr)
    raise e
  ensure
    $stdout.reopen(original_stdout)
    $stderr.reopen(original_stderr)
  end
  retval
end

# Opt out of transactional fixtures when a test must COMMIT and be visible on another
# connection (e.g. Thread.new + FIND). Rails reloads fixtures between tests of this
# class; teardown also reloads so the next transactional class does not inherit commits.
module NonTransactionalFixtures
  extend ActiveSupport::Concern

  included do
    self.use_transactional_tests = false

    teardown do
      ActiveRecord::FixtureSet.reset_cache
      # Rails stores loaded fixtures in a class var; clear so the next class reloads.
      if ActiveRecord::TestFixtures.class_variable_defined?(:@@already_loaded_fixtures)
        ActiveRecord::TestFixtures.class_variable_set(:@@already_loaded_fixtures, {}) # rubocop:disable Style/ClassVars
      end
      ActiveRecord::FixtureSet.create_fixtures(
        self.class.fixture_path,
        self.class.fixture_table_names
      )
    end
  end
end

def clear_jobs
  jobs = JSON.parse(get_jobs(nil).body)
  jobs.each{ |job|
    delete_job(job['id'])
  }
end

def delete_job(part, param = {})
  part = part ? '/' + part.to_s : ''
  delete "/api/0.1/jobs#{part}.json?api_key=testkey1&" + param.collect{ |k, v| "#{k}=" + URI::DEFAULT_PARSER.escape(v.to_s) }.join('&')
end

def get_jobs(part, param = {})
  get "/api/0.1/jobs#{part}.json?api_key=testkey1&" + param.collect{ |k, v| "#{k}=" + URI::DEFAULT_PARSER.escape(v.to_s) }.join('&')
end

if ENV['BENCHMARK'] == 'true'
  require 'capybara/rails'
  require 'capybara/minitest'
  require 'pi'
  require 'webdrivers/chromedriver'
  BENCHMARK_CPU_RATE = cpu_rate 17000

  # Browser testing configuration
  class ActionDispatch::IntegrationTest

    self.use_transactional_fixtures = false

    include Devise::Test::IntegrationHelpers

    # Make the Capybara DSL available in all integration tests
    include Capybara::DSL
    # Make `assert_*` methods behave like Minitest assertions
    include Capybara::Minitest::Assertions

    def setup
      WebMock.allow_net_connect!

      Capybara.run_server = true

      Capybara.app_host = 'http://localhost:3020'
      Capybara.server_host = 'localhost'
      Capybara.server_port = '3020'
      Capybara.configure do |config|
        config.default_host = 'http://localhost:3020'
      end

      # Full chrome version
      Capybara.register_driver :selenium_chrome do |app|
        browser_options = ::Selenium::WebDriver::Chrome::Options.new
        browser_options.args << '--window-size=1920x1080'
        Capybara::Selenium::Driver.new(app, browser: :chrome, options: browser_options)
      end

      # Headless chrome version
      Capybara.register_driver :selenium_chrome_headless do |app|
        browser_options = ::Selenium::WebDriver::Chrome::Options.new
        browser_options.args << '--headless'
        browser_options.args << '--window-size=1920x1080'
        Capybara::Selenium::Driver.new(app, browser: :chrome, options: browser_options)
      end

      Capybara.javascript_driver = :selenium_chrome

      Capybara.configure do |config|
        # Time after assert_selector fails (for instance to wait end of ajax query)
        config.default_max_wait_time = 45 # seconds
      end
    end

    # Reset sessions and driver between tests
    # Use super wherever this method is redefined in your individual test classes
    def teardown
      Capybara.reset_sessions!
      Capybara.use_default_driver
    end
  end
end
