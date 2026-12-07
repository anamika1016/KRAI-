class AddTrainingEditVisibilityIndexes < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    # The approval history page includes pending, approved, and rejected
    # revisions, so the pending-only indexes cannot serve its visibility OR.
    add_index :module_records,
      "(data::jsonb ->> 'requester_identity')",
      name: "index_training_edit_requests_on_requester_identity",
      where: "module_slug = 'training-form-edit-request'",
      algorithm: :concurrently,
      if_not_exists: true

    add_index :module_records,
      "(data::jsonb -> 'approver_identities')",
      name: "index_training_edit_requests_on_approver_identities_all",
      using: :gin,
      where: "module_slug = 'training-form-edit-request'",
      algorithm: :concurrently,
      if_not_exists: true
  end
end
