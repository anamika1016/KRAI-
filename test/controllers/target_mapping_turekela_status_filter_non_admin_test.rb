require "test_helper"

# The farmer-picker's Turekela month/status split (see Afl.turekela_filtered)
# is wired into TargetMappingsController#vrp_mappings, the single JSON
# endpoint the Target Mapping Master form calls regardless of who's logged
# in -- there's no separate code path for a Cluster Incharge or an Agronomist.
# This confirms that holds for both, not just for an admin login.
class TargetMappingTurekelaStatusFilterNonAdminTest < ActionDispatch::IntegrationTest
  def afl(status:, name:)
    Afl.create!(farmer_name: name, tracenet_no: SecureRandom.hex(6), fco_id: Afl::TUREKELA_FCO_ID,
      ics_id: "ics-turekela", ics_name: "ICS Turekela", village_id: "v-turekela",
      village_name: "Village Turekela", status: status)
  end

  def farmers_for(vrp_id:, month_name:)
    get vrp_mappings_target_mappings_path, params: {
      vrp_id: vrp_id, fco_id: "1006||Turekela", ics_id: "ics-turekela||ICS Turekela",
      village_id: "v-turekela||Village Turekela", month_name: month_name
    }, as: :json
    assert_response :success
    response.parsed_body.fetch("farmers").map { |row| row["farmer_name"] }
  end

  test "a Cluster Incharge login sees the same Nov/Dec status split as an admin" do
    cc = User.create!(user_name: "cc_turekela_#{SecureRandom.hex(4)}", password: "secret",
      first_name: "CC", last_name: "Turekela", role: "Cluster Incharge", status: "Active",
      email: "cc-turekela-#{SecureRandom.hex(4)}@example.test", mobile_no: "98765#{rand(10000..99999)}")
    post login_path, params: { login: cc.user_name, password: "secret" }
    assert_response :redirect

    vrp = Vrp.create!(name: "CC Turekela JJ", father_husband_name: "Father", gender: :male,
      date_of_birth: Date.new(1990, 1, 1), date_of_joining: Date.current, aadhar_no: "123456780033",
      account_no: "1234567892", bank_name: "Bank", branch: "Branch", ifsc_code: "TEST0123456",
      address: "Address", mobile_no: "9876540033", email: "cc_turekela_jj@example.com",
      experience_in_years: 1, office_detail_id: 0, to_office_detail_id: 0, vrp_type_ids: [1],
      gram_panchayat_ids: [1], village_ids: [1], user_name: "cc_turekela_jj", password: "secret",
      fcoc: "FCO-C Turekela", status: 55, is_active: true, created_by_id: cc.id,
      cluster_incharge: cc.full_name)

    december_baseline = afl(status: "0", name: "CC December Baseline Farmer")
    november_batch = afl(status: "1", name: "CC November Batch Farmer")

    november = farmers_for(vrp_id: vrp.id, month_name: "November")
    assert_includes november, november_batch.farmer_name
    refute_includes november, december_baseline.farmer_name

    december = farmers_for(vrp_id: vrp.id, month_name: "December")
    assert_includes december, december_baseline.farmer_name
    refute_includes december, november_batch.farmer_name
  end

  test "an Agronomist login sees the same Nov/Dec status split as an admin" do
    agronomist = User.create!(user_name: "agro_turekela_#{SecureRandom.hex(4)}", password: "secret",
      first_name: "Agro", last_name: "Turekela", role: "Agronomist", status: "Active",
      email: "agro-turekela-#{SecureRandom.hex(4)}@example.test", mobile_no: "98765#{rand(10000..99999)}")
    post login_path, params: { login: agronomist.user_name, password: "secret" }
    assert_response :redirect

    vrp = Vrp.create!(name: "Agronomist Turekela JJ", father_husband_name: "Father", gender: :male,
      date_of_birth: Date.new(1990, 1, 1), date_of_joining: Date.current, aadhar_no: "123456780044",
      account_no: "1234567893", bank_name: "Bank", branch: "Branch", ifsc_code: "TEST0123456",
      address: "Address", mobile_no: "9876540044", email: "agro_turekela_jj@example.com",
      experience_in_years: 1, office_detail_id: 0, to_office_detail_id: 0, vrp_type_ids: [1],
      gram_panchayat_ids: [1], village_ids: [1], user_name: "agro_turekela_jj", password: "secret",
      fcoc: "FCO-C Turekela", status: 55, is_active: true, created_by_id: agronomist.id)

    december_baseline = afl(status: "0", name: "Agro December Baseline Farmer")
    november_batch = afl(status: "1", name: "Agro November Batch Farmer")

    november = farmers_for(vrp_id: vrp.id, month_name: "November")
    assert_includes november, november_batch.farmer_name
    refute_includes november, december_baseline.farmer_name

    december = farmers_for(vrp_id: vrp.id, month_name: "December")
    assert_includes december, december_baseline.farmer_name
    refute_includes december, november_batch.farmer_name
  end
end
