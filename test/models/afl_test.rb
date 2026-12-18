require "test_helper"

class AflTest < ActiveSupport::TestCase
  test "maps Farm_ID Excel header to farm_id" do
    assert_equal :farm_id, Afl.column_for_header("Farm_ID")
    assert_equal :farm_id, Afl.column_for_header("farm id")
  end

  test "imports farm_id from an uploaded row" do
    result = Afl.import_rows([["FARM-101", "Test Farmer"]], ["Farm_ID", "Farmer_Name"])

    assert_equal 1, result[:imported]
    assert_equal "FARM-101", Afl.find_by!(farmer_name: "Test Farmer").farm_id
  end

  test "turekela_expected_status is 1 through November and 0 for December" do
    assert_equal "1", Afl.turekela_expected_status("November")
    assert_equal "1", Afl.turekela_expected_status("August")
    assert_equal "0", Afl.turekela_expected_status("december")
    assert_nil Afl.turekela_expected_status("")
    assert_nil Afl.turekela_expected_status(nil)
    assert_nil Afl.turekela_expected_status("All Months")
  end

  test "turekela_filtered keeps every non-Turekela farmer regardless of status" do
    sausar_december_baseline = Afl.create!(farmer_name: "Sausar #{SecureRandom.hex(3)}", fco_id: "1004", status: "0")
    sausar_november_batch = Afl.create!(farmer_name: "Sausar #{SecureRandom.hex(3)}", fco_id: "1004", status: "1")

    assert_includes Afl.turekela_filtered("November"), sausar_december_baseline
    assert_includes Afl.turekela_filtered("November"), sausar_november_batch
    assert_includes Afl.turekela_filtered("December"), sausar_december_baseline
    assert_includes Afl.turekela_filtered("December"), sausar_november_batch
  end

  test "turekela_filtered restricts Turekela farmers by status per month" do
    december_baseline = Afl.create!(farmer_name: "Turekela #{SecureRandom.hex(3)}", fco_id: Afl::TUREKELA_FCO_ID, status: "0")
    november_batch = Afl.create!(farmer_name: "Turekela #{SecureRandom.hex(3)}", fco_id: Afl::TUREKELA_FCO_ID, status: "1")

    assert_includes Afl.turekela_filtered("November"), november_batch
    assert_not_includes Afl.turekela_filtered("November"), december_baseline

    assert_includes Afl.turekela_filtered("December"), december_baseline
    assert_not_includes Afl.turekela_filtered("December"), november_batch
  end

  test "turekela_filtered applies no restriction for a blank/All Months selection" do
    december_baseline = Afl.create!(farmer_name: "Turekela #{SecureRandom.hex(3)}", fco_id: Afl::TUREKELA_FCO_ID, status: "0")
    november_batch = Afl.create!(farmer_name: "Turekela #{SecureRandom.hex(3)}", fco_id: Afl::TUREKELA_FCO_ID, status: "1")

    assert_includes Afl.turekela_filtered(nil), december_baseline
    assert_includes Afl.turekela_filtered(nil), november_batch
  end

  test "search matches fields outside the list table columns" do
    marker = SecureRandom.hex(6)
    afl = Afl.create!(
      farmer_name: "Farmer #{marker}",
      purchase_product_type: "Hidden #{marker}"
    )

    assert_includes Afl.search("Hidden #{marker}"), afl
  end
end
