class AddTrainingEditRevisionRecordLookupIndex < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    # The Training Form List joins its visible records to the newest edit
    # revision for each record, including decided revisions. The existing
    # record_id index covers only Pending rows, so a large revision history
    # otherwise gets scanned on every list open.
    add_index :module_records,
      "(data::jsonb ->> 'record_id'), id DESC",
      name: "index_training_edit_requests_on_record_id_and_id",
      where: "module_slug = 'training-form-edit-request'",
      algorithm: :concurrently,
      if_not_exists: true

    # Pending approval badges are user scoped in SQL so every page does not
    # read and discard the whole global pending queue.
    add_index :module_records,
      "(data::jsonb ->> 'requester_identity')",
      name: "index_pending_training_edits_on_requester",
      where: "module_slug = 'training-form-edit-request' AND data::jsonb ->> 'status' = 'Pending'",
      algorithm: :concurrently,
      if_not_exists: true

    add_index :module_records,
      "(data::jsonb -> 'approver_identities')",
      name: "index_pending_training_edits_on_approver_identities",
      using: :gin,
      where: "module_slug = 'training-form-edit-request' AND data::jsonb ->> 'status' = 'Pending'",
      algorithm: :concurrently,
      if_not_exists: true

    # The generic option-cache version is cheap to check and changes as soon as
    # any ModuleRecord is saved; this index supports its latest-update lookup.
    add_index :module_records,
      :updated_at,
      name: "index_module_records_on_updated_at",
      order: { updated_at: :desc },
      algorithm: :concurrently,
      if_not_exists: true

    # Legacy owner lookup used by TargetMappingsController: preserve its exact
    # username match and normalized email match while avoiding a user-record
    # scan for every target-mapping page.
    add_index :module_records,
      "(data::jsonb ->> 'user_name')",
      name: "index_new_users_on_exact_user_name",
      where: "module_slug = 'new-user'",
      algorithm: :concurrently,
      if_not_exists: true

    add_index :module_records,
      "LOWER(BTRIM(data::jsonb ->> 'email'))",
      name: "index_new_users_on_normalized_email",
      where: "module_slug = 'new-user'",
      algorithm: :concurrently,
      if_not_exists: true
  end
end
