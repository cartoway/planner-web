require 'test_helper'

class IndexControllerTest < ActionController::TestCase

  setup do
    @reseller = resellers(:reseller_one)
    request.host = @reseller.host
  end

  test 'should get index' do
    get :index
    assert_response :success
    assert_valid response
  end

  test 'index uses v2 layout by default for signed-in users' do
    sign_in users(:user_one)
    get :index
    assert_response :success
    assert_template layout: 'v2/layouts/application'
    assert_select '.index-dashboard .row .col-12.col-md-6.col-lg-4', minimum: 2
    assert_select '.company-logo.text-center', 1
    assert_select 'h2.text-center', text: I18n.t('index.motto')
  end

  test 'index keeps v2 layout when preference is legacy' do
    enable_layout_legacy!
    sign_in users(:user_one)
    get :index
    assert_response :success
    assert_template layout: 'v2/layouts/application'
    assert_select '.index-dashboard .row .col-12.col-md-6.col-lg-4', minimum: 2
  end

  test 'home dashboard lists recent operations' do
    user = users(:user_one)
    planning = plannings(:planning_one)
    # Historize first so the second publish can reuse the same routes.
    historized = publish_operation!(planning: planning, name: 'Historized Op')
    historized.update_columns(status: 'historized', name: 'Historized Op')
    operation = publish_operation!(planning: planning, clear: false, name: 'Dashboard Op')
    operation.update_columns(name: 'Dashboard Op')
    sign_in user

    get :index
    assert_response :success
    assert_includes response.body, I18n.t('operations.menu')
    assert_includes response.body, 'Dashboard Op'
    assert_select '.index-dashboard .v2-index-card', minimum: 2
    assert_select '.index-dashboard .v2-index-card .badge.text-bg-primary', text: I18n.t('operations.statuses.in_progress'), minimum: 1
    assert_select '.index-dashboard .v2-index-card .badge.text-bg-secondary', text: I18n.t('operations.statuses.historized'), minimum: 1
    assert_select '.index-dashboard .v2-index-card .status-segments', minimum: 2
    assert_select %(a[href="#{operation_path(operation)}"]), minimum: 1
    assert_select %(a[href="#{operations_path}"]), minimum: 1
  ensure
    Operation.where(customer_id: planning.customer_id).delete_all
  end

  test 'unsupported browser page shows detected browser name and version' do
    @request.user_agent = 'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Cursor/3.9.16 Chrome/144.0.7559.236 Electron/40.10.3 Safari/537.36'

    get :unsupported_browser, params: { browser: 'modern' }

    assert_response :success
    assert_includes response.body, 'Electron'
    assert_includes response.body, '40.10.3'
  end

  test 'should raise a warning flash error' do
    user = users(:user_one)
    user.customer.update! end_subscription: Time.now + 15.days
    sign_in user
    get :index
    assert_not_nil flash.now[:warning]
  end

  test 'home dashboard planning edit and new links disable turbo' do
    planning = plannings(:planning_one)
    sign_in users(:user_one)

    get :index
    assert_response :success
    assert_select %(a[href="#{edit_planning_path(planning)}"][data-turbo="false"]), minimum: 1
    assert_select %(a[href="#{new_planning_path}"][data-turbo="false"]), minimum: 1
  end

  test 'home dashboard zoning links disable turbo' do
    zoning = zonings(:zoning_one)
    sign_in users(:user_one)

    get :index
    assert_response :success
    assert_select %(a[href="#{edit_zoning_path(zoning)}"][data-turbo="false"]), minimum: 1
    assert_select %(a[href="#{new_zoning_path}"][data-turbo="false"]), minimum: 1
    assert_select %(a[href="#{zonings_path}"][data-turbo="false"]), minimum: 1
  end

  test 'home dashboard planning and zoning links disable turbo when preference is legacy' do
    enable_layout_legacy!
    planning = plannings(:planning_one)
    zoning = zonings(:zoning_one)
    sign_in users(:user_one)

    get :index
    assert_response :success
    assert_select %(a[href="#{edit_planning_path(planning)}"][data-turbo="false"]), minimum: 1
    assert_select %(a[href="#{new_planning_path}"][data-turbo="false"]), minimum: 1
    assert_select %(a[href="#{edit_zoning_path(zoning)}"][data-turbo="false"]), minimum: 1
    assert_select %(a[href="#{new_zoning_path}"][data-turbo="false"]), minimum: 1
    assert_select %(a[href="#{zonings_path}"][data-turbo="false"]), minimum: 1
  end

  test 'home dashboard hides planning dashboard link when planning_dashboard operation is not visible' do
    return unless Role.column_names.include?('planning_toolbar')

    @reseller.update!(planning_dashboard_url: 'https://analytics.example.com?p_id={P_ID}')
    user = users(:user_one)
    ops = Preferences::Catalog.default_planning_toolbar.deep_dup
    ops['planning']['segment_controls']['planning_dashboard'] = { 'visible' => false, 'usable' => false }
    role = Role.create!(
      reseller: @reseller,
      name: "no-home-planning-dashboard-#{SecureRandom.hex(4)}",
      planning_toolbar: ops,
      spaces: Preferences::Catalog.default_spaces
    )
    user.update!(role_id: role.id)
    sign_in user

    get :index
    assert_response :success
    assert_not_includes response.body, 'analytics.example.com'
  ensure
    user.update!(role_id: nil)
    role&.destroy
    @reseller.update!(planning_dashboard_url: nil)
    sign_in users(:user_one)
  end

  test 'home dashboard hides plannings card when plannings space is not visible' do
    user = users(:user_one)
    spaces = Preferences::Catalog.default_spaces.deep_dup
    spaces['plannings'] = {
      'visible' => false,
      'usable' => false,
      'actions' => spaces['plannings']['actions']
    }
    role = Role.create!(
      reseller: @reseller,
      name: "home-plannings-hidden-#{SecureRandom.hex(4)}",
      planning_toolbar: Preferences::Catalog.default_planning_toolbar,
      spaces: Preferences::Catalog.normalize_spaces(spaces)
    )
    user.update!(role_id: role.id)
    sign_in user

    get :index
    assert_response :success
    assert_not_includes response.body, I18n.t('plannings.menu.plannings')
    assert_not_includes response.body, I18n.t('spaces.view_forbidden')
  ensure
    user&.update!(role_id: nil)
    role&.destroy
  end

  test 'home dashboard shows view_forbidden when plannings space is disabled' do
    user = users(:user_one)
    spaces = Preferences::Catalog.default_spaces.deep_dup
    spaces['plannings'] = {
      'visible' => true,
      'usable' => false,
      'actions' => spaces['plannings']['actions']
    }
    role = Role.create!(
      reseller: @reseller,
      name: "home-plannings-disabled-#{SecureRandom.hex(4)}",
      planning_toolbar: Preferences::Catalog.default_planning_toolbar,
      spaces: Preferences::Catalog.normalize_spaces(spaces)
    )
    user.update!(role_id: role.id)
    sign_in user

    get :index
    assert_response :success
    assert_includes response.body, I18n.t('plannings.menu.plannings')
    assert_includes response.body, I18n.t('spaces.view_forbidden')
    assert_select %(a[href="#{new_planning_path}"]), count: 0
  ensure
    user&.update!(role_id: nil)
    role&.destroy
  end
end
