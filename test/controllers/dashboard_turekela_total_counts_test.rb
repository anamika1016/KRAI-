require "test_helper"

# Reported: Admin Dashboard, FCO-C Turekela, Month = November -- Total Farmer
# Count (and the ICS/Village counts built on the same scope) read 0 even
# though the November status-batch had just been uploaded. dashboard_total_
# afl_farmer_scope has its own, separate "created before the end of the
# selected month" cutoff on afls.created_at -- unrelated to Afl.status -- and
# a status-batch upload is, by design, created today regardless of which
# month its data is tagged for. That cutoff is right for every other FCO (no
# status split exists there), so it only needs to step aside for Turekela.
class DashboardTurekelaTotalCountsTest < ActiveSupport::TestCase
  def controller_for(month, fcoc)
    c = ModulesController.new
    c.request = ActionDispatch::TestRequest.create
    c.params = ActionController::Parameters.new(month: month, fcoc: fcoc)
    c.define_singleton_method(:current_app_user) { { "user_type" => "Admin", "role" => "Admin", "name" => "Admin", "username" => "admin" } }
    c.instance_variable_set(:@dashboard_month_filter_value, month)
    c.instance_variable_set(:@dashboard_fcoc_filter_value, fcoc)
    c
  end

  # TEMP, Dashboard Summary cards only (2026-12-19, explicit request): status
  # "1" is disabled here for now -- every month shows the status "0" row only.
  # When the dynamic Nov=1/Dec=0 split is restored in dashboard_total_afl_
  # farmer_scope, restore this test's original assertions (November -> the
  # status=1 row, December -> the status=0 row) too.
  test "a Turekela status-batch row uploaded today still counts for the month its Status tags it for" do
    december_baseline = Afl.create!(farmer_name: "December Baseline", fco_id: Afl::TUREKELA_FCO_ID,
      ics_id: "ics-turekela-a", village_id: "village-turekela-a", status: "0", created_at: Time.current)
    november_batch = Afl.create!(farmer_name: "November Batch", fco_id: Afl::TUREKELA_FCO_ID,
      ics_id: "ics-turekela-b", village_id: "village-turekela-b", status: "1", created_at: Time.current)

    november_count = controller_for("November", "FCO-C Turekela").send(:dashboard_total_afl_farmer_scope).count
    december_count = controller_for("December", "FCO-C Turekela").send(:dashboard_total_afl_farmer_scope).count

    assert_equal 1, november_count, "status 1 is temporarily disabled -- November must also show only the status=0 row"
    assert_equal 1, december_count, "December must count the status=0 row"
  end

  test "a non-Turekela FCO keeps the created_at historical cutoff unchanged" do
    old_sausar = Afl.create!(farmer_name: "Old Sausar", fco_id: "1004", status: "0",
      created_at: Date.new(2026, 7, 1))
    just_uploaded_sausar = Afl.create!(farmer_name: "Just Uploaded Sausar", fco_id: "1004", status: "0",
      created_at: Time.current)

    travel_to Date.new(2026, 12, 18) do
      november_count = controller_for("November", "FCO-C Sausar").send(:dashboard_total_afl_farmer_scope).count
      assert_equal 1, november_count, "a farmer created in December must stay out of November's historical total"
      assert_equal old_sausar.id, controller_for("November", "FCO-C Sausar").send(:dashboard_total_afl_farmer_scope).first.id
    end
  end
end
