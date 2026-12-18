require "test_helper"

# Turekela only: the farmer master already in production is the
# December-onward baseline (hand-set to status "0"); a separate upload
# specifically for the November-or-before period carries status "1". The
# farmer picker in Target Mapping Master has to honour the same split so a CC
# mapping a December target doesn't see (or accidentally pick) November's
# farmers, and vice versa. Every other FCO is untouched -- see
# Afl.turekela_filtered.
class TargetMappingTurekelaStatusFilterTest < ActionDispatch::IntegrationTest
  setup do
    User.create!(user_name: "tm_turekela_admin", password: "secret", first_name: "TM",
      last_name: "Admin", user_type: "admin", status: "Active",
      email: "tm-turekela@example.test", mobile_no: "9876500841")
    post login_path, params: { login: "tm_turekela_admin", password: "secret" }

    @vrp = Vrp.create!(name: "Turekela Filter JJ", father_husband_name: "Father", gender: :male,
      date_of_birth: Date.new(1990, 1, 1), date_of_joining: Date.current, aadhar_no: "123456780022",
      account_no: "1234567891", bank_name: "Bank", branch: "Branch", ifsc_code: "TEST0123456",
      address: "Address", mobile_no: "9876540022", email: "turekela_filter_jj@example.com",
      experience_in_years: 1, office_detail_id: 0, to_office_detail_id: 0, vrp_type_ids: [1],
      gram_panchayat_ids: [1], village_ids: [1], user_name: "turekela_filter_jj", password: "secret",
      fcoc: "FCO-C Turekela", status: 55, is_active: true)
  end

  def farmers_for(fco_id:, month_name:)
    get vrp_mappings_target_mappings_path, params: {
      vrp_id: @vrp.id, fco_id: fco_id, ics_id: "ics-turekela||ICS Turekela",
      village_id: "v-turekela||Village Turekela", month_name: month_name
    }, as: :json
    assert_response :success
    response.parsed_body.fetch("farmers").map { |row| row["farmer_name"] }
  end

  def afl(fco_id:, status:, name:)
    Afl.create!(farmer_name: name, tracenet_no: SecureRandom.hex(6), fco_id: fco_id,
      ics_id: "ics-turekela", ics_name: "ICS Turekela", village_id: "v-turekela",
      village_name: "Village Turekela", status: status)
  end

  test "Turekela farmer picker shows status 1 for November and status 0 for December" do
    december_baseline = afl(fco_id: Afl::TUREKELA_FCO_ID, status: "0", name: "December Baseline Farmer")
    november_batch = afl(fco_id: Afl::TUREKELA_FCO_ID, status: "1", name: "November Batch Farmer")

    november = farmers_for(fco_id: "1006||Turekela", month_name: "November")
    assert_includes november, november_batch.farmer_name
    refute_includes november, december_baseline.farmer_name

    december = farmers_for(fco_id: "1006||Turekela", month_name: "December")
    assert_includes december, december_baseline.farmer_name
    refute_includes december, november_batch.farmer_name
  end

  test "a non-Turekela FCO ignores status entirely" do
    sausar_old = afl(fco_id: "1004", status: "0", name: "Sausar Old Farmer")
    sausar_new = afl(fco_id: "1004", status: "1", name: "Sausar New Farmer")

    november = farmers_for(fco_id: "1004||Sausar", month_name: "November")
    assert_includes november, sausar_old.farmer_name
    assert_includes november, sausar_new.farmer_name

    december = farmers_for(fco_id: "1004||Sausar", month_name: "December")
    assert_includes december, sausar_old.farmer_name
    assert_includes december, sausar_new.farmer_name
  end
end
