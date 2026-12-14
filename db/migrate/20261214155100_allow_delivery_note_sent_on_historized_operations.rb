# frozen_string_literal: true

class AllowDeliveryNoteSentOnHistorizedOperations < ActiveRecord::Migration[6.1]
  def up
    execute <<~SQL
      CREATE OR REPLACE FUNCTION public.enforce_operation_stop_status_event_write() RETURNS trigger
      LANGUAGE plpgsql
      AS $$
      DECLARE
        op_id integer;
      BEGIN
        -- Backoffice delivery-note audit is allowed after historization.
        IF NEW.status = 'delivery_note_sent' THEN
          RETURN NEW;
        END IF;

        SELECT operation_routes.operation_id INTO op_id
        FROM operation_stops
        INNER JOIN operation_routes ON operation_routes.id = operation_stops.operation_route_id
        WHERE operation_stops.id = NEW.operation_stop_id;

        IF NOT public.operation_execution_write_allowed(op_id, NEW.recorded_at) THEN
          RAISE EXCEPTION 'operation_closed'
            USING ERRCODE = 'check_violation';
        END IF;

        RETURN NEW;
      END;
      $$;
    SQL
  end

  def down
    execute <<~SQL
      CREATE OR REPLACE FUNCTION public.enforce_operation_stop_status_event_write() RETURNS trigger
      LANGUAGE plpgsql
      AS $$
      DECLARE
        op_id integer;
      BEGIN
        SELECT operation_routes.operation_id INTO op_id
        FROM operation_stops
        INNER JOIN operation_routes ON operation_routes.id = operation_stops.operation_route_id
        WHERE operation_stops.id = NEW.operation_stop_id;

        IF NOT public.operation_execution_write_allowed(op_id, NEW.recorded_at) THEN
          RAISE EXCEPTION 'operation_closed'
            USING ERRCODE = 'check_violation';
        END IF;

        RETURN NEW;
      END;
      $$;
    SQL
  end
end
