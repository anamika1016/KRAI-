require "test_helper"
require "csv"

# Reported from AFL Upload: a 3,957-row CSV where every row's ID already
# existed came back with "5,835,860 rows skipped" instead of 3,957.
# flush_import_batch did `batch = reject_existing_ids(batch, ...)`, pointing
# the local variable at a new filtered array -- so the `ensure batch.clear`
# cleared that new array, not the caller's real batch in import_csv. Once the
# sheet crossed IMPORT_BATCH_SIZE, the caller's batch never shrank again:
# every later row re-triggered a flush over an ever-growing batch, and
# reject_existing_ids re-appended its "already exists" rows to `skipped` on
# every single one of those flushes.
class AflImportBatchFlushTest < ActiveSupport::TestCase
  setup do
    @path = Rails.root.join("tmp", "afl_import_batch_flush_#{SecureRandom.hex(4)}.csv")
    @original_batch_size = Afl::IMPORT_BATCH_SIZE
    Afl.send(:remove_const, :IMPORT_BATCH_SIZE)
    Afl.const_set(:IMPORT_BATCH_SIZE, 2)
  end

  teardown do
    File.delete(@path) if File.exist?(@path)
    Afl.send(:remove_const, :IMPORT_BATCH_SIZE)
    Afl.const_set(:IMPORT_BATCH_SIZE, @original_batch_size)
  end

  def write_csv(ids)
    CSV.open(@path, "w") do |csv|
      csv << %w[id FCO_ID Farmer_Name]
      ids.each { |id| csv << [id, "1004", "Farmer #{id}"] }
    end
  end

  test "a sheet of only already-existing IDs reports exactly as many skips as rows, past one batch flush" do
    existing = Array.new(5) { Afl.create!(farmer_name: "Existing #{SecureRandom.hex(3)}").id }
    write_csv(existing)

    result = Afl.import_csv(@path.to_s)

    assert_equal 0, result[:imported]
    assert_equal existing.size, result[:skipped].size,
      "each row must be reported skipped exactly once, not re-reported on every later flush"
  end

  test "mixing new and already-existing IDs across multiple batches still imports and skips the right counts" do
    existing = Array.new(4) { Afl.create!(farmer_name: "Existing #{SecureRandom.hex(3)}").id }
    new_ids = (900201..900206).to_a
    write_csv(existing + new_ids)

    result = Afl.import_csv(@path.to_s)

    assert_equal new_ids.size, result[:imported]
    assert_equal existing.size, result[:skipped].size
    assert_equal new_ids.sort, Afl.where(id: new_ids).pluck(:id).sort
  end
end
