module ApplicationHelper
  def jeevika_jankar_transfer_display(label)
    label.to_s.sub(/\s*-\s*\d+\s*\z/, "").strip.presence || label.to_s
  end

  # Section headings used by the Training Form (show.html.erb). The edit-request
  # page reuses them so a reviewer sees the changes laid out exactly like the
  # form they were made on.
  TRAINING_FORM_SECTIONS = {
    "Month" => ["01", "Location & reporting period"],
    "Trainer Name" => ["02", "Trainer & resource persons"],
    "Training Date" => ["03", "Training details"],
    "Farmer Count" => ["04", "Farmer participation"],
    "Photo Front View" => ["05", "Photos & documentation"]
  }.freeze

  # Farmer id lists are stored as raw ids. Show the same identity the Training
  # Form shows while selecting them -- name, father, tracenet -- so a reviewer
  # can tell who was added or removed. Ids with no AFL row stay as-is.
  def training_farmer_labels(ids)
    ids = Array(ids).map(&:to_s).compact_blank.uniq
    return {} if ids.empty? || !"Afl".safe_constantize&.table_exists?

    @training_farmer_label_cache ||= {}
    missing = ids - @training_farmer_label_cache.keys
    if missing.any?
      Afl.where(id: missing).select(:id, :farmer_name, :father_name, :tracenet_no).each do |farmer|
        @training_farmer_label_cache[farmer.id.to_s] = {
          name: farmer.farmer_name.to_s.strip.presence || "Farmer ##{farmer.id}",
          meta: [("Father: #{farmer.father_name}" if farmer.father_name.present?),
                 ("Tracenet: #{farmer.tracenet_no}" if farmer.tracenet_no.present?)].compact.join(" · ")
        }
      end
      (missing - @training_farmer_label_cache.keys).each do |id|
        @training_farmer_label_cache[id] = { name: "Farmer ##{id}", meta: "not in AFL master" }
      end
    end
    @training_farmer_label_cache.slice(*ids)
  end

  # Extra record keys the form stores but does not list as fields. The geo-tagged
  # photo belongs with Photos; the farmer selection gets the same "Select target
  # farmers" section the form uses.
  TRAINING_SECTION_EXTRAS = {
    "05" => [["training_photo_upload_with_geo_tag", "Training Photo Upload with Geo Tag"]]
  }.freeze
  TRAINING_FARMER_SECTION = ["06", "Select target farmers", [["selected_farmer_ids", "Target Farmers"]]].freeze
  # Internal duplicates of fields already shown, plus bookkeeping keys. Showing
  # them again only adds noise for the approver.
  TRAINING_HIDDEN_KEYS = %w[
    selected_farmer_names main_activity_type trainee_department
    training_subject training_topic target_mapping_id target_mapping_ids
    main_activities sub_activities geo_latitude geo_longitude
  ].freeze

  # Lay the edit request out exactly like the Training Form: same sections, same
  # field order, every filled field shown so a reviewer reads it as the form.
  # Each entry carries :changed so the view can highlight edits.
  def training_edit_request_sections(changed_keys, all_keys: [])
    changed = changed_keys.map(&:to_s)
    known = (changed + all_keys.map(&:to_s)).uniq
    resolve = ->(key) { known.find { |c| c == key || c.tr("-", "_") == key.tr("-", "_") } || key }
    build = ->(key, label) { { key: key, label: label, changed: changed.include?(key) } }

    sections = []
    current = nil
    close = lambda do
      next unless current
      Array(TRAINING_SECTION_EXTRAS[current[:number]]).each do |key, label|
        actual = resolve.(key)
        current[:fields] << build.(actual, label)
      end
      sections << current if current[:fields].any?
    end

    Array(ModulesController::MODULES.dig("training-form", :fields)).each do |field|
      heading = TRAINING_FORM_SECTIONS[field]
      if heading
        close.call
        current = { number: heading[0], title: heading[1], fields: [] }
      end
      current ||= { number: "01", title: "Details", fields: [] }
      current[:fields] << build.(resolve.(field.parameterize(separator: "_")), field)
    end
    close.call

    number, title, fields = TRAINING_FARMER_SECTION
    farmer_fields = fields.map { |key, label| build.(resolve.(key), label) }
    sections << { number: number, title: title, fields: farmer_fields }
    sections
  end

  # Stored upload paths can outlive the file on disk (restored DB, or a deploy
  # that wiped public/uploads). Split them so the form links what is really
  # there and reports the rest, instead of rendering links that 404.
  def partition_existing_uploads(urls)
    Array(urls).partition do |url|
      text = url.to_s
      next true unless text.start_with?("/uploads/module_records/")

      filename = text[%r{\A/uploads/module_records/([^/?#]+)\z}, 1]
      next false if filename.blank?

      # Mirror UploadsController's guard: anything that is not a plain filename
      # can never be served, so report it as missing rather than linking it.
      decoded = CGI.unescape(filename)
      next false unless decoded == File.basename(decoded)

      UploadsController::MODULE_RECORD_UPLOAD_ROOT.join(decoded).file?
    end
  end

  def bill_print_block_name(vrp)
    value = vrp&.vrp_profile&.block_id.to_s.strip
    return "-" if value.blank?
    return value unless value.match?(/\A\d+\z/)

    ModuleRecord.find_by(module_slug: "block-master", id: value)&.data&.[]("block_name").presence || "-"
  end

  def farmer_farm_information_select_options
    return [] unless "FarmerFarmInformation".safe_constantize&.table_exists?

    FarmerFarmInformation
      .order(:farm_id, :farmer_name)
      .limit(1_000)
      .map { |record| [farmer_farm_information_option_label(record), record.id] }
  end

  def farmer_farm_information_option_label(record)
    [record.farm_id, record.farmer_name, record.ics_name].compact_blank.join(" - ")
  end

  def linked_farmer_farm_id(record)
    record.farmer_farm_information&.farm_id.presence || "-"
  end

  def linked_farmer_name(record)
    record.farmer_farm_information&.farmer_name.presence || "-"
  end

  def linked_ics_name(record)
    record.farmer_farm_information&.ics_name.presence || "-"
  end

  SIDEBAR_SECTIONS = [
    {
      title: "LG Directory",
      icon: "▦",
      links: [
        ["All List", :module, "lg-directory-list"],
        ["State Entry", :module, "state-master"],
        ["District Entry", :module, "district-master"],
        ["Block Entry", :module, "block-master"],
        ["GP Entry", :module, "gram-panchayat-master"],
        ["Village Entry", :module, "village-master"],
        ["Month Entry", :module, "month-master"]
      ]
    },
    {
      title: "Stakeholder",
      icon: "▩",
      links: [
        ["Stakeholder Name", :module, "stakeholder-master"],
        ["Stakeholder Person Type", :module, "stakeholder-role"],
        ["Role", :module, "role-name"]
      ]
    },
    {
      title: "Office Setup",
      icon: "▧",
      links: [
        ["Parent Office Add", :module, "parent-office-add"],
        ["Office Category Add", :module, "office-category-add"],
        ["Sub Office Add", :module, "office-mapping-add"],
        ["ICS TO MAPPING", :module, "ics-to-mapping"]
      ]
    },
    {
      title: "Activity Setup",
      icon: "▤",
      links: [
        ["Project Add", :module, "project-master"],
        ["Main Activity", :module, "add-activity-group"],
        ["Main Activity List", :module, "activity-group-list"],
        ["Sub Activity", :module, "add-vrp-activity"],
        ["Sub Activity List", :module, "vrp-activity-list"]
      ]
    },
    {
      title: "User Register",
      icon: "▩",
      links: [
        ["All User", :route, :users_path],
        ["Registration", :route, :new_user_path],
        ["Login Detail by App", :route, :app_login_events_path]
      ]
    },
    {
      title: "User Mapping",
      icon: "▧",
      links: [
        ["Jeevika Jankar Transfer", :module, "jeevika-jankar-transfer"],
        ["Jeevika Jankar Transfer List", :module, "jeevika-jankar-transfer-list"],
        ["User Hierarchy Mapping", :module, "user-hierarchy-mapping"],
        ["Cluster Incharge Under Jeevika Jankar User", :module, "user-hierarchy-list"]
      ]
    },
    {
      title: "Resource Person Type",
      icon: "▧",
      links: [
        # ["Resource Person Type", :module, "role-management"],
        # ["User Management Person Type", :module, "user-management-role"],
        # ["Person Type", :module, "person-type"],
        ["Access Control", :module, "access-control"],
        ["Access Control List", :module, "access-control-list"]
      ]
    },
    {
      title: "Jeevika Jankar Registration",
      icon: "▥",
      links: [
        ["Add Jeevika Jankar Type", :module, "add-vrp-type"],
        ["Jeevika Jankar Registration", :route, :new_vrp_path],
        ["Jeevika Jankar List", :route, :vrps_path],
        ["Jeevika Jankar Approval Queue", :route, :approvals_vrps_path],
        ["Jeevika Jankar Approval Form", :module, "approval-master"],
        ["Jeevika Jankar Approval List", :module, "approval-list"],
        ["Accepted Agreement by Jeevika Jankar", :route, :vrp_agreements_path]
      ]
    },
    # {
    #   title: "Bill Management",
    #   icon: "▧",
    #   links: [
    #     ["Bill Entry", :module, "vrp-bill-add"],
    #     ["Bill List", :module, "vrp-bill-list"]
    #   ]
    # },
    {
      title: "Target Mapping",
      icon: "▤",
      links: [
        ["AFL Upload", :route, :afls_path],
        # ["VRP ICS Mapping", :route, :vrp_ics_mappings_path],
        ["Target Mapping Master", :route, :target_mappings_path]
      ]
    },
    {
      title: "Farmer Target",
      icon: "▥",
      links: [
        # ["Farmer Training Topic Mapping", :module, "training-topic-mapping"],
        ["Training Form", :module, "training-form"],
        ["Training Form List", :module, "training-form-list"],
        ["Training Form Edit Approval List", :route, :training_edit_approvals_path],
        ["Other Target", :module, "other-target"],
        ["Other Target List", :module, "other-target-list"],
        ["Farmer Participation Report", :route, :farmer_participation_report_path]
      ]
    },
    # {
    #   title: "ICS MASTER",
    #   icon: "▥",
    #   links: [
    #     ["ICS Master", :module, "ics-master"]
    #   ]
    # },
    {
      title: "Jeevika Jankar Bill",
      icon: "▧",
      links: [
        ["Bill Process", :module, "jeevika-jankar-bill-process"],
        ["Bill List", :module, "jeevika-jankar-bill-list"],
        ["Pending Approval List", :module, "jeevika-jankar-pending-bill-list"],
        ["Observation List", :module, "jeevika-jankar-observation-list"],
        ["Payment List", :module, "jeevika-jankar-payment-list"],
        ["Payment List Detail", :module, "jeevika-jankar-payment-list-detail"],
        ["Completed Payment List", :module, "jeevika-jankar-completed-payment-list"]
      ]
    },
    {
      title: "JJ Exam",
      icon: "▨",
      links: [
        ["Exam Setup", :route, :jj_quizzes_path]
      ]
    },
  ].freeze

  def sidebar_sections
    return @sidebar_sections if defined?(@sidebar_sections)
    return visible_vrp_sidebar_sections if vrp_login_user?

    allowed_keys = allowed_sidebar_keys
    return @sidebar_sections = SIDEBAR_SECTIONS if allowed_keys.nil?

    @sidebar_sections = SIDEBAR_SECTIONS.filter_map do |section|
      # Access Control decides every link. The Training Form Edit Approval List
      # used to be handed to any Agronomist/Cluster role on top of whatever was
      # granted, so a role given two lists saw three and the grant could not be
      # taken away. Needing its own tick makes the screen match the form.
      allowed_links = section[:links].select { |link| allowed_keys.include?(sidebar_access_key(link)) }
      section.merge(links: allowed_links) if allowed_links.any?
    end
  end

  def pending_training_approvals
    @pending_training_approvals ||= TrainingEditApproval.summaries_for(current_app_user, pending_only: true)
  end

  def training_sidebar_pending?(link)
    ["training-form-list", "training_edit_approvals_path"].include?(link[2].to_s) && pending_training_approvals.any?
  end

  def sidebar_link_path(link)
    _label, type, target = link
    type == :module ? module_path(target) : public_send(target)
  end

  def sidebar_link_active?(link)
    _label, type, target = link

    if type == :module
      request.path.include?(target)
    else
      return request.path.start_with?(public_send(target)) if target == :ics_exit_declaration_farmer_farm_information_path

      request.path == public_send(target)
    end
  end

  def sidebar_section_active?(section)
    section[:links].any? { |link| sidebar_link_active?(link) }
  end

  # The caption under the signed-in name. User Setup spells a person's role in
  # "role"; the other keys are the spellings older records and JJ logins use.
  # Generic "User" is an account type, not a useful designation, so skip it.
  SIDEBAR_ROLE_KEYS = %w[role role_name stakeholder_role user_management_role person_type].freeze

  def sidebar_user_role_label
    user = current_app_user
    return "Role not assigned" if user.blank?

    role = SIDEBAR_ROLE_KEYS
      .filter_map { |key| user[key].to_s.strip.presence }
      .find { |value| !value.casecmp("User").zero? }
    return role if role.present?

    account_type = user["user_type"].to_s.strip
    return account_type if account_type.present? && !account_type.casecmp("User").zero?

    "Role not assigned"
  end

  def sidebar_access_key(link)
    label, _type, _target = link
    {
      "Jeevika Jankar Registration" => "vrp-registration",
      "Jeevika Jankar List" => "vrp-list",
      "Jeevika Jankar Approval Queue" => "vrp-approval-queue",
      "Jeevika Jankar Approval Form" => "vrp-approval-form",
      "Jeevika Jankar Approval List" => "vrp-approval-list",
      "Jeevika Jankar Targets" => "vrp-targets"
    }.fetch(label.to_s, label.parameterize)
  end

  def resource_person_label(label)
    {
      "Stakeholder" => "Stakeholder Category",
      "Role" => "Role",
      "Role Name" => "Role Name",
      "Stakeholder Role" => "Stakeholder Person Type",
      "User Management Role" => "User Management Person Type",
      "Person Type" => "Person Type",
      "Parent Office" => "Parent Office Name",
      "Sub Office Name" => "Sub Office Name",
      "ICS / Block" => "ICS Name",
      "Gram Name" => "Village Name",
      "VRP Type" => "Jeevika Jankar Type",
      "Select VRP Type" => "Select Jeevika Jankar Type",
      "VRP Type Name" => "Jeevika Jankar Type Name",
      "Jeevika Jankar Type" => "Jeevika Jankar Type",
      "Jeevika Jankar Type Name" => "Jeevika Jankar Type Name",
      "Activity Group" => "Main Activity",
      "Activity Group Name" => "Main Activity Name",
      "Activity Name" => "Sub Activity Name",
      "VRP Activity" => "Sub Activity",
      "External Input" => "Internal Inspector Name",
      "Training Register Upload" => "Evidence/Documentation PDF",
      "Photo Front View" => "Opening/Introduction Photo — Trainer",
      "Photo Back View" => "Farmer Interaction Photo",
      "Photo Close-up View" => "Wide Group Photo",
      "Photo Long Shot" => "Training Activity Photo — Trainer",
      "VRP" => "Jeevika Jankar",
      "Select VRP" => "Select Jeevika Jankar",
      "VRP Name" => "Jeevika Jankar Name",
      "VRP Registration" => "Jeevika Jankar Registration",
      "VRP List" => "Jeevika Jankar List",
      "VRP Approval Queue" => "Jeevika Jankar Approval Queue",
      "VRP Approval Form" => "Jeevika Jankar Approval Form",
      "VRP Approval List" => "Jeevika Jankar Approval List",
      "VRP Targets" => "Jeevika Jankar Targets"
    }.fetch(label.to_s, label)
  end

  def allowed_sidebar_keys
    return @allowed_sidebar_keys if defined?(@allowed_sidebar_keys)
    return nil unless current_app_user.present?
    return nil if admin_access_user?
    return @allowed_sidebar_keys = [] unless defined?(ModuleRecord) && ModuleRecord.table_exists?

    @allowed_sidebar_keys = Rails.cache.fetch(sidebar_access_cache_key, expires_in: 10.minutes, race_condition_ttl: 30.seconds) do
      compute_allowed_sidebar_keys
    end
  rescue StandardError => error
    Rails.logger.warn("Sidebar access cache skipped: #{error.class}: #{error.message}")
    @allowed_sidebar_keys = compute_allowed_sidebar_keys
  end

  def sidebar_access_cache_key
    [
      "sidebar-access-keys-exact-v2",
      sidebar_access_user_cache_key,
      sidebar_access_records_fingerprint
    ].to_json
  end

  def sidebar_access_user_cache_key
    current_app_user
      .slice("id", "user_id", "username", "user_name", "user_type", "stakeholder", "stakeholder_role", "role", "role_name", "user_management_role", "person_type", "vrp_types", "record_type")
      .sort
      .to_h
  end

  def sidebar_access_records_fingerprint
    @sidebar_access_records_fingerprint ||= ModuleRecord
      .where(module_slug: "access-control")
      .pick(Arel.sql("COUNT(*)"), Arel.sql("COALESCE(MAX(id), 0)"), Arel.sql("COALESCE(EXTRACT(EPOCH FROM MAX(updated_at))::bigint, 0)"))
  end

  def compute_allowed_sidebar_keys
    access_records = active_sidebar_access_records
      .select do |record|
        data = record_data(record)
        record_stakeholder = data["stakeholder_name"].presence || data["stakeholder"]
        stakeholder_match = access_value_matches?(record_stakeholder, current_app_user["stakeholder"])
        record_stakeholder_role = data["stakeholder_role"].presence || data["stakeholder_person_type"]
        stakeholder_role_match = access_value_matches?(record_stakeholder_role, current_app_user["stakeholder_role"])
        record_role = data["role"].presence || data["role_name"]
        role_match = access_value_matches?(record_role, current_app_user["role"])
        record_role_name = data["role"].present? ? data["role_name"] : nil
        role_name_match = access_value_matches?(record_role_name, current_app_user["role_name"])
        record_user_management_role = data["user_management_role"].presence || data["user_management_person_type"]
        user_management_role_match = access_value_matches?(record_user_management_role, current_app_user["user_management_role"])
        record_person_type = data["person_type"]
        person_type_match = access_value_matches?(record_person_type, current_app_user["person_type"])
        record_vrp_type = data["jeevika_jankar_type"].presence || data["vrp_type"].presence || data["select_vrp_type"]
        vrp_type_match = access_value_matches_any?(record_vrp_type, current_app_user["vrp_types"])
        can_view = data["can_view"].blank? || data["can_view"].to_s.casecmp("Yes").zero?
        next can_view && record_vrp_type.present? && vrp_type_match if vrp_login_user?

        stakeholder_match && stakeholder_role_match && role_match && role_name_match && user_management_role_match && person_type_match && vrp_type_match && can_view
      end

    # Read the grant from the most specific record that matches this login. A
    # record that leaves Stakeholder Role / Role Name blank matches everyone, so
    # letting it add its links on top meant a role granted two lists still saw a
    # third, and that extra could not be taken away from its own Access Control
    # screen. Records that are equally specific still combine, so a grant split
    # across two rows of the same role keeps working.
    access_records = most_specific_sidebar_access_records(access_records)

    access_records.flat_map do |record|
      data = record_data(record)
      access_values(data["sub_module_names"].presence || data["sub_module_name"])
        .flat_map { |name| sidebar_access_name_keys(name) }
    end.uniq
  end

  def most_specific_sidebar_access_records(records)
    return records if records.size < 2

    scored = records.map { |record| [sidebar_access_specificity(record), record] }
    best = scored.map(&:first).max
    scored.select { |score, _record| score == best }.map(&:last)
  end

  # How many identity fields the record actually names. A blank field matches
  # every login, so a record that names more of them is the more deliberate one.
  def sidebar_access_specificity(record)
    data = record_data(record)
    [
      data["stakeholder_name"].presence || data["stakeholder"],
      data["stakeholder_role"].presence || data["stakeholder_person_type"],
      data["role"].presence || data["role_name"],
      data["user_management_role"].presence || data["user_management_person_type"],
      data["person_type"],
      data["jeevika_jankar_type"].presence || data["vrp_type"].presence || data["select_vrp_type"]
    ].count(&:present?)
  end

  def active_sidebar_access_records
    @active_sidebar_access_records ||= ModuleRecord
      .where(module_slug: "access-control")
      .where.not("COALESCE(LOWER(BTRIM(data::jsonb ->> 'deleted')), '') IN (?)", %w[1 true yes deleted])
      .where.not("COALESCE(LOWER(BTRIM(data::jsonb ->> 'is_deleted')), '') IN (?)", %w[1 true yes deleted])
      .where.not("COALESCE(LOWER(BTRIM(data::jsonb ->> 'discarded')), '') IN (?)", %w[1 true yes deleted])
      .where("COALESCE(BTRIM(data::jsonb ->> 'status'), '') = '' OR LOWER(BTRIM(data::jsonb ->> 'status')) = 'active'")
      .order(created_at: :desc)
      .to_a
  end

  def sidebar_access_name_keys(name)
    keys = [name.presence&.parameterize].compact
    keys << "vrp-approval-queue" if ["VRP Approval", "Jeevika Jankar Approval", "Jeevika Jankar Approval Queue"].include?(name.to_s.strip)
    keys << "vrp-approval" if ["VRP Approval Queue", "Jeevika Jankar Approval Queue"].include?(name.to_s.strip)
    if ["VRP Registration", "Jeevika Jankar Registration"].include?(name.to_s.strip)
      keys.concat(["vrp-registration", "jeevika-jankar-registration"])
    end
    if ["VRP List", "Jeevika Jankar List"].include?(name.to_s.strip)
      keys.concat(["vrp-list", "jeevika-jankar-list"])
    end
    if ["VRP Approval Form", "Jeevika Jankar Approval Form"].include?(name.to_s.strip)
      keys.concat(["vrp-approval-form", "jeevika-jankar-approval-form", "approval-master"])
    end
    if ["VRP Approval List", "Jeevika Jankar Approval List"].include?(name.to_s.strip)
      keys.concat(["vrp-approval-list", "jeevika-jankar-approval-list", "approval-list"])
    end
    if ["VRP Type", "Add Jeevika Jankar Type", "Jeevika Jankar Type"].include?(name.to_s.strip)
      keys.concat(["vrp-type", "add-jeevika-jankar-type", "jeevika-jankar-type"])
    end
    if ["Farmer Training", "Farmer Target"].include?(name.to_s.strip)
      keys.concat(["farmer-training", "farmer-target"])
    end
    if ["Farmer Training Form", "Training Form", "Farmer Target Form"].include?(name.to_s.strip)
      keys.concat(["farmer-training-form", "training-form", "farmer-target-form"])
    end
    if ["Farmer Training Form List", "Training Form List", "Farmer Target Form List"].include?(name.to_s.strip)
      keys.concat(["farmer-training-form-list", "training-form-list", "farmer-target-form-list"])
    end
    if ["Seed Distribution Target", "Seed Distribution Target Form"].include?(name.to_s.strip)
      keys.concat(["seed-distribution-target", "seed-distribution-target-form"])
    end
    if ["Seed Distribution Target List"].include?(name.to_s.strip)
      keys.concat(["seed-distribution-target-list"])
    end
    if ["PAPL360 Target", "PAPL360 Targate", "PAPL360 Target Form"].include?(name.to_s.strip)
      keys.concat(["papl360-target", "papl360-targate", "papl360-target-form"])
    end
    if ["PAPL360 Target List", "PAPL360 Targate List"].include?(name.to_s.strip)
      keys.concat(["papl360-target-list", "papl360-targate-list"])
    end
    if ["Add Farmer Form"].include?(name.to_s.strip)
      keys.concat(["add-farmer-form"])
    end
    if ["Farmer Farm Information", "Farmer FARM Information", "Farmer_FARM _Information"].include?(name.to_s.strip)
      keys.concat(["farmer-farm-information", "application-format-for-exit-of-farmer-from-ics"])
    end
    if ["All Basic Detail List", "All Land List", "Land List", "Farmer Farm Information List"].include?(name.to_s.strip)
      keys.concat(["all-basic-detail-list", "all-land-list", "land-list", "farmer-farm-information-list"])
    end
    if ["Farm Map", "Farm Map (lat long gps)", "FRAM MAP (lat long gps)"].include?(name.to_s.strip)
      keys.concat(["farm-map", "farm-map-lat-long-gps", "fram-map-lat-long-gps"])
    end
    if ["Crop Map Session Wise Farm Map", "Crop Map Session Wise Farm Map (lat long gps)"].include?(name.to_s.strip)
      keys << "crop-map-session-wise-farm-map-lat-long-gps"
    end
    if ["Farm-Crop-Area Details", "Farm Crop Area Details"].include?(name.to_s.strip)
      keys << "farm-crop-area-details"
    end
    if ["Seed & Planting Material", "Seed Planting Material"].include?(name.to_s.strip)
      keys << "seed-planting-material"
    end
    if ["Soil Conditioners & Fertility Input Records", "Soil Conditioner Fertility Input Records"].include?(name.to_s.strip)
      keys << "soil-conditioners-fertility-input-records"
    end
    if ["On Farm Input Records", "Record of on farm input"].include?(name.to_s.strip)
      keys << "on-farm-input-records"
    end
    if ["Disease, Insects, Pests & Weed Management Record", "Disease Insects Pests Weed Management Record"].include?(name.to_s.strip)
      keys << "disease-insects-pests-weed-management-record"
    end
    if ["Contamination Control Records", "Contamination Control"].include?(name.to_s.strip)
      keys << "contamination-control-records"
    end
    if ["Target Mapping Master", "Target Mapping", "VRP Targets", "Target Mapped JJ"].include?(name.to_s.strip)
      keys.concat(["target-mapping-master", "target-mapping", "vrp-targets", "target-mapped-jj"])
    end
    if ["Bill Process", "Jeevika Jankar Bill", "Jeevika Jankar Bill Process"].include?(name.to_s.strip)
      keys.concat(["bill-process", "jeevika-jankar-bill", "jeevika-jankar-bill-process"])
    end
    if ["Bill List", "Jeevika Jankar Bill List"].include?(name.to_s.strip)
      keys.concat(["bill-list", "jeevika-jankar-bill-list", "jeevika-jankar-pending-bill-list"])
    end
    if ["Observation List", "Jeevika Jankar Observation List"].include?(name.to_s.strip)
      keys.concat(["observation-list", "jeevika-jankar-observation-list"])
    end
    if ["Payment List", "Jeevika Jankar Payment List"].include?(name.to_s.strip)
      keys.concat(["payment-list", "jeevika-jankar-payment-list"])
    end
    if ["Payment List Detail", "Jeevika Jankar Payment List Detail"].include?(name.to_s.strip)
      keys.concat(["payment-list-detail", "jeevika-jankar-payment-list-detail"])
    end
    if ["Completed Payment List", "Jeevika Jankar Completed Payment List"].include?(name.to_s.strip)
      keys.concat(["completed-payment-list", "jeevika-jankar-completed-payment-list"])
    end
    if ["JJ Exam", "Jeevika Jankar Exam", "Exam Setup"].include?(name.to_s.strip)
      keys.concat(["jj-exam", "exam-setup"])
    end
    keys.uniq
  end

  def access_values(value)
    Array(value)
      .flat_map { |item| item.to_s.split(",") }
      .map(&:strip)
      .reject(&:blank?)
  end

  def access_value_matches?(record_value, user_value)
    record_value.blank? || (user_value.present? && record_value.to_s.strip.casecmp(user_value.to_s.strip).zero?)
  end

  def access_value_matches_any?(record_value, user_values)
    return true if record_value.blank?

    Array(user_values).any? { |value| value.to_s.strip.casecmp(record_value.to_s.strip).zero? }
  end

  def admin_access_user?
    current_app_user["user_type"].to_s.strip.casecmp("admin").zero?
  end

  def vrp_login_user?
    current_app_user&.dig("record_type").to_s == "Vrp"
  end

  def current_vrp_identity_url
    return unless vrp_login_user?

    vrp_id = current_app_user&.dig("id").presence
    return if vrp_id.blank?

    "http://krai.ploughmanagro.com/VRP_ID:#{vrp_id}"
  end

  def vrp_sidebar_sections
    [
      {
        title: "Target Mapping",
        icon: "▨",
        links: [
          ["Target Mapped JJ", :route, :target_mappings_path]
        ]
      },
      {
        title: "Farmer Target",
        icon: "▥",
      links: [
        ["Training Form", :module, "training-form"],
        ["Training Form List", :module, "training-form-list"],
        ["Training Form Edit Approval List", :route, :training_edit_approvals_path],
        ["Other Target", :module, "other-target"],
        ["Other Target List", :module, "other-target-list"],
        ["Farmer Participation Report", :route, :farmer_participation_report_path]
        ]
      },
      {
        title: "Jeevika Jankar Bill",
        icon: "▧",
        links: [
          ["Bill Process", :module, "jeevika-jankar-bill-process"],
          ["Bill List", :module, "jeevika-jankar-bill-list"],
          ["Observation List", :module, "jeevika-jankar-observation-list"],
          ["Payment List", :module, "jeevika-jankar-payment-list"],
          ["Payment List Detail", :module, "jeevika-jankar-payment-list-detail"],
          ["Completed Payment List", :module, "jeevika-jankar-completed-payment-list"]
        ]
      }
    ]
  end

  def visible_vrp_sidebar_sections
    allowed_keys = allowed_sidebar_keys
    sections = vrp_sidebar_sections

    sections.filter_map do |section|
      if section[:links].any? { |link| link.first == "Target Mapped JJ" }
        next section
      end

      next if allowed_keys.blank?

      allowed_links = section[:links].select { |link| allowed_keys.include?(sidebar_access_key(link)) }
      section.merge(links: allowed_links) if allowed_links.any?
    end
  end

  def current_stakeholder
    @current_stakeholder ||= matching_stakeholder_record("stakeholder-master") || active_stakeholder_records("stakeholder-master").first
  end

  def current_stakeholder_profile
    @current_stakeholder_profile ||= matching_stakeholder_record("stakeholder-profile") || active_stakeholder_records("stakeholder-profile").first
  end

  def app_display_name
    @app_display_name ||= current_stakeholder&.data&.[]("stakeholder_name_in_english").presence ||
      current_stakeholder&.data&.[]("stakeholder_name").presence ||
      ENV.fetch("APP_NAME", "VRP")
  end

  def app_logo_path
    @app_logo_path ||= begin
      logo = app_stakeholder_logo.to_s.strip
      # /icon.svg is a legacy red-dot placeholder, not a usable brand mark.
      logo = "" if logo.match?(%r{(?:\A|/)icon\.svg(?:\?[^/]*)?\z}i)
      logo.presence || "/ploughman-agro-logo.png"
    end
  end

  # The Stakeholder Name logo, or nil when none is configured. Used for the browser
  # favicon so it can cleanly fall back to the static icons when absent.
  def app_stakeholder_logo
    return @app_stakeholder_logo if defined?(@app_stakeholder_logo)

    @app_stakeholder_logo = matching_stakeholder_record("stakeholder-master")&.data&.[]("logo_upload").presence ||
      matching_stakeholder_record("stakeholder-profile")&.data&.[]("logo_upload").presence ||
      current_stakeholder&.data&.[]("logo_upload").presence ||
      current_stakeholder_profile&.data&.[]("logo_upload").presence
  end

  def active_stakeholder_records(module_slug)
    return [] unless defined?(ModuleRecord) && ModuleRecord.table_exists?

    @active_stakeholder_records ||= {}
    @active_stakeholder_records[module_slug] ||= ModuleRecord
      .where(module_slug: module_slug)
      .order(updated_at: :desc)
      .select do |record|
        status = record_data(record)["status"]
        status.blank? || status.to_s.casecmp("Active").zero?
      end
  end

  def matching_stakeholder_record(module_slug)
    @matching_stakeholder_records ||= {}
    return @matching_stakeholder_records[module_slug] if @matching_stakeholder_records.key?(module_slug)

    names = current_user_stakeholder_names
    return @matching_stakeholder_records[module_slug] = nil if names.blank?

    @matching_stakeholder_records[module_slug] = active_stakeholder_records(module_slug).detect do |record|
      names.any? { |stakeholder_name| stakeholder_record_matches?(record, stakeholder_name) }
    end
  end

  def current_user_stakeholder_names
    return @current_user_stakeholder_names if defined?(@current_user_stakeholder_names)

    names = [current_app_user&.dig("stakeholder")]
    username = current_app_user&.dig("username").to_s

    if defined?(User) && User.table_exists?
      user = User.find_by(user_name: username) || User.find_by(id: current_app_user&.dig("id"))
      names << user&.stakeholder
    end

    if defined?(ModuleRecord) && ModuleRecord.table_exists? && username.present?
      stakeholder = ModuleRecord
        .where(module_slug: "new-user")
        # Keep the original exact match while exposing the existing lower()
        # expression index to PostgreSQL. Select one scalar instead of loading
        # the full registration JSON into a ModuleRecord for every page.
        .where("LOWER(data::jsonb ->> 'user_name') = LOWER(?)", username)
        .where("data::jsonb ->> 'user_name' = ?", username)
        .order(updated_at: :desc)
        .pick(Arel.sql("data::jsonb ->> 'stakeholder'"))
      names << stakeholder
    end

    @current_user_stakeholder_names = names.compact_blank.map { |name| name.to_s.strip }.uniq
  rescue ActiveRecord::StatementInvalid
    legacy_user = ModuleRecord
      .where(module_slug: "new-user")
      .order(updated_at: :desc)
      .detect { |record| record_data(record)["user_name"].to_s == username }
    names << legacy_user&.data&.[]("stakeholder")
    @current_user_stakeholder_names = names.compact_blank.map { |name| name.to_s.strip }.uniq
  end

  def stakeholder_record_matches?(record, stakeholder_name)
    normalized_stakeholder = normalize_stakeholder_name(stakeholder_name)
    return false if normalized_stakeholder.blank?

    data = record_data(record)
    values = [
      data["stakeholder_name_in_english"],
      data["stakeholder_name_in_hindi"],
      data["stakeholder_name"],
      data["profile_name"]
    ]

    values.compact.any? do |value|
      normalized_value = normalize_stakeholder_name(value)
      normalized_value == normalized_stakeholder ||
        normalized_value.split.include?(normalized_stakeholder) ||
        normalized_stakeholder.split.include?(normalized_value)
    end
  end

  def record_data(record)
    data = record.respond_to?(:data) ? record.data : nil
    data.is_a?(Hash) ? data : {}
  end

  def normalize_stakeholder_name(value)
    value.to_s.downcase.gsub(/[^a-z0-9]+/, " ").squish
  end
end
