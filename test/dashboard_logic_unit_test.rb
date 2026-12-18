# Database-free checks: run with `bin/rails runner test/dashboard_logic_unit_test.rb`.
require "minitest/autorun"
require "ostruct"

class DashboardLogicUnitTest < Minitest::Test
  def test_other_indicator_cards_and_list_respect_to_mapping
    targets = ["hinganghat-ics", "sausar-ics"].each_with_index.map do |ics, index|
      OpenStruct.new(id: index + 1, ics_id: ics, fco_name: "Sausar", month_name: "November",
        main_activity_name: "Inspection", activity_name: "Check", target_quantity: 125)
    end
    [nil, [], ["hinganghat-ics"]].each do |mapped_ics|
      c = controller(month: "November", fcoc: "FCO-C Sausar", to_name: "TO-Hinganghat")
      c.instance_variable_set(:@dashboard_month_filter_value, "November")
      c.define_singleton_method(:dashboard_to_mapped_ics_ids) { |*_| mapped_ics }
      c.define_singleton_method(:dashboard_target_mappings) { targets }
      c.define_singleton_method(:jeevika_jankar_main_activity_settings) { [] }
      c.define_singleton_method(:jeevika_jankar_sub_activity_settings) { |_| [] }
      c.define_singleton_method(:jeevika_jankar_activity_setting_for) { |*_| { main_activity_type: "Other" } }
      c.define_singleton_method(:approved_other_target_achievement_index) { |**_| {} }
      c.define_singleton_method(:vrp_target_completed_quantity) { |*_, **_| 25 }
      c.define_singleton_method(:dashboard_fco_names) { ["Sausar"] }

      rows = c.send(:dashboard_other_mapping_progress_rows)
      assert_equal(mapped_ics.present? ? ["1"] : [], rows.map { |row| row["target_mapping_id"] })
      totals = c.send(:dashboard_other_activity_totals)
      assert_equal(mapped_ics.present? ? 125 : 0, totals[:mapped_farmer])
      assert_equal(mapped_ics.present? ? 25 : 0, totals[:achievement_farmer])
    end
  end

  def test_agronomist_all_months_rolls_up_assigned_fco_and_preserves_monthly_scope
    owned = OpenStruct.new(id: 1, fcoc: "FCO-C Turekela")
    colleague = OpenStruct.new(id: 2, fcoc: "Turekela")
    unrelated = OpenStruct.new(id: 3, fcoc: "FCO-C Sausar")
    original_all = Vrp.method(:all)
    Vrp.define_singleton_method(:all) { [owned, colleague, unrelated] }
    begin
      ["", "all", "September", nil].each do |month|
        filters = month.nil? ? {} : { month: month, fcoc: "FCO-C Sausar" }
        c = controller(filters)
        c.define_singleton_method(:current_app_user) { { "role" => "Agronomist", "user_type" => "user" } }
        c.define_singleton_method(:model_ready?) { |_| true }
        c.define_singleton_method(:dashboard_own_vrps_list) { [owned] }
        c.define_singleton_method(:scoped_jeevika_vrp_visible?) { |vrp| vrp.id == owned.id }
        all_months = ["", "all"].include?(month)
        assert_equal all_months, c.send(:dashboard_agronomist_all_months?)
        assert_equal all_months ? [1, 2] : [1], c.send(:dashboard_visible_vrp_ids)
        assert_equal ["turekela"], c.send(:dashboard_agronomist_all_month_fcos)
        if all_months
          assert_equal "all", c.send(:dashboard_summary_target_params)["month"]
          assert_equal "all", c.send(:dashboard_summary_afl_params)[:month]
          assert_equal "all", c.send(:dashboard_summary_participation_params, status: "red")[:training_month]
        end
      end
      admin = controller(month: "")
      admin.define_singleton_method(:current_app_user) { { "user_type" => "admin", "role" => "Agronomist" } }
      refute admin.send(:dashboard_agronomist_all_months?)
    ensure
      Vrp.define_singleton_method(:all, original_all)
    end
  end

  def test_agronomist_all_month_farmer_scope_includes_unmapped_farmers
    captured = []
    original_where = Afl.method(:where)
    Afl.define_singleton_method(:where) do |*arguments|
      captured << arguments
      OpenStruct.new(to_sql: "authorized farmer scope")
    end
    begin
      ["", "September"].each do |month|
        c = controller(month: month)
        c.define_singleton_method(:current_app_user) { { "role" => "Agronomist", "user_type" => "user" } }
        c.define_singleton_method(:dashboard_vrps) { [OpenStruct.new(fcoc: "Turekela")] }
        c.define_singleton_method(:training_fcoc_filter_values) { |_| ["turekela", "1006"] }
        targets = OpenStruct.new(to_sql: "SELECT afl_ids FROM authorized_targets")
        targets.define_singleton_method(:select) { |_| self }
        c.define_singleton_method(:dashboard_visible_target_scope) { targets }
        c.send(:dashboard_user_visible_farmer_scope)
        sql, binds = captured.last
        if month.blank?
          assert_includes sql, "fco_id"
          assert_equal ["turekela", "1006"], binds[:values]
          refute_includes sql, "authorized_targets"
        else
          assert_includes sql, "authorized_targets"
        end
      end
    ensure
      Afl.define_singleton_method(:where, original_where)
    end
  end

  def test_all_month_participation_lists_keep_user_scope_without_august_fallback
    %w[FCOC CC Agronomist admin].each do |role|
      [nil, "September"].each do |month|
        c = controller(month: month.to_s)
        c.define_singleton_method(:current_app_user) { { "role" => role, "user_type" => role == "admin" ? "admin" : "user" } }
        c.define_singleton_method(:training_fcoc_ids_from_param) { |_| ["1004"] }
        c.define_singleton_method(:dashboard_visible_target_scope) { OpenStruct.new(to_sql: "SELECT * FROM target_mappings WHERE vrp_id = 987654") }
        c.define_singleton_method(:dashboard_visible_farmer_scope) { OpenStruct.new(to_sql: "SELECT * FROM afls WHERE id = 987654") }
        c.define_singleton_method(:selected_participation_sql_week) { nil }
        sql_queries = []
        connection = ActiveRecord::Base.connection
        original_sanitize = ActiveRecord::Base.method(:sanitize_sql_array)
        ActiveRecord::Base.define_singleton_method(:sanitize_sql_array) do |statement|
          sql, binds = statement
          sql.gsub(/(?<!:):([a-z_]+)/) do
            Array(binds.fetch(Regexp.last_match(1).to_sym)).map { |value| "'#{value}'" }.join(", ")
          end
        end
        original_exec_query = connection.method(:exec_query)
        connection.define_singleton_method(:exec_query) { |sql| sql_queries << sql; [] }
        begin
          c.send(:compute_farmer_training_mapped_farmer_count_and_popups, month_name: month, fcoc_name: "Sausar")
          %w[unique no_activity no_training_mapping training_mapped_no_entry red green yellow].each do |status|
            c.send(:farmer_training_participation_rows_from_sql, status, month_name: month, fcoc_name: "Sausar")
          end
        ensure
          connection.define_singleton_method(:exec_query, original_exec_query)
          ActiveRecord::Base.define_singleton_method(:sanitize_sql_array, original_sanitize)
        end
        assert_equal 8, sql_queries.size, role
        sql_queries.each do |sql|
          assert_includes sql, "987654", role unless role == "admin"
          refute_includes sql, "%{", role
          # Admin used to be left out of All Months here, so its Mapped Farmer
          # card stayed pinned to the literal August fallback while Pending
          # beside it counted every month. All Months is all months for every
          # role now -- which is what this test's own name asks for.
          refute_match(/month.*= 'august'/i, sql, role)
          if month.nil?
            refute_match(/(?:month_name|->> 'month')\s*\)?\s*= /, sql, role)
          else
            assert_includes sql, "'september'", role
          end
        end
      end
    end
  end

  def test_other_target_lookup_keeps_aliases_order_and_scope_changes
    c = controller
    first = OpenStruct.new(id: 1, vrp_id: 7, month_name: " August ", vrp: OpenStruct.new(name: "JJ Name", user_name: "jj-login"))
    second = OpenStruct.new(id: 2, vrp_id: 7, month_name: "August", vrp: first.vrp)
    july = OpenStruct.new(id: 3, vrp_id: 7, month_name: "July", vrp: first.vrp)
    c.instance_variable_set(:@other_target_candidate_targets, [first, second, july])
    %w[7 jj-login].push("jj name").each do |identity|
      assert_equal [first, second], c.send(:other_target_candidates_for_match, identity, "august")
    end
    assert_equal [july], c.send(:other_target_candidates_for_match, "7", "july")
    c.instance_variable_set(:@other_target_candidate_targets, [second])
    assert_equal [second], c.send(:other_target_candidates_for_match, "7", "august")
  end

  def test_blank_assignment_group_does_not_load_global_dashboard_targets
    c = controller
    c.define_singleton_method(:dashboard_target_mappings) { raise "unnecessary global target load" }
    c.define_singleton_method(:dashboard_target_assignment_signature) { |_| ["signature"] }
    target = OpenStruct.new(mapping_group_key: "", main_activity_name: "Training", activity_name: "Soil")
    assert_equal ["signature", "training", "soil"], c.send(:dashboard_target_assignment_key, target)
  end

  def test_widget_cache_reuses_summary_but_keeps_filters_and_users_isolated
    build = lambda do |query, user_id = "1", version = "v1"|
      c = Api::V1::JeevikaJankarDashboardController.new
      request = ActionDispatch::TestRequest.create
      request.set_header("QUERY_STRING", query)
      c.request = request
      c.define_singleton_method(:current_api_user_payload) { { "id" => user_id, "user_type" => "admin" } }
      c.define_singleton_method(:cache_table_version) { |_| version }
      c.define_singleton_method(:cache_module_records_version) { |_| version }
      c
    end
    first = build.call("month=July&widget=mapped_farmer")
    second = build.call("widget=total_mapped_sub_activities&month=July")
    key = first.send(:admin_dashboard_cache_key, "summary")
    assert_equal key, second.send(:admin_dashboard_cache_key, "summary")
    refute_equal key, build.call("month=August").send(:admin_dashboard_cache_key, "summary")
    refute_equal key, build.call("month=July", "2").send(:admin_dashboard_cache_key, "summary")
    refute_equal key, build.call("month=July", "1", "v2").send(:admin_dashboard_cache_key, "summary")
    original_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    calls = 0
    [first, second].each do |c|
      assert_equal({ count: 42 }, c.send(:cache_admin_dashboard_payload, "summary") { calls += 1; { count: 42 } })
    end
    assert_equal 1, calls
  ensure
    Rails.cache = original_cache if original_cache
  end

  def controller(params = {})
    instance = ModulesController.new
    instance.params = ActionController::Parameters.new(params)
    instance
  end

  def test_sub_activities_follow_month_and_ics
    c = controller(month: "July", ics: "ICS A")
    targets = [
      OpenStruct.new(month_name: "July", activity_name: "July Training", ics_name: "ICS A"),
      OpenStruct.new(month_name: "August", activity_name: "August Training", ics_name: "ICS A"),
      OpenStruct.new(month_name: "July", activity_name: "Other ICS Training", ics_name: "ICS B")
    ]
    assert_equal ["July Training"], c.send(:dashboard_filter_sub_activity_options, targets)
    c = controller(month: "August", ics: "ICS A")
    assert_equal ["August Training"], c.send(:dashboard_filter_sub_activity_options, targets)
    c = controller(month: "", ics: "ICS A")
    assert_equal ["August Training", "July Training"], c.send(:dashboard_filter_sub_activity_options, targets)
  end

  # The "Main Major Work Indicator - Other" box totals the saved Other Target
  # entries, not just the target mappings -- see dashboard_other_target_entry_rows.
  def test_other_activity_totals_sum_saved_other_target_entries
    c = controller
    # Isolates the standalone-entry path this test is about: no real
    # target_mappings means dashboard_other_mapping_progress_rows' own
    # target_mapping-linked half contributes nothing here.
    c.define_singleton_method(:dashboard_target_mappings) { [] }
    entries = [
      { "main_activity" => "Other", "fco_name" => "FCO-C Sausar", "target" => 40, "achievement" => 30 },
      { "main_activity" => "Other", "fco_name" => "FCO-C Turekela", "target" => 20, "achievement" => 20 }
    ]
    c.define_singleton_method(:dashboard_other_target_entry_rows) { entries }
    totals = c.send(:dashboard_other_activity_totals)
    assert_equal 60, totals[:mapped_farmer]
    assert_equal 50, totals[:achievement_farmer]
    assert_equal 10, totals[:pending_farmer]
    assert_equal 83.33, totals[:achieved]
    assert_equal 1, totals[:main_major_work_indicator]

    c.define_singleton_method(:dashboard_other_target_entry_rows) { [] }
    assert_equal 0, c.send(:dashboard_other_activity_totals)[:main_major_work_indicator]
  end

  def test_completed_payments_are_not_limited_by_jj_assignment
    c = controller
    c.define_singleton_method(:admin_dashboard_user?) { false }
    assert c.send(:jeevika_completed_payment_item_visible?, { "jeevika_jankar_id" => "12" })
    assert c.send(:jeevika_completed_payment_item_visible?, { "jeevika_jankar_id" => "13" })
    refute c.send(:jeevika_completed_payment_item_visible?, {})
  end

  def test_bill_list_batches_each_month_and_preserves_process_summary
    c = controller
    calls = []
    c.instance_variable_set(:@jeevika_jankar_target_summary, { original: true })
    c.define_singleton_method(:jeevika_jankar_bill_rows) do |vrp_id:, month_name:, totals_only:|
      raise "Bill list should only load totals" unless totals_only
      calls << [vrp_id, month_name]
      @jeevika_jankar_target_summary = vrp_id.split(",").to_h do |id|
        [id, { month_name.downcase => { target: id.to_i, achievement: 1 } }]
      end
    end
    bills = [["12", "July"], ["13", "July"], ["12", "August"]].map do |id, month|
      OpenStruct.new(data: { "select_vrp" => id, "bill_month" => month })
    end
    c.send(:preload_jeevika_bill_process_totals, bills)
    assert_equal [["12,13", "July"], ["12", "August"]], calls
    assert_equal 13, c.send(:jeevika_jankar_bill_total_target, bills[1])
    assert_equal 1, c.send(:jeevika_jankar_bill_total_achievement, bills[2])
    assert_equal({ original: true }, c.instance_variable_get(:@jeevika_jankar_target_summary))
    refute c.instance_variable_get(:@bill_list_batch_totals)
  end

  def test_monthly_counts_skip_unused_training_record_loading
    c = controller
    c.define_singleton_method(:training_participation_targets_for_dashboard) { |**_| [] }
    c.define_singleton_method(:training_participation_dashboard_counts_from_sql) { |**_| { total: 7 } }
    c.define_singleton_method(:dashboard_training_participation_records) { |**_| raise "Unused training records loaded" }
    assert_equal({ total: 7 }, c.send(:training_participation_dashboard_counts_uncached, month_name: "July", fcoc_name: nil))
  end

  def capture_sql_for(c)
    sql_queries = []
    connection = ActiveRecord::Base.connection
    original_sanitize = ActiveRecord::Base.method(:sanitize_sql_array)
    ActiveRecord::Base.define_singleton_method(:sanitize_sql_array) do |statement|
      sql, binds = statement
      sql.gsub(/(?<!:):([a-z_]+)/) do
        Array(binds.fetch(Regexp.last_match(1).to_sym)).map { |value| "'#{value}'" }.join(", ")
      end
    end
    original_exec_query = connection.method(:exec_query)
    connection.define_singleton_method(:exec_query) { |sql| sql_queries << sql; [] }
    yield c
    sql_queries
  ensure
    connection.define_singleton_method(:exec_query, original_exec_query)
    ActiveRecord::Base.define_singleton_method(:sanitize_sql_array, original_sanitize)
  end

  def turekela_sql_controller(month)
    c = controller(month: month)
    c.define_singleton_method(:current_app_user) { { "role" => "admin", "user_type" => "admin" } }
    c.define_singleton_method(:training_fcoc_ids_from_param) { |_| ["1006"] }
    c.define_singleton_method(:dashboard_visible_target_scope) { OpenStruct.new(to_sql: "SELECT * FROM target_mappings") }
    c.define_singleton_method(:dashboard_visible_farmer_scope) { OpenStruct.new(to_sql: "SELECT * FROM afls") }
    c.define_singleton_method(:selected_participation_sql_week) { nil }
    c
  end

  # Reported: the farmer master already in production is the December-onward
  # baseline (hand-set to status 0); a separate upload specifically for the
  # November-or-before period carries status 1, matched back onto existing
  # rows by their own ID -- and only Turekela has this split, so every
  # afl-scoped dashboard query has to carry the right guard for whichever
  # month is selected. This test sits at the SQL layer precisely because the
  # dev database doesn't have real monthly AFL data to exercise this end to
  # end.
  def test_turekela_status_filter_expects_1_through_november
    c = turekela_sql_controller("November")
    sql_queries = capture_sql_for(c) do
      c.send(:compute_farmer_training_mapped_farmer_count_and_popups, month_name: "November", fcoc_name: "Turekela")
      c.send(:farmer_training_attendance_counts_by_fco, month_name: "November", fcoc_name: "Turekela")
    end

    assert_operator sql_queries.size, :>, 0
    sql_queries.each do |sql|
      assert_includes sql, "fco_id <> '1006'"
      assert_includes sql, "status = '1'"
      refute_includes sql, "%{"
    end
  end

  def test_turekela_status_filter_switches_to_0_from_december
    c = turekela_sql_controller("December")
    sql_queries = capture_sql_for(c) do
      c.send(:compute_farmer_training_mapped_farmer_count_and_popups, month_name: "December", fcoc_name: "Turekela")
      c.send(:farmer_training_attendance_counts_by_fco, month_name: "December", fcoc_name: "Turekela")
    end

    assert_operator sql_queries.size, :>, 0
    sql_queries.each do |sql|
      assert_includes sql, "fco_id <> '1006'"
      assert_includes sql, "status = '0'"
      refute_includes sql, "%{"
    end
  end

  # No month selected ("All Months") -- there is no month to compare against,
  # so neither query should mention afl status at all.
  def test_turekela_status_filter_is_absent_for_all_months
    c = turekela_sql_controller("")
    sql_queries = capture_sql_for(c) do
      c.send(:compute_farmer_training_mapped_farmer_count_and_popups, month_name: nil, fcoc_name: "Turekela")
    end

    assert_operator sql_queries.size, :>, 0
    sql_queries.each { |sql| refute_match(/a\.status/i, sql) }
  end
end
