require "test_helper"

# Reported: the "Other Target List" page shows real entries for September,
# October, November (FCO-C Sausar), but the dashboard's "Main Major Work
# Indicator - Other" box reads 0 no matter which month is selected. These
# entries are the standalone kind -- saved directly against a Jeevika Jankar,
# never raised against a row in Target Mapping Master -- so they only ever
# reach the box through dashboard_standalone_other_target_rows.
class DashboardOtherTargetBoxMonthTest < ActionDispatch::IntegrationTest
  setup do
    User.create!(user_name: "other_target_box_admin", password: "secret", first_name: "Other",
      last_name: "Admin", user_type: "admin", status: "Active",
      email: "other-target-box@example.test", mobile_no: "9876500871")
    post login_path, params: { login: "other_target_box_admin", password: "secret" }
  end

  def other_target_entry(month:, main_activity:, target:, achievement:)
    ModuleRecord.create!(module_slug: "other-target", data: {
      "jeevika_jankar_name" => "Aanjana Uikey", "fcoc_name" => "FCO-C Sausar", "month" => month,
      "main_activity" => main_activity, "sub_activity" => "Internal Inspection Document",
      "target" => target.to_s, "achievement" => achievement.to_s
    })
  end

  test "the box sums standalone Other Target entries for the selected month, not just TargetMapping-linked ones" do
    other_target_entry(month: "September", main_activity: "Internal Inspection", target: 10, achievement: 5)
    other_target_entry(month: "October", main_activity: "Internal Inspection", target: 8, achievement: 8)
    other_target_entry(month: "November", main_activity: "External Audit", target: 6, achievement: 3)

    get dashboard_path, params: { month: "November", fcoc: "All FCO", to_name: "All TO" }
    assert_response :success
    totals = @controller.instance_variable_get(:@dashboard_other_activity_totals)
    assert_equal 6, totals[:mapped_farmer], "only November's entry should count toward the box"
    assert_equal 3, totals[:achievement_farmer]

    get dashboard_path, params: { month: "October", fcoc: "All FCO", to_name: "All TO" }
    assert_response :success
    totals = @controller.instance_variable_get(:@dashboard_other_activity_totals)
    assert_equal 8, totals[:mapped_farmer], "October's own entry should count when October is selected"
    assert_equal 8, totals[:achievement_farmer]
  end

  test "the box also counts entries saved with only the real form's 'department' key, not 'fco_name'/'fcoc_name'" do
    # The "Other Target" form's FCO field is actually labelled "Department" --
    # module_field_aliases["FCO Name"] = [fco_name, trainee_department,
    # department, fcoc_name], and this is what real saved entries carry.
    ModuleRecord.create!(module_slug: "other-target", data: {
      "jeevika_jankar_name" => "Aanjana Uikey", "department" => "FCO-C Sausar", "month" => "November",
      "main_activity" => "External Audit", "sub_activity" => "Internal Inspection Document",
      "target" => "6", "achievement" => "3"
    })

    get dashboard_path, params: { month: "November", fcoc: "All FCO", to_name: "All TO" }
    assert_response :success
    totals = @controller.instance_variable_get(:@dashboard_other_activity_totals)
    assert_equal 6, totals[:mapped_farmer]
    assert_equal 3, totals[:achievement_farmer]
  end

  test "a rejected/pending Other Target entry is excluded from the box, same as the approval rule elsewhere" do
    other_target_entry(month: "November", main_activity: "External Audit", target: 6, achievement: 3)
    ModuleRecord.create!(module_slug: "other-target", data: {
      "jeevika_jankar_name" => "Ajay Parteti", "fcoc_name" => "FCO-C Sausar", "month" => "November",
      "main_activity" => "External Audit", "sub_activity" => "Internal Inspection Document",
      "target" => "100", "achievement" => "100", "approval_status" => "Rejected"
    })

    get dashboard_path, params: { month: "November", fcoc: "All FCO", to_name: "All TO" }
    assert_response :success
    totals = @controller.instance_variable_get(:@dashboard_other_activity_totals)
    assert_equal 6, totals[:mapped_farmer], "the rejected entry's 100 must not be counted"
  end
end
