# frozen_string_literal: true

# Remove JSON empty-string quantity values ("") left in DB before QuantityAttr
# started converting blanks to nil. Numeric 0 is kept.
class NilifyEmptyDeliverableQuantityStrings < ActiveRecord::Migration[6.1]
  TABLES = {
    visits: %i[pickups deliveries],
    vehicles: %i[capacities],
    route_data: %i[pickups deliveries]
  }.freeze

  def up
    TABLES.each do |table, columns|
      columns.each { |column| strip_empty_json_strings!(table, column) }
    end
  end

  def down
    # Irreversible data cleanup
  end

  private

  def strip_empty_json_strings!(table, column)
    quote_table = connection.quote_table_name(table)
    quote_column = connection.quote_column_name(column)

    execute <<~SQL.squish
      UPDATE #{quote_table}
      SET #{quote_column} = COALESCE((
        SELECT jsonb_object_agg(key, value)
        FROM jsonb_each(#{quote_column})
        WHERE value <> '""'::jsonb
      ), '{}'::jsonb)
      WHERE #{quote_column} IS NOT NULL
        AND #{quote_column} <> '{}'::jsonb
        AND EXISTS (
          SELECT 1
          FROM jsonb_each(#{quote_column}) AS entry
          WHERE entry.value = '""'::jsonb
        )
    SQL
  end
end
