# Copyright © Mapotempo, 2016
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
require 'coerce'

class V01::Visits < Grape::API
  helpers ConvertDeprecatedHelper
  helpers SharedParams
  helpers do
    # Never trust parameters from the scary internet, only allow the white list through.
    def visit_params
      p = ActionController::Parameters.new(params)
      p = p[:visit] if p.key?(:visit)

      # Deals with deprecated quantity
      unless p[:quantities]
        convert_deprecated_quantities(p, current_customer.deliverable_units)
      end
      # Serialize quantities
      if p[:quantities]
        p[:quantities] = p[:quantities].reject { |q| q.blank? }
        if p[:quantities].any?
          p[:pickups] = {}
          p[:deliveries] = {}
          p[:quantities].each{ |q|
            p[:pickups][q[:deliverable_unit_id].to_s] = q[:pickup] unless q[:pickup].nil?
            p[:pickups][q[:deliverable_unit_id].to_s] = q[:quantity].abs if q[:quantity] && q[:quantity] < 0
            p[:deliveries][q[:deliverable_unit_id].to_s] = q[:quantity] if q[:quantity] && q[:quantity] > 0
            p[:deliveries][q[:deliverable_unit_id].to_s] = q[:delivery] unless q[:delivery].nil?
          }
        end
        p.delete(:quantities)
      end

      convert_timewindows(p)

      deliverable_unit_ids = current_customer.deliverable_units.map{ |du| du.id.to_s }
      nested_visit_custom_attributes = current_customer.custom_attributes.for_visit.map(&:name)

      p.permit(:ref, :duration, :time_window_start_1, :time_window_end_1, :time_window_start_2, :time_window_end_2, :priority, :revenue, :force_position, tag_ids: [], pickups: deliverable_unit_ids, deliveries: deliverable_unit_ids, custom_attributes: nested_visit_custom_attributes)
    end
  end

  resource :destinations do
    params do
      requires :destination_id, type: String, desc: SharedParams::ID_DESC
    end
    segment '/:destination_id' do

      resource :visits do
        desc 'Fetch destination\'s visits.',
        detail: 'Returns visits nested under one destination (numeric id or ref:VALUE). Filter with ids.',
        nickname: 'getVisits',
        is_array: true,
        success: V01::Status.success(:code_200, V01::Entities::Visit),
        failure: V01::Status.failures(is_array: true)
        params do
          optional :ids, type: Array[String], desc: 'Select returned visits by id separated with comma. You can specify ref (not containing comma) instead of id, in this case you have to add "ref:" before each ref, e.g. ref:ref1,ref:ref2,ref:ref3.', coerce_with: CoerceArrayString
        end
        get do
          destination_id = ParseIdsRefs.read(params[:destination_id])
          visits = if params.key?(:ids)
            current_customer.destinations.includes_visits.where(destination_id).first!.visits.select{ |visit|
              params[:ids].any?{ |s| ParseIdsRefs.match(s, visit) }
            }
          else
            current_customer.destinations.includes_visits.where(destination_id).first!.visits.load
          end
          present visits, with: V01::Entities::Visit
        end

        desc 'Fetch visit.',
          detail: 'Returns one visit of the destination by numeric id or ref:VALUE.',
          nickname: 'getVisit',
          success: V01::Status.success(:code_200, V01::Entities::Visit),
          failure: V01::Status.failures
        params do
          requires :id, type: String, desc: SharedParams::ID_DESC
        end
        get ':id' do
          destination_id = ParseIdsRefs.read(params[:destination_id])
          id = ParseIdsRefs.read(params[:id])
          present current_customer.destinations.includes_visits.where(destination_id).first!.visits.where(id).first!, with: V01::Entities::Visit
        end

        desc 'Fetch visit stops.',
          detail: 'Returns all StopVisit occurrences of this visit across plannings (one stop per planning route that includes the visit).',
          nickname: 'getVisitStops',
          is_array: true,
          success: V01::Entities::Stop
        params do
          requires :id, type: String, desc: SharedParams::ID_DESC
        end
        get ':id/stops' do
          destination_id = ParseIdsRefs.read(params[:destination_id])
          id = ParseIdsRefs.read(params[:id])
          present current_customer.destinations.includes_visits.where(destination_id).first!.visits.where(id).first!.stop_visits, with: V01::Entities::Stop
        end

        desc 'Create visit.',
          detail: 'Adds a visit to an existing destination. Rejected if an optimizer job is running. Existing plannings are not automatically updated: create a new planning or insert the stop afterwards.',
          nickname: 'createVisit',
          success: V01::Status.success(:code_201, V01::Entities::Visit),
          failure: V01::Status.failures
        params do
          use :request_visit
        end
        post do
          raise Exceptions::JobInProgressError if current_customer.blocking_job

          params[:tag_ids] = filter_tag_ids_belong_to_customer(params[:tag_ids], current_customer) if params[:tag_ids]
          destination_id = ParseIdsRefs.read(params[:destination_id])
          destination = current_customer.destinations.where(destination_id).first!
          visit = destination.visits.build(visit_params)
          visit.save!
          destination.customer.save!
          present visit, with: V01::Entities::Visit
        end

        desc 'Update visit.',
          detail: 'Updates time windows, quantities, tags, duration, force_position. Rejected if an optimizer job is running. Existing planning stops become outdated until refresh.',
          nickname: 'updateVisit',
          success: V01::Status.success(:code_200, V01::Entities::Visit),
          failure: V01::Status.failures
        params do
          requires :id, type: String, desc: SharedParams::ID_DESC
          use :request_visit
        end
        put ':id' do
          raise Exceptions::JobInProgressError if current_customer.blocking_job

          params[:tag_ids] = filter_tag_ids_belong_to_customer(params[:tag_ids], current_customer) if params[:tag_ids]
          destination_id = ParseIdsRefs.read(params[:destination_id])
          id = ParseIdsRefs.read(params[:id])
          destination = current_customer.destinations.where(destination_id).first!
          visit = destination.visits.where(id).first!
          visit.update! visit_params
          destination.customer.save!
          present visit, with: V01::Entities::Visit
        end

        desc 'Delete visit.',
          detail: 'Deletes the visit and its stops on existing plannings. The destination is kept. Rejected if an optimizer job is running.',
          nickname: 'deleteVisit',
          success: V01::Status.success(:code_204),
          failure: V01::Status.failures
        params do
          requires :id, type: String, desc: SharedParams::ID_DESC
        end
        delete ':id' do
          raise Exceptions::JobInProgressError if current_customer.blocking_job

          destination_id = ParseIdsRefs.read(params[:destination_id])
          id = ParseIdsRefs.read(params[:id])
          destination = current_customer.destinations.where(destination_id).first!
          destination.visits.where(id).first!.destroy
          destination.customer.save!
          status 204
        end
      end
    end
  end

  resource :visits do
    desc 'Update multiple visits.',
      detail: 'Bulk-assigns tag_ids on the listed visits (numeric ids or ref:VALUE). Rejected if an optimizer job is running.',
      nickname: 'updateVisits'
    params do
      requires :ids, type: Array[String], desc: 'Ids separated by comma. You can specify ref (not containing comma) instead of id, in this case you have to add "ref:" before each ref, e.g. ref:ref1,ref:ref2,ref:ref3.', coerce_with: CoerceArrayString
      optional :tag_ids, type: Array[Integer], desc: 'Ids separated by comma.', coerce_with: CoerceArrayInteger, documentation: { param_type: 'form' }
    end
    put do
      Visit.transaction do
        raise Exceptions::JobInProgressError if current_customer.blocking_job

        visits = current_customer.visits.select{ |visit|
          params[:ids].any?{ |s| ParseIdsRefs.match(s, visit) }
        }.each{ |visit|
          visit.assign_attributes(tag_ids: params[:tag_ids])
          visit.save!
        }
        present visits, with: V01::Entities::Visit
      end
    end

    desc 'Delete visits by tags (object must have all provided tags).',
      nickname: 'deleteVisitsByTag',
      success: V01::Status.success(:code_204),
      failure: V01::Status.failures
    params do
      requires :tag_ids, type: Array[Integer], desc: 'Tag ids or refs separated by comma. Prefix refs with "ref:" e.g. ref:promo,ref:vip', coerce_with: ->(value) { ParseIdsRefs.where(Tag, CoerceArrayString.parse(value)).pluck(:id) }, documentation: { param_type: 'form', example: '1,2,ref:vip' }
    end
    delete 'by_tags' do
      raise Exceptions::JobInProgressError if current_customer.blocking_job

      Visit.transaction do
        tag_ids = filter_tag_ids_belong_to_customer(params[:tag_ids], current_customer)

        if tag_ids.blank?
          error! V01::Status.code_response(:code_304), 304
        end

        visits_query =
          current_customer.visits
                          .joins(:tags)
                          .where(tags: { id: tag_ids })
                          .select('visits.id')
                          .reorder(nil)
                          .group('visits.id')
                          .having('COUNT(DISTINCT tags.id) = ?', tag_ids.size)

        ids = visits_query.pluck('visits.id')

        if ids.empty?
          error! V01::Status.code_response(:code_304), 304
        end

        authorize! :delete_by_tags, Visit

        if current_customer.visits.count == ids.size
          authorize! :delete_all, Visit
          current_customer.delete_all_visits
        else
          current_customer.delete_visits(ids)
        end

        status 204
      end
    end

    desc 'Delete multiple visits.',
      detail: 'Deletes visits listed in ids, or all visits of destinations listed in destination_ids. WARNING: if both are omitted or empty, ALL visits of the customer are deleted (destinations are kept). Rejected if an optimizer job is running.',
      nickname: 'deleteVisits',
      success: V01::Status.success(:code_204),
      failure: V01::Status.failures
    params do
      optional :ids, type: Array[String], desc: 'Visit ids separated by comma. You can specify ref (not containing comma) instead of id, in this case you have to add "ref:" before each ref, e.g. ref:ref1,ref:ref2,ref:ref3.', coerce_with: CoerceArrayString
      optional :destination_ids, type: Array[String], desc: 'Destination ids separated by comma (numeric ids or ref:VALUE). Deletes every visit belonging to those destinations. Ignored when ids is present.', coerce_with: CoerceArrayString
    end
    delete do
      raise Exceptions::JobInProgressError if current_customer.blocking_job

      Visit.transaction do
        if params[:ids] && !params[:ids].empty?
          authorize! :destroy, Visit
          visits = current_customer.visits.select { |visit|
            params[:ids].any? { |s| ParseIdsRefs.match(s, visit) }
          }

          if current_customer.visits.count == visits.count
            authorize! :delete_all, Visit
            current_customer.delete_all_visits
          else
            current_customer.delete_visits(visits.map(&:id))
          end
        elsif params[:destination_ids] && !params[:destination_ids].empty?
          authorize! :delete_all, Visit
          destination_ids = current_customer.destinations.where(ParseIdsRefs.where_clause(params[:destination_ids])).pluck(:id)
          error! V01::Status.code_response(:code_304), 304 if destination_ids.empty?

          current_customer.delete_all_visits(destination_ids: destination_ids)
        else
          authorize! :delete_all, Visit
          current_customer.delete_all_visits
        end

        status 204
      end
    end
  end
end
