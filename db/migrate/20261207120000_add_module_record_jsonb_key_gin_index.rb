class AddModuleRecordJsonbKeyGinIndex < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    # Generic form dropdowns search active records by the presence of any
    # candidate JSON key. The default jsonb_ops GIN supports the ?| operator.
    add_index :module_records,
      "(data::jsonb)",
      name: "index_module_records_on_data_jsonb_keys",
      using: :gin,
      algorithm: :concurrently,
      if_not_exists: true
  end
end
