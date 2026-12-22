require "base64"

# Revisions remain separate from live training data until the responsible Agronomist approves.
class TrainingEditApproval
  SLUG = "training-form-edit-request".freeze
  IMAGE_KEYS = %w[training_register_upload training_photo_upload_with_geo_tag].freeze
  class InvalidTransition < StandardError; end

  def self.identity(actor)
    "#{actor['record_type'].presence || 'User'}:#{actor['id']}"
  end

  def self.username(value)
    value.to_s.sub(/\s*\([^)]*\)\s*\z/, "").gsub(/\s+/, " ").strip.downcase
  end

  # An approver may be stored by login, display name, or mobile; treat them all as the
  # same person so the current approver is recognised regardless of which form was saved.
  def self.actor_usernames(actor)
    [actor["username"], actor["user_name"], actor["name"], actor["mobile_no"]]
      .compact_blank.map { |value| username(value) }.uniq
  end

  def self.automatic_routing(data, actor, staff_catalogue: nil)
    office = TrainingStaffScope.office_for(data, actor)
    candidates = TrainingStaffScope.staff(office, :agronomist, catalogue: staff_catalogue)
      .reject { |candidate| candidate["user_name"].blank? || identity(candidate) == identity(actor) }
      .uniq { |candidate| username(candidate["user_name"]) }
    return {} unless candidates.one?

    approver = candidates.first
    { "approvers" => [TrainingStaffScope.name(approver)],
      "approver_identities" => [identity(approver)], "approval_office" => office, "approval_role" => "agronomist" }
  end

  def self.assign_automatic_approver!(revision, staff_catalogue: nil)
    return revision unless revision.data["status"] == "Pending" && revision.data["approval_role"] != "agronomist"

    revision.with_lock do
      data = revision.data.deep_dup
      routing = automatic_routing(data["before"] || {}, data["requester"] || {}, staff_catalogue: staff_catalogue)
      routing = { "approvers" => [], "approver_identities" => [], "approval_role" => nil } if routing.empty?
      updated_data = data.merge(routing).merge("step" => 0)
      # Legacy unassigned requests are rechecked so a later Agronomist assignment
      # is still picked up. Skip the identical write/reload on every page render.
      next revision if updated_data == data

      revision.update!(data: updated_data)
    end
    revision.reload
  end

  def self.submit!(record:, proposed:, actor:)
    record.with_lock do
      pending = ModuleRecord.where(module_slug: SLUG).where("data::jsonb ->> 'record_id' = ? AND data::jsonb ->> 'status' = 'Pending'", record.id.to_s).first
      if pending && pending.data["requester_identity"] != identity(actor)
        raise InvalidTransition, "Another user's edit is pending approval for this training form."
      end
      routing = automatic_routing(record.data, actor)
      raise InvalidTransition, "A single active Agronomist account must be assigned to this training's FCO office before submitting the edit." if routing.empty?
      IMAGE_KEYS.each { |key| proposed[key] = (Array(record.data[key]) + Array(proposed[key])).compact_blank.uniq }
      # Preserve creator/ownership fields; CC edits cannot reassign records.
      record.data.each { |key, value| proposed[key] = value if key.start_with?("created_by") || %w[vrp_id select_vrp jeevika_jankar_id].include?(key) }
      if pending
        pending.with_lock do
          raise InvalidTransition, "This request was already decided. Reload the training form before editing." unless pending.data["status"] == "Pending"
          raise InvalidTransition, "The original record changed. Reload before submitting." unless comparable_data(pending.data["before"]) == comparable_data(record.data)
          previous = pending.data.deep_dup
          history = Array(previous["history"]) + [{ "action" => "resubmitted", "actor" => identity(actor), "at" => Time.current.iso8601 }]
          pending.update!(data: previous.merge(routing).merge(
            "proposed" => proposed, "step" => 0, "history" => history,
            "evidence" => (Array(previous["evidence"]) + evidence(record.data, proposed)).uniq
          ))
        end
        return pending
      end
      ModuleRecord.create!(module_slug: SLUG, data: {
        "record_id" => record.id, "before" => record.data.deep_dup, "proposed" => proposed,
        "requester" => actor.slice("id", "record_type", "username", "user_name", "name", "stakeholder", *TrainingStaffScope::OFFICE_KEYS),
        "requester_identity" => identity(actor), "status" => "Pending", "step" => 0,
        "history" => [], "evidence" => evidence(record.data, proposed)
      }.merge(routing))
    end
  end

  def self.edit_data(record, actor)
    return record.data unless record.module_slug == "training-form"

    revision = ModuleRecord.where(module_slug: SLUG)
      .where("data::jsonb ->> 'record_id' = ? AND data::jsonb ->> 'status' = 'Pending'", record.id.to_s).first
    return record.data unless revision && revision.data["requester_identity"] == identity(actor)

    revision.data["proposed"].deep_dup
  end

  def self.evidence(*snapshots)
    snapshots.flat_map { |data| IMAGE_KEYS.flat_map { |key| Array(data[key]) } }.compact_blank.uniq.filter_map do |url|
      next unless url.is_a?(String) && url.start_with?("/uploads/module_records/")
      path = Rails.root.join("public", url.delete_prefix("/"))
      root = Rails.root.join("public/uploads/module_records")
      next unless root.directory? && path.file? && path.realpath.to_s.start_with?("#{root.realpath}/")
      { "url" => url, "filename" => path.basename.to_s, "base64" => Base64.strict_encode64(path.binread) }
    end
  end

  def self.pending_for(actor)
    return [] if actor.blank?

    # The sidebar checks all pending revisions. Reuse one catalogue for this request
    # instead of loading every User and new-user record once per revision.
    staff_catalogue = TrainingStaffScope.staff_catalogue
    ModuleRecord.where(module_slug: SLUG).where("data::jsonb ->> 'status' = 'Pending'").order(id: :desc).select do |revision|
      assign_automatic_approver!(revision, staff_catalogue: staff_catalogue)
      visible?(revision, actor)
    end
  end

  # Lists and badges need routing metadata, not image evidence or training snapshots.
  # Projected revisions are read-only; routing and decisions use complete records.
  def self.summary_scope(scope = ModuleRecord.where(module_slug: SLUG), latest_per_record: false)
    # Keep identity/status filters in the indexed source query, then parse each
    # matching text snapshot once before extracting the small summary fields.
    parsed = scope.except(:select, :order).select(
      :id, :module_slug, :created_at, :updated_at,
      Arel.sql("module_records.data::jsonb AS data")
    )
    source_order = scope.order_values
    scope = ModuleRecord.unscoped.from(Arel.sql(<<~SQL.squish))
      (WITH parsed_training_summaries AS MATERIALIZED (#{parsed.to_sql})
       SELECT * FROM parsed_training_summaries) module_records
    SQL
    scope = scope.order(*source_order) if source_order.any?

    projection = <<~SQL.squish
      jsonb_strip_nulls(jsonb_build_object(
        'record_id', module_records.data::jsonb -> 'record_id',
        'requester_identity', module_records.data::jsonb -> 'requester_identity',
        'requester', module_records.data::jsonb -> 'requester',
        'status', module_records.data::jsonb -> 'status',
        'step', module_records.data::jsonb -> 'step',
        'approvers', module_records.data::jsonb -> 'approvers',
        'approver_identities', module_records.data::jsonb -> 'approver_identities',
        'approval_role', module_records.data::jsonb -> 'approval_role'
      ))::text AS data
    SQL

    if latest_per_record
      # Training Form List displays only the newest revision for each record.
      # DISTINCT ON plus id DESC keeps that exact choice without loading the
      # entire revision history into Ruby.
      scope.select(Arel.sql(<<~SQL.squish))
        DISTINCT ON (module_records.data::jsonb ->> 'record_id')
        module_records.id, module_records.module_slug, module_records.created_at,
        module_records.updated_at, #{projection}
      SQL
        .reorder(Arel.sql("(module_records.data::jsonb ->> 'record_id'), module_records.id DESC"))
        .readonly
    else
      scope.select(:id, :module_slug, :created_at, :updated_at)
        # Approval queues only need routing and list display fields. Construct
        # a small JSON object instead of loading large snapshots.
        .select(projection)
        .readonly
    end
  end

  # The Training Form List needs the newest revision for each visible record.
  # Restrict the indexed revision scan to the IDs already present on the list,
  # then keep the same newest-id selection and summary fields.
  def self.latest_summaries_for_record_ids(record_ids)
    ids = Array(record_ids).filter_map { |id| id.to_s.presence }.uniq
    return [] if ids.empty?

    connection = ModuleRecord.connection
    visible_ids = ids.map { |id| connection.quote(id) }.join(", ")
    projection = <<~SQL.squish
      jsonb_strip_nulls(jsonb_build_object(
        'record_id', module_records.data::jsonb -> 'record_id',
        'requester_identity', module_records.data::jsonb -> 'requester_identity',
        'requester', module_records.data::jsonb -> 'requester',
        'status', module_records.data::jsonb -> 'status',
        'step', module_records.data::jsonb -> 'step',
        'approvers', module_records.data::jsonb -> 'approvers',
        'approver_identities', module_records.data::jsonb -> 'approver_identities',
        'approval_role', module_records.data::jsonb -> 'approval_role'
      ))::text AS data
    SQL
    # Materialize the JSON cast once per selected revision. data is text and
    # can contain megabytes of evidence; casting separately for each summary
    # key reparses the entire snapshot for every key.
    sql = <<~SQL
      WITH parsed_requests AS MATERIALIZED (
        SELECT id, module_slug, created_at, updated_at, data::jsonb AS data
        FROM module_records
        WHERE module_slug = #{connection.quote(SLUG)}
        #{"AND data::jsonb ->> 'record_id' = #{connection.quote(ids.first)}" if ids.one?}
      ), latest_revision_ids AS MATERIALIZED (
        SELECT DISTINCT ON (data ->> 'record_id') id,
               data ->> 'record_id' AS record_id
        FROM parsed_requests
        WHERE data ->> 'record_id' = ANY(ARRAY[#{visible_ids}]::text[])
        ORDER BY data ->> 'record_id', id DESC
      ), parsed_revisions AS MATERIALIZED (
        SELECT revisions.*, latest_revision_ids.record_id
        FROM latest_revision_ids
        JOIN parsed_requests revisions ON revisions.id = latest_revision_ids.id
      )
      SELECT module_records.id, module_records.module_slug,
             module_records.created_at, module_records.updated_at, #{projection}
      FROM parsed_revisions module_records
      ORDER BY module_records.record_id
    SQL

    ModuleRecord.find_by_sql(sql).each(&:readonly!)
  end

  def self.summaries_for(actor, pending_only: false)
    return [] if actor.blank?

    scope = ModuleRecord.where(module_slug: SLUG)
    if pending_only
      scope = scope.where("data::jsonb ->> 'status' = 'Pending'")
    end
    summaries = if actor["user_type"].to_s.casecmp("admin").zero?
      summary_scope(scope).order(id: :desc).to_a
    else
      # Project visible rows through their indexed identity paths directly.
      # This avoids materializing a potentially huge ID array in Ruby and
      # sending it back as one large `WHERE id IN (...)` query.
      visible_revision_summary_rows(scope, actor, include_pending_legacy_routing: true)
    end
    legacy_routing_ids = summaries.filter_map do |summary|
      summary.id if summary.data["status"] == "Pending" && summary.data["approval_role"] != "agronomist"
    end
    full_revisions = ModuleRecord.where(id: legacy_routing_ids).index_by(&:id) if legacy_routing_ids.any?
    staff_catalogue = nil
    summaries.filter_map do |summary|
      if summary.data["status"] == "Pending" && summary.data["approval_role"] != "agronomist"
        # Preserve legacy routing, loading staff once only when routing is needed.
        staff_catalogue ||= TrainingStaffScope.staff_catalogue
        revision = full_revisions&.[](summary.id) || ModuleRecord.find(summary.id)
        assign_automatic_approver!(revision, staff_catalogue: staff_catalogue)
        summary.data = revision.data.except("before", "proposed", "evidence", "history")
      end
      summary if visible?(summary, actor)
    end
  end

  # The application layout asks for pending approvals on every page. Filter
  # that queue in SQL before projecting JSON instead of loading every pending
  # request and checking visibility in Ruby. Keep unassigned legacy rows in the
  # scope because rendering them can assign the current active Agronomist.
  def self.visible_scope(scope, actor, include_pending_legacy_routing: false)
    aliases = actor_usernames(actor)
    identity_value = identity(actor)
    normalized_approver_value = "TRANSLATE(approver.value, CHR(9) || CHR(10) || CHR(11) || CHR(12) || CHR(13), '     ')"
    normalized_approver = <<~SQL.squish
      LOWER(BTRIM(REGEXP_REPLACE(
        REGEXP_REPLACE(#{normalized_approver_value}, ' *[(][^)]*[)] *$', ''),
        ' +', ' ', 'g'
      )))
    SQL
    legacy_approver_match = legacy_approver_match_sql(aliases, normalized_approver: normalized_approver)

    visibility_sql = <<~SQL.squish
        module_records.data::jsonb ->> 'requester_identity' = :training_actor_identity
        OR module_records.data::jsonb -> 'approver_identities' ? :training_actor_identity
        OR (
          module_records.data::jsonb -> 'approver_identities' IS NULL
          OR module_records.data::jsonb -> 'approver_identities' IN (
            'null'::jsonb, '""'::jsonb, '[]'::jsonb, '{}'::jsonb, 'false'::jsonb
          )
        ) AND (#{legacy_approver_match})
    SQL
    if include_pending_legacy_routing
      visibility_sql += <<~SQL.squish
        OR (
          module_records.data::jsonb ->> 'status' = 'Pending'
          AND COALESCE(module_records.data::jsonb ->> 'approval_role', '') <> 'agronomist'
        )
      SQL
    end

    scope.where(
      visibility_sql,
      training_actor_identity: identity_value,
      training_approver_aliases: aliases
    )
  end

  def self.visible_revision_scope(scope, actor, include_pending_legacy_routing: false)
    aliases = actor_usernames(actor)
    identity_value = identity(actor)
    ids = scope.where("data::jsonb ->> 'requester_identity' = ?", identity_value).pluck(:id)
    ids.concat(scope.where(
      "data::jsonb -> 'approver_identities' ? :training_actor_identity",
      training_actor_identity: identity_value
    ).pluck(:id))

    if aliases.any?
      legacy_identity_empty = <<~SQL.squish
        data::jsonb -> 'approver_identities' IS NULL
        OR data::jsonb -> 'approver_identities' IN (
          'null'::jsonb, '""'::jsonb, '[]'::jsonb, '{}'::jsonb, 'false'::jsonb
        )
      SQL
      legacy_scope = scope.where("(#{legacy_identity_empty})")
        .where(legacy_approver_match_sql(aliases), training_approver_aliases: aliases)
      ids.concat(legacy_scope.pluck(:id))
    end

    if include_pending_legacy_routing
      ids.concat(scope.where("data::jsonb ->> 'status' = 'Pending'")
        .where("COALESCE(data::jsonb ->> 'approval_role', '') <> 'agronomist'")
        .pluck(:id))
    end

    scope.where(id: ids.uniq)
  end

  def self.visible_revision_summary_rows(scope, actor, include_pending_legacy_routing: false)
    aliases = actor_usernames(actor)
    actor_identity = identity(actor)
    candidate_scopes = [
      scope.where("data::jsonb ->> 'requester_identity' = ?", actor_identity),
      scope.where("data::jsonb -> 'approver_identities' ? :training_actor_identity",
        training_actor_identity: actor_identity)
    ]

    if aliases.any?
      legacy_identity_empty = <<~SQL.squish
        data::jsonb -> 'approver_identities' IS NULL
        OR data::jsonb -> 'approver_identities' IN (
          'null'::jsonb, '""'::jsonb, '[]'::jsonb, '{}'::jsonb, 'false'::jsonb
        )
      SQL
      candidate_scopes << scope.where("(#{legacy_identity_empty})")
        .where(legacy_approver_match_sql(aliases), training_approver_aliases: aliases)
    end

    if include_pending_legacy_routing
      candidate_scopes << scope.where("data::jsonb ->> 'status' = 'Pending'")
        .where("COALESCE(data::jsonb ->> 'approval_role', '') <> 'agronomist'")
    end

    # Keep each indexed identity path, but fetch them in one database round trip.
    sql = candidate_scopes.map { |candidate_scope| "(#{summary_scope(candidate_scope).to_sql})" }.join(" UNION ALL ")
    ModuleRecord.find_by_sql(sql).each(&:readonly!)
      .uniq(&:id)
      .sort_by(&:id)
      .reverse
  end

  def self.legacy_approver_match_sql(aliases, normalized_approver: nil)
    return "FALSE" if aliases.blank?

    normalized_approver ||= <<~SQL.squish
      LOWER(BTRIM(REGEXP_REPLACE(
        REGEXP_REPLACE(
          TRANSLATE(approver.value, CHR(9) || CHR(10) || CHR(11) || CHR(12) || CHR(13), '     '),
          ' *[(][^)]*[)] *$', ''
        ),
        ' +', ' ', 'g'
      )))
    SQL
    <<~SQL.squish
      EXISTS (
        SELECT 1
        FROM jsonb_array_elements_text(
          CASE
            WHEN jsonb_typeof(module_records.data::jsonb -> 'approvers') = 'array'
              THEN module_records.data::jsonb -> 'approvers'
            ELSE '[]'::jsonb
          END
        ) AS approver(value)
        WHERE #{normalized_approver} IN (:training_approver_aliases)
      )
    SQL
  end

  def self.visible?(revision, actor)
    return true if actor["user_type"].to_s.casecmp("admin").zero? || revision.data["requester_identity"] == identity(actor)

    if revision.data["approver_identities"].present?
      return Array(revision.data["approver_identities"]).include?(identity(actor))
    end
    aliases = actor_usernames(actor)
    Array(revision.data["approvers"]).any? { |label| aliases.include?(username(label)) }
  end

  def self.can_decide?(revision, actor)
    return false unless revision.data["status"] == "Pending" && Array(revision.data["approvers"]).any?
    return true if actor["user_type"].to_s.casecmp("admin").zero?

    if revision.data["approver_identities"].present?
      return revision.data["approver_identities"][revision.data["step"].to_i] == identity(actor)
    end
    approver = revision.data["approvers"][revision.data["step"].to_i]
    actor_usernames(actor).include?(username(approver))
  end

  # The "before" snapshot and the live record store the same values in different
  # shapes: blank as nil or "", a single upload as "path" or ["path"], and keys
  # that only appear once a newer form version saves them. Comparing raw hashes
  # therefore rejects approvals where nothing actually changed, so compare a
  # normalised view instead. Real content edits still differ and are still caught.
  def self.comparable_data(data)
    Hash(data).each_with_object({}) do |(key, value), memo|
      normalized = comparable_value(value)
      memo[key] = normalized unless normalized.nil?
    end
  end

  def self.comparable_value(value)
    case value
    when String
      value.strip.presence
    when Array
      cleaned = value.filter_map { |item| comparable_value(item) }
      # A single upload is stored as "path" in one snapshot and ["path"] in the
      # other, so collapse one-element arrays to make those two forms equal.
      cleaned.size == 1 ? cleaned.first : cleaned.presence
    when Hash
      comparable_data(value).presence
    else
      value
    end
  end

  # Apply only the requested changes to the latest record. A later unrelated
  # edit must not block approval or be overwritten by the old proposed snapshot.
  def self.merge_approved_data(before:, proposed:, current:)
    before, proposed, current = [before, proposed, current].map { |value| Hash(value) }
    keys = before.keys | proposed.keys
    # Email is stamped/backfilled on save, not an editable training field.
    # Keep the current email even for old pending snapshots lacking that key.
    changed = keys.reject { |key| key == "created_by_email" }
      .select { |key| comparable_value(before[key]) != comparable_value(proposed[key]) }
    protected_keys = (before.keys | current.keys).select do |key|
      (key.start_with?("created_by") && key != "created_by_email") ||
        (%w[vrp_id select_vrp jeevika_jankar_id fco_name trainee_department] + TrainingStaffScope::OFFICE_KEYS).include?(key)
    end
    conflicts = changed.select do |key|
      live = comparable_value(current[key])
      live != comparable_value(before[key]) && live != comparable_value(proposed[key])
    end
    # Ownership/office changes can invalidate the saved approval routing.
    conflicts |= protected_keys.select { |key| comparable_value(current[key]) != comparable_value(before[key]) }
    if conflicts.any?
      raise InvalidTransition, "These training fields changed after this request: #{conflicts.sort.join(', ')}. Reject this request and submit a fresh edit."
    end

    current.deep_dup.tap do |merged|
      changed.each do |key|
        proposed.key?(key) ? merged[key] = proposed[key].deep_dup : merged.delete(key)
      end
    end
  end

  def self.status_label(revision)
    status = revision.data["status"].to_s
    return "Approved" if status == "Approved"
    return "Rejected" if status == "Rejected"

    approver = Array(revision.data["approvers"])[revision.data["step"].to_i]
    approver.present? ? "Pending at #{approver}" : "Pending - Agronomist assignment unavailable"
  end

  def self.decide!(revision:, actor:, decision:, remarks:)
    assign_automatic_approver!(revision)
    raise InvalidTransition, "Invalid decision." unless %w[approve reject route].include?(decision)
    revision.with_lock do
      data = revision.data.deep_dup
      if decision == "route"
        raise InvalidTransition, "Only admin can route an unassigned pending request." unless actor["user_type"].to_s.casecmp("admin").zero? && data["status"] == "Pending" && Array(data["approvers"]).empty?
        routing = automatic_routing(data["before"] || {}, data["requester"] || {})
        raise InvalidTransition, "Assign a single active Agronomist account to the training's FCO office first." if routing.empty?
        data.merge!(routing)
      else
        raise InvalidTransition, "This request is not awaiting your approval." unless can_decide?(revision, actor)
        raise InvalidTransition, "Remarks are required." if remarks.blank?
        if decision == "reject"
          data["status"] = "Rejected"
        else
          data["step"] = data["step"].to_i + 1
          if data["step"] >= data["approvers"].size
            record = ModuleRecord.find(data["record_id"])
            record.with_lock do
              raise InvalidTransition, "The original record is no longer a training form." unless record.module_slug == "training-form"
              merged = merge_approved_data(before: data["before"], proposed: data["proposed"], current: record.data)
              record.update!(data: merged)
            end
            data["status"] = "Approved"
          end
        end
      end
      data["history"] << { "action" => decision, "actor" => identity(actor), "remarks" => remarks, "at" => Time.current.iso8601 }
      revision.update!(data: data)
    end
  end
end
