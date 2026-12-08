# frozen_string_literal: true

class AddMailSettingsToResellers < ActiveRecord::Migration[6.1]
  def up
    add_column :resellers, :mail_settings, :jsonb, null: false, default: {} unless column_exists?(:resellers, :mail_settings)
  end

  def down
    remove_column :resellers, :mail_settings if column_exists?(:resellers, :mail_settings)
  end
end
