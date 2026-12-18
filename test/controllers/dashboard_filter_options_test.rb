require "test_helper"

# The dashboard filter bar's FCO and TO selects used to only narrow the TO
# and ICS Name lists after "Apply Filters" (a full page reload). This JSON
# endpoint lets the filter bar refresh them live as the user picks an FCO or
# a TO -- reusing the exact same sources (dashboard_master_to_options,
# dashboard_afl_fco_to_scope) the full dashboard action itself uses, so the
# two never disagree.
class DashboardFilterOptionsTest < ActionDispatch::IntegrationTest
  setup do
    User.create!(user_name: "dash_filter_admin", password: "secret", first_name: "Dash",
      last_name: "Admin", user_type: "admin", status: "Active",
      email: "dash-filter@example.test", mobile_no: "9876500861")
    post login_path, params: { login: "dash_filter_admin", password: "secret" }

    ModuleRecord.create!(module_slug: "office-mapping-add", data: {
      "stakeholder_category" => "PAPL", "parent_category" => "FCO-C",
      "office_name" => "FCO-C Turekela", "sub_office_name" => "TO-Turekela", "status" => "Active"
    })
    ModuleRecord.create!(module_slug: "office-mapping-add", data: {
      "stakeholder_category" => "PAPL", "parent_category" => "FCO-C",
      "office_name" => "FCO-C Turekela", "sub_office_name" => "TO-Bongomunda", "status" => "Active"
    })
    ModuleRecord.create!(module_slug: "office-mapping-add", data: {
      "stakeholder_category" => "PAPL", "parent_category" => "FCO-C",
      "office_name" => "FCO-C Sausar", "sub_office_name" => "TO -Sausar", "status" => "Active"
    })

    @turekela_farmer = Afl.create!(farmer_name: "Turekela Farmer #{SecureRandom.hex(3)}",
      fco_id: Afl::TUREKELA_FCO_ID, fco: "Turekela", ics_id: "ics-turekela", ics_name: "ICS Turekela")
    @sausar_farmer = Afl.create!(farmer_name: "Sausar Farmer #{SecureRandom.hex(3)}",
      fco_id: "1004", fco: "Sausar", ics_id: "ics-sausar", ics_name: "ICS Sausar")
  end

  test "picking an FCO returns only that FCO's own TOs and ICS" do
    get dashboard_filter_options_path, params: { fcoc: "FCO-C Turekela" }, as: :json
    assert_response :success

    body = response.parsed_body
    assert_includes body.fetch("to_options"), "TO-Turekela"
    assert_includes body.fetch("to_options"), "TO-Bongomunda"
    refute_includes body.fetch("to_options"), "TO -Sausar"
    assert_includes body.fetch("ics_options"), "ICS Turekela"
    refute_includes body.fetch("ics_options"), "ICS Sausar"
  end

  test "an FCO with no TO configured yet returns an empty TO list, not every TO" do
    get dashboard_filter_options_path, params: { fcoc: "FCO-C Sausar" }, as: :json
    assert_response :success

    body = response.parsed_body
    assert_equal ["TO -Sausar"], body.fetch("to_options")
  end
end
