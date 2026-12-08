# Uses the same target population for both the FCO summary and VRP drill-down.
require "digest"

class DemonstrationMethodReport
  # View List (per-JJ drill-down) columns. Each training method has a record Count
  # and a distinct Farmer count; "Target Farmer Count" is village-deduped per JJ.
  HEADERS = [
    "fco_id", "fco_name", "ICS Name", "Village Name", "TO Name", "Cluster Coordinator", "vrp_id", "VRP Name",
    "OPG Target / Done", "General Training/Meeting", "Input Demo INM",
    "Input Demo PM", "FFS", "CC TARGET STATUS", "Status"
  ].freeze

  METRICS = ["OPG Target", "General Training/Meeting", "Input Demo INM", "Input Demo PM", "FFS", "CC TARGET STATUS"].freeze

  # Excel export: each metric split into separate Target and Achievement columns
  # (instead of the combined "target / done" cell shown in the on-screen list).
  EXPORT_HEADERS = [
    "fco_id", "fco_name", "ICS Name", "Village Name", "TO Name", "Cluster Coordinator", "vrp_id", "VRP Name",
    "OPG Target", "OPG Achievement",
    "General Training/Meeting Target", "General Training/Meeting Achievement",
    "Input Demo INM Target", "Input Demo INM Achievement",
    "Input Demo PM Target", "Input Demo PM Achievement",
    "FFS Target", "FFS Achievement",
    "CC Target", "CC Achievement",
    "Status"
  ].freeze

  # "All Data" export: the same monthly Target/Achievement totals, but broken
  # into one row per calendar date so each day's contribution toward the
  # month's Achievement count is visible (Target stays the monthly figure --
  # targets are assigned per month, not per day, so it repeats on every date
  # row for that JJ).
  EXPORT_DATE_WISE_HEADERS = [
    "fco_id", "fco_name", "ICS Name", "Village Name", "TO Name", "Cluster Coordinator", "vrp_id", "VRP Name", "Date",
    "OPG Target", "OPG Achievement (This Date)",
    "General Training/Meeting Target", "General Training/Meeting Achievement (This Date)",
    "Input Demo INM Target", "Input Demo INM Achievement (This Date)",
    "Input Demo PM Target", "Input Demo PM Achievement (This Date)",
    "FFS Target", "FFS Achievement (This Date)",
    "CC Target", "CC Achievement (This Date)"
  ].freeze

  METHOD_ACHIEVEMENT_KEYS = {
    "general training/meeting" => "General Training/Meeting Achievement",
    "input demo inm" => "Input Demo INM Achievement",
    "input demo pm" => "Input Demo PM Achievement",
    "ffs" => "FFS Achievement"
  }.freeze

  def initialize(targets:, month: "August", visible_vrp_ids: nil)
    @visible_vrp_ids = visible_vrp_ids&.map(&:to_s)
    if targets.is_a?(ActiveRecord::Relation) && !targets.loaded?
      @target_ids = targets.pluck(:id).uniq
      @fco_ids = nil
    else
      list = Array(targets)
      @target_ids = list.map(&:id).uniq
      # Targets are already in memory — read their FCO ids here instead of
      # firing another WHERE id IN (...) query with a huge id list later.
      @fco_ids = list.filter_map { |t| t.fco_id if t.respond_to?(:fco_id) }
        .map(&:to_s).reject(&:blank?).uniq.presence
    end
    @month = month.to_s.strip.downcase
  end

  # Count saved sessions once per JJ. Joining FCO/village/month target rows
  # here would multiply sessions or lose months without a monthly mapping.
  def achievements_by_jj
    @achievements_by_jj ||= cached_report_data(:achievements_by_jj) do
      connection = TargetMapping.connection
      scope = demonstration_target_scope
      scope = scope.where(vrp_id: @visible_vrp_ids) unless @visible_vrp_ids.nil?
      scope = scope.where("LOWER(TRIM(month_name)) = ?", @month) unless @month.blank? || @month == "all"
      month_filter = @month.blank? || @month == "all" ? all_months_filter : "LOWER(TRIM(mr.data::jsonb ->> 'month')) = #{connection.quote(@month)}"
      counts = METHOD_ACHIEVEMENT_KEYS.map do |method, key|
        "COUNT(*) FILTER (WHERE LOWER(TRIM(mr.data::jsonb ->> 'training_method')) = #{connection.quote(method)}) AS #{connection.quote_column_name(key)}"
      end.join(", ")
      connection.select_all(<<~SQL).to_a.to_h { |row| [row["vrp_id"].to_s, row] }
        WITH #{training_records_cte(month_filter)}
        SELECT TRIM(mr.data::jsonb ->> 'created_by_id') AS vrp_id, #{counts}
        FROM training_records mr
        WHERE #{month_filter}
          AND TRIM(mr.data::jsonb ->> 'created_by_id') IN (
            SELECT DISTINCT scoped.vrp_id::text FROM (#{scope.to_sql}) scoped
          )
        GROUP BY TRIM(mr.data::jsonb ->> 'created_by_id')
      SQL
    end
  end

  def achievement_totals
    @achievement_totals ||= METHOD_ACHIEVEMENT_KEYS.values.index_with do |key|
      achievements_by_jj.values.sum { |row| row[key].to_i }
    end
  end

  def rows
    @rows ||= cached_report_data(:rows) do
      connection = TargetMapping.connection
      scope = demonstration_target_scope
      scope = scope.where("LOWER(TRIM(month_name)) = ?", @month) unless @month.blank? || @month == "all"
      month_filter = if @month.blank? || @month == "all"
        all_months_filter
      else
        "LOWER(TRIM(mr.data::jsonb ->> 'month')) = #{connection.quote(@month)}"
      end
      raw_rows = connection.select_all(<<~SQL).to_a
        WITH #{training_records_cte(month_filter)}, scoped_targets AS (
          #{scope.to_sql}
        ), village_target AS (
          SELECT
            t.fco_id, t.fco_name, t.vrp_id, t.village_id,
            MAX(COALESCE(t.opg_training_target, 0)) AS opg_training_target,
            MAX(COALESCE(t.week_wise_opg_target, 0)) AS general_training_target,
            MAX(COALESCE(t.input_demo_inm_target, 0)) AS input_demo_inm_target,
            MAX(COALESCE(t.input_demo_pm_target, 0)) AS input_demo_pm_target,
            MAX(COALESCE(t.ffs_target, 0)) AS ffs_target,
            MAX(COALESCE(t.cc_target, 0)) AS cc_target
          FROM scoped_targets t
          GROUP BY t.fco_id, t.fco_name, t.vrp_id, t.village_id, LOWER(TRIM(t.month_name))
        ), vrp_target AS (
          SELECT
            fco_id, fco_name, vrp_id,
            SUM(opg_training_target) AS opg_training_target,
            SUM(general_training_target) AS general_training_target,
            SUM(input_demo_inm_target) AS input_demo_inm_target,
            SUM(input_demo_pm_target) AS input_demo_pm_target,
            SUM(ffs_target) AS ffs_target,
            SUM(cc_target) AS cc_target
          FROM village_target
          GROUP BY fco_id, fco_name, vrp_id
        ), entry_data AS (
          SELECT
            TRIM(mr.data::jsonb ->> 'created_by_id') AS vrp_id,
            COUNT(*) FILTER (WHERE LOWER(TRIM(mr.data::jsonb ->> 'training_method')) = 'general training/meeting') AS general_training_done,
            COUNT(*) FILTER (WHERE LOWER(TRIM(mr.data::jsonb ->> 'training_method')) = 'input demo inm') AS input_demo_inm_done,
            COUNT(*) FILTER (WHERE LOWER(TRIM(mr.data::jsonb ->> 'training_method')) = 'input demo pm') AS input_demo_pm_done,
            COUNT(*) FILTER (WHERE LOWER(TRIM(mr.data::jsonb ->> 'training_method')) = 'ffs') AS ffs_done,
            -- CC achievement only counts sessions that still name a Cluster
            -- Coordinator. Clearing the field, or picking "N/A", must drop the
            -- session from the CC total while leaving the per-method counts
            -- above untouched -- the training still happened. Records saved
            -- before the field existed have no key at all and still count.
            COUNT(*) FILTER (
              WHERE LOWER(TRIM(mr.data::jsonb ->> 'training_method'))
                      IN ('general training/meeting', 'input demo inm', 'input demo pm', 'ffs')
                AND NOT (
                  (mr.data::jsonb ? 'cluster_coordinator_name')
                  AND COALESCE(TRIM(mr.data::jsonb ->> 'cluster_coordinator_name'), '') ~* '^(|n\\.?/?a\\.?|none|nil|null|-+)$'
                )
            ) AS cc_done
          FROM training_records mr
          WHERE #{month_filter}
            -- Only in-scope JJ records; the final LEFT JOIN discards the rest anyway,
            -- so results are identical but the scan/group is far smaller.
            AND TRIM(mr.data::jsonb ->> 'created_by_id') IN (
              SELECT DISTINCT vt.vrp_id::text FROM vrp_target vt
            )
          GROUP BY TRIM(mr.data::jsonb ->> 'created_by_id')
        )
        SELECT
          vt.fco_id, vt.fco_name,
          (
            SELECT STRING_AGG(DISTINCT NULLIF(TRIM(ics.ics_name), ''), ', '
              ORDER BY NULLIF(TRIM(ics.ics_name), ''))
            FROM scoped_targets ics
            WHERE ics.fco_id IS NOT DISTINCT FROM vt.fco_id
              AND ics.fco_name IS NOT DISTINCT FROM vt.fco_name
              AND ics.vrp_id IS NOT DISTINCT FROM vt.vrp_id
          ) AS "ICS Name",
          (
            SELECT STRING_AGG(DISTINCT NULLIF(TRIM(village.village_name), ''), ', '
              ORDER BY NULLIF(TRIM(village.village_name), ''))
            FROM scoped_targets village
            WHERE village.fco_id IS NOT DISTINCT FROM vt.fco_id
              AND village.fco_name IS NOT DISTINCT FROM vt.fco_name
              AND village.vrp_id IS NOT DISTINCT FROM vt.vrp_id
          ) AS "Village Name",
          COALESCE(v.cluster_incharge, '') AS "Cluster Coordinator",
          vt.vrp_id,
          COALESCE(v.name, '') AS "VRP Name",
          COALESCE(v.to_name, '') AS "TO Name",
          vt.general_training_target AS gen_target,
          COALESCE(ed.general_training_done, 0) AS gen_done,
          vt.input_demo_inm_target AS inm_target,
          COALESCE(ed.input_demo_inm_done, 0) AS inm_done,
          vt.input_demo_pm_target AS pm_target,
          COALESCE(ed.input_demo_pm_done, 0) AS pm_done,
          vt.ffs_target AS ffs_target,
          COALESCE(ed.ffs_done, 0) AS ffs_done,
          COALESCE(vt.cc_target, 0) AS cc_target,
          COALESCE(ed.cc_done, 0) AS cc_done
        FROM vrp_target vt
        LEFT JOIN vrps v ON v.id::text = vt.vrp_id::text
        LEFT JOIN entry_data ed ON ed.vrp_id = vt.vrp_id::text
        ORDER BY vt.fco_id, "Cluster Coordinator", vt.vrp_id
      SQL

      raw_rows.map do |r|
        gen_t = r["gen_target"].to_i
        gen_d = r["gen_done"].to_i
        inm_t = r["inm_target"].to_i
        inm_d = r["inm_done"].to_i
        pm_t  = r["pm_target"].to_i
        pm_d  = r["pm_done"].to_i
        ffs_t = r["ffs_target"].to_i
        ffs_d = r["ffs_done"].to_i
        cc_t  = r["cc_target"].to_i
        cc_d  = r["cc_done"].to_i
        # A training session is not a CC achievement unless a CC target was
        # assigned to this JJ. This prevents FCOs/JJs with a zero target from
        # displaying unrelated training entries as CC achievement.
        cc_d = 0 unless cc_t.positive?

        tot_t = gen_t + inm_t + pm_t + ffs_t
        tot_d = gen_d + inm_d + pm_d + ffs_d

        status = if tot_t.positive? && tot_d.zero?
          "Red"
        elsif tot_t.positive? && tot_d > 0 && tot_d < tot_t
          "Yellow"
        else
          "Green"
        end

        {
          "fco_id"                  => r["fco_id"],
          "fco_name"                => r["fco_name"],
          "ICS Name"                => r["ICS Name"],
          "Village Name"            => r["Village Name"],
          "TO Name"                 => r["TO Name"],
          "Cluster Coordinator"     => r["Cluster Coordinator"],
          "vrp_id"                  => r["vrp_id"],
          "VRP Name"                => r["VRP Name"],
          "OPG Target / Done"       => "#{tot_t} / #{tot_d}",
          "General Training/Meeting"=> "#{gen_t} / #{gen_d}",
          "Input Demo INM"          => "#{inm_t} / #{inm_d}",
          "Input Demo PM"           => "#{pm_t} / #{pm_d}",
          "FFS"                     => "#{ffs_t} / #{ffs_d}",
          "CC TARGET STATUS"        => "#{cc_t} / #{cc_d}",
          "Status"                  => status,
          # Split numeric values used by the Excel export (EXPORT_HEADERS).
          "OPG Target"              => tot_t,
          "OPG Achievement"         => tot_d,
          "General Training/Meeting Target"      => gen_t,
          "General Training/Meeting Achievement" => gen_d,
          "Input Demo INM Target"       => inm_t,
          "Input Demo INM Achievement"  => inm_d,
          "Input Demo PM Target"        => pm_t,
          "Input Demo PM Achievement"   => pm_d,
          "FFS Target"                  => ffs_t,
          "FFS Achievement"             => ffs_d,
          "CC Target"                   => cc_t,
          "CC Achievement"              => cc_d
        }
      end
    end
  end

  # One row per JJ per calendar date that has at least one training-form
  # entry in the selected month -- days with nothing entered produce no row.
  # Target columns repeat the same monthly target used in #rows; only the
  # Achievement columns are date-scoped.
  def date_wise_rows
    @date_wise_rows ||= cached_report_data(:date_wise_rows) do
      connection = TargetMapping.connection
      scope = demonstration_target_scope
      scope = scope.where("LOWER(TRIM(month_name)) = ?", @month) unless @month.blank? || @month == "all"
      month_filter = if @month.blank? || @month == "all"
        all_months_filter
      else
        "LOWER(TRIM(mr.data::jsonb ->> 'month')) = #{connection.quote(@month)}"
      end
      raw_rows = connection.select_all(<<~SQL).to_a
        WITH #{training_records_cte(month_filter)}, scoped_targets AS (
          #{scope.to_sql}
        ), village_target AS (
          SELECT
            t.fco_id, t.fco_name, t.vrp_id, t.village_id,
            MAX(COALESCE(t.week_wise_opg_target, 0)) AS general_training_target,
            MAX(COALESCE(t.input_demo_inm_target, 0)) AS input_demo_inm_target,
            MAX(COALESCE(t.input_demo_pm_target, 0)) AS input_demo_pm_target,
            MAX(COALESCE(t.ffs_target, 0)) AS ffs_target,
            MAX(COALESCE(t.cc_target, 0)) AS cc_target
          FROM scoped_targets t
          GROUP BY t.fco_id, t.fco_name, t.vrp_id, t.village_id, LOWER(TRIM(t.month_name))
        ), vrp_target AS (
          SELECT
            fco_id, fco_name, vrp_id,
            SUM(general_training_target) AS general_training_target,
            SUM(input_demo_inm_target) AS input_demo_inm_target,
            SUM(input_demo_pm_target) AS input_demo_pm_target,
            SUM(ffs_target) AS ffs_target,
            SUM(cc_target) AS cc_target
          FROM village_target
          GROUP BY fco_id, fco_name, vrp_id
        ), entry_data_by_date AS (
          SELECT
            TRIM(mr.data::jsonb ->> 'created_by_id') AS vrp_id,
            NULLIF(BTRIM(mr.data::jsonb ->> 'training_date'), '') AS training_date_raw,
            COUNT(*) FILTER (WHERE LOWER(TRIM(mr.data::jsonb ->> 'training_method')) = 'general training/meeting') AS general_training_done,
            COUNT(*) FILTER (WHERE LOWER(TRIM(mr.data::jsonb ->> 'training_method')) = 'input demo inm') AS input_demo_inm_done,
            COUNT(*) FILTER (WHERE LOWER(TRIM(mr.data::jsonb ->> 'training_method')) = 'input demo pm') AS input_demo_pm_done,
            COUNT(*) FILTER (WHERE LOWER(TRIM(mr.data::jsonb ->> 'training_method')) = 'ffs') AS ffs_done,
            -- Same CC exclusion rule as #rows: a session only counts toward CC
            -- achievement if it still names a Cluster Coordinator.
            COUNT(*) FILTER (
              WHERE LOWER(TRIM(mr.data::jsonb ->> 'training_method'))
                      IN ('general training/meeting', 'input demo inm', 'input demo pm', 'ffs')
                AND NOT (
                  (mr.data::jsonb ? 'cluster_coordinator_name')
                  AND COALESCE(TRIM(mr.data::jsonb ->> 'cluster_coordinator_name'), '') ~* '^(|n\\.?/?a\\.?|none|nil|null|-+)$'
                )
            ) AS cc_done
          FROM training_records mr
          WHERE #{month_filter}
            AND TRIM(mr.data::jsonb ->> 'created_by_id') IN (
              SELECT DISTINCT vt.vrp_id::text FROM vrp_target vt
            )
          GROUP BY TRIM(mr.data::jsonb ->> 'created_by_id'), NULLIF(BTRIM(mr.data::jsonb ->> 'training_date'), '')
        )
        SELECT
          vt.fco_id, vt.fco_name,
          (
            SELECT STRING_AGG(DISTINCT NULLIF(TRIM(ics.ics_name), ''), ', '
              ORDER BY NULLIF(TRIM(ics.ics_name), ''))
            FROM scoped_targets ics
            WHERE ics.fco_id IS NOT DISTINCT FROM vt.fco_id
              AND ics.fco_name IS NOT DISTINCT FROM vt.fco_name
              AND ics.vrp_id IS NOT DISTINCT FROM vt.vrp_id
          ) AS "ICS Name",
          (
            SELECT STRING_AGG(DISTINCT NULLIF(TRIM(village.village_name), ''), ', '
              ORDER BY NULLIF(TRIM(village.village_name), ''))
            FROM scoped_targets village
            WHERE village.fco_id IS NOT DISTINCT FROM vt.fco_id
              AND village.fco_name IS NOT DISTINCT FROM vt.fco_name
              AND village.vrp_id IS NOT DISTINCT FROM vt.vrp_id
          ) AS "Village Name",
          COALESCE(v.cluster_incharge, '') AS "Cluster Coordinator",
          vt.vrp_id,
          COALESCE(v.name, '') AS "VRP Name",
          COALESCE(v.to_name, '') AS "TO Name",
          ed.training_date_raw,
          vt.general_training_target AS gen_target,
          ed.general_training_done AS gen_done,
          vt.input_demo_inm_target AS inm_target,
          ed.input_demo_inm_done AS inm_done,
          vt.input_demo_pm_target AS pm_target,
          ed.input_demo_pm_done AS pm_done,
          vt.ffs_target AS ffs_target,
          ed.ffs_done AS ffs_done,
          COALESCE(vt.cc_target, 0) AS cc_target,
          ed.cc_done AS cc_done
        FROM vrp_target vt
        INNER JOIN entry_data_by_date ed ON ed.vrp_id = vt.vrp_id::text
        LEFT JOIN vrps v ON v.id::text = vt.vrp_id::text
        ORDER BY vt.fco_id, "Cluster Coordinator", vt.vrp_id, ed.training_date_raw
      SQL

      raw_rows.map do |r|
        cc_t = r["cc_target"].to_i
        cc_d = cc_t.positive? ? r["cc_done"].to_i : 0
        gen_t = r["gen_target"].to_i
        inm_t = r["inm_target"].to_i
        pm_t  = r["pm_target"].to_i
        ffs_t = r["ffs_target"].to_i
        gen_d = r["gen_done"].to_i
        inm_d = r["inm_done"].to_i
        pm_d  = r["pm_done"].to_i
        ffs_d = r["ffs_done"].to_i

        {
          "fco_id"              => r["fco_id"],
          "fco_name"            => r["fco_name"],
          "ICS Name"            => r["ICS Name"],
          "Village Name"        => r["Village Name"],
          "TO Name"             => r["TO Name"],
          "Cluster Coordinator" => r["Cluster Coordinator"],
          "vrp_id"              => r["vrp_id"],
          "VRP Name"            => r["VRP Name"],
          "Date"                => display_date(r["training_date_raw"]),
          "OPG Target"                              => gen_t + inm_t + pm_t + ffs_t,
          "OPG Achievement (This Date)"              => gen_d + inm_d + pm_d + ffs_d,
          "General Training/Meeting Target"          => gen_t,
          "General Training/Meeting Achievement (This Date)" => gen_d,
          "Input Demo INM Target"                    => inm_t,
          "Input Demo INM Achievement (This Date)"    => inm_d,
          "Input Demo PM Target"                      => pm_t,
          "Input Demo PM Achievement (This Date)"      => pm_d,
          "FFS Target"                                => ffs_t,
          "FFS Achievement (This Date)"                => ffs_d,
          "CC Target"                                  => cc_t,
          "CC Achievement (This Date)"                 => cc_d,
          "_sort_date" => parsed_date(r["training_date_raw"])
        }
      end.sort_by { |row| [row["fco_id"].to_s, row["Cluster Coordinator"].to_s, row["vrp_id"].to_s, row["_sort_date"] || Date.new(1, 1, 1)] }
    end
  end

  def summary
    @summary ||= cached_report_data(:summary) do
      connection = TargetMapping.connection
      scope = demonstration_target_scope
      scope = scope.where("LOWER(TRIM(month_name)) = ?", @month) unless @month.blank? || @month == "all"
      month_filter = @month.blank? || @month == "all" ? all_months_filter : "LOWER(TRIM(mr.data::jsonb ->> 'month')) = #{connection.quote(@month)}"
      connection.select_all(<<~SQL).to_a
        WITH #{training_records_cte(month_filter)}, scoped_targets AS (
          #{scope.to_sql}
        ), village_target AS (
          SELECT t.fco_id, t.fco_name, t.village_id,
            MAX(COALESCE(t.opg_training_target, 0)) AS opg_training_target,
            MAX(COALESCE(t.week_wise_opg_target, 0)) AS general_training_target,
            MAX(COALESCE(t.input_demo_inm_target, 0)) AS input_demo_inm_target,
            MAX(COALESCE(t.input_demo_pm_target, 0)) AS input_demo_pm_target,
            MAX(COALESCE(t.ffs_target, 0)) AS ffs_target,
            MAX(COALESCE(t.cc_target, 0)) AS cc_target
          FROM scoped_targets t
          GROUP BY t.fco_id, t.fco_name, t.village_id, LOWER(TRIM(t.month_name))
        ), fco_target AS (
          SELECT fco_id, fco_name,
            SUM(opg_training_target) AS opg_training_target,
            SUM(general_training_target) AS general_training_target,
            SUM(input_demo_inm_target) AS input_demo_inm_target,
            SUM(input_demo_pm_target) AS input_demo_pm_target,
            SUM(ffs_target) AS ffs_target,
            SUM(cc_target) AS cc_target
          FROM village_target GROUP BY fco_id, fco_name
        ), vrp_fco AS (
          SELECT DISTINCT t.fco_id, t.fco_name, t.vrp_id
          FROM scoped_targets t
        ), entry_data AS (
          SELECT vf.fco_id, vf.fco_name,
            COUNT(*) FILTER (WHERE LOWER(TRIM(mr.data::jsonb ->> 'training_method')) = 'general training/meeting') AS general_training_meeting,
            COUNT(*) FILTER (WHERE LOWER(TRIM(mr.data::jsonb ->> 'training_method')) = 'input demo inm') AS input_demo_inm,
            COUNT(*) FILTER (WHERE LOWER(TRIM(mr.data::jsonb ->> 'training_method')) = 'input demo pm') AS input_demo_pm,
            COUNT(*) FILTER (WHERE LOWER(TRIM(mr.data::jsonb ->> 'training_method')) = 'ffs') AS ffs
          FROM training_records mr
          INNER JOIN vrp_fco vf ON vf.vrp_id::text = TRIM(mr.data::jsonb ->> 'created_by_id')
          WHERE #{month_filter}
          GROUP BY vf.fco_id, vf.fco_name
        )
        SELECT ft.fco_id, ft.fco_name,
          ft.opg_training_target AS "OPG Target",
          ft.cc_target AS "CC Target",
          ft.general_training_target AS "General Training/Meeting Target",
          COALESCE(ed.general_training_meeting, 0) AS "General Training/Meeting",
          COALESCE(ed.general_training_meeting, 0) AS "General Training/Meeting Done",
          ft.input_demo_inm_target AS "Input Demo INM Target",
          COALESCE(ed.input_demo_inm, 0) AS "Input Demo INM",
          COALESCE(ed.input_demo_inm, 0) AS "Input Demo INM Done",
          ft.input_demo_pm_target AS "Input Demo PM Target",
          COALESCE(ed.input_demo_pm, 0) AS "Input Demo PM",
          COALESCE(ed.input_demo_pm, 0) AS "Input Demo PM Done",
          ft.ffs_target AS "FFS Target",
          COALESCE(ed.ffs, 0) AS "FFS",
          COALESCE(ed.ffs, 0) AS "FFS Done"
        FROM fco_target ft
        LEFT JOIN entry_data ed ON ed.fco_id::text = ft.fco_id::text
          AND ed.fco_name IS NOT DISTINCT FROM ft.fco_name
        ORDER BY ft.fco_id
      SQL
    end
  end

  private

  def cached_report_data(kind)
    target_signature = Digest::SHA256.hexdigest(@target_ids.sort.join(","))
    visible_signature = if @visible_vrp_ids.nil?
      "all"
    else
      Digest::SHA256.hexdigest(@visible_vrp_ids.sort.join(","))
    end
    DashboardQueryCache.fetch(
      ["demonstration-method-v4", kind, @month, target_signature, visible_signature],
      versions: [
        DashboardQueryCache.table_version(TargetMapping),
        DashboardQueryCache.table_version(ModuleRecord, module_slug: "training-form"),
        DashboardQueryCache.table_version(Vrp)
      ]
    ) { yield }
  end

  # Use the same JJ/month population as selecting each month individually.
  # A session without a mapping in its own month must not appear only when
  # switching to All Months.
  def all_months_filter
    scope = demonstration_target_scope
    <<~SQL.squish
      EXISTS (
        SELECT 1 FROM (#{scope.to_sql}) monthly_target
        WHERE monthly_target.vrp_id::text = TRIM(mr.data::jsonb ->> 'created_by_id')
          AND NULLIF(LOWER(TRIM(monthly_target.month_name)), '') =
              LOWER(TRIM(mr.data::jsonb ->> 'month'))
      )
    SQL
  end

  # Parse training JSON once per statement; saved edits remain visible.
  def training_records_cte(month_filter)
    "training_records AS MATERIALIZED (SELECT mr.data::jsonb AS data FROM module_records mr WHERE mr.module_slug = 'training-form' AND #{month_filter})"
  end

  # Preserve the selected FCO(s), but use every mapping in those FCOs for the
  # month. This is the same population as the supplied FCO-wise SQL query.
  def demonstration_target_scope
    # Preserve the caller's JJ/month/activity scope, including an empty scope.
    # Expanding to the whole FCO reintroduces unrelated CC achievements.
    TargetMapping.where(id: @target_ids)
  end

  # training_date is saved as either DD/MM/YYYY or YYYY-MM-DD text.
  def parsed_date(value)
    Date.parse(value.to_s)
  rescue ArgumentError, TypeError
    nil
  end

  def display_date(value)
    parsed_date(value)&.strftime("%d/%m/%Y") || value.to_s.presence || "-"
  end
end
