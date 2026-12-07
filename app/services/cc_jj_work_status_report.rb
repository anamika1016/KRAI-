require "digest"

class CcJjWorkStatusReport
  # FCO list comes from the farmer master so a new FCO is covered here too.
  HEADERS = ["month", "fco_id", "fpo_id", "fpo_name", "cluster_incharge", "vrp_name", "total_farmer", "No Activity Mapping", "No Training Mapping", "Training Mapped But No Entry", "Training Entry Done", "Red", "Completed", "Cluster Coordinator Involved", "Agronomist Involved"].freeze

  def initialize(calculator:, month: nil, fco: nil, to_name: nil)
    @calculator = calculator
    filters = calculator.request ? calculator.params : {}
    @month = (month || (filters.key?(:month) ? filters[:month] : DashboardDefaults.month)).to_s.strip
    @fco = (fco || filters[:fcoc] || filters[:fco] || filters[:fco_id]).to_s.strip
    @fco = "" if @fco.downcase.start_with?("all")
    # A selected FCO can arrive as a name ("FCO-C Sausar") or an id. Resolve
    # through the directory so a later-added office is recognised too.
    @fco = FcoDirectory.id_for(@fco) || @fco unless @fco.match?(/\A\d+\z/)
    # Fall back to the logged-in user's own Sub Office Name (Agronomist/CC)
    # when no TO was explicitly chosen, same auto-fill the dashboard cards use
    # -- otherwise a user whose TO only ever auto-fills (never an explicit URL
    # param) would see this list unfiltered while the card above it narrows.
    @to_name = (to_name || filters[:to_name] || filters[:to]).to_s.strip
    @to_name = @calculator.send(:dashboard_user_sub_office_to_value).to_s.strip if @to_name.blank? && @calculator.respond_to?(:dashboard_user_sub_office_to_value, true)
  end

  def summary
    @summary ||= cached_report_data(:summary) do
      result = execute("summary")
      represented = result.map { |row| row["fco_id"] }
      execute("represented_fcos").map { |row| row["fco_id"] }.each do |fco_id|
        next if represented.include?(fco_id)

        result << { "month" => all_months? ? "All Months" : @month, "fco_id" => fco_id,
          "status" => "No Training Mapping", "toatl_cc" => 0, "toatl_jj" => 0,
          "map_farmer" => 0, "red_farmer" => 0, "green_farmer" => 0 }
      end
      result.sort_by { |row| [row["fco_id"].to_s, row["status"] == "Red" ? 0 : 1] }
    end
  end

  def rows
    @rows ||= cached_report_data(:rows) { execute("rows") }
  end

  def caption
    "#{all_months? ? 'All Months' : @month} · #{FcoDirectory.name_by_id.fetch(@fco, FcoDirectory.names.to_sentence)}"
  end

  private

  def cached_report_data(kind)
    user = @calculator.send(:current_app_user) || {}
    visible_ids = @calculator.send(:dashboard_visible_vrp_ids).map(&:to_s).sort
    DashboardQueryCache.fetch(
      [
        "cc-jj-work-status", kind, @month.downcase, @fco.downcase, @to_name.downcase,
        @calculator.send(:dashboard_filter_param, :ics, :ics_name).to_s.downcase,
        user.values_at("record_type", "id", "username", "user_type", "role").map(&:to_s),
        Digest::SHA256.hexdigest(visible_ids.join(","))
      ],
      versions: [
        DashboardQueryCache.table_version(TargetMapping),
        DashboardQueryCache.table_version(ModuleRecord, module_slug: "training-form"),
        DashboardQueryCache.table_version(ModuleRecord, module_slug: "new-user"),
        DashboardQueryCache.table_version(ModuleRecord, module_slug: "ics-to-mapping"),
        DashboardQueryCache.table_version(ModuleRecord, module_slug: "office-category-add"),
        DashboardQueryCache.table_version(ModuleRecord, module_slug: "office-mapping-add"),
        DashboardQueryCache.table_version(Afl),
        DashboardQueryCache.table_version(Vrp),
        DashboardQueryCache.table_version(User)
      ]
    ) { yield }
  end

  def all_months?
    @month.blank? || @month.downcase.start_with?("all")
  end

  # Resolve saved JJ labels to current user records. Old target mappings can
  # retain an inactive CC's name, and username/full-name variants can name the
  # same coordinator. Only a currently active account contributes a CC.
  def active_cc_expression(connection, column)
    @active_cc_labels ||= begin
      users = User.order(:id).to_a
      legacy_users = ModuleRecord.where(module_slug: "new-user").order(updated_at: :desc, id: :desc).to_a
      Vrp.where.not(cluster_incharge: [nil, ""]).distinct.pluck(:cluster_incharge).to_h do |label|
        user = matching_cc_account(users, label) { |candidate| [candidate.user_name, candidate.full_name] }
        if user
          name = user.active? ? (user.full_name.presence || user.user_name) : nil
        else
          legacy = matching_cc_account(legacy_users, label) do |record|
            data = record.data
            [data["user_name"], data["name"], [data["first_name"], data["last_name"]].compact_blank.join(" ")]
          end
          name = if legacy && @calculator.send(:active_module_record?, legacy)
            data = legacy.data
            [data["first_name"], data["last_name"]].compact_blank.join(" ").presence || data["name"].presence || data["user_name"]
          end
        end
        [label, name]
      end
    end
    clauses = @active_cc_labels.filter_map do |label, name|
      "WHEN #{connection.quote(label)} THEN #{connection.quote(name)}" if name.present?
    end
    return "NULL::text" if clauses.empty?

    "CASE #{column} #{clauses.join(' ')} ELSE NULL END"
  end

  def matching_cc_account(accounts, label)
    values = @calculator.send(:cluster_label_match_values, label)
    exact = accounts.find do |account|
      yield(account).any? { |name| (values & @calculator.send(:cluster_label_match_values, name)).any? }
    end
    exact || accounts.find do |account|
      yield(account).any? { |name| @calculator.send(:cluster_label_matches?, name, label) }
    end
  end

  def execute(kind)
    sql = Rails.root.join("app/queries/cc_jj_work_status", "#{kind}.sql").read
    connection = ActiveRecord::Base.connection
    fco_ids = FcoDirectory.ids
    selected_fcos = @fco.blank? ? fco_ids : fco_ids & [@fco]
    stored_fco_ids = selected_fcos.flat_map { |id| FcoDirectory.aliases_for(id).grep(/\A\d+\z/) }.uniq
    fcos = selected_fcos.map { |id| connection.quote(id) }.join(", ")
    stored_fcos = stored_fco_ids.map { |id| connection.quote(id) }.join(", ")
    assignment_scope = if @calculator.send(:dashboard_global_view_user?)
      "TRUE"
    else
      ids = @calculator.send(:dashboard_visible_vrp_ids).map { |id| connection.quote(id) }
      ids.empty? ? "FALSE" : "m.vrp_id IN (#{ids.join(', ')})"
    end
    # TO filter: same Condition 1/2 rule as Dashboard Summary -- an ICS TO
    # MAPPING match narrows to that TO's ICS; no mapping yet for this TO
    # leaves both filters below as TRUE, i.e. the full FCO total.
    to_ics_ids = @to_name.present? ? @calculator.send(:dashboard_to_mapped_ics_ids, @fco, @to_name) : nil
    to_ics_quoted = Array(to_ics_ids).map { |id| connection.quote(id) }.join(", ")
    list_to_filter = to_ics_ids.present? ? "LOWER(BTRIM(a.ics_id)) IN (#{to_ics_quoted})" : "TRUE"
    summary_to_filter = to_ics_ids.present? ? "fvm.afl_id IN (SELECT id::text FROM public.afls WHERE LOWER(BTRIM(ics_id)) IN (#{to_ics_quoted}))" : "TRUE"
    replacements = {
      active_cc_label: active_cc_expression(connection, "cluster_incharge"),
      registered_active_cc_label: active_cc_expression(connection, "v.cluster_incharge"),
      assignment_visibility_filter: assignment_scope,
      summary_fco_filter: selected_fcos.empty? ? "FALSE" : "LOWER(TRIM(fvm.fco_id)) IN (#{fcos})",
      list_fco_filter: selected_fcos.empty? ? "FALSE" : "LOWER(TRIM(a.fco_id)) IN (#{stored_fcos})",
      list_to_filter: list_to_filter,
      summary_to_filter: summary_to_filter,
      month_label: connection.quote(all_months? ? "All Months" : @month),
      target_month_filter: all_months? ? "TRUE" : "LOWER(TRIM(t.month_name)) = #{connection.quote(@month.downcase)}",
      entry_month_filter: all_months? ? "TRUE" : "LOWER(TRIM(COALESCE(mr.data::jsonb ->> 'month', ''))) = #{connection.quote(@month.downcase)}"
    }
    sql = sql.gsub(/%\{(\w+)\}/) { replacements.fetch(Regexp.last_match(1).to_sym) }
    sql = @calculator.send(:dashboard_scoped_training_sql, sql)
    connection.select_all(sql).to_a.map do |row|
      if kind == "rows"
        row["vrp_name"] = row["vrp_name"].presence || "Not mapped"
        row["cluster_incharge"] = row["cluster_incharge"].presence || "Not assigned"
      end
      row
    end
  end
end
