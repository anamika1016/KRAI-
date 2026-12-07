# Shared cache for read-only dashboard report queries. Results are keyed by the
# report filters, current visibility scope, and source table versions.
class DashboardQueryCache
  # Table versions use MAX(id)/MAX(updated_at), which notice inserts and
  # updates but cannot notice deletion of a non-maximum row. Keep cached
  # results short-lived so deletions also become visible promptly.
  CACHE_TTL = 10.seconds
  MAX_ENTRIES = 64
  CACHE_LOCK = Mutex.new
  CACHE = {}

  def self.fetch(key, versions:)
    return yield if Array(versions).any?(&:nil?)

    cache_key = ["dashboard/report-query/v1", key, versions]
    DashboardCacheFill.synchronize(cache_key) do
      local_fetch(cache_key) { yield }
    end
  rescue StandardError => e
    Rails.logger.warn("Dashboard report cache failed: #{e.class} - #{e.message}")
    raise
  end

  def self.table_version(model_class, module_slug: nil)
    table_name = model_class.table_name
    version_key = ["dashboard/report-table-version/v1", table_name, module_slug]
    fetch(version_key, versions: ["short-lived"]) do
      scope = module_slug.present? ? model_class.where(module_slug: module_slug) : model_class.all
      scope.pick(
        Arel.sql("COUNT(*)"),
        Arel.sql("COALESCE(MAX(id), 0)"),
        Arel.sql("COALESCE(EXTRACT(EPOCH FROM MAX(updated_at))::bigint, 0)")
      ).join(":")
    end
  rescue StandardError => e
    Rails.logger.warn("Dashboard report table version failed: #{e.class} - #{e.message}")
    nil
  end

  def self.local_fetch(key)
    now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    cached = CACHE_LOCK.synchronize do
      entry = CACHE[key]
      if entry && entry[0] > now
        entry
      else
        CACHE.delete(key)
        nil
      end
    end
    return cached[1] if cached

    value = yield
    CACHE_LOCK.synchronize do
      CACHE.delete_if { |_cached_key, entry| entry[0] <= now }
      CACHE.shift while CACHE.size >= MAX_ENTRIES
      CACHE[key] = [now + CACHE_TTL, value]
    end
    value
  end
  private_class_method :local_fetch
end
