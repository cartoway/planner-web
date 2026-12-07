# Copyright © Mapotempo, 2013-2014
#
# This file is part of Mapotempo.
#
# Mapotempo is free software. You can redistribute it and/or
# modify since you respect the terms of the GNU Affero General
# Public License as published by the Free Software Foundation,
# either version 3 of the License, or (at your option) any later version.
#
# Mapotempo is distributed in the hope that it will be useful, but WITHOUT
# ANY WARRANTY; without even the implied warranty of MERCHANTABILITY
# or FITNESS FOR A PARTICULAR PURPOSE.  See the Licenses for more details.
#
# You should have received a copy of the GNU Affero General Public License
# along with Mapotempo. If not, see:
# <http://www.gnu.org/licenses/agpl.html>
#
require 'csv'
require 'importer_destinations'
require 'destinations_import'

class DestinationsController < ApplicationController
  include LinkBack
  include PreferencesAuthorization
  include V2Layout

  before_action :authenticate_user!
  before_action :set_destination, only: [:show, :edit, :update, :destroy, :append_visit]
  after_action :warnings, only: [:create, :update]
  around_action :over_max_limit, only: [:create, :duplicate]
  before_action -> { deny_unless_space_action_usable!(:destination, :delete_all_destinations) }, only: [:clear]
  before_action -> { deny_unless_space_action_usable!(:destination, :delete_all_visits) }, only: [:clear_visits]
  before_action -> { deny_unless_space_action_usable!(:destination, :edit) }, only: [:upload_csv, :upload_tomtom]
  before_action :deny_import_clear_without_permission!, only: [:upload_csv, :upload_tomtom]

  load_and_authorize_resource except: [:map, :list_columns, :import_status, :clear_visits]

  # visits/_form and v2/visits/_form iterate @visit_custom_attributes; keep it set for v1 and v2 destination flows.
  before_action :assign_visit_custom_attributes, only: [:new, :edit, :create, :update, :append_visit]
  before_action :assign_sidebar_operation_stops, only: [:edit, :create, :update, :append_visit]
  before_action -> { authorize! :index, Destination }, only: [:map]

  def index
    @customer = current_user.customer
    respond_to do |format|
      format.html do
        if current_user.destinations_index_v2?
          load_destinations_index_page
          frame_list = turbo_frame_request? && turbo_frame_request_id == 'destinations_list'

          if frame_list
            render partial: 'v2/destinations/list_frame', layout: false
          else
            render 'v2/destinations/index', layout: 'v2/layouts/application'
          end
        end
        # Legacy: default destinations/index template (application layout).
      end
      format.json do
        @destinations = if !@customer.is_editable?
          current_user.customer.destinations.reorder('geocoding_accuracy ASC NULLS LAST').includes([:tags])
        else
          current_user.customer.destinations.reorder('geocoding_accuracy ASC NULLS LAST').includes_visits
        end
        @tags = current_user.customer.tags
        render :index
      end
      format.excel do
        @destinations = current_user.customer.destinations.reorder('geocoding_accuracy ASC NULLS LAST').includes([:tags, { visits: :tags }, { customer: [:custom_attributes, :deliverable_units] }])
        @tags = current_user.customer.tags
        send_data render_to_string.encode(I18n.t('encoding'), invalid: :replace, undef: :replace, replace: ''),
            type: 'text/csv',
            filename: format_filename(t('activerecord.models.destinations.other')) + '.csv',
            disposition: params.key?(:disposition) ? params[:disposition] : 'attachment'
      end
      format.csv do
        @destinations = current_user.customer.destinations.reorder('geocoding_accuracy ASC NULLS LAST').includes([:tags, { visits: :tags }, { customer: [:custom_attributes, :deliverable_units] }])
        @tags = current_user.customer.tags
        response.headers['Content-Disposition'] = 'attachment; filename="' + format_filename(t('activerecord.models.destinations.other')) + '.csv"'
      end
    end
  end

  # Import modal poll. Status only — the legacy index JSON also dumps every destination and visit.
  def import_status
    authorize! :index, Destination
    @customer = current_user.customer
    render json: destination_import_status_payload
  end

  def list_columns
    authorize! :index, Destination
    @customer = current_user.customer
    allowed = ::Preferences::Catalog.destinations_list_allowed_column_ids(@customer)
    active = Array(params[:active]).map(&:to_s) & allowed
    hidden = Array(params[:hidden]).map(&:to_s) & allowed
    hidden = (allowed - active) if hidden.empty? && active.any?
    current_user.apply_self_service_display_ui!(
      headers_params: { destinations_list: { active: active, hidden: hidden } }
    )
    unless current_user.save
      head :unprocessable_entity
      return
    end

    load_destinations_index_page
    # Refresh table only — keep toolbar + column dropdown mounted (scroll position preserved).
    render partial: 'v2/destinations/list_body', layout: false
  end

  def show
    # Not for save/update
    # => Allow using different graph
    @customer = current_user.customer
    @destination = Destination.find params[:id] || params[:destination_id]
    respond_to do |format|
      format.json
    end
  end

  def new
    # Do not association.build: an unsaved destination on the association can leak into list queries/UI.
    store = current_user.customer.stores.first
    @destination = Destination.new(customer: current_user.customer)
    @destination.name = t('destinations.index.default_name')
    @destination.postalcode = store&.postalcode
    @destination.city = store&.city
    render_form_or_list('new_sidebar', 'v2/destinations/index', destinations_path) do
      @customer = current_user.customer
      load_destinations_index_page
    end
  end

  def edit
    render_form_or_list('edit_sidebar', 'v2/destinations/index', destinations_path) do
      @customer = current_user.customer
      load_destinations_index_page
    end
  end

  # V2 sidebar: persist a new visit server-side, append its fieldset via Turbo Stream (keeps form scroll and edits).
  def append_visit
    unless turbo_frame_request? && turbo_frame_request_id == "form_sidebar"
      respond_to do |format|
        format.html { redirect_to edit_destination_path(@destination) }
      end
      return
    end

    respond_to do |format|
      format.turbo_stream do
        append_visit_and_assign!
      rescue ActiveRecord::RecordInvalid => e
        append_visit_render_invalid(e)
      end
      format.html do
        visit = append_visit_and_assign!
        @scroll_to_visit_id = visit.id
        render "edit_sidebar", layout: false
      rescue ActiveRecord::RecordInvalid => e
        append_visit_render_invalid(e)
      end
    end
  end

  def append_visit_and_assign!
    visit = build_visit_to_append
    ActiveRecord::Base.transaction do
      visit.save!
      @destination.customer.save!
    end
    @destination.reload
    assign_v2_visit_form_layout!
    assign_sidebar_operation_stops
    @visit = visit
    @visit_field_index = @destination.visits.index(visit) + 1
    visit
  end

  def append_visit_render_invalid(error)
    @destination.reload
    assign_sidebar_operation_stops
    flash.now[:error] = error.record.errors.full_messages.to_sentence
    render "edit_sidebar", layout: false, status: :unprocessable_entity
  end

  def create
    respond_to do |format|
      p = destination_params
      time_with_day_params(params, p, [:time_window_start_1, :time_window_end_1, :time_window_start_2, :time_window_end_2])
      @destination = current_user.customer.destinations.build(p)
      @destination.visits.build if sidebar_submit? && @destination.visits.empty?
      apply_geocode_on_save!(@destination)

      if @destination.save && current_user.customer.save
        format.html do
          if sidebar_submit?
            render 'close_sidebar', layout: false
          else
            redirect_to link_back || destination_save_redirect_path, notice: t('activerecord.successful.messages.created', model: @destination.class.model_name.human)
          end
        end
      else
        flash.now[:error] = @destination.customer.errors.full_messages unless @destination.customer.errors.empty?
        format.html do
          if sidebar_submit?
            render "new_sidebar", layout: false, status: :unprocessable_entity
          else
            render action: "new"
          end
        end
      end
    end
  end

  def update
    respond_to do |format|
      Destination.transaction do
        p = destination_params
        time_with_day_params(params, p, [:time_window_start_1, :time_window_end_1, :time_window_start_2, :time_window_end_2])
        @destination.assign_attributes(p)
        apply_geocode_on_save!(@destination)

        if @destination.save && @destination.customer.save
          format.html do
            if sidebar_submit?
              render 'close_sidebar', layout: false
            else
              redirect_to link_back || destination_save_redirect_path, notice: t('activerecord.successful.messages.updated', model: @destination.class.model_name.human)
            end
          end
        else
          flash.now[:error] = @destination.customer.errors.full_messages unless @destination.customer.errors.empty?
          format.html do
            if sidebar_submit?
              render "edit_sidebar", layout: false, status: :unprocessable_entity
            else
              render action: "edit"
            end
          end
        end
      end
    end
  end

  def destroy
    @destination.destroy
    respond_to do |format|
      format.html { redirect_to destinations_url }
    end
  end

  def import_template
    respond_to do |format|
      format.excel do
        send_data render_to_string.encode(I18n.t('encoding'), invalid: :replace, undef: :replace, replace: ''),
            type: 'text/csv',
            filename: format_filename('import_template.csv'),
            disposition: params.key?(:disposition) ? params[:disposition] : 'attachment'
      end
      format.csv
    end
  end

  def import
    @columns_default = current_user.customer&.advanced_options&.dig('import', 'destinations', 'spreadsheetColumnsDef')

    @import_csv = ImportCsv.new(
      column_def: @columns_default
    )
    @import_tomtom = ImportTomtom.new
  end

  def upload_csv
    customer = current_user.customer
    if customer.blocking_job
      redirect_to destinations_path, alert: I18n.t('errors.planning.job_in_progress')
      return
    end

    planning_attrs = import_planning_attributes_from_params
    @importer = ImporterDestinations.new(customer, planning_attrs)
    @columns_default = (customer&.advanced_options&.dig('import', 'destinations', 'spreadsheetColumnsDef') || {}).merge(import_csv_params[:column_def] || {})
    @import_csv = ImportCsv.new(import_csv_params.merge(importer: @importer, content_code: :html, column_def: @columns_default))
    if @import_csv.valid?
      blob = DestinationsImport.persist_upload!(@import_csv.file)
      planning_opts = {}
      planning_opts[:vehicle_usage_set_id] = planning_attrs[:vehicle_usage_set].id if planning_attrs[:vehicle_usage_set]
      options = {
        replace: @import_csv.replace,
        delete_plannings: @import_csv.delete_plannings,
        column_def: @columns_default,
        content_code: :html,
        planning: planning_opts
      }
      result = DestinationsImport.enqueue(customer, source: 'csv', blob: blob, options: options)
      if result == false
        @import_tomtom = ImportTomtom.new
        flash.now[:alert] = customer.errors.full_messages.join(', ')
        render action: 'import'
      else
        redirect_to action: 'index'
      end
    else
      @import_tomtom = ImportTomtom.new
      render action: 'import'
    end
  rescue ImportBaseError => e
    @import_csv ||= ImportCsv.new
    @import_csv.errors.add(:base, e.message)
    @import_tomtom = ImportTomtom.new
    render action: 'import'
  end

  def upload_tomtom
    customer = current_user.customer
    if customer.blocking_job
      redirect_to destinations_path, alert: I18n.t('errors.planning.job_in_progress')
      return
    end

    @import_tomtom = ImportTomtom.new import_tomtom_params.merge(importer: ImporterDestinations.new(customer), customer: customer, content_code: :html)
    if customer.device.configured?(:tomtom) && @import_tomtom.valid?
      result = DestinationsImport.enqueue(
        customer,
        source: 'tomtom',
        options: { replace: @import_tomtom.replace, content_code: :html }
      )
      if result == false
        @import_csv = ImportCsv.new
        flash.now[:alert] = customer.errors.full_messages.join(', ')
        render action: :import
      else
        flash[:warning] = @import_tomtom.warnings.join(', ') if @import_tomtom.warnings.any?
        redirect_to destinations_path, notice: t('.success')
      end
    else
      @import_csv = ImportCsv.new
      render action: :import
    end
  rescue DeviceServiceError => e
    redirect_to destination_import_path, alert: e.message
  rescue ImportBaseError => e
    @import_tomtom ||= ImportTomtom.new
    @import_tomtom.errors.add(:base, e.message)
    @import_csv = ImportCsv.new
    render action: :import
  end

  def clear
    authorize! :delete_all, Destination
    Destination.transaction do
      current_user.customer.delete_all_destinations
    end
    respond_to do |format|
      format.html { redirect_to action: 'index' }
    end
  end

  def clear_visits
    authorize! :delete_all, Visit
    Destination.transaction do
      current_user.customer.delete_all_visits
    end
    respond_to do |format|
      format.html { redirect_to action: 'index' }
    end
  end

  # GeoJSON for the v2 map (clustered layers, optional bbox / bounds-only).
  def map
    scope = destinations_filtered_scope
    render json: DestinationsMapGeojson.build(
      scope: scope,
      per_page: destinations_index_per_page,
      bbox: parse_map_bbox_param,
      highlight_id: params[:highlight_destination_id],
      bounds_only: ActiveModel::Type::Boolean.new.cast(params[:bounds_only])
    )
  end

  private

  def deny_import_clear_without_permission!
    replace = params.dig(:import_csv, :replace).presence || params.dig(:import_tomtom, :replace)
    case replace.to_s
    when '1', 'true', 'destinations'
      deny_unless_space_action_usable!(:destination, :delete_all_destinations)
    when 'visits'
      deny_unless_space_action_usable!(:destination, :delete_all_visits)
    end
  end

  def destination_import_status_payload
    if @customer.destination_import_running?
      job = @customer.job_destination_import
      {
        import: {
          id: job.id,
          progress: job.progress,
          attempts: job.attempts,
          error: false,
          message: nil,
          customer_id: @customer.id
        }
      }
    elsif (failed = @customer.last_failed_destination_import_job)
      {
        import: {
          id: failed['id'],
          attempts: 1,
          progress: nil,
          error: true,
          message: failed['error'],
          customer_id: @customer.id
        }
      }
    else
      {}
    end
  end

  def load_destinations_index_page
    per_page = destinations_index_per_page
    page = [params[:page].to_i, 1].max
    filtered = destinations_filtered_scope
    scope = filtered.includes([:tags, { visits: :tags }, { customer: :deliverable_units }])

    @total_count = scope.count
    @destinations = scope.offset((page - 1) * per_page).limit(per_page)
    @total_visits_count = Visit.where(destination_id: filtered.unscope(:order).select(:id)).count
    @page_visits_count = @destinations.sum { |destination| destination.visits.size }
    @tags = current_user.customer.tags
    @pagination = { page: page, per_page: per_page, total: @total_count }
    @active_filters = destinations_index_active_filters
    @search_query = destinations_index_live_query
    @destinations_list_sort = DestinationsListSort.parse(params, customer: @customer)
    allowed = ::Preferences::Catalog.destinations_list_allowed_column_ids(@customer)
    active = current_user.destinations_list_active_column_ids(@customer)
    @destinations_list_columns = ::Preferences::Catalog.filter_order(active, allowed)
  end

  def destinations_index_per_page
    if params[:per_page].present?
      per_page = ::Preferences::Catalog::Headers.normalize_destinations_index_per_page(params[:per_page])
      persist_destinations_index_per_page_preference!(per_page) if current_user.destinations_index_per_page != per_page
      per_page
    else
      current_user.destinations_index_per_page
    end
  end

  def persist_destinations_index_per_page_preference!(per_page)
    current_user.apply_self_service_display_ui!(
      headers_params: { destinations_index: { per_page: per_page } }
    )
    current_user.update_columns(headers: current_user.headers)
  end

  def destinations_index_active_filters
    filters = Array(params[:filters]).compact.map(&:strip).reject(&:blank?)
    q = params[:q].to_s.strip
    # Plain text without a key is shown as a removable badge like key:value filters.
    if q.present? && !q.include?(':')
      filters = (filters + [q]).uniq
    end
    filters
  end

  # Live text still typed in the field (key:value drafts). Plain q is promoted to badges.
  def destinations_index_live_query
    q = params[:q].to_s.strip
    return '' if q.blank? || !q.include?(':')

    q
  end

  def destinations_index_search_conditions
    conditions = destinations_index_active_filters.flat_map { |f| DestinationSearchParser.parse(f) }
    live_q = destinations_index_live_query
    conditions += DestinationSearchParser.parse(live_q) if live_q.present?
    conditions
  end

  def destinations_filtered_scope
    scope = current_user.customer.destinations
    conditions = destinations_index_search_conditions
    scope = DestinationSearchScope.apply(scope, conditions) if conditions.any?
    sort = DestinationsListSort.parse(params, customer: current_user.customer)
    return sort.apply(scope) if sort

    scope.reorder(Arel.sql('destinations.geocoding_accuracy ASC NULLS LAST, destinations.id ASC'))
  end

  # west, south, east, north
  def parse_map_bbox_param
    if params[:bbox].present?
      parts = params[:bbox].to_s.split(',').map(&:to_f)
      return parts if parts.size == 4 && parts.all?(&:finite?)
    elsif %w[west south east north].all? { |k| params[k].present? }
      parts = %w[west south east north].map { |k| params[k].to_f }
      return parts if parts.all?(&:finite?)
    end
    nil
  end

  def assign_v2_visit_form_layout!
    @dest_form_mutable = helpers.current_user_destination_form_submit_enabled?(@destination)
    @v2_label_col = 'col-form-label col-md-10 offset-md-1 fw-bold'
    @v2_bootstrap_label_col = 'col-md-10 offset-md-1 fw-bold'
    @v2_control_col = 'col-md-10 offset-md-1 field'
  end

  def build_visit_to_append
    @destination.visits.build
  end

  def assign_visit_custom_attributes
    customer = @destination&.customer || current_user&.customer
    @visit_custom_attributes = customer ? customer.custom_attributes.for_visit.to_a : []
  end

  def assign_sidebar_operation_stops
    @operation_stops_by_visit_id = nil
    @destination_operation_stops = nil
    return unless @destination&.persisted?
    return unless can?(:show, Operation)

    visit_ids = @destination.visits.select(&:persisted?).map(&:id)
    @operation_stops_by_visit_id = OperationStop.for_visits(visit_ids).to_a.group_by(&:visit_id)
    @destination_operation_stops = OperationStop.for_destination(@destination).to_a
  end

  def time_with_day_params(params, local_params, times)
    va = local_params[:visits_attributes]
    return if va.blank?

    raw_root = params[:destination]&.dig(:visits_attributes)
    return if raw_root.blank?

    if va.is_a?(Array)
      va.each_with_index do |_, i|
        times.each do |time|
          local_params[:visits_attributes][i][time] = ChronicDuration.parse("#{raw_root[i]["#{time}_day".to_sym]} days and #{local_params[:visits_attributes][i][time].tr(':', 'h')}min", keep_zero: true) unless raw_root[i]["#{time}_day".to_sym].to_s.empty? || local_params[:visits_attributes][i][time].to_s.empty?
        end
      end
    else
      # Strong params use ActionController::Parameters (not a Hash); keys are usually "1", "2", …
      va.each_pair do |k, _|
        raw = raw_root[k] || raw_root[k.to_s] || raw_root[k.to_i]
        next unless raw

        times.each do |time|
          day_key = "#{time}_day"
          day_part = raw[day_key] || raw[day_key.to_sym]
          next if day_part.to_s.empty? || local_params[:visits_attributes][k][time].to_s.empty?

          local_params[:visits_attributes][k][time] =
            ChronicDuration.parse("#{day_part} days and #{local_params[:visits_attributes][k][time].tr(':', 'h')}min", keep_zero: true)
        end
      end
    end
  end

  # Use callbacks to share common setup or constraints between actions.
  def set_destination
    @destination = current_user.customer.destinations.find params[:id] || params[:destination_id]
  end

  def warnings
    flash[:warning] = @destination.warnings.join(', ') if @destination.warnings && @destination.warnings.any?
  end

  # Never trust parameters from the scary internet, only allow the white list through.
  def destination_params
    # Deals with deprecated quantity
    if params[:visits_attributes]
      params[:visits_attributes].each{ |p|
        if !p[:quantities] && p[:quantity] && !current_user.customer.deliverable_units.empty?
          p[:quantities] = { current_user.customer.deliverable_units[0].id => p.delete(:quantity) }
        end
      }
    end

    o = params.require(:destination).permit(
      :ref,
      :name,
      :street,
      :detail,
      :postalcode,
      :city,
      :state,
      :country,
      :lat,
      :lng,
      :phone_number,
      :email,
      :comment,
      :duration,
      :geocoding_accuracy,
      :geocoding_level,
      tag_ids: [],
      visits_attributes: [
        :id,
        :ref,
        :duration,
        :time_window_start_1,
        :time_window_end_1,
        :time_window_start_2,
        :time_window_end_2,
        :priority,
        :force_position,
        :revenue,
        :_destroy,
        tag_ids: [],
        custom_attributes: {},
        quantities: current_user.customer.deliverable_units.map{ |du| du.id.to_s },
        quantities_operations: current_user.customer.deliverable_units.map{ |du| du.id.to_s },
        deliveries: current_user.customer.deliverable_units.map{ |du| du.id.to_s },
        pickups: current_user.customer.deliverable_units.map{ |du| du.id.to_s }
      ]
    )
    if o[:visits_attributes]
      visits = o[:visits_attributes]
      visit_rows = visits.is_a?(Array) ? visits : visits.each_value
      visit_rows.each do |v|
        next unless v && v[:quantities_operations]

        v[:quantities_operations].each do |k, qo|
          v[:quantities][k] = "#{-v[:quantities][k].to_f}" if v[:quantities][k].to_f > 0 && qo.to_sym == :empty
        end
      end
    end
    o
  end

  # Re-geocode server-side when the client flagged a successful preview at submit time.
  def apply_geocode_on_save!(destination)
    dest_params = params[:destination]
    return unless dest_params
    return unless ActiveModel::Type::Boolean.new.cast(dest_params[:geocode_on_save])

    fingerprint = dest_params[:geocode_on_save_fingerprint].to_s
    return if fingerprint.blank?
    return unless helpers.destination_form_address_geocodable?(destination)

    expected = helpers.destination_form_address_fingerprint(
      street: destination.street,
      postalcode: destination.postalcode,
      city: destination.city,
      state: destination.state,
      country: destination.country
    )
    return unless fingerprint == expected

    destination.geocode
  end

  # Never trust parameters from the scary internet, only allow the white list through.
  def import_csv_params
    params.require(:import_csv).permit(
      :replace,
      :file,
      :delete_plannings,
      :vehicle_usage_set_id,
      column_def: @importer.columns.keys
    )
  end

  def import_planning_attributes_from_params
    # Blank = keep existing VUS on update; new plannings use customer first set.
    vehicle_usage_set_id = params.dig(:import_csv, :vehicle_usage_set_id).presence
    return {} if vehicle_usage_set_id.blank?

    {
      vehicle_usage_set: current_user.customer.vehicle_usage_sets.find(vehicle_usage_set_id)
    }
  end

  # Never trust parameters from the scary internet, only allow the white list through.
  def import_tomtom_params
    params.require(:import_tomtom).permit(:replace)
  end

  def destination_save_redirect_path
    if sidebar_submit?
      destinations_path(highlight_destination_id: @destination.id)
    else
      edit_destination_path(@destination)
    end
  end
end
