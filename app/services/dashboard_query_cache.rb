# Shared cache for read-only dashboard report queries. Results are keyed by the
# report filters, current visibility scope, and source table versions.
class DashboardQueryCache
  # Table versions use MAX(id)/MAX(updated_at), which notice inserts and
  # updates but cannot notice deletion of a non-maximum row. Keep cached
  # results short-lived so deletions also become visible promptly.
  CACHE_TTL = 10.seconds
  VERSION_TTL = 10.seconds

  def self.fetch(key, versions:)
    return yield if Array(versions).any?(&:nil?)

    cache_key = ["dashboard/report-query/v1", key, versions]
    computation_started = false
    computed = false
    computed_value = nil
    DashboardCacheFill.synchronize(cache_key) do
      Rails.cache.fetch(cache_key, expires_in: CACHE_TTL) do
        computation_started = true
        computed_value = yield
        computed = true
        computed_value
      end
    end
  rescue StandardError => e
    return computed_value if computed
    raise if computation_started

    Rails.logger.warn("Dashboard report cache failed: #{e.class} - #{e.message}")
    yield
  end

  def self.table_version(model_class, module_slug: nil)
    table_name = model_class.table_name
    version_key = ["dashboard/report-table-version/v1", table_name, module_slug]
    Rails.cache.fetch(version_key, expires_in: VERSION_TTL) do
      scope = module_slug.present? ? model_class.where(module_slug: module_slug) : model_class.all
      [scope.maximum(:id), scope.maximum(:updated_at)&.utc&.iso8601(6)]
    end
  rescue StandardError => e
    Rails.logger.warn("Dashboard report table version failed: #{e.class} - #{e.message}")
    nil
  end
end
