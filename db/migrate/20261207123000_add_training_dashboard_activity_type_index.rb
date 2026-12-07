class AddTrainingDashboardActivityTypeIndex < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    # Dashboard participation CTEs always constrain training records by
    # main_activity_type and optionally by month/activity. Match those JSON
    # expressions so PostgreSQL can narrow the training-form rows before
    # expanding farmer and target arrays.
    add_index :module_records,
      "LOWER(TRIM(COALESCE((data::jsonb ->> 'main_activity_type'), ''))), LOWER(TRIM(COALESCE((data::jsonb ->> 'month'), ''))), LOWER(TRIM(COALESCE((data::jsonb ->> 'main_activity'), '')))",
      name: "index_training_forms_on_type_month_activity",
      where: "module_slug = 'training-form'",
      algorithm: :concurrently,
      if_not_exists: true
  end
end
