module InstantRecord
  class Compiler
    class SchemaLock
      class << self
        private

        def with_sqlite
          db = ::SQLite3::Database.new(":memory:")
          yield db
        ensure
          db&.close unless db&.closed?
        end

        def execute_sql(db, sql)
          db.execute_batch(sql)
        end

        def apply_version_transactionally!(db, version, statements)
          return if statements.empty?

          db.execute("BEGIN IMMEDIATE")
          begin
            statements.each { |sql| db.execute_batch(sql) }
            db.execute("COMMIT")
          rescue StandardError => e
            begin
              db.execute("ROLLBACK")
            rescue StandardError
            end
            raise BuildError, "migration #{version} failed inside transaction: #{e.message}"
          end
        end

        def snapshot_schema_sql(db, context = nil)
          read_rows(
            db,
            "SELECT sql FROM sqlite_master WHERE sql IS NOT NULL AND name NOT LIKE 'sqlite_%' ORDER BY type DESC, name ASC",
            context
          ).map(&:first)
        end

        def introspect_tables(db, context = nil)
          table_names(db, context).each_with_object({}) do |table, map|
            map[table] = column_names(table_info(db, table, context))
          end
        end

        def table_names(db, context = nil)
          read_rows(db, "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name ASC", context).map(&:first)
        end

        # Rows of cid, name, type, notnull, dflt_value, pk.
        def table_info(db, table, context = nil)
          read_rows(db, "PRAGMA table_info(#{quote_table_name(table)})", context)
        end

        # Every replay reads the whole schema, so these reads skip Active Record.
        # It still words the error of one that fails. The read is not run again: the
        # first attempt can change what a second one sees.
        def read_rows(db, sql, context = nil)
          unless ActiveRecord.query_transformers.empty?
            sql = with_error_adapter(context) { |adapter| adapter.send(:preprocess_query, sql) } # Query log tags are part of some error texts.
          end
          begin
            db.prepare(sql) do |statement|
              rows = []
              while (row = statement.step)
                rows << row
              end
              rows
            end
          rescue StandardError => e
            raise with_error_adapter(context) { |adapter| adapter.send(:translate_exception_class, e, sql, []) }
          end
        end

        def with_error_adapter(context)
          return yield context.adapter! if context

          adapter = ActiveRecord::ConnectionAdapters::SQLite3Adapter.new({ adapter: "sqlite3", database: ":memory:" })
          yield adapter
        ensure
          adapter&.disconnect!
        end

        def quote_table_name(table)
          ActiveRecord::ConnectionAdapters::SQLite3Adapter.quote_table_name(table)
        end

        def quote_column_name(col)
          ActiveRecord::ConnectionAdapters::SQLite3Adapter.quote_column_name(col)
        end

        def table_exists?(db, name, context = nil)
          read_rows(db, "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = '#{::SQLite3::Database.quote(name)}'", context).any?
        end

        def last_matching_step_index(versions, pattern)
          idx = versions.rindex { |step| Array(step["statements"]).any? { |sql| pattern.match?(sql) } }
          idx || -1
        end

        def ensure_gem_tables_from_snapshot!(db, tables, start_idx, last_outbox_create, last_sync_meta_create)
          added = nil
          if last_outbox_create <= start_idx && !tables.include?("instant_record_outbox")
            execute_sql(db, OUTBOX_TABLE_DDL)
            (added ||= []) << "instant_record_outbox"
          end
          if last_sync_meta_create <= start_idx && !tables.include?("instant_record_sync_metadata")
            execute_sql(db, SYNC_METADATA_TABLE_DDL)
            (added ||= []) << "instant_record_sync_metadata"
          end
          added ? (tables + added).sort : tables
        end

        def ensure_gem_tables!(db, start_idx, last_outbox_create, last_sync_meta_create, context)
          if !table_exists?(db, "instant_record_outbox", context) && last_outbox_create <= start_idx
            execute_sql(db, OUTBOX_TABLE_DDL)
          end
          if !table_exists?(db, "instant_record_sync_metadata", context) && last_sync_meta_create <= start_idx
            execute_sql(db, SYNC_METADATA_TABLE_DDL)
          end
        end

        def verify_integrity!(db, context = nil)
          result = read_rows(db, "PRAGMA integrity_check", context).map(&:first)
          raise "SQLite PRAGMA integrity_check failed: #{result.join(', ')}" unless result == ["ok"]
        end
      end
    end
  end
end
