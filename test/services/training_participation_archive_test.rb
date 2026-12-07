require "minitest/autorun"
require "tmpdir"
require "rack"
require "rack/files"
require "rack/mock"
require "time"
require_relative "../../app/services/training_participation_archive"

class TrainingParticipationArchiveTest < Minitest::Test
  def setup
    @directory = Dir.mktmpdir("participation-archive-test")
    @source = File.join(@directory, "selected.pdf")
    File.binwrite(@source, Random.new(42).bytes(512 * 1024))
    File.binwrite(File.join(@directory, "other-ics.pdf"), "unrelated")
    @files = [{ name: "selected.pdf", path: @source }]
    @cache = File.join(@directory, "cache")
  end

  def teardown
    FileUtils.remove_entry(@directory)
  end

  def fetch
    TrainingParticipationArchive.fetch(@files, directory: @cache)
  end

  def test_complete_archive_opens_and_contains_only_selected_files
    Zip::File.open(fetch) do |zip|
      assert_equal ["selected.pdf"], zip.entries.map(&:name)
      assert_equal File.binread(@source), zip.read("selected.pdf")
    end
  end

  def test_fast_compression_reduces_compressible_content_without_changing_it
    content = "training register row\n" * 20_000
    File.binwrite(@source, content)
    path = fetch
    assert_operator File.size(path), :<, content.bytesize / 10
    Zip::File.open(path) { |zip| assert_equal content, zip.read("selected.pdf") }
  end

  def test_retries_reuse_identical_archive_and_source_changes_invalidate_it
    path = fetch
    mtime = File.mtime(path)
    assert_equal path, fetch
    assert_equal mtime, File.mtime(path)
    File.binwrite(@source, "updated attachment")
    refute_equal path, fetch
  end

  def test_interrupted_download_can_resume_to_a_valid_complete_zip
    path = fetch
    first = response(path, "bytes=0-9999")
    rest = response(path, "bytes=10000-")
    assert_equal 206, first[0]
    assert_equal 206, rest[0]
    assert_equal "bytes 0-9999/#{File.size(path)}", first[1]["content-range"]
    bytes = read_body(first[2]) + read_body(rest[2])
    assert_equal File.binread(path), bytes
    Zip::File.open_buffer(bytes) { |zip| assert_equal File.binread(@source), zip.read("selected.pdf") }
  end

  def test_full_download_reports_size_and_invalid_range_returns_416
    path = fetch
    full = response(path)
    assert_equal 200, full[0]
    assert_equal File.size(path).to_s, full[1]["content-length"]
    assert_equal File.binread(path), read_body(full[2])
    invalid = response(path, "bytes=#{File.size(path)}-")
    assert_equal 416, invalid[0]
    invalid[2].close if invalid[2].respond_to?(:close)
  end

  def test_old_if_range_validator_restarts_instead_of_combining_different_archives
    path = fetch
    env = Rack::MockRequest.env_for("/download.zip")
    env["HTTP_RANGE"] = "bytes=10000-"
    env["HTTP_IF_RANGE"] = '"old-archive"'
    result = TrainingParticipationArchive.response(path, env)
    assert_equal 200, result[0]
    assert_equal File.binread(path), read_body(result[2])
    env["HTTP_IF_RANGE"] = result[1]["etag"]
    resumed = TrainingParticipationArchive.response(path, env)
    assert_equal 206, resumed[0]
    assert_equal File.binread(path).byteslice(10000..), read_body(resumed[2])
  end

  def response(path, range = nil)
    env = Rack::MockRequest.env_for("/download.zip")
    env["HTTP_RANGE"] = range if range
    TrainingParticipationArchive.response(path, env)
  end

  def read_body(body)
    output = +"".b
    body.each { |chunk| output << chunk }
    output
  ensure
    body.close if body.respond_to?(:close)
  end
end
