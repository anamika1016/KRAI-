require "test_helper"

# TEMP, Dashboard Summary only (2026-12-19, explicit request): the Total
# ICS/Villages/Farmer Count cards (and their "View List" drill-down) must
# show only status "0" Turekela farmers, for every month -- status "1" is
# disabled here for now. Every other feature (Target Mapping Master's farmer
# picker, Farmer Training Participation, etc. -- anything still calling
# Afl.turekela_filtered directly) must keep the normal dynamic Nov=1/Dec=0
# split untouched. Delete this file when the temporary override in
# dashboard_total_afl_farmer_scope / AflsController#apply_afl_filters is
# reverted.
class DashboardSummaryTurekelaStatusZeroOnlyTest < ActionDispatch::IntegrationTest
  setup do
    User.create!(user_name: "summary_status_zero_admin", password: "secret", first_name: "Summary",
      last_name: "Admin", user_type: "admin", status: "Active",
      email: "summary-status-zero@example.test", mobile_no: "9876500881")
    post login_path, params: { login: "summary_status_zero_admin", password: "secret" }

    # created_at is set well before any month's historical cutoff
    # (dashboard_total_afl_farmer_scope's unrelated created_at < month_cutoff
    # rule for non-Turekela-only selections) so these fixtures aren't
    # accidentally excluded by that separate mechanism in the "All FCO" test
    # below -- only the status filter is under test here.
    @december_baseline = Afl.create!(farmer_name: "December Baseline Farmer", fco_id: Afl::TUREKELA_FCO_ID,
      ics_id: "ics-turekela-zero", ics_name: "ICS Turekela Zero", village_id: "village-turekela-zero",
      village_name: "Village Turekela Zero", status: "0", created_at: Date.new(2026, 1, 15), tracenet_no: SecureRandom.hex(4))
    @november_batch = Afl.create!(farmer_name: "November Batch Farmer", fco_id: Afl::TUREKELA_FCO_ID,
      ics_id: "ics-turekela-one", ics_name: "ICS Turekela One", village_id: "village-turekela-one",
      village_name: "Village Turekela One", status: "1", created_at: Date.new(2026, 1, 15), tracenet_no: SecureRandom.hex(4))
  end

  test "the Dashboard Summary card's Total Farmer Count shows only status 0, for any month" do
    %w[November December All].each do |month|
      get dashboard_path, params: { month: month, fcoc: "FCO-C Turekela" }
      assert_response :success
      count = @controller.send(:dashboard_total_afl_farmer_scope).count
      assert_equal 1, count, "#{month}: only the status=0 farmer should count"
    end
  end

  test "the card's View List (summary_mode) shows only the status 0 farmer, for any month" do
    %w[November December].each do |month|
      get afls_path, params: { fcoc: "FCO-C Turekela", month: month, summary_mode: "farmer" }
      assert_response :success
      names = @controller.instance_variable_get(:@afls).map { |row| row[:farmer_name] || row["farmer_name"] }
      assert_includes names, @december_baseline.farmer_name
      refute_includes names, @november_batch.farmer_name
    end
  end

  test "the card excludes status 1 even when All FCO is selected, not just when Turekela alone is picked" do
    sausar = Afl.create!(farmer_name: "Sausar Farmer", fco_id: "1004", tracenet_no: SecureRandom.hex(4),
      created_at: Date.new(2026, 1, 15))

    %w[November December All].each do |month|
      get dashboard_path, params: { month: month, fcoc: "All FCO" }
      assert_response :success
      ids = @controller.send(:dashboard_total_afl_farmer_scope).pluck(:id)
      assert_includes ids, @december_baseline.id, "#{month}: status=0 Turekela row must still count"
      assert_includes ids, sausar.id, "#{month}: other FCOs must be unaffected"
      refute_includes ids, @november_batch.id, "#{month}: status=1 Turekela row must not count under All FCO either"
    end
  end

  test "a non-Turekela FCO's View List is unaffected" do
    sausar = Afl.create!(farmer_name: "Sausar Farmer", fco_id: "1004", tracenet_no: SecureRandom.hex(4))

    get afls_path, params: { fcoc: "FCO-C Sausar", summary_mode: "farmer" }
    assert_response :success
    names = @controller.instance_variable_get(:@afls).map { |row| row[:farmer_name] || row["farmer_name"] }
    assert_includes names, sausar.farmer_name
  end

  test "Afl.turekela_filtered itself (Target Mapping Master, Farmer Training, etc.) is untouched" do
    assert_equal "1", Afl.turekela_expected_status("November")
    assert_equal "0", Afl.turekela_expected_status("December")

    november_ids = Afl.turekela_filtered("November").where(id: [@december_baseline.id, @november_batch.id]).pluck(:id)
    assert_equal [@november_batch.id], november_ids

    december_ids = Afl.turekela_filtered("December").where(id: [@december_baseline.id, @november_batch.id]).pluck(:id)
    assert_equal [@december_baseline.id], december_ids
  end
end
