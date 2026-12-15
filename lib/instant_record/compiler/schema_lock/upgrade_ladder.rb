module InstantRecord
  class Compiler
    class SchemaLock
      class << self
        private

        def replay_upgrade_ladder!(report, lock, model_index)
          versions = lock["versions"].sort_by { |entry| entry["version"].to_i }
          baseline_sql = Array(lock["baseline_schema_sql"])
          context = SqlContext.new
          step_classifications = versions.map { |entry| classify_statements(entry["statements"]) }
          last_opaque_index = step_classifications.rindex { |classified| opaque?(classified) } || -1

          head_schema, snapshots = check_fresh_head_schema(report, baseline_sql, versions, step_classifications, context)
          return if head_schema.nil? || versions.empty?

          plan = ReplayPlan.new(
            versions: versions,
            step_classifications: step_classifications,
            last_opaque_index: last_opaque_index,
            head_version: lock["schema_version"],
            head_schema: head_schema,
            model_index: model_index,
            last_outbox_create: last_matching_step_index(versions, OUTBOX_TABLE_PATTERN),
            last_sync_meta_create: last_matching_step_index(versions, SYNC_METADATA_TABLE_PATTERN),
            seed_templates: {}.compare_by_identity,
            context: context
          )

          # Replay from EVERY historical version V_i (plus baseline if present) up to HEAD.
          starting_points = []
          unless baseline_sql.empty?
            starting_points << {
              version: lock["baseline"],
              schema_sql: baseline_sql,
              start_idx: -1,
              snapshot: snapshots[:baseline]
            }
          end
          versions.each_with_index do |entry, idx|
            starting_points << {
              version: entry["version"],
              schema_sql: Array(entry["schema_sql"]),
              start_idx: idx,
              snapshot: snapshots[idx]
            }
          end

          starting_points.each do |start|
            report.replayed_versions << start[:version]
            check_replay(report, start, plan)
          end
        ensure
          context&.close!
        end

        # Reference HEAD schema built cleanly from start -> HEAD.
        def check_fresh_head_schema(report, baseline_sql, versions, step_classifications, context)
          snapshots = {}
          head_schema = with_sqlite do |db|
            # Only bytes without rows can start a replay; an unclassified statement may insert some.
            # A baseline must be schema DDL alone, so an UPDATE there rules them out too.
            restorable = db.respond_to?(:serialize) && db.respond_to?(:deserialize)
            latest = nil

            baseline_classified = classify_statements(baseline_sql)
            restorable &&= baseline_classified.none? { |kind, _| kind == :opaque || kind == :update }
            baseline_sql.each { |sql| execute_sql(db, sql) }
            unless baseline_sql.empty? || versions.empty?
              latest = snapshots[:baseline] = capture_snapshot(db, baseline_classified, nil, context, capture_bytes: restorable)
            end

            versions.each_with_index do |entry, idx|
              statements = entry["statements"]
              apply_version_transactionally!(db, entry["version"], statements)
              classified = step_classifications[idx]
              restorable &&= !opaque?(classified)
              unless statements.empty? && latest
                latest = capture_snapshot(db, classified, latest, context, capture_bytes: restorable)
              end
              snapshots[idx] = latest
            end

            verify_integrity!(db, context)
            latest ? latest[:col_sets] : introspect_tables(db, context)
          end
          add_check(report, "fresh HEAD schema", :ok, "#{head_schema.size} table(s), PRAGMA integrity_check ok")
          [head_schema, snapshots]
        rescue StandardError => e
          add_check(report, "fresh HEAD schema", :error, e.message)
          [nil, nil]
        end

        # Carries the columns of untouched tables over from the previous snapshot.
        # Unclassified statements can change any table, so all are read again.
        def capture_snapshot(db, classified, previous, context, capture_bytes:)
          schema_sql, tables, has_other_objects = read_master_snapshot(db, context)
          table_infos = {}
          col_sets = {}
          changed_tables = tables
          unless opaque?(classified)
            if previous
              table_infos = previous[:table_infos].dup
              col_sets = previous[:col_sets].dup
            end
            touched = tables_with_changed_columns(classified)
            changed_tables = tables.select { |table| touched.include?(table.downcase) }
          end
          changed_tables.each do |table|
            table_infos[table] = table_info(db, table, context)
            col_sets[table] = column_names(table_infos[table])
          end

          {
            schema_sql: schema_sql,
            tables: tables,
            table_infos: table_infos,
            col_sets: col_sets,
            bytes: (capture_bytes && !has_other_objects) ? db.serialize : nil
          }
        end

        def opaque?(classified)
          classified.any? { |kind, _| kind == :opaque }
        end

        def tables_with_changed_columns(classified)
          classified.filter_map { |kind, table| table if kind == :create_table || kind == :alter_add }.to_set
        end

        def column_names(table_info)
          table_info.to_set { |_cid, name| name.to_s }
        end

        def steps_touching(populated_tables, step_indexes, step_classifications)
          required = populated_tables.dup
          loop do
            size = required.size
            step_indexes.each do |idx|
              classified = step_classifications[idx]
              required.merge(classified.map(&:last)) if classified.any? { |_, table| required.include?(table) }
            end
            break if required.size == size
          end
          step_indexes.select { |idx| step_classifications[idx].any? { |_, table| required.include?(table) } }
        end

        def read_master_snapshot(db, context)
          rows = read_rows(
            db,
            "SELECT type, name, sql FROM sqlite_master WHERE sql IS NOT NULL AND name NOT LIKE 'sqlite_%' ORDER BY type DESC, name ASC",
            context
          )
          schema_sql = []
          tables = []
          has_other_objects = false
          rows.each do |type, name, sql|
            schema_sql << sql
            if type == "table"
              tables << name
            elsif type != "index"
              has_other_objects = true
            end
          end
          tables.sort!
          [schema_sql, tables, has_other_objects]
        end

        def classify_statements(statements)
          Array(statements).map { |sql| classify_statement(sql) }
        end

        def classify_statement(sql)
          s = sql.to_s.strip.sub(/;\s*\z/, "")
          return [:opaque, nil] if s.empty? || OPAQUE_SQL_PATTERN.match?(s)

          if (m = CREATE_TABLE_PATTERN.match(s))
            [:create_table, (m[1] || m[2]).downcase]
          elsif (m = CREATE_INDEX_PATTERN.match(s))
            [:create_index, (m[1] || m[2]).downcase]
          elsif (m = ALTER_ADD_PATTERN.match(s))
            [:alter_add, (m[1] || m[2]).downcase]
          elsif (m = SIMPLE_UPDATE_PATTERN.match(s)) && !UPDATE_JOIN_PATTERN.match?(s)
            [:update, (m[1] || m[2]).downcase]
          else
            [:opaque, nil]
          end
        end

        def check_replay(report, start, plan)
          name = "replay #{start[:version]}"
          preserved = replay_to_head!(start, plan)
          remaining = plan.versions.size - start[:start_idx] - 1
          add_check(report, name, :ok,
            "#{remaining} step(s) -> #{plan.head_version}, #{preserved} pending outbox row(s) preserved & compatible")
        rescue StandardError => e
          add_check(report, name, :error, e.message)
        end

        def replay_to_head!(start, plan)
          from_version = start[:version]
          context = plan.context
          snapshot = start[:snapshot] if start[:snapshot][:bytes] && start[:schema_sql] == start[:snapshot][:schema_sql]
          # With every later statement classified, steps that touch no populated table can be skipped.
          pruned = snapshot && plan.last_opaque_index <= start[:start_idx]

          with_sqlite do |db|
            tables = snapshot ? restore_snapshot!(db, snapshot, start, plan) : build_schema!(db, start, plan)
            seeded_ids, populated_tables = seed_rows_and_outbox!(db, from_version, plan, tables, snapshot && snapshot[:table_infos])

            step_indexes = ((start[:start_idx] + 1)...plan.versions.size).to_a
            step_indexes = steps_touching(populated_tables, step_indexes, plan.step_classifications) if pruned
            step_indexes.each do |idx|
              step = plan.versions[idx]
              apply_version_transactionally!(db, step["version"], step["statements"])
            end

            verify_integrity!(db, context)
            has_outbox = pruned ? tables.include?("instant_record_outbox") : table_exists?(db, "instant_record_outbox", context)
            surviving = has_outbox ? read_outbox_rows(db, context) : []
            parsed_changes = verify_outbox_survival!(from_version, seeded_ids, surviving)
            upgraded_schema =
              if pruned
                pruned_schema(db, snapshot, populated_tables, step_indexes, plan)
              else
                introspect_tables(db, context)
              end
            verify_schema_parity!(from_version, plan.head_schema, upgraded_schema)
            verify_outbox_compatibility!(from_version, plan.head_version, surviving, parsed_changes, plan.head_schema, plan.model_index)

            seeded_ids.size
          end
        end

        def restore_snapshot!(db, snapshot, start, plan)
          db.deserialize(snapshot[:bytes])
          ensure_gem_tables_from_snapshot!(db, snapshot[:tables], start[:start_idx], plan.last_outbox_create, plan.last_sync_meta_create)
        end

        def build_schema!(db, start, plan)
          start[:schema_sql].each { |sql| execute_sql(db, sql) }
          ensure_gem_tables!(db, start[:start_idx], plan.last_outbox_create, plan.last_sync_meta_create, plan.context)
          table_names(db, plan.context)
        end

        # The columns at HEAD of a pruned replay. Only altered tables need reading;
        # one that is neither populated nor altered counts as HEAD has it.
        def pruned_schema(db, snapshot, populated_tables, step_indexes, plan)
          altered = tables_with_changed_columns(step_indexes.flat_map { |idx| plan.step_classifications[idx] })

          plan.head_schema.to_h do |table, head_columns|
            name = table.downcase
            columns =
              if altered.include?(name)
                column_names(table_info(db, table, plan.context))
              elsif populated_tables.include?(name)
                snapshot[:col_sets][table]
              else
                head_columns
              end
            [table, columns]
          end
        end
      end
    end
  end
end
