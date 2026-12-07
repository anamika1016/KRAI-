require "digest"
require "fileutils"
require "tempfile"
require "zip"
require "zlib"
require "rack/files"
require "rack/request"
require "time"

# Keep a completed, immutable ZIP available for HTTP byte-range retries.
# The caller supplies only the attachments from its authorized filtered rows.
class TrainingParticipationArchive
  def self.response(path, env)
    etag = %Q("#{File.basename(path, '.zip')}")
    headers = env.dup
    validator = headers["HTTP_IF_RANGE"]
    if validator && validator != etag && validator != File.mtime(path).httpdate
      headers.delete("HTTP_RANGE")
    end
    status, response_headers, body = Rack::Files.new(File.dirname(path)).serving(Rack::Request.new(headers), path)
    response_headers["etag"] = etag
    response_headers["accept-ranges"] = "bytes"
    [status, response_headers, body]
  end

  def self.fetch(files, directory: Rails.root.join("tmp", "training_participation_archives"))
    FileUtils.mkdir_p(directory, mode: 0o700)
    signature = files.map do |file|
      stat = File.stat(file.fetch(:path))
      [file.fetch(:name), file.fetch(:path).to_s, stat.size, stat.mtime.to_r.to_s, stat.ctime.to_r.to_s]
    end
    key = Digest::SHA256.hexdigest(Marshal.dump(["v2-fast-deflate", signature]))
    destination = File.join(directory, "#{key}.zip")
    File.open(File.join(directory, "#{key}.lock"), File::RDWR | File::CREAT, 0o600) do |lock|
      lock.flock(File::LOCK_EX)
      return destination if File.file?(destination)

      temporary = Tempfile.new([key, ".zip"], directory)
      begin
        Zip::OutputStream.open(temporary.path) do |zip|
          files.each do |file|
            # Fast, lossless compression reduces transfer size without changing
            # source images or PDFs. Reuse the result on subsequent downloads.
            zip.put_next_entry(file.fetch(:name), "", Zip::ExtraField.new,
              Zip::Entry::DEFLATED, Zlib::BEST_SPEED)
            File.open(file.fetch(:path), "rb") { |input| IO.copy_stream(input, zip) }
          end
        end
        File.rename(temporary.path, destination)
      ensure
        temporary.close!
      end
    end
    destination
  end
end
