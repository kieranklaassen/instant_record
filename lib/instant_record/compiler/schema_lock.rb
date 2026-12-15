require "active_record"
require "active_record/connection_adapters/sqlite3_adapter"
require "active_support/inflector"
require "digest"
require "fileutils"
require "json"
require "set"
require_relative "../outbox_upcaster"
require_relative "browser_migrations"
require_relative "runner"

module InstantRecord
  class Compiler
    # Committed schema lockfile (`db/instant_record_lock.json`) and upgrade-ladder
    # CI/doctor replay verifier.
    #
    # Records every published browser migration version's compiled SQLite DDL and
    # cumulative sqlite_master schema snapshot. Verification replays EVERY
    # historical schema version — populated with realistic rows AND pending
    # OutboxMutation rows — through every subsequent transactional migration step
    # up to HEAD, confirming SQLite integrity, outbox survival, final schema
    # parity, and outbox-to-HEAD attribute compatibility (via `upcast_outbox`).
    class SchemaLock
      LOCKFILE_VERSION = 1
      FILENAME = "db/instant_record_lock.json"

      INTERNAL_TABLES = %w[
        instant_record_outbox
        instant_record_sync_metadata
        instant_record_sync_notices
        instant_record_changes
        instant_record_applied_mutations
        ar_internal_metadata
        schema_migrations
      ].freeze

      INTERNAL_TABLE_SET = INTERNAL_TABLES.to_set.freeze
      SEED_NOW = "2026-11-20T00:00:00.000000Z"
      SYNC_METADATA_INSERT_SQL = "INSERT OR REPLACE INTO instant_record_sync_metadata (key, value, created_at, updated_at) VALUES (?, ?, ?, ?)"
      OUTBOX_INSERT_SQL = "INSERT INTO instant_record_outbox (id, record_type, record_id, operation, changes_payload, base_version, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)"

      OUTBOX_TABLE_DDL = <<~SQL.strip
        CREATE TABLE IF NOT EXISTS "instant_record_outbox" (
          "id" varchar NOT NULL PRIMARY KEY,
          "record_type" varchar NOT NULL,
          "record_id" varchar NOT NULL,
          "operation" varchar NOT NULL,
          "changes_payload" text,
          "base_version" integer DEFAULT 0 NOT NULL,
          "created_at" datetime(6) NOT NULL,
          "updated_at" datetime(6) NOT NULL
        )
      SQL

      SYNC_METADATA_TABLE_DDL = <<~SQL.strip
        CREATE TABLE IF NOT EXISTS "instant_record_sync_metadata" (
          "key" varchar NOT NULL PRIMARY KEY,
          "value" varchar,
          "created_at" datetime(6) NOT NULL,
          "updated_at" datetime(6) NOT NULL
        )
      SQL

      OUTBOX_TABLE_PATTERN = /CREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?["`]?instant_record_outbox["`]?\b/i
      SYNC_METADATA_TABLE_PATTERN = /CREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?["`]?instant_record_sync_metadata["`]?\b/i

      OPAQUE_SQL_PATTERN = /;|--|\/\*|\b(?:SELECT|REFERENCES|FOREIGN|TRIGGER|VIEW|VIRTUAL|TEMP|TEMPORARY|ATTACH|DETACH|PRAGMA|WITH|DROP|DELETE|INSERT|REPLACE|REINDEX|VACUUM|ANALYZE|EXPLAIN)\b/i
      CREATE_TABLE_PATTERN = /\ACREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?(?:["`]([^"`]+)["`]|([a-zA-Z_][a-zA-Z0-9_]*))\s*\(/i
      CREATE_INDEX_PATTERN = /\ACREATE\s+(?:UNIQUE\s+)?INDEX\s+(?:IF\s+NOT\s+EXISTS\s+)?(?:["`][^"`]+["`]|[a-zA-Z_][a-zA-Z0-9_]*)\s+ON\s+(?:["`]([^"`]+)["`]|([a-zA-Z_][a-zA-Z0-9_]*))\s*\(/i
      ALTER_ADD_PATTERN = /\AALTER\s+TABLE\s+(?:["`]([^"`]+)["`]|([a-zA-Z_][a-zA-Z0-9_]*))\s+ADD\s+/i
      SIMPLE_UPDATE_PATTERN = /\AUPDATE\s+(?:["`]([^"`]+)["`]|([a-zA-Z_][a-zA-Z0-9_]*))\s+SET\s+/i
      UPDATE_JOIN_PATTERN = /\b(?:FROM|JOIN)\b/i

      SqlContext = Struct.new(:adapter, keyword_init: true) do
        def adapter!
          self.adapter ||= ActiveRecord::ConnectionAdapters::SQLite3Adapter.new({ adapter: "sqlite3", database: ":memory:" })
        end

        def close!
          adapter&.disconnect!
          self.adapter = nil
        end
      end

      ReplayPlan = Struct.new(
        :versions,
        :step_classifications,
        :last_opaque_index,
        :head_version,
        :head_schema,
        :model_index,
        :last_outbox_create,
        :last_sync_meta_create,
        :seed_templates,
        :context,
        keyword_init: true
      )

      Check = Struct.new(:name, :status, :detail, keyword_init: true) do
        def ok? = status != :error
      end

      Report = Struct.new(:lock_path, :checks, :replayed_versions, keyword_init: true) do
        def ok? = checks.all?(&:ok?)

        def errors
          checks.reject(&:ok?).map { |c| "#{c.name}: #{c.detail}" }
        end

        def to_s
          lines = ["InstantRecord schema lock check — #{lock_path}"]
          checks.each do |check|
            badge = check.ok? ? "OK" : "ERROR"
            lines << format("  [%-8s] %-24s %s", badge, check.name, check.detail)
          end
          lines.join("\n")
        end
      end

      class << self
        def path(root)
          File.join(root.to_s, FILENAME)
        end

        def generate(root:, baseline: nil, migration_paths: nil, existing: nil, only_files: nil)
          plan = BrowserMigrations.plan(root: root, baseline: baseline, migration_paths: migration_paths, only_files: only_files)
          validate_immutability!(plan, existing) if existing

          baseline_int = plan["baseline"]
          baseline_schema_sql = build_baseline_schema_sql(
            root: root,
            baseline: baseline_int,
            migration_paths: migration_paths,
            only_files: only_files,
            existing: existing
          )

          versions = []
          with_sqlite do |conn|
            baseline_schema_sql.each { |sql| execute_sql(conn, sql) }

            plan.fetch("migrations", {}).sort_by { |v, _| v.to_i }.each do |version_str, statements|
              version_int = version_str.to_i
              apply_version_transactionally!(conn, version_int, statements)
              versions << {
                "version" => version_int,
                "digest" => plan.fetch("history").fetch(version_str),
                "statements" => statements,
                "schema_sql" => snapshot_schema_sql(conn)
              }
            end
          end

          lock = {
            "lockfile_version" => LOCKFILE_VERSION,
            "schema_version" => plan["version"],
            "baseline" => baseline_int,
            "versions" => versions
          }
          lock["baseline_schema_sql"] = baseline_schema_sql unless baseline_schema_sql.empty?
          lock
        end

        def write!(root:, baseline: nil, migration_paths: nil, lock_path: nil, force: false, only_files: nil)
          target = lock_path || path(root)
          existing = !force && File.file?(target) ? JSON.parse(File.read(target)) : nil
          lock = generate(root: root, baseline: baseline, migration_paths: migration_paths, existing: existing, only_files: only_files)
          FileUtils.mkdir_p(File.dirname(target))
          File.write(target, JSON.pretty_generate(lock) + "\n")
          lock
        end

        def verify(root:, baseline: nil, migration_paths: nil, models: nil, lock_path: nil, only_files: nil)
          report = Report.new(lock_path: lock_path || path(root), checks: [], replayed_versions: [])

          lock = check_lockfile(report)
          return report unless lock

          plan = check_plan(report, root: root, baseline: baseline, migration_paths: migration_paths, only_files: only_files)
          return report unless plan

          # A wrong schema version or baseline is reported, but does not stop the replay.
          check_schema_version(report, lock, plan, scoped: !only_files.nil?)
          return report unless check_migration_history(report, lock, plan)

          replay_upgrade_ladder!(report, lock, index_models(models))
          report
        end

        private

        def add_check(report, name, status, detail)
          report.checks << Check.new(name: name, status: status, detail: detail)
        end

        def check_lockfile(report)
          target = report.lock_path
          unless File.file?(target)
            add_check(report, "lockfile", :error, "missing #{target} (run `bin/rails instant_record:schema:lock`)")
            return
          end

          lock = parse_lockfile(target)
          unless lock.is_a?(Hash) && lock["lockfile_version"] == LOCKFILE_VERSION && lock["versions"].is_a?(Array)
            add_check(report, "lockfile", :error, "invalid or unsupported lockfile format")
            return
          end

          add_check(report, "lockfile", :ok, "v#{lock['lockfile_version']} (#{lock['versions'].size} versions)")
          lock
        end

        def check_plan(report, **options)
          BrowserMigrations.plan(**options)
        rescue BuildError => e
          add_check(report, "migrations plan", :error, e.message)
          nil
        end

        def check_schema_version(report, lock, plan, scoped: false)
          version_ok = scoped ? (plan["version"].to_i >= lock["schema_version"].to_i) : (lock["schema_version"] == plan["version"])
          if !version_ok
            add_check(report, "schema version", :error,
              "lockfile is at #{lock['schema_version']}, db/schema.rb is at #{plan['version']} (run `bin/rails instant_record:schema:lock`)")
          elsif lock["baseline"] != plan["baseline"]
            add_check(report, "schema baseline", :error,
              "lockfile baseline #{lock['baseline'].inspect} differs from configured #{plan['baseline'].inspect}")
          else
            add_check(report, "schema version", :ok, plan["version"].to_s)
          end
        end

        def check_migration_history(report, lock, plan)
          drift_errors = compare_versions(plan, lock)
          drift_errors.each { |message| add_check(report, "migration history", :error, message) }
          return false if drift_errors.any?

          add_check(report, "migration history", :ok, "all #{lock['versions'].size} locked versions immutable and current")
          true
        end

        def parse_lockfile(path)
          JSON.parse(File.read(path))
        rescue JSON::ParserError
          nil
        end

        def validate_immutability!(plan, existing)
          baseline_int = plan["baseline"]
          current_migrations = plan.fetch("migrations", {})
          current_history = plan.fetch("history", {})

          Array(existing["versions"]).each do |entry|
            version_str = entry["version"].to_i.to_s
            next if baseline_int && entry["version"].to_i <= baseline_int

            unless current_migrations.key?(version_str)
              raise BuildError, "Published browser migration #{version_str} was removed from #{FILENAME}. Add a new migration instead."
            end

            if current_history[version_str] != entry["digest"] || current_migrations[version_str] != entry["statements"]
              raise BuildError, "Published browser migration #{version_str} changed from #{FILENAME}. Add a new migration instead."
            end
          end
        end

        def compare_versions(plan, lock)
          errors = []
          baseline_int = plan["baseline"]
          current_migrations = plan.fetch("migrations", {})
          current_history = plan.fetch("history", {})
          locked_by_version = lock["versions"].each_with_object({}) { |entry, map| map[entry["version"].to_i.to_s] = entry }

          locked_by_version.each do |version_str, entry|
            next if baseline_int && version_str.to_i <= baseline_int

            unless current_migrations.key?(version_str)
              errors << "published migration #{version_str} was deleted"
              next
            end

            expected_digest = Digest::SHA256.hexdigest(JSON.generate(entry["statements"]))
            if entry["digest"] != expected_digest
              errors << "lockfile digest mismatch for migration #{version_str}"
            elsif current_history[version_str] != entry["digest"] || current_migrations[version_str] != entry["statements"]
              errors << "published migration #{version_str} changed; add a new migration instead"
            end
          end

          current_migrations.each_key do |version_str|
            unless locked_by_version.key?(version_str)
              errors << "migration #{version_str} is not recorded in #{FILENAME} (run `bin/rails instant_record:schema:lock`)"
            end
          end

          errors
        end

        def build_baseline_schema_sql(root:, baseline:, migration_paths:, existing:, only_files: nil)
          return [] if baseline.nil?

          if existing && existing["baseline"] == baseline && existing["baseline_schema_sql"].is_a?(Array) && !existing["baseline_schema_sql"].empty?
            return existing["baseline_schema_sql"]
          end

          # Compile migrations <= baseline from migration_paths if available so
          # post-baseline upgrades can replay against a real baseline schema.
          full_plan = BrowserMigrations.plan(root: root, baseline: nil, migration_paths: migration_paths, only_files: only_files)
          pre = full_plan.fetch("migrations", {}).select { |v, _| v.to_i <= baseline }
          return [] if pre.empty?

          with_sqlite do |conn|
            pre.sort_by { |v, _| v.to_i }.each do |v, stmts|
              apply_version_transactionally!(conn, v.to_i, stmts)
            end
            snapshot_schema_sql(conn)
          end
        rescue BuildError
          []
        end
      end
    end
  end
end

require_relative "schema_lock/upgrade_ladder"
require_relative "schema_lock/sqlite_helpers"
require_relative "schema_lock/outbox_verification"
