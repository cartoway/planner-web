# frozen_string_literal: true

# Copyright © Cartoway, 2026
#
# This file is part of Cartoway Planner.
#
# Cartoway Planner is free software. You can redistribute it and/or
# modify since you respect the terms of the GNU Affero General
# Public License as published by the Free Software Foundation,
# either version 3 of the License, or (at your option) any later version.
#
# Cartoway Planner is distributed in the hope that it will be useful, but WITHOUT
# ANY WARRANTY; without even the implied warranty of MERCHANTABILITY
# or FITNESS FOR A PARTICULAR PURPOSE.  See the Licenses for more details.
#
# You should have received a copy of the GNU Affero General Public License
# along with Cartoway Planner. If not, see:
# <http://www.gnu.org/licenses/agpl.html>
#
module Preferences
  module Catalog
    # Planning / route header metrics (edit head toolbar).
    module Headers
      HEADER_PLANNING = %w[
        stops total_duration work_duration distance total_revenue total_cost balance vehicles emission speed
        used_reloads quantities drive_time wait_time visits_duration rests_duration
      ].freeze

      HEADER_ROUTE = %w[
        stops total_duration work_duration distance total_revenue total_cost balance speed emission
        used_reloads quantities drive_time wait_time visits_duration rests_duration
      ].freeze

      HEADER_PLANNING_DEFAULT = (HEADER_PLANNING - %w[total_duration drive_time wait_time visits_duration rests_duration]).freeze
      HEADER_ROUTE_DEFAULT = (HEADER_ROUTE - %w[total_duration drive_time wait_time visits_duration rests_duration]).freeze

      DESTINATIONS_INDEX_LEGACY = 'legacy'
      DESTINATIONS_INDEX_V2 = 'v2'
      DESTINATIONS_INDEX_DEFAULT = DESTINATIONS_INDEX_V2
      DESTINATIONS_INDEX_VALUES = [DESTINATIONS_INDEX_LEGACY, DESTINATIONS_INDEX_V2].freeze
      DESTINATIONS_INDEX_PER_PAGE_DEFAULT = 25

      module_function

      def default_headers
        {
          'planning' => {
            'active' => HEADER_PLANNING_DEFAULT.dup,
            'hidden' => (HEADER_PLANNING - HEADER_PLANNING_DEFAULT).dup
          },
          'route' => {
            'active' => HEADER_ROUTE_DEFAULT.dup,
            'hidden' => (HEADER_ROUTE - HEADER_ROUTE_DEFAULT).dup
          },
          'stop_list' => StopList.default_zone,
          'destinations_list' => DestinationsList.default_zone,
          'destinations_index' => default_destinations_index_config
        }
      end

      def default_destinations_index_config
        {
          'version' => DESTINATIONS_INDEX_DEFAULT,
          'per_page' => DESTINATIONS_INDEX_PER_PAGE_DEFAULT
        }
      end

      def normalize_destinations_index(raw)
        value = raw.is_a?(Hash) ? raw.stringify_keys['version'] : raw
        value = value.to_s
        DESTINATIONS_INDEX_VALUES.include?(value) ? value : DESTINATIONS_INDEX_DEFAULT
      end

      def normalize_destinations_index_per_page(raw)
        value = raw.to_i
        value = DESTINATIONS_INDEX_PER_PAGE_DEFAULT if value <= 0
        value.clamp(1, 100)
      end

      def normalize_destinations_index_config(raw)
        if raw.is_a?(Hash)
          h = raw.stringify_keys
          default_destinations_index_config.merge(
            'version' => normalize_destinations_index(h['version']),
            'per_page' => normalize_destinations_index_per_page(h['per_page'])
          )
        else
          default_destinations_index_config.merge(
            'version' => normalize_destinations_index(raw)
          )
        end
      end

      def header_zone_active_default(zone)
        zone.to_s == 'route' ? HEADER_ROUTE_DEFAULT.dup : HEADER_PLANNING_DEFAULT.dup
      end

      def normalize_header_zone(raw, allowed)
        default_active =
          allowed == HEADER_ROUTE ? HEADER_ROUTE_DEFAULT.dup : HEADER_PLANNING_DEFAULT.dup
        z = raw.is_a?(Hash) ? raw.stringify_keys : {}
        active = Core.filter_order(z['active'], allowed)
        hidden_src = Core.filter_order(z['hidden'], allowed)
        active.uniq!
        hidden_src.uniq!
        hidden_src -= active
        if active.empty?
          active = Core.filter_order(default_active, allowed)
        end
        missing_hidden = allowed.reject { |id| active.include?(id) }
        hidden_ordered = (hidden_src & missing_hidden) + (missing_hidden - hidden_src).sort_by { |id| allowed.index(id) }
        { 'active' => active, 'hidden' => hidden_ordered }
      end

      def normalize_headers(raw, customer: nil)
        h = raw.is_a?(Hash) ? raw.stringify_keys : {}
        {
          'planning' => normalize_header_zone(h['planning'], HEADER_PLANNING),
          'route' => normalize_header_zone(h['route'], HEADER_ROUTE),
          'stop_list' => StopList.normalize_zone(h['stop_list'].presence || h['stop_display']),
          'destinations_list' => DestinationsList.normalize_zone(h['destinations_list'], customer: customer),
          'destinations_index' => normalize_destinations_index_config(h['destinations_index'])
        }
      end
    end
  end
end
