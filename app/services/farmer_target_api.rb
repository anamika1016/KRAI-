# frozen_string_literal: true

# Farmer Target module APIs for React Native.
# Stores ModuleRecord rows with the same slugs as the web UI (ModulesController untouched).
class FarmerTargetApi
  TRAINING_PHOTO_FIELDS = %w[training_photo_upload_with_geo_tag photo_front_view photo_back_view photo_close_up_view photo_long_shot].freeze
  TRAINING_REGISTER_FIELD = "training_register_upload"
  MAX_TRAINING_PHOTO_SIZE = 5.megabytes
  TRAINING_PHOTO_CONTENT_TYPES = %w[image/jpeg image/png image/webp image/heic image/heif].freeze
  OTHER_TARGET_SLUGS = %w[seed-distribution-target papl360-target other-target].freeze
  TARGET_SLUGS = (%w[training-form add-farmer-form] + OTHER_TARGET_SLUGS).freeze

  def initialize(current_app_user:, module_slug:, exclude_record_id: nil)
    @current_app_user = current_app_user || {}
    @module_slug = module_slug.to_s
    @exclude_record_id = exclude_record_id
  end

  def list(month: nil)
    scope = ModuleRecord.where(module_slug: @module_slug).order(created_at: :desc)
    records = list_month_scope(scope, month).to_a

    preload_visibility_vrps!(records) unless admin_user?

    records
      .select { |record| visible?(record) }
      .map { |record| record_payload(record) }
  end

  # Match the web Training Form List: select the latest screen window before
  # applying its role visibility, then put pending edit requests first.
  # The web's Show all link is available to API clients via all=1.
  def training_list(request:, show_all: false, month: nil)
    scope = ModuleRecord.where(module_slug: "training-form").order(created_at: :desc, id: :desc)
    scope = list_month_scope(scope, month)
    scope = scope.limit(ModulesController::SCREEN_RECORD_LIMIT) unless show_all
    records = scope.to_a
    web = ModulesController.new
    web.request = request
    web.instance_variable_set(:@current_app_user, current_app_user)
    web.instance_variable_set(:@slug, "training-form-list")
    records.select! { |record| web.send(:target_record_visible?, record) }
    pending_ids = TrainingEditApproval.summaries_for(current_app_user, pending_only: true)
      .map { |revision| revision.data["record_id"].to_s }.to_set
    records.sort_by! do |record|
      [pending_ids.include?(record.id.to_s) ? 0 : 1, -(record.created_at || Time.at(0)).to_f, -record.id.to_i]
    end
    records.map { |record| record_payload(record) }
  end

  # Apply the mobile month window before the training screen limit. Legacy
  # rows without an activity month use their creation date, as other lists do.
  def list_month_scope(scope, month)
    return scope if month.blank?

    start = Time.current.beginning_of_month
    scope.where(
      "LOWER(BTRIM(data::jsonb->>'month')) = :month OR " \
      "(NULLIF(BTRIM(data::jsonb->>'month'), '') IS NULL AND created_at >= :start AND created_at < :finish)",
      month: month.to_s.strip.downcase, start: start, finish: start.next_month
    )
  end
  private :list_month_scope

  def find(id)
    record = ModuleRecord.find_by(id: id, module_slug: @module_slug)
    return nil unless record && visible?(record)

    record
  end

  def create(raw_attrs)
    upload_errors = training_photo_upload_errors(raw_attrs) + training_register_upload_errors(raw_attrs)
    return { success: false, errors: upload_errors } if upload_errors.any?

    data = normalize_incoming(raw_attrs)
    data = normalize_for_slug(data)
    errors = validation_errors(data)
    return { success: false, errors: errors } if errors.any?

    record = ModuleRecord.new(module_slug: @module_slug, data: data)
    if record.save
      { success: true, record: record }
    else
      { success: false, errors: record.errors.full_messages }
    end
  end

  def update(id, raw_attrs)
    record = find(id)
    return { success: false, errors: ["Record not found or not accessible."] } unless record

    upload_errors = training_photo_upload_errors(raw_attrs) + training_register_upload_errors(raw_attrs)
    return { success: false, errors: upload_errors } if upload_errors.any?

    incoming = normalize_incoming(raw_attrs)
    # Merge new values over existing data so unchanged fields are preserved.
    # A training form edits from the actor's own pending revision when there is
    # one, exactly as the web edit screen does -- otherwise a second edit would
    # silently drop the changes still waiting for approval.
    base = training_form? ? TrainingEditApproval.edit_data(record, current_app_user) : record.data
    merged = base.merge(incoming)
    # Strip internal stamps from incoming so existing creator stamps are kept
    %w[created_by_id created_by_username created_by_name created_by_email created_by_record_type].each do |key|
      merged[key] = record.data[key] if record.data[key].present?
    end
    data = normalize_for_slug(merged)
    errors = validation_errors(data)
    return { success: false, errors: errors } if errors.any?

    if training_form?
      # An edit that adds files must not replace the evidence already on the
      # record, same rule as the web.
      data = preserve_training_uploads(record.data, data)
      return submit_training_edit_for_approval(record, data) if training_edit_needs_approval?
    end

    if record.update(data: data)
      { success: true, record: record }
    else
      { success: false, errors: record.errors.full_messages }
    end
  end

  def form_options(include_farmers: true)
    case @module_slug
    when "training-form"
      mappings = training_target_mappings(include_farmers: include_farmers)
      {
        autofill: target_form_autofill,
        current_vrp: current_seed_target_vrp_option,
        months: master_month_options(mappings.map { |mapping| mapping[:month] }),
        target_mappings: mappings,
        training_methods: ["General Training/Meeting", "Input Demo INM", "Input Demo PM", "FFS"],
        **target_form_staff_options(mappings)
      }
    when *OTHER_TARGET_SLUGS
      mappings = seed_distribution_target_mappings
      {
        autofill: target_form_autofill,
        months: master_month_options(mappings.map { |mapping| mapping[:month] }),
        target_mappings: mappings,
        current_vrp: current_seed_target_vrp_option,
        **target_form_staff_options(mappings)
      }
    when "add-farmer-form"
      {
        mappings: add_farmer_form_mappings
      }
    else
      {}
    end
  end

  def training_months
    master_month_options(training_target_mappings(include_farmers: false).map { |mapping| mapping[:month] })
  end

  # Filter mapping metadata first, then load farmer details only for that result.
  def training_mappings_with_farmers(mappings)
    return [] if mappings.empty?

    targets = training_target_scope.where(id: mappings.map { |mapping| mapping[:target_mapping_id] }).to_a
    preload_training_farmers_for_targets!(targets)
    by_id = targets.index_by { |target| target.id.to_s }
    mappings.map do |mapping|
      target = by_id.fetch(mapping[:target_mapping_id].to_s)
      ids = training_target_farmer_ids(target)
      mapping.merge(completed_farmer_ids: completed_training_farmer_ids_for(target, ids), farmers: training_farmers_for_ids(ids))
    end
  end

  def record_payload(record)
    payload = {
      id: record.id,
      module_slug: record.module_slug,
      created_at: record.created_at,
      updated_at: record.updated_at,
      data: record.data
    }
    if record.module_slug == "training-form"
      uploads = training_upload_payload(record.data)
      payload[:uploads] = uploads
      payload[:training_register] = uploads[:training_register]
      payload[:photos] = uploads[:photos]
      payload[:photo_count] = uploads[:photos].sum { |photo| photo[:files].size }
    end
    payload
  end

  private

  # Keep the original `data` object intact for existing clients, and expose the
  # same six web upload controls in a stable mobile-friendly shape.  The web
  # form stores each field as either a single path or an array, so normalising
  # here prevents a missing photo when the storage representation differs.
  def training_upload_payload(data)
    register = upload_files_for(data[TRAINING_REGISTER_FIELD])
    labels = {
      "training_photo_upload_with_geo_tag" => "Training Photo Upload with Geo Tag",
      "photo_front_view" => "Photo Front View",
      "photo_back_view" => "Photo Back View",
      "photo_close_up_view" => "Photo Close-up View",
      "photo_long_shot" => "Photo Long Shot"
    }
    {
      training_register: { field: TRAINING_REGISTER_FIELD, label: "Training Register Upload", files: register },
      photos: labels.map do |field, label|
        # Older web records used `photo_close-up_view`; retain that saved
        # evidence under the current close-up slot.
        value = field == "photo_close_up_view" ? (data[field].presence || data["photo_close-up_view"]) : data[field]
        { field: field, label: label, files: upload_files_for(value) }
      end
    }
  end

  def upload_files_for(value)
    Array(value).flatten.compact_blank.map(&:to_s).uniq.map do |path|
      { path: path, url: path, filename: File.basename(path) }
    end
  end

  def master_month_options(extra_months = [])
    master_months = active_month_master_records.filter_map do |record|
      status = record.data["status"].to_s.strip.downcase
      next if status == "inactive"

      record.data["month_name"].presence || record.data["month"].presence || record.data["name"].presence
    end

    (master_months + Array(extra_months)).map(&:to_s).map(&:strip).reject(&:blank?)
      .uniq { |month| month.downcase }
      .sort_by { |month| [Date::MONTHNAMES.index(month.capitalize) || 13, month] }
  end

  attr_reader :current_app_user

  def normalize_incoming(raw_attrs)
    data = {}
    Hash(raw_attrs).each do |key, value|
      key = key.to_s
      next if %w[controller action format token authenticity_token].include?(key)

      data[key] = normalize_incoming_value(value)
    end
    data
  end

  def normalize_incoming_value(value)
    case value
    when Array
      value.map { |item| normalize_incoming_value(item) }.compact_blank
    when ActionController::Parameters
      value.to_unsafe_h.transform_values { |item| normalize_incoming_value(item) }
    when Hash
      value.transform_values { |item| normalize_incoming_value(item) }
    else
      value.respond_to?(:original_filename) ? store_uploaded_module_file(value) : value
    end
  end

  def normalize_for_slug(data)
    case @module_slug
    when "training-form"
      normalize_training_form_data(data)
    when "add-farmer-form"
      normalize_add_farmer_form_data(data)
    when *OTHER_TARGET_SLUGS
      normalize_seed_distribution_target_data(data)
    else
      stamp_target_record_creator!(data)
      data
    end
  end

  def validation_errors(data)
    case @module_slug
    when "training-form"
      training_form_error_messages(data)
    when "add-farmer-form"
      add_farmer_form_error_messages(data)
    when *OTHER_TARGET_SLUGS
      seed_distribution_target_error_messages(data)
    else
      []
    end
  end

  def visible?(record)
    return true if admin_user?

    if vrp_login_user?
      return false unless current_vrp_record

      return target_record_matches_vrp?(record, current_vrp_record)
    end

    return true if created_by_current_user?(record)

    vrp = target_record_vrp_for_visibility(record)
    if vrp
      return true if vrp_registered_by_current_user?(vrp)
      return true if vrp_office_visible?(vrp)
      return true if cluster_visible_vrp_ids.map(&:to_s).include?(vrp.id.to_s)
    end

    return false unless mapped_vrp_scope_active?

    cluster_visible_vrps.any? { |visible_vrp| target_record_matches_vrp?(record, visible_vrp) }
  end

  def admin_user?
    current_app_user["user_type"].to_s.strip.casecmp("admin").zero?
  end

  def vrp_login_user?
    current_app_user["record_type"].to_s == "Vrp"
  end

  def current_vrp_record
    return @current_vrp_record if defined?(@current_vrp_record)
    return @current_vrp_record = nil unless model_ready?(:Vrp)

    user = current_app_user
    id_values = [user["id"], user["vrp_id"]].compact_blank.map(&:to_s).select { |value| value.match?(/\A\d+\z/) }
    user_names = [user["username"], user["user_name"], user["name"]].compact_blank.map { |value| value.to_s.strip.downcase }.uniq
    mobile_values = [user["mobile_no"], user["mobile"], user["phone"]].compact_blank.map { |value| value.to_s.gsub(/\D/, "").last(10) }.reject(&:blank?).uniq
    email = user["email"].to_s.strip.downcase

    vrp = Vrp.where(id: id_values).first if vrp_login_user? && id_values.any?
    vrp ||= Vrp.where("LOWER(user_name) IN (?)", user_names).first if user_names.any? && Vrp.column_names.include?("user_name")
    vrp ||= Vrp.where(mobile_no: mobile_values).first if mobile_values.any? && Vrp.column_names.include?("mobile_no")
    vrp ||= Vrp.where("LOWER(email) = ?", email).first if email.present? && Vrp.column_names.include?("email")
    vrp ||= Vrp.where(id: id_values).first if vrp.blank? && id_values.any?
    @current_vrp_record = vrp
  end

  def created_by_current_user?(record)
    data = record.data
    current_ids = current_user_ids.map(&:to_s)
    return true if data["created_by_id"].present? && current_ids.include?(data["created_by_id"].to_s)

    current_values = visibility_values(
      current_app_user["username"],
      current_app_user["user_name"],
      current_app_user["name"],
      current_app_user["email"],
      current_app_user["mobile_no"]
    )
    record_values = visibility_values(
      data["created_by_username"],
      data["created_by_name"],
      data["created_by_email"],
      data["trainer_name"],
      data["trainer_contact"]
    )
    (current_values & record_values).any?
  end

  def target_record_vrp_for_visibility(record)
    return unless model_ready?(:Vrp)

    vrp_id = record.data["jeevika_jankar_id"].presence || record.data["vrp_id"].presence || record.data["select_vrp"].presence
    return visibility_vrp_by_id(vrp_id) if vrp_id.present?

    nil
  end

  def preload_visibility_vrps!(records)
    ids = records.filter_map do |record|
      record.data["jeevika_jankar_id"].presence || record.data["vrp_id"].presence || record.data["select_vrp"].presence
    end.map(&:to_s).select { |id| id.match?(/\A\d+\z/) }.uniq

    @visibility_vrps_by_id = ids.blank? || !model_ready?(:Vrp) ? {} : Vrp.where(id: ids).index_by { |vrp| vrp.id.to_s }
  end

  def visibility_vrp_by_id(vrp_id)
    return nil if vrp_id.blank?

    @visibility_vrps_by_id ||= {}
    return @visibility_vrps_by_id[vrp_id.to_s] if @visibility_vrps_by_id.key?(vrp_id.to_s)

    @visibility_vrps_by_id[vrp_id.to_s] = Vrp.find_by(id: vrp_id)
  end

  def target_record_matches_vrp?(record, vrp)
    values = [
      record.data["jeevika_jankar_id"],
      record.data["vrp_id"],
      record.data["jeevika_jankar_name"],
      record.data["vrp_name"],
      record.data["select_vrp"],
      record.data["trainer_contact"],
      record.data["trainer_name"],
      record.data["contact_number"],
      record.data["jeevika_jankar_contact"]
    ].map { |value| normalize_text(value) }.reject(&:blank?)
    return false if values.blank?

    labels = [
      vrp.id,
      vrp.name,
      vrp.user_name,
      vrp.mobile_no,
      [vrp.name, vrp.mobile_no.presence].compact_blank.join(" - ")
    ].map { |value| normalize_text(value) }.reject(&:blank?)

    (values & labels).any?
  end

  def vrp_registered_by_current_user?(vrp)
    current_ids = current_user_ids.map(&:to_s)
    return true if vrp.created_by_id.present? && current_ids.include?(vrp.created_by_id.to_s)
    return true if vrp.respond_to?(:user_id) && vrp.user_id.present? && current_ids.include?(vrp.user_id.to_s)

    false
  end

  def vrp_office_visible?(vrp)
    vrp_fcoc = visibility_values(vrp.fcoc)
    vrp_to = visibility_values(vrp.to_name)
    current_fcoc = current_app_user_fcoc_values
    current_to = current_app_user_to_values

    fcoc_matches = vrp_fcoc.any? && (vrp_fcoc & current_fcoc).any?
    to_matches = vrp_to.any? && (vrp_to & current_to).any?

    return fcoc_matches && to_matches if vrp_fcoc.any? && vrp_to.any?
    return fcoc_matches if vrp_fcoc.any?
    return to_matches if vrp_to.any?

    false
  end

  # current_app_user never changes mid-request, but vrp_office_visible? is
  # called once per VRP from training_target_scope's Vrp.all.select -- cache
  # these two instead of re-running visibility_values on every VRP.
  def current_app_user_fcoc_values
    @current_app_user_fcoc_values ||= visibility_values(
      current_app_user["fcoc"],
      current_app_user["fcoc_name"],
      current_app_user["office_category"],
      current_app_user["parent_office"]
    )
  end

  def current_app_user_to_values
    @current_app_user_to_values ||= visibility_values(
      current_app_user["to"],
      current_app_user["to_name"],
      current_app_user["sub_office_name"],
      current_app_user["office"],
      current_app_user["office_name"]
    )
  end

  def mapped_vrp_scope_active?
    return false if vrp_login_user?

    cluster_incharge_login? || cluster_visible_vrps.any?
  end

  def cluster_incharge_login?
    return false if admin_user? || vrp_login_user?

    current_role = [current_app_user["role"], current_app_user["role_name"]].compact_blank.join(" ")
    current_role.downcase.include?("cluster")
  end

  def cluster_visible_vrp_ids
    # training_target_scope checks membership here once per VRP in Vrp.all --
    # cache the id set (and use a Set, not an Array) so that is an O(1) lookup
    # instead of rebuilding the list and doing an O(n) scan on every VRP.
    @cluster_visible_vrp_ids ||= cluster_visible_vrps.map(&:id).to_set
  end

  def cluster_visible_vrps
    return @cluster_visible_vrps if defined?(@cluster_visible_vrps)
    return @cluster_visible_vrps = [] unless model_ready?(:Vrp)

    labels = cluster_labels
    return @cluster_visible_vrps = [] if labels.blank?

    @cluster_visible_vrps = Vrp.where.not(cluster_incharge: [nil, ""]).select do |vrp|
      labels.any? { |label| labels_match?(label, vrp.cluster_incharge) }
    end
  end

  def cluster_labels
    [
      current_app_user["name"],
      current_app_user["username"],
      current_app_user["user_name"]
    ].compact_blank.uniq
  end

  def labels_match?(expected, actual)
    left = normalize_user_label(expected)
    right = normalize_user_label(actual)
    return false if left.blank? || right.blank?

    left == right || left.include?(right) || right.include?(left)
  end

  def current_user_ids
    @current_user_ids ||= [current_app_user["id"]].compact.uniq
  end

  def visibility_values(*values)
    Array(values).flatten.compact_blank.map { |value| normalize_user_label(value) }.reject(&:blank?).uniq
  end

  def normalize_text(value)
    value.to_s.strip.downcase
  end

  def normalize_user_label(label)
    label.to_s.downcase.gsub(/[^a-z0-9]+/, " ").squish
  end

  def stamp_target_record_creator!(data)
    user = current_app_user
    %w[approval_status approval_state deleted is_deleted discarded].each { |key| data.delete(key) }
    data["created_by_record_type"] = user["record_type"].to_s
    data["created_by_id"] = user["id"].to_s
    data["created_by_username"] = user["username"].presence || user["user_name"].to_s
    data["created_by_name"] = user["name"].to_s
    data["created_by_email"] = user["email"].to_s
  end

  def normalize_training_form_data(data)
    stamp_target_record_creator!(data)
    normalize_target_form_staff_fields!(data)
    trainer_name, trainer_contact = training_trainer_defaults
    data["trainer_name"] = trainer_name if trainer_name.present?
    data["trainer_contact"] = trainer_contact if trainer_contact.present?
    data["fco_name"] = data["fco_name"].presence || data["trainee_department"].presence || training_trainee_department_default
    data["trainee_department"] = data["fco_name"] if data["trainee_department"].blank?
    data["cluster_coordinator_name"] = data["cluster_coordinator_name"].presence || data["internal_trainer_name_1"].presence
    data["agronomist_name"] = data["agronomist_name"].presence || data["internal_trainer_name_2"].presence
    data["main_activity_type"] = data["main_activity_type"].presence || "Training"
    data["main_activity"] = data["main_activity"].presence || data["training_topic"].presence
    data["sub_activity"] = data["sub_activity"].presence || data["training_subject"].presence
    data["training_topic"] = data["main_activity"] if data["main_activity"].present?
    data["training_subject"] = data["sub_activity"] if data["sub_activity"].present?

    if (mapping = training_target_match(data))
      data["target_mapping_id"] = mapping[:target_mapping_id]
      data["jeevika_jankar_id"] = mapping[:vrp_id]
      data["jeevika_jankar_name"] = mapping[:jeevika_jankar_name]
      data["jeevika_jankar_contact"] = mapping[:contact_number]
      data["main_activity_type"] = mapping[:main_activity_type]
    end

    selected_farmer_ids = Array(data["selected_farmer_ids"]).map(&:to_s).reject(&:blank?).uniq
    data["selected_farmer_ids"] = selected_farmer_ids
    data["selected_farmer_names"] = training_farmer_names(selected_farmer_ids)
    data["farmer_count"] = selected_farmer_ids.size.to_s
    total = training_total_farmer_count(data)
    data["total_farmer_count"] = total.to_s if total
    data.delete("status")
    data
  end

  def normalize_seed_distribution_target_data(data)
    stamp_target_record_creator!(data)
    normalize_target_form_staff_fields!(data)
    data["main_activity_type"] = "Other"
    data["training_topic"] = data["training_topic"].presence || data["main_activity"].presence
    data["training_subject"] = data["training_subject"].presence || data["sub_activity"].presence
    data["main_activity"] = data["training_topic"] if data["main_activity"].blank?
    data["sub_activity"] = data["training_subject"] if data["sub_activity"].blank?
    data["completion_date"] = data["completion_date"].presence || data["date"].presence || Date.current.to_s
    data["date"] = data["completion_date"]

    if (mapping = seed_distribution_target_match(data))
      data["target_mapping_id"] = mapping[:target_mapping_id]
      data["jeevika_jankar_id"] = mapping[:vrp_id]
      data["jeevika_jankar_name"] = mapping[:jeevika_jankar_name]
      data["contact_number"] = mapping[:contact_number]
      data["jeevika_jankar_contact"] = mapping[:contact_number]
      data["department"] = mapping[:department]
      data["fcoc_name"] = mapping[:department]
      data["main_activity_type"] = mapping[:main_activity_type]
      data["target"] = mapping[:target].to_s
      data["main_activity"] = mapping[:training_topic]
      data["sub_activity"] = mapping[:training_subject]
      data["training_topic"] = mapping[:training_topic]
      data["training_subject"] = mapping[:training_subject]
    end

    selected_farmer_ids = Array(data["selected_farmer_ids"]).map(&:to_s).reject(&:blank?).uniq
    if data["target_mapping_id"].present?
      pending_farmer_ids = pending_other_target_farmer_ids_for(data["target_mapping_id"])
      selected_farmer_ids &= pending_farmer_ids unless pending_farmer_ids.nil?
    end
    data["selected_farmer_ids"] = selected_farmer_ids
    data["selected_farmer_names"] = training_farmer_names(selected_farmer_ids)
    data["farmer_count"] = selected_farmer_ids.size.to_s if selected_farmer_ids.any?

    data["achievement"] = numeric_string(data["achievement"]) if data["achievement"].present?
    data["target"] = numeric_string(data["target"]) if data["target"].present?
    data.delete("status")
    data
  end

  def normalize_add_farmer_form_data(data)
    stamp_target_record_creator!(data)

    mapping = add_farmer_form_mapping_for(data["target_mapping_id"])
    if mapping
      data["vrp_id"] = mapping[:vrp_id]
      data["jeevika_jankar_id"] = mapping[:vrp_id]
      data["jeevika_jankar_name"] = mapping[:jeevika_jankar_name]
      data["contact_number"] = mapping[:contact_number]
      data["fco_id"] = mapping[:fco_id]
      data["fco_name"] = mapping[:fco_name]
      data["ics_id"] = mapping[:ics_id]
      data["ics_name"] = mapping[:ics_name]
      data["village_id"] = mapping[:village_id]
      data["village_name"] = mapping[:village_name]
      data["mapped_village"] = mapping[:label]
      data["new_farmer_target"] = mapping[:target_quantity]
    end

    data.delete("selected_farmer_ids")
    data["no_farmer"] = whole_number_value(data["no_farmer"]).to_s if whole_number_value(data["no_farmer"])
    data
  end

  def training_form_error_messages(data)
    required_fields = {
      "month" => "Month",
      "ics_block" => "ICS Name",
      "gram_name" => "Village Name",
      "fco_name" => "FCO Name",
      "trainer_name" => "Trainer Name",
      "trainer_contact" => "Trainer Contact",
      "training_date" => "Training Date",
      "training_location" => "Training Location",
      "main_activity" => "Main Activity",
      "sub_activity" => "Sub Activity",
      "training_method" => "Training Method",
      "training_description" => "Training Description",
      "male_count" => "Male Count",
      "female_count" => "Female Count",
      "next_farmer_training_date" => "Next Farmer Training Date",
      "training_register_upload" => "Training Register Upload"
    }

    errors = missing_required_data_errors(data, required_fields)
    errors << "Training Photo required hai." unless TRAINING_PHOTO_FIELDS.any? { |field| data[field].present? }
    errors << "Mapped Training activity target select karein." unless training_target_match(data)
    selected_farmer_ids = Array(data["selected_farmer_ids"]).map(&:to_s).reject(&:blank?).uniq
    farmer_count = whole_number_value(data["farmer_count"].presence || "0")
    male_count = whole_number_value(data["male_count"])
    female_count = whole_number_value(data["female_count"])
    total_farmer_count = whole_number_value(data["total_farmer_count"].presence || training_total_farmer_count(data).to_s)

    errors << "Target Farmers select karein." if selected_farmer_ids.blank?
    errors.concat(training_farmer_selection_errors(data, selected_farmer_ids)) if selected_farmer_ids.any? && training_form_activity_scope_present?(data)
    errors << "Farmer Count valid whole number hona chahiye." if farmer_count.nil?
    errors << "Male Count valid whole number hona chahiye." if male_count.nil?
    errors << "Female Count valid whole number hona chahiye." if female_count.nil?
    errors << "Total Farmer Count valid whole number hona chahiye." if total_farmer_count.nil?
    # Male + Female only drives Total Farmer Count; matching Farmer Count is not required.

    if farmer_count && selected_farmer_ids.any? && farmer_count != selected_farmer_ids.size
      errors << "Farmer Count selected farmers ke count ke equal hona chahiye."
    end
    errors
  end

  def seed_distribution_target_error_messages(data)
    errors = missing_required_data_errors(
      data,
      "jeevika_jankar_name" => "Jeevika Jankar Name",
      "contact_number" => "Contact Number",
      "month" => "Month",
      "ics" => "ICS",
      "village" => "Village",
      "training_topic" => "Main Activity",
      "training_subject" => "Sub Activity",
      "completion_date" => "Completion Date",
      "target" => "Target",
      "achievement" => "Achievement"
    )

    target = decimal_value(data["target"])
    achievement = decimal_value(data["achievement"])
    errors << "Target valid number hona chahiye." if target.nil?
    errors << "Achievement valid number hona chahiye." if achievement.nil?
    errors << "Target zero se kam nahi ho sakta." if target && target.negative?
    errors << "Achievement zero se kam nahi ho sakta." if achievement && achievement.negative?
    errors << "Achievement Target se jyada nahi ho sakta." if target && achievement && achievement > target

    target_mapping = seed_distribution_target_match(data)
    new_farmer_target = target_mapping&.dig(:new_farmer_target)
    farmer_count = whole_number_value(data["farmer_count"])
    selected_farmer_ids = Array(data["selected_farmer_ids"]).map(&:to_s).reject(&:blank?).uniq
    unless new_farmer_target
      errors << "Farmer Count required hai." if data["farmer_count"].blank?
      errors << "Mapped Farmers select karein." if selected_farmer_ids.blank?
      errors << "Farmer Count valid whole number hona chahiye." if farmer_count.nil?
      errors << "Farmer Count selected farmers ke count ke equal hona chahiye." if farmer_count && selected_farmer_ids.any? && farmer_count != selected_farmer_ids.size
      errors << "Farmer Count Target se jyada nahi ho sakta." if target && farmer_count && farmer_count > target
    end

    errors << "Mapped Other activity target select karein." if target_mapping.blank?
    errors << "Contact Number valid 10 digit hona chahiye." if data["contact_number"].present? && data["contact_number"].to_s.gsub(/\D/, "").length != 10
    errors
  end

  def add_farmer_form_error_messages(data)
    errors = []
    mapping = add_farmer_form_mapping_for(data["target_mapping_id"])

    errors << "Mapped Village required hai." if mapping.blank?
    errors << "New Farmer Target required hai." if mapping.present? && data["new_farmer_target"].to_i != mapping[:target_quantity].to_i
    errors << "No. Farmer required hai." if data["no_farmer"].blank?
    errors << "No. Farmer valid whole number hona chahiye." if data["no_farmer"].present? && whole_number_value(data["no_farmer"]).nil?
    errors << "No. Farmer 0 se jyada hona chahiye." if whole_number_value(data["no_farmer"]) && whole_number_value(data["no_farmer"]).to_i <= 0
    errors
  end

  def training_target_mappings(include_farmers: true)
    @training_target_mappings_by_mode ||= {}
    return @training_target_mappings_by_mode[include_farmers] if @training_target_mappings_by_mode.key?(include_farmers)
    return @training_target_mappings_by_mode[include_farmers] = [] unless model_ready?(:TargetMapping)

    activity_settings = main_activity_settings
    sub_activity_settings = sub_activity_settings_for(activity_settings)
    targets = training_target_scope
      .includes(:vrp)
      .order(:ics_name, :ics_id, :village_name, :village_id, :id)
      .to_a
    preload_training_farmers_for_targets!(targets) if include_farmers

    @training_target_mappings_by_mode[include_farmers] = targets
      .filter_map do |target|
        activity_setting = activity_setting_for(target, activity_settings, sub_activity_settings)
        next if activity_setting.blank? || !training_main_activity_type?(activity_setting[:main_activity_type])

        farmer_ids = include_farmers ? training_target_farmer_ids(target) : []
        {
          target_mapping_id: target.id.to_s,
          vrp_id: target.vrp_id.to_s,
          jeevika_jankar_name: target.vrp&.name.presence || target.vrp&.user_name.presence || "Jeevika Jankar ##{target.vrp_id}",
          contact_number: target.vrp&.mobile_no.to_s.gsub(/\D/, "").last(10),
          fco_id: target.fco_id.to_s,
          fco_name: target.fco_name.presence || target.vrp&.fcoc.to_s,
          fpo_id: target.fco_id.to_s,
          fpo_name: target.fco_name.presence || target.vrp&.fcoc.to_s,
          department: target.vrp&.fcoc.to_s.strip,
          month: target.month_name.to_s.strip,
          ics: target.ics_name.presence || target.ics_id,
          village: target.village_name.presence || target.village_id,
          main_activity_type: activity_setting[:main_activity_type].presence || "Training",
          main_activity: target.main_activity_name.to_s.strip,
          sub_activity: target.activity_name.to_s.strip,
          new_farmer_target: new_farmer_target_mapping?(target),
          completed_farmer_ids: include_farmers ? completed_training_farmer_ids_for(target, farmer_ids) : [],
          farmers: include_farmers ? training_farmers_for_ids(farmer_ids) : []
        }
      end
      .reject { |mapping| mapping[:ics].blank? && mapping[:village].blank? }
      .uniq
  end

  def seed_distribution_target_mappings
    return @seed_distribution_target_mappings if defined?(@seed_distribution_target_mappings)
    return @seed_distribution_target_mappings = [] unless model_ready?(:TargetMapping)

    activity_settings = main_activity_settings
    sub_activity_settings = sub_activity_settings_for(activity_settings)

    targets = training_target_scope
      .includes(:vrp)
      .order(:ics_name, :ics_id, :village_name, :village_id, :id)
      .to_a
    preload_other_target_completed_farmer_ids!(targets)
    preload_training_farmers_for_targets!(targets)

    @seed_distribution_target_mappings = targets
      .filter_map do |target|
        activity_setting = activity_setting_for(target, activity_settings, sub_activity_settings)
        next unless activity_setting.present? && !training_main_activity_type?(activity_setting[:main_activity_type])

        farmer_ids = target_farmer_ids(target)
        {
          target_mapping_id: target.id.to_s,
          vrp_id: target.vrp_id.to_s,
          jeevika_jankar_name: target.vrp&.name.presence || target.vrp&.user_name.presence || "Jeevika Jankar ##{target.vrp_id}",
          contact_number: target.vrp&.mobile_no.to_s.gsub(/\D/, "").last(10),
          department: target.vrp&.fcoc.to_s.strip,
          month: target.month_name.to_s.strip,
          ics: target.ics_name.presence || target.ics_id,
          village: target.village_name.presence || target.village_id,
          main_activity_type: activity_setting[:main_activity_type].presence || "Other",
          training_topic: target.main_activity_name.to_s.strip,
          training_subject: target.activity_name.to_s.strip,
          main_activity: target.main_activity_name.to_s.strip,
          sub_activity: target.activity_name.to_s.strip,
          target: target.target_quantity.to_s,
          new_farmer_target: new_farmer_target_mapping?(target),
          completed_farmer_ids: other_target_completed_farmer_ids_for(target.id),
          farmers: training_farmers_for_ids(farmer_ids)
        }
      end
      .reject { |mapping| mapping[:ics].blank? && mapping[:village].blank? }
      .uniq
  end

  def add_farmer_form_mappings
    return @add_farmer_form_mappings if defined?(@add_farmer_form_mappings)
    return @add_farmer_form_mappings = [] unless model_ready?(:TargetMapping)

    scope = TargetMapping.includes(:vrp).order(:village_name, :village_id, :id)
      .select { |target| new_farmer_target_mapping?(target) }

    if vrp_login_user?
      vrp = current_vrp_record
      return @add_farmer_form_mappings = [] unless vrp

      scope = scope.select { |target| target.vrp_id.to_s == vrp.id.to_s }
    elsif !admin_user?
      visible_ids = add_farmer_visible_vrp_ids
      return @add_farmer_form_mappings = [] if visible_ids.blank?

      scope = scope.select { |target| visible_ids.include?(target.vrp_id.to_s) }
    end

    @add_farmer_form_mappings = scope.map { |target| add_farmer_mapping_payload(target) }
  end

  def add_farmer_form_mapping_for(mapping_id)
    add_farmer_form_mappings.find { |mapping| mapping[:id].to_s == mapping_id.to_s }
  end

  def add_farmer_visible_vrp_ids
    ids = cluster_visible_vrp_ids.map(&:to_s)
    current_ids = current_user_ids
    if current_ids.any? && model_ready?(:Vrp)
      scope = Vrp.where(created_by_id: current_ids)
      scope = scope.or(Vrp.where(user_id: current_ids)) if Vrp.column_names.include?("user_id")
      ids.concat(scope.pluck(:id).map(&:to_s))
    end
    ids.reject(&:blank?).uniq
  end

  def add_farmer_mapping_payload(target)
    village_label = target.village_name.presence || target.village_id.to_s
    vrp = target.vrp
    {
      id: target.id.to_s,
      vrp_id: target.vrp_id.to_s,
      jeevika_jankar_name: vrp&.name.presence || vrp&.user_name.presence || "Jeevika Jankar ##{target.vrp_id}",
      contact_number: vrp&.mobile_no.to_s.gsub(/\D/, "").last(10),
      fco_id: target.fco_id.to_s,
      fco_name: target.fco_name.to_s,
      ics_id: target.ics_id.to_s,
      ics_name: target.ics_name.to_s,
      village_id: target.village_id.to_s,
      village_name: target.village_name.to_s,
      label: village_label,
      target_quantity: target.target_quantity.to_i.to_s
    }
  end

  def current_seed_target_vrp_option
    return nil unless vrp_login_user? && current_vrp_record.present?

    {
      value: current_vrp_record.id.to_s,
      label: current_vrp_record.name.presence || current_vrp_record.user_name.presence || "Jeevika Jankar ##{current_vrp_record.id}",
      contact_number: current_vrp_record.mobile_no.to_s.gsub(/\D/, "").last(10),
      department: current_vrp_record.fcoc.to_s.strip
    }
  end

  def target_form_autofill
    vrp = current_vrp_record if vrp_login_user?

    {
      jeevika_jankar_id: vrp&.id&.to_s,
      jeevika_jankar_name: vrp&.name.presence || current_app_user["name"].to_s,
      contact_number: (vrp&.mobile_no.presence || current_app_user["mobile_no"]).to_s.gsub(/\D/, "").last(10),
      department: vrp&.fcoc.presence || current_app_user["fcoc"].presence || current_app_user["fcoc_name"].to_s,
      trainer_name: vrp&.name.presence || current_app_user["name"].to_s,
      trainer_contact: (vrp&.mobile_no.presence || current_app_user["mobile_no"]).to_s.gsub(/\D/, "").last(10)
    }
  end

  # The web forms select a CC and an Agronomist from the FCO staff directory.
  # Return that same dynamic catalogue to both Training and Other Target mobile
  # forms.  `staff_by_fco` lets a client refresh its dropdown when the FCO is
  # changed, while the flat aliases keep existing clients simple.
  def target_form_staff_options(mappings)
    # A JJ cannot choose any staff member in the FCO.  The web form assigns the
    # JJ's own Cluster Incharge and the User who registered that JJ. Mirror that
    # rule in the API so Pinki, for example, receives only her mapped CC and
    # Agronomist instead of the complete Sausar staff directory.
    return mapped_vrp_staff_options(current_vrp_record) if vrp_login_user? && current_vrp_record.present?

    offices = Array(mappings).filter_map do |mapping|
      mapping[:fco_name].presence || mapping[:department].presence || mapping[:fpo_name].presence
    end
    offices.concat([
      current_app_user["fcoc"], current_app_user["fcoc_name"],
      current_app_user["office_name"], training_trainee_department_default
    ])
    offices = offices.compact_blank.uniq { |office| TrainingStaffScope.normalize(office) }
    catalogue = TrainingStaffScope.staff_catalogue
    staff_by_fco = offices.map do |office|
      cc_names = TrainingStaffScope.options(office, :cluster_coordinator, catalogue: catalogue)
      agronomist_names = TrainingStaffScope.options(office, :agronomist, catalogue: catalogue)
      {
        fco: office,
        fco_name: office,
        cc_names: cc_names,
        cluster_coordinator_names: cc_names,
        agronomist_names: agronomist_names
      }
    end

    cc_names = staff_by_fco.flat_map { |row| row[:cc_names] }.uniq { |name| TrainingStaffScope.normalize(name) }
    agronomist_names = staff_by_fco.flat_map { |row| row[:agronomist_names] }.uniq { |name| TrainingStaffScope.normalize(name) }
    {
      cc_names: cc_names,
      cluster_coordinator_names: cc_names,
      agronomist_names: agronomist_names,
      staff_by_fco: staff_by_fco
    }
  rescue StandardError => error
    Rails.logger.warn("Target form staff options failed: #{error.class}: #{error.message}")
    { cc_names: ["N/A"], cluster_coordinator_names: ["N/A"], agronomist_names: ["N/A"], staff_by_fco: [] }
  end

  def mapped_vrp_staff_options(vrp)
    office = vrp.fcoc.presence || training_trainee_department_default
    cc_names = staff_option_values(vrp.cluster_incharge)
    agronomist_names = staff_option_values(mapped_vrp_agronomist_name(vrp))

    {
      cc_names: cc_names,
      cluster_coordinator_names: cc_names,
      agronomist_names: agronomist_names,
      staff_by_fco: [{
        fco: office,
        fco_name: office,
        cc_names: cc_names,
        cluster_coordinator_names: cc_names,
        agronomist_names: agronomist_names
      }]
    }
  end

  def mapped_vrp_agronomist_name(vrp)
    return if vrp.created_by_id.blank? || !model_ready?(:User)

    user = User.find_by(id: vrp.created_by_id)
    TrainingStaffScope.name(user.attributes) if user
  end

  def staff_option_values(value)
    ["N/A", value].compact_blank.uniq { |name| TrainingStaffScope.normalize(name) }
  end

  # Accept either the mobile field names or the legacy web field names and
  # persist both canonical values.  Reports therefore work for data saved from
  # either client without requiring any web form changes.
  def normalize_target_form_staff_fields!(data)
    cc_name = data["cc_name"].presence || data["cluster_coordinator_name"].presence || data["internal_trainer_name_1"].presence
    agronomist_name = data["agronomist_name"].presence || data["internal_trainer_name_2"].presence
    data["cc_name"] = cc_name if cc_name.present?
    data["cluster_coordinator_name"] = cc_name if cc_name.present?
    data["agronomist_name"] = agronomist_name if agronomist_name.present?
  end

  def training_target_match(data)
    selected_month = normalize_text(data["month"])
    selected_ics = normalize_text(data["ics_block"].presence || data["ics"])
    selected_village = normalize_text(data["gram_name"].presence || data["village"])
    selected_main_activity = normalize_text(data["main_activity"].presence || data["training_topic"])
    selected_sub_activity = normalize_text(data["sub_activity"].presence || data["training_subject"])
    selected_main_activity_type = normalize_text(data["main_activity_type"])

    training_target_mappings(include_farmers: false).find do |mapping|
      normalize_text(mapping[:month]) == selected_month &&
        (selected_main_activity_type.blank? || normalize_text(mapping[:main_activity_type]) == selected_main_activity_type) &&
        normalize_text(mapping[:ics]) == selected_ics &&
        normalize_text(mapping[:village]) == selected_village &&
        normalize_text(mapping[:main_activity]) == selected_main_activity &&
        normalize_text(mapping[:sub_activity]) == selected_sub_activity
    end
  end

  def seed_distribution_target_match(data)
    selected_vrp = normalize_text(data["jeevika_jankar_id"].presence || data["jeevika_jankar_name"])
    selected_month = normalize_text(data["month"])
    selected_ics = normalize_text(data["ics"])
    selected_village = normalize_text(data["village"])
    selected_topic = normalize_text(data["training_topic"].presence || data["main_activity"])
    selected_subject = normalize_text(data["training_subject"].presence || data["sub_activity"])
    selected_main_activity_type = normalize_text(data["main_activity_type"])

    seed_distribution_target_mappings.find do |mapping|
      [mapping[:vrp_id], mapping[:jeevika_jankar_name]].any? { |value| normalize_text(value) == selected_vrp } &&
        (selected_main_activity_type.blank? || normalize_text(mapping[:main_activity_type]) == selected_main_activity_type) &&
        normalize_text(mapping[:month]) == selected_month &&
        normalize_text(mapping[:ics]) == selected_ics &&
        normalize_text(mapping[:village]) == selected_village &&
        normalize_text(mapping[:training_topic]) == selected_topic &&
        normalize_text(mapping[:training_subject]) == selected_subject
    end
  end

  def training_target_scope
    return @training_target_scope if defined?(@training_target_scope)

    scope = TargetMapping.includes(:vrp)
    if vrp_login_user?
      scope = scope.where(vrp_id: current_vrp_record&.id)
    elsif !admin_user?
      visible_ids = Vrp.all.select { |vrp| vrp_registered_by_current_user?(vrp) || vrp_office_visible?(vrp) || cluster_visible_vrp_ids.include?(vrp.id) }.map(&:id)
      scope = scope.where(vrp_id: visible_ids)
    end
    @training_target_scope = scope
  end

  def target_mapping_by_id(target_mapping_id)
    return nil if target_mapping_id.blank?

    @target_mapping_by_id ||= {}
    id = target_mapping_id.to_s
    return @target_mapping_by_id[id] if @target_mapping_by_id.key?(id)

    visible_targets_by_id = training_target_scope.to_a.index_by { |target| target.id.to_s }
    @target_mapping_by_id.merge!(visible_targets_by_id)
    @target_mapping_by_id[id]
  end

  def training_trainer_defaults
    if vrp_login_user? && current_vrp_record.present?
      return [current_vrp_record.name, current_vrp_record.mobile_no]
    end

    [current_app_user["name"], current_app_user["mobile_no"]]
  end

  def training_trainee_department_default
    [
      current_vrp_record&.fcoc,
      current_app_user["fcoc"],
      current_app_user["fcoc_name"]
    ].compact_blank.first.to_s
  end

  def training_form_activity_scope_present?(data)
    data["month"].present? && data["gram_name"].present? && data["main_activity"].present? && data["sub_activity"].present?
  end

  def training_farmer_selection_errors(data, selected_farmer_ids)
    pending_ids = pending_training_farmer_ids_for(data)
    return [] if pending_ids.nil? || (selected_farmer_ids - pending_ids).empty?

    mapped_ids = pending_training_farmer_ids_for(data, include_completed: true)
    unmapped_ids = selected_farmer_ids - mapped_ids
    completed_ids = (selected_farmer_ids & mapped_ids) - pending_ids
    errors = []
    if unmapped_ids.any?
      errors << "#{unmapped_ids.size} selected farmer(s) is training target mein mapped nahi hain. Farmer list refresh karke dobara select karein."
    end
    if completed_ids.any?
      errors << "#{completed_ids.size} selected farmer(s) ki training is month aur activity ke liye pehle se saved hai. Farmer list refresh karke available farmers select karein."
    end
    Rails.logger.warn("[farmer_target_api] training_selection_rejected target_mapping_id=#{data['target_mapping_id']} selected_count=#{selected_farmer_ids.size} pending_count=#{pending_ids.size} unmapped_count=#{unmapped_ids.size} completed_count=#{completed_ids.size}")
    errors
  end

  def pending_training_farmer_ids_for(data, include_completed: false)
    return nil unless model_ready?(:TargetMapping)

    selected_month = normalize_text(data["month"])
    selected_ics = normalize_text(data["ics_block"])
    selected_village = normalize_text(data["gram_name"])
    selected_main_activity_type = normalize_text(data["main_activity_type"])
    selected_main_activity = normalize_text(data["main_activity"])
    selected_sub_activity = normalize_text(data["sub_activity"])
    activity_settings = main_activity_settings
    sub_activity_settings = sub_activity_settings_for(activity_settings)

    training_target_scope.each_with_object([]) do |target, ids|
      activity_setting = activity_setting_for(target, activity_settings, sub_activity_settings)
      next if activity_setting.blank? || !training_main_activity_type?(activity_setting[:main_activity_type])

      target_main_activity_type = normalize_text(activity_setting[:main_activity_type].presence || "Training")
      next if normalize_text(target.month_name) != selected_month
      next if selected_ics.present? && normalize_text(target.ics_name.presence || target.ics_id) != selected_ics
      next if normalize_text(target.village_name.presence || target.village_id) != selected_village
      next if selected_main_activity_type.present? && target_main_activity_type != selected_main_activity_type
      next if normalize_text(target.main_activity_name) != selected_main_activity
      next if normalize_text(target.activity_name) != selected_sub_activity

      farmer_ids = training_target_farmer_ids(target)
      ids.concat(include_completed ? farmer_ids : farmer_ids - completed_training_farmer_ids_for(target, farmer_ids))
    end.uniq
  end

  def pending_other_target_farmer_ids_for(target_mapping_id)
    return nil unless model_ready?(:TargetMapping)

    target = target_mapping_by_id(target_mapping_id)
    return [] unless target

    target_farmer_ids(target) - other_target_completed_farmer_ids_for(target.id)
  end

  def other_target_completed_farmer_ids_for(target_mapping_id)
    return [] unless model_ready?(:ModuleRecord)

    if defined?(@other_target_completed_farmer_ids_by_target) && @other_target_completed_farmer_ids_by_target.key?(target_mapping_id.to_s)
      return Array(@other_target_completed_farmer_ids_by_target[target_mapping_id.to_s])
    end

    targets = model_ready?(:TargetMapping) ? TargetMapping.where(id: target_mapping_id).to_a : []
    preload_other_target_completed_farmer_ids!(targets)
    Array(@other_target_completed_farmer_ids_by_target[target_mapping_id.to_s])
  end

  def preload_other_target_completed_farmer_ids!(targets)
    targets_by_id = Array(targets).index_by { |target| target.id.to_s }
    @other_target_completed_farmer_ids_by_target ||= {}
    return @other_target_completed_farmer_ids_by_target if targets_by_id.blank?

    missing_targets_by_id = targets_by_id.reject { |id, _target| @other_target_completed_farmer_ids_by_target.key?(id) }
    return @other_target_completed_farmer_ids_by_target if missing_targets_by_id.blank?

    records_by_target = ModuleRecord
      .where(module_slug: @module_slug)
      .where("data::jsonb ->> 'target_mapping_id' IN (?)", missing_targets_by_id.keys)
      .order(created_at: :asc)
      .reject { |record| @exclude_record_id.present? && record.id.to_s == @exclude_record_id.to_s }
      .select { |record| blocking_other_target_record?(record) }
      .group_by { |record| record.data["target_mapping_id"].to_s }

    @other_target_completed_farmer_ids_by_target.merge!(missing_targets_by_id.transform_values do |target|
      mapped_farmer_ids = target_farmer_ids(target)
      completed_ids = Array(records_by_target[target.id.to_s])
        .flat_map { |record| Array(record.data["selected_farmer_ids"]).map(&:to_s) }
        .reject(&:blank?)
        .uniq
      mapped_farmer_ids.present? ? (completed_ids & mapped_farmer_ids) : completed_ids
    end)
  end

  def blocking_other_target_record?(record)
    return false if truthy_flag?(record.data["deleted"]) || truthy_flag?(record.data["is_deleted"]) || truthy_flag?(record.data["discarded"])

    status = record.data["approval_status"].presence || record.data["approval_state"].presence || record.data["status"].presence
    return true if status.blank?

    normalized_status = normalize_text(status)
    return false if normalized_status.include?("reject") || normalized_status.include?("return") || normalized_status == "inactive"

    true
  end

  def completed_training_farmer_ids_for(target, farmer_ids)
    farmer_ids = Array(farmer_ids).map(&:to_s).reject(&:blank?).uniq
    return [] if farmer_ids.blank?

    key = training_activity_key(target.month_name, target.main_activity_name, target.activity_name)
    Array(training_completion_index[key]) & farmer_ids
  end

  def training_completion_index
    return @training_completion_index if defined?(@training_completion_index)

    @training_completion_index = Hash.new { |hash, key| hash[key] = [] }
    return @training_completion_index unless model_ready?(:ModuleRecord)

    training_completion_records.each do |record|
      next if @exclude_record_id.present? && record.id.to_s == @exclude_record_id.to_s

      summary = {
        month: record.data["month"],
        training_topic: record.data["main_activity"].presence || record.data["training_topic"],
        training_subject: record.data["sub_activity"].presence || record.data["training_subject"]
      }
      key = training_activity_key(summary[:month], summary[:training_topic], summary[:training_subject])
      next if key.all?(&:blank?)

      @training_completion_index[key] |= Array(record.data["selected_farmer_ids"]).map(&:to_s).reject(&:blank?)
    end

    @training_completion_index
  end

  def training_activity_key(month, main_activity, sub_activity = nil)
    [normalize_text(month), normalize_text(main_activity), normalize_text(sub_activity)]
  end

  def training_farmers_for_ids(farmer_ids)
    return [] unless model_ready?(:Afl)

    farmer_ids = Array(farmer_ids).map(&:to_s).reject(&:blank?).uniq
    return [] if farmer_ids.blank?

    training_farmers_by_id(farmer_ids).values.compact.sort_by { |farmer| [farmer.farmer_name.to_s.downcase, farmer.id] }.map do |farmer|
      {
        id: farmer.id.to_s,
        farmer_name: farmer.farmer_name.presence || "Farmer ##{farmer.id}",
        father_name: farmer.father_name.to_s,
        tracenet_no: farmer.tracenet_no.to_s,
        mobile_no: farmer.mobile_no.to_s,
        khasara_no: farmer.khasara_no.to_s
      }
    end
  end

  def preload_training_farmers_for_targets!(targets)
    training_farmers_by_id(Array(targets).flat_map { |target| target_farmer_ids(target) })
  end

  def training_farmers_by_id(farmer_ids)
    ids = Array(farmer_ids).map(&:to_s).reject(&:blank?).uniq
    return {} if ids.blank?

    @training_farmers_by_id_cache ||= {}
    missing_ids = ids.reject { |id| @training_farmers_by_id_cache.key?(id) }
    missing_ids.each_slice(5_000) do |slice|
      Afl
        .where(id: slice)
        .select(:id, :farmer_name, :father_name, :mobile_no, :tracenet_no, :khasara_no)
        .find_each { |farmer| @training_farmers_by_id_cache[farmer.id.to_s] = farmer }
      slice.each { |id| @training_farmers_by_id_cache[id] = nil unless @training_farmers_by_id_cache.key?(id) }
    end

    ids.index_with { |id| @training_farmers_by_id_cache[id] }.compact
  end

  def training_target_farmer_ids(target)
    saved_ids = Array(target.afl_ids).map(&:to_s).reject(&:blank?).uniq
    return saved_ids if saved_ids.any?

    mapped_ids = mapped_training_farmer_ids(target)
    return mapped_ids if mapped_ids.any?

    training_location_farmer_ids(target)
  end

  def mapped_training_farmer_ids(target)
    return [] unless model_ready?(:VrpIcsMapping)

    vrp_ics_mappings_for(target.vrp_id).select do |mapping|
      training_location_matches?(mapping.fco_id, mapping.fco_name, target.fco_id, target.fco_name) &&
        training_location_matches?(mapping.ics_id, mapping.ics_name, target.ics_id, target.ics_name) &&
        training_location_matches?(mapping.village_id, mapping.village_name, target.village_id, target.village_name)
    end.flat_map { |mapping| Array(mapping.afl_ids).map(&:to_s) }.reject(&:blank?).uniq
  end

  def vrp_ics_mappings_for(vrp_id)
    @vrp_ics_mappings_by_vrp_id ||= {}
    key = vrp_id.to_s
    return @vrp_ics_mappings_by_vrp_id[key] if @vrp_ics_mappings_by_vrp_id.key?(key)

    @vrp_ics_mappings_by_vrp_id[key] = VrpIcsMapping.where(vrp_id: vrp_id).to_a
  end

  def training_location_farmer_ids(target)
    return [] unless model_ready?(:Afl)

    cache_key = [
      target.fco_id, target.fco_name,
      target.ics_id, target.ics_name,
      target.village_id, target.village_name
    ].map { |value| normalize_text(value) }
    @training_location_farmer_ids_cache ||= {}
    return @training_location_farmer_ids_cache[cache_key] if @training_location_farmer_ids_cache.key?(cache_key)

    scope = Afl.all
    scope = filter_location_scope(scope, :fco_id, :fco, target.fco_id, target.fco_name)
    scope = filter_location_scope(scope, :ics_id, :ics_name, target.ics_id, target.ics_name)
    scope = filter_location_scope(scope, :village_id, :village_name, target.village_id, target.village_name)
    @training_location_farmer_ids_cache[cache_key] = scope.distinct.pluck(:id).map(&:to_s)
  end

  def filter_location_scope(scope, id_column, name_column, id_value, name_value)
    id_values = location_values(id_value).map { |value| normalize_text(value) }.reject(&:blank?).uniq
    name_values = location_values(name_value).map { |value| normalize_text(value) }.reject(&:blank?).uniq
    return scope.none if id_values.blank? && name_values.blank?

    clauses = []
    binds = {}
    if id_values.any?
      clauses << "LOWER(BTRIM(COALESCE(#{Afl.connection.quote_column_name(id_column)}::text, ''))) IN (:#{id_column}_values)"
      binds["#{id_column}_values".to_sym] = id_values
    end
    if name_values.any?
      clauses << "LOWER(BTRIM(COALESCE(#{Afl.connection.quote_column_name(name_column)}, ''))) IN (:#{name_column}_values)"
      binds["#{name_column}_values".to_sym] = name_values
    end

    scope.where(clauses.join(" OR "), binds)
  end

  def location_values(value)
    Array(value).flat_map do |item|
      text = item.to_s.strip
      next [] if text.blank?

      parsed = begin
        JSON.parse(text) if text.start_with?("[")
      rescue JSON::ParserError
        nil
      end
      parsed.is_a?(Array) ? parsed : text.split(",")
    end.map { |item| item.to_s.strip }.reject(&:blank?)
  end

  def training_location_matches?(left_id, left_name, right_id, right_name)
    left = [left_id, left_name].compact_blank.flat_map { |value| value.to_s.split("||") }.map { |value| normalize_text(value) }.reject(&:blank?)
    right = [right_id, right_name].compact_blank.flat_map { |value| value.to_s.split("||") }.map { |value| normalize_text(value) }.reject(&:blank?)
    left.any? && right.any? && (left & right).any?
  end

  def training_farmer_names(farmer_ids)
    training_farmers_for_ids(farmer_ids).map { |farmer| farmer[:farmer_name] }
  end

  def training_total_farmer_count(data)
    male_count = whole_number_value(data["male_count"])
    female_count = whole_number_value(data["female_count"])
    return nil unless male_count && female_count

    male_count + female_count
  end

  def target_farmer_ids(target)
    Array(target.respond_to?(:afl_ids) ? target.afl_ids : []).map(&:to_s).reject(&:blank?).uniq
  end

  def new_farmer_target_mapping?(target)
    target_farmer_ids(target).blank? && target.target_quantity.to_f.positive?
  end

  def main_activity_settings
    return @main_activity_settings if defined?(@main_activity_settings)
    return @main_activity_settings = {} unless model_ready?(:ModuleRecord)

    @main_activity_settings = active_module_records_scope(ModuleRecord.where(module_slug: "add-activity-group"))
      .order(created_at: :desc)
      .select { |record| active_module_record?(record) }
      .each_with_object({}) do |record, settings|
        name = normalize_text(record.data["main_activity_name"].presence || record.data["activity_group_name"])
        next if name.blank? || settings.key?(name)

        settings[name] = {
          main_activity_name: record.data["main_activity_name"].presence || record.data["activity_group_name"],
          main_activity_type: record.data["main_activity_type"].presence || "Training"
        }
      end
  end

  def active_month_master_records
    @active_month_master_records ||= ModuleRecord.where(module_slug: "month-master").order(created_at: :desc).to_a
  end

  def training_completion_records
    return @training_completion_records if defined?(@training_completion_records)

    @training_completion_records = active_module_records_scope(ModuleRecord.where(module_slug: "training-form"))
      .order(created_at: :desc)
      .select { |record| active_module_record?(record) }
  end

  def sub_activity_settings_for(activity_settings)
    return @sub_activity_settings if defined?(@sub_activity_settings)
    return @sub_activity_settings = {} unless model_ready?(:ModuleRecord)

    @sub_activity_settings = active_module_records_scope(ModuleRecord.where(module_slug: "add-vrp-activity"))
      .order(created_at: :desc)
      .select { |record| active_module_record?(record) }
      .each_with_object({}) do |record, settings|
        main_key = normalize_text(record.data["main_activity"].presence || record.data["activity_group"])
        sub_key = normalize_text(record.data["sub_activity_name"].presence || record.data["activity_name"])
        next if main_key.blank? || sub_key.blank? || settings.key?(sub_key)

        settings[sub_key] = activity_settings[main_key] if activity_settings[main_key].present?
      end
  end

  def activity_setting_for(target, activity_settings, sub_activity_settings)
    main_key = normalize_text(target.main_activity_name)
    sub_key = normalize_text(target.activity_name)
    activity_settings[main_key] || activity_settings[sub_key] || sub_activity_settings[sub_key] || sub_activity_settings[main_key]
  end

  def training_main_activity_type?(value)
    normalize_text(value.presence || "Training") == normalize_text("Training")
  end

  def active_module_record?(record)
    return false if truthy_flag?(record.data["deleted"]) || truthy_flag?(record.data["is_deleted"]) || truthy_flag?(record.data["discarded"])

    status = record.data["status"].to_s.strip
    return true if status.blank?

    status.casecmp("Active").zero?
  end

  # Push the same active/deleted checks into SQL so API calculations do not
  # instantiate every historical training/activity row just to discard it.
  # Keep active_module_record? as the final Ruby check for exact parity.
  def active_module_records_scope(scope)
    whitespace = "CHR(9) || CHR(10) || CHR(11) || CHR(12) || CHR(13)"
    normalize = ->(key) { "LOWER(BTRIM(TRANSLATE(COALESCE(data::jsonb ->> '#{key}', ''), #{whitespace}, '     ')))" }

    %w[deleted is_deleted discarded].each do |key|
      scope = scope.where.not("#{normalize.call(key)} IN (?)", %w[1 true yes deleted])
    end
    scope.where("#{normalize.call('status')} IN ('', 'active')")
  end

  def truthy_flag?(value)
    %w[1 true yes deleted].include?(value.to_s.strip.downcase)
  end

  def missing_required_data_errors(data, fields)
    fields.filter_map { |key, label| "#{label} required hai." if data[key].blank? }
  end

  def whole_number_value(value)
    string = value.to_s.strip
    return nil if string.blank? || !string.match?(/\A\d+\z/)

    string.to_i
  end

  def decimal_value(value)
    string = value.to_s.strip
    return nil if string.blank?

    number = BigDecimal(string)
    number.finite? ? number : nil
  rescue ArgumentError
    nil
  end

  def numeric_string(value)
    number = decimal_value(value)
    return value unless number&.finite?

    number == number.to_i ? number.to_i.to_s : number.to_s("F")
  end

  def store_uploaded_module_file(upload)
    upload_dir = Rails.root.join("public", "uploads", "module_records")
    FileUtils.mkdir_p(upload_dir)

    extension = File.extname(upload.original_filename)
    basename = File.basename(upload.original_filename, extension).parameterize
    filename = "#{Time.current.to_i}-#{SecureRandom.hex(4)}-#{basename}#{extension.downcase}"
    path = upload_dir.join(filename)

    if upload.respond_to?(:tempfile) && upload.tempfile
      upload.tempfile.rewind
      IO.copy_stream(upload.tempfile, path)
    else
      File.binwrite(path, upload.read)
    end
    "/uploads/module_records/#{filename}"
  end

  def training_form?
    @module_slug == "training-form"
  end

  # Mirrors the web edit screen: a Cluster Incharge cannot write a training
  # form straight back, the change becomes a revision an Agronomist approves.
  # Letting the API save directly would be a way around that approval.
  #
  # The role can be filed under any of these keys, so this reads the same list
  # the web's compute_module_cluster_incharge_login does -- cluster_incharge_login?
  # only looks at two of them and is used for list visibility, not for this gate.
  def training_edit_needs_approval?
    return false if admin_user? || vrp_login_user?

    %w[role role_name stakeholder_role user_management_role person_type designation]
      .filter_map { |key| current_app_user[key].presence }
      .any? { |role| role.to_s.downcase.include?("cluster") }
  end

  def submit_training_edit_for_approval(record, data)
    revision = TrainingEditApproval.submit!(record: record, proposed: data, actor: current_app_user)
    {
      success: true,
      record: record,
      pending_approval: true,
      status_label: TrainingEditApproval.status_label(revision)
    }
  rescue TrainingEditApproval::InvalidTransition => error
    { success: false, errors: [error.message] }
  end

  # An edit that uploads more evidence adds to what is already saved instead of
  # replacing it. Same field list and rule as the web.
  def preserve_training_uploads(previous_data, next_data)
    %w[training_register_upload training_photo_upload_with_geo_tag
       photo_front_view photo_back_view photo_close_up_view photo_long_shot].each do |key|
      next if next_data[key].blank?

      next_data[key] = (Array(previous_data[key]) + Array(next_data[key])).compact_blank.uniq
    end
    next_data
  end

  def training_photo_upload_errors(raw_attrs)
    return [] unless @module_slug == "training-form"

    raw = raw_attrs.respond_to?(:to_unsafe_h) ? raw_attrs.to_unsafe_h : Hash(raw_attrs)
    uploads = TRAINING_PHOTO_FIELDS.flat_map { |field| Array(raw[field] || raw[field.to_sym]) }.compact_blank
    uploads.each_with_object([]) do |upload, errors|
      next unless upload.respond_to?(:original_filename)

      unless TRAINING_PHOTO_CONTENT_TYPES.include?(upload.content_type.to_s.downcase)
        errors << "Training photos must be JPEG, PNG, WEBP, HEIC, or HEIF images."
      end
      if upload.respond_to?(:size) && upload.size.to_i > MAX_TRAINING_PHOTO_SIZE
        errors << "Each training photo must be 5 MB or smaller."
      end
    end.uniq
  end

  def training_register_upload_errors(raw_attrs)
    return [] unless @module_slug == "training-form"

    raw = raw_attrs.respond_to?(:to_unsafe_h) ? raw_attrs.to_unsafe_h : Hash(raw_attrs)
    uploads = Array(raw[TRAINING_REGISTER_FIELD] || raw[TRAINING_REGISTER_FIELD.to_sym]).compact_blank
    uploads.filter_map do |upload|
      next unless upload.respond_to?(:original_filename)
      next if File.extname(upload.original_filename.to_s).casecmp?(".pdf") && upload.content_type.to_s == "application/pdf"

      "Evidence/Documentation PDF must be a PDF file."
    end.uniq
  end

  def model_ready?(name)
    klass = name.to_s.safe_constantize
    klass.present? && (!klass.respond_to?(:table_exists?) || klass.table_exists?)
  end
end
