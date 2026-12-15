module InstantRecord
  class Compiler
    class SchemaLock
      class << self
        private

        def seed_rows_and_outbox!(db, version, plan, tables, table_infos)
          context = plan.context
          has_sync_meta = tables.include?("instant_record_sync_metadata")
          has_outbox = tables.include?("instant_record_outbox")

          seeded_ids = []
          populated_tables = Set.new
          outbox_stmt = nil

          db.execute("BEGIN")
          begin
            if has_sync_meta
              db.execute(
                SYNC_METADATA_INSERT_SQL,
                ["schema_version", format("%020d", version.to_i), SEED_NOW, SEED_NOW]
              )
              populated_tables << "instant_record_sync_metadata"
            end

            templates = table_infos ? plan.seed_templates : {}.compare_by_identity # Columns read here are never seen again.

            tables.each_with_index do |table, idx|
              next if INTERNAL_TABLE_SET.include?(table)

              columns = table_infos ? table_infos[table] : table_info(db, table, context)
              next if columns.nil? || columns.empty?

              template = templates[columns] ||= build_seed_template(table, columns)
              values, id_val, changes_json = seed_row_for(template, table, idx)
              db.execute(template[:insert_sql], values)
              populated_tables << table.downcase
              next unless has_outbox

              record_type = resolve_record_type(table, plan.model_index)
              record_id = (id_val || "rec-#{version}-#{idx}").to_s
              mutation_id = "replay-#{version}-#{table}-create"

              outbox_stmt ||= db.prepare(OUTBOX_INSERT_SQL)
              outbox_stmt.execute!(mutation_id, record_type, record_id, "create", changes_json, 0, SEED_NOW, SEED_NOW)
              seeded_ids << mutation_id
            end

            populated_tables << "instant_record_outbox" if has_outbox && !seeded_ids.empty?
            db.execute("COMMIT")
          rescue StandardError
            begin
              db.execute("ROLLBACK")
            rescue StandardError
            end
            raise
          ensure
            outbox_stmt&.close unless outbox_stmt&.closed?
          end

          [seeded_ids, populated_tables]
        end

        def build_seed_template(table, columns)
          specs = []
          quoted_cols = []
          columns.each_with_index do |(_cid, raw_name, raw_type, _notnull, dflt, raw_pk), col_idx|
            name = raw_name.to_s
            type = raw_type.to_s.downcase
            pk = raw_pk.to_i > 0
            quoted_cols << quote_column_name(name)

            kind, const_val =
              if name == "id" && !type.include?("int")
                [:str_id, nil]
              elsif pk && type.include?("int")
                [:int_pk, nil]
              elsif name == "sync_state"
                [:const, "pending"]
              elsif name == "server_version"
                [:const, 0]
              elsif name == "created_at" || name == "updated_at" || type.include?("datetime") || type.include?("timestamp")
                [:const, SEED_NOW]
              elsif type.include?("date")
                [:const, "2026-11-20"]
              elsif type.include?("bool")
                [:const, 0]
              elsif type.include?("int")
                [:const, dflt ? dflt.to_i : (col_idx + 1)]
              elsif type.include?("float") || type.include?("real") || type.include?("dec") || type.include?("num")
                [:const, 1.0]
              elsif type.include?("blob")
                [:const, "seed"]
              else
                [:str_col, "seed-#{table}-#{name}-"]
              end

            specs << [name, kind, const_val]
          end

          placeholders = Array.new(specs.size, "?").join(", ")
          {
            specs: specs,
            rows: {},
            insert_sql: "INSERT INTO #{quote_table_name(table)} (#{quoted_cols.join(', ')}) VALUES (#{placeholders})"
          }
        end

        def seed_row_for(template, table, idx)
          cached = template[:rows][idx]
          return cached if cached

          specs = template[:specs]
          values = Array.new(specs.size)
          changes = {}
          id_val = nil

          specs.each_with_index do |(name, kind, const_val), i|
            val =
              case kind
              when :const then const_val
              when :str_id then "seed-#{table}-#{idx}"
              when :int_pk then idx + 1
              else "#{const_val}#{idx}"
              end
            values[i] = val
            id_val = val if name == "id"
            changes[name] = val unless name == "sync_state"
          end

          template[:rows][idx] = [values, id_val, JSON.generate(changes)]
        end

        def read_outbox_rows(db, context)
          read_rows(
            db,
            "SELECT id, record_type, record_id, operation, changes_payload, base_version, created_at, updated_at FROM instant_record_outbox ORDER BY created_at, id",
            context
          )
        end

        def verify_outbox_survival!(from_version, seeded_ids, surviving)
          surviving_ids = surviving.map { |row| row[0].to_s }
          missing = seeded_ids - surviving_ids
          unless missing.empty?
            raise "upgrade from #{from_version} lost #{missing.size} pending OutboxMutation row(s): #{missing.join(', ')}"
          end

          surviving.map do |row|
            JSON.parse(row[4].to_s)
          rescue JSON::ParserError => e
            raise "upgrade from #{from_version} corrupted OutboxMutation #{row[0]} JSON: #{e.message}"
          end
        end

        def verify_schema_parity!(from_version, head_schema, upgraded_schema)
          head_schema.each do |table, expected_cols|
            actual_cols = upgraded_schema[table]
            next if actual_cols == expected_cols

            unless actual_cols
              raise "upgrade from #{from_version} is missing table #{table.inspect} present at HEAD"
            end

            missing_cols = expected_cols - actual_cols
            extra_cols = actual_cols - expected_cols
            if missing_cols.any? || extra_cols.any?
              details = []
              details << "missing columns: #{missing_cols.to_a.sort.join(', ')}" if missing_cols.any?
              details << "extra columns: #{extra_cols.to_a.sort.join(', ')}" if extra_cols.any?
              raise "upgrade from #{from_version} drifted on table #{table.inspect} (#{details.join('; ')})"
            end
          end
        end

        def verify_outbox_compatibility!(from_version, head_version, surviving, parsed_changes, head_schema, model_index)
          has_global_upcasters = !OutboxUpcaster.registry.empty?

          surviving.each_with_index do |row, idx|
            changes = parsed_changes[idx]
            next unless changes.is_a?(Hash)

            record_type = row[1]
            model = find_model(record_type, model_index)
            has_model_upcasters = model && model.respond_to?(:instant_record_outbox_upcasters) && !model.instant_record_outbox_upcasters.empty?

            if has_global_upcasters || has_model_upcasters
              mutation = {
                id: row[0],
                record_type: record_type,
                record_id: row[2],
                operation: row[3],
                base_version: row[5].to_i,
                schema_version: from_version,
                changes: changes
              }

              mutation, changes = OutboxUpcaster.apply_global(mutation, changes)
              record_type = mutation[:record_type]
              model = find_model(record_type, model_index)
              changes = OutboxUpcaster.apply_for_model(model, changes, mutation) if model
            end

            table_name =
              if model && model.respond_to?(:table_name) && head_schema.key?(model.table_name)
                model.table_name
              else
                rt_str = record_type.to_s
                guess = model_index[:guessed_tables][rt_str] ||= rt_str.tableize
                head_schema.key?(guess) ? guess : nil
              end
            next unless table_name

            head_cols = head_schema.fetch(table_name)
            unknown = nil
            changes.each_key do |k|
              ks = k.is_a?(String) ? k : k.to_s
              next if ks == "sync_state" || head_cols.include?(ks)

              (unknown ||= []) << ks
            end
            next unless unknown

            raise "pending OutboxMutation from schema #{from_version} for #{record_type} carries column(s) " \
                  "#{unknown.join(', ')} missing at HEAD #{head_version}. Add an upcast_outbox transform on #{record_type}."
          end
        end

        def index_models(models)
          by_name = {}
          by_table = {}
          Array(models).each do |item|
            klass = item.is_a?(String) ? item.safe_constantize : item
            next unless klass.is_a?(Class)

            by_name[klass.name] = klass if klass.name
            by_table[klass.table_name] = klass if klass.respond_to?(:table_name) && klass.table_name
          end
          { by_name: by_name, by_table: by_table, guessed_names: {}, guessed_tables: {} }
        end

        def resolve_record_type(table, model_index)
          if (klass = model_index[:by_table][table]) && klass.name
            return klass.name
          end

          model_index[:guessed_names][table] ||= ActiveSupport::Inflector.classify(table)
        end

        def find_model(record_type, model_index)
          model_index[:by_name][record_type.to_s] || InstantRecord.synced_model(record_type)
        end
      end
    end
  end
end
