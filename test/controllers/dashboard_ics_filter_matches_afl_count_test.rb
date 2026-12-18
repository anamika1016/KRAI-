require "test_helper"

# Reported: Total ICS Count said 10, but the ICS Name dropdown (and, after a
# month change, the count) only ever offered 9/8. The dropdown was built from
# Target Mapping rows while the card counted distinct ICS straight from the
# AFL farmer master -- an ICS with farmers uploaded but no activity mapped
# yet (or the reverse) showed up in one and not the other. Both now read the
# same dashboard_afl_fco_to_scope.
class DashboardIcsFilterMatchesAflCountTest < ActionDispatch::IntegrationTest
  setup do
    User.create!(user_name: "ics_filter_admin", password: "secret", first_name: "ICS",
      last_name: "Admin", user_type: "admin", status: "Active",
      email: "ics-filter@example.test", mobile_no: "9876500851")
    post login_path, params: { login: "ics_filter_admin", password: "secret" }
  end

  def afl(ics_name:, ics_id:)
    Afl.create!(farmer_name: "Farmer #{SecureRandom.hex(3)}", tracenet_no: SecureRandom.hex(6),
      fco_id: "1004", fco: "Sausar", ics_id: ics_id, ics_name: ics_name,
      village_id: "v-#{ics_id}", village_name: "Village #{ics_id}")
  end

  test "an ICS with farmers but no target mapping yet appears in both the card and the dropdown" do
    afl(ics_name: "Mapped ICS", ics_id: "mapped-ics")
    afl(ics_name: "Unmapped ICS", ics_id: "unmapped-ics")

    get dashboard_path, params: { fcoc: "FCO-C Sausar" }
    assert_response :success

    ics_count = @controller.send(:dashboard_total_afl_ics_count)
    assert_equal 2, ics_count, "both ICS have farmers, Target Mapping or not"

    options = @controller.instance_variable_get(:@filter_ics_options)
    assert_includes options, "Mapped ICS"
    assert_includes options, "Unmapped ICS"
    assert_equal ics_count, options.size, "the dropdown must list exactly as many ICS as the card counts"
  end
end
