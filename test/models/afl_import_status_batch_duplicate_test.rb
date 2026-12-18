require "test_helper"
require "csv"

# Turekela's status-batch re-upload intentionally repeats a farmer's existing
# id to add a second, differently-tagged row for them (see
# Afl.turekela_filtered). The plain "ID already exists -> skip" rule still has
# to protect an ordinary accidental re-upload (no Status column), so only a
# row that carries a Status value is exempted, and only by landing as a new
# row -- the original is never touched.
class AflImportStatusBatchDuplicateTest < ActiveSupport::TestCase
  setup do
    @path = Rails.root.join("tmp", "afl_status_batch_#{SecureRandom.hex(4)}.csv")
  end

  teardown do
    File.delete(@path) if File.exist?(@path)
  end

  def write_csv(rows, with_status: true)
    CSV.open(@path, "w") do |csv|
      csv << (with_status ? %w[id FCO_ID Farmer_Name Status] : %w[id FCO_ID Farmer_Name])
      rows.each { |id, name, status| csv << (with_status ? [id, Afl::TUREKELA_FCO_ID, name, status] : [id, Afl::TUREKELA_FCO_ID, name]) }
    end
  end

  test "a row with a Status value and an existing id lands as a new row, old row untouched" do
    existing = Afl.create!(farmer_name: "December Baseline", fco_id: Afl::TUREKELA_FCO_ID, status: "0")
    write_csv([[existing.id, "November Batch", "1"]])

    result = Afl.import_csv(@path.to_s)

    assert_equal 1, result[:imported], "the status-tagged row must go in as its own row"
    assert_empty result[:skipped]
    assert_equal 2, Afl.where(farmer_name: ["December Baseline", "November Batch"]).count

    existing.reload
    assert_equal "December Baseline", existing.farmer_name, "the original row must be left exactly as it was"
    assert_equal "0", existing.status

    new_row = Afl.find_by!(farmer_name: "November Batch")
    assert_not_equal existing.id, new_row.id, "the new row gets its own id, not the reused one"
    assert_equal "1", new_row.status
  end

  test "a row with no Status value and an existing id is still skipped, not duplicated" do
    existing = Afl.create!(farmer_name: "Plain Farmer", fco_id: "1004")
    write_csv([[existing.id, "Duplicate Attempt", nil]], with_status: false)

    result = Afl.import_csv(@path.to_s)

    assert_equal 0, result[:imported]
    assert_equal 1, result[:skipped].size
    assert_match(/already exists/, result[:skipped].first[:reason])
    assert_equal 1, Afl.where(id: existing.id).count
    assert_equal "Plain Farmer", existing.reload.farmer_name
  end

  test "a mix of status-tagged duplicates and plain new rows imports correctly" do
    existing = Afl.create!(farmer_name: "December Baseline", fco_id: Afl::TUREKELA_FCO_ID, status: "0")
    write_csv([
      [existing.id, "November Batch", "1"],
      [nil, "Brand New Farmer", "1"]
    ])

    result = Afl.import_csv(@path.to_s)

    assert_equal 2, result[:imported]
    assert_empty result[:skipped]
    assert_equal 3, Afl.where(fco_id: Afl::TUREKELA_FCO_ID).count
  end
end
