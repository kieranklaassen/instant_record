module InstantRecord
  class Compiler
    class ReachabilityTracer
      private

      def resolve_visitor_edges!(rel, visitor)
        # 1. Constant references: check exact/longer matches across BOTH tables before falling back to prefixes,
        # so a parent namespace like `Slack` never shadows `Slack::FakeReplyJob` in app/jobs/.
        visitor.constants.each do |ref|
          name = constant_name(ref, @known_constants)
          target_rel = @known_constants[name]
          next unless target_rel

          if stageable_constants.key?(name)
            enqueue(target_rel)
          elsif !@staged_extra_files.include?(target_rel)
            const_name = ref[:segments].join("::")
            @errors << "Missing symbol #{const_name} referenced at #{rel}:#{ref[:line]} — " \
                       "defined in #{target_rel} (outside local-first island). " \
                       "Wrap server-only code in `server_only do ... end` or add it to `include: { files: [#{target_rel.inspect}] }`."
          end
        end

        # 2. ActiveRecord associations -> stage target model or flag missing model.
        visitor.associations.each do |assoc|
          ref = { segments: assoc[:class_name].split("::"), top_level: false, namespace: assoc[:namespace] }
          model_rel = stageable_constants[constant_name(ref, stageable_constants)]
          if model_rel
            enqueue(model_rel)
          elsif !assoc[:through]
            expected = "app/models/#{ActiveSupport::Inflector.underscore(assoc[:class_name])}.rb"
            unless safe_source_file?(expected)
              @errors << "Missing model #{assoc[:class_name]} for association :#{assoc[:name]} at #{rel}:#{assoc[:line]} " \
                         "(expected #{expected})."
            end
          end
        end

        # 3. Render calls -> stage matching partials/templates or flag missing template.
        visitor.renders.each do |ref|
          matches = find_rendered(rel, ref)
          matches.each { |path| enqueue(path) }
          next if matches.any?

          label, hint_key = ref[:kind] == :partial ? %w[partial partials] : %w[template views]
          @errors << "Missing #{label} #{ref[:target].inspect} rendered at #{rel}:#{ref[:line]} " \
                     "(searched under app/views/#{view_dir_for(rel)}). Add the file or declare include: { #{hint_key}: [...] }."
        end

        # 4. Controller layout declarations.
        visitor.layouts.each do |ref|
          matches = find_view_files("layouts", ref[:target], partial: false)
          matches.each { |path| enqueue(path) }
          next if matches.any?

          @errors << "Missing layout #{ref[:target].inspect} declared at #{rel}:#{ref[:line]} " \
                     "(expected app/views/layouts/#{ref[:target]}.html.erb)."
        end

        # 5. Controller helper declarations.
        visitor.helper_decls.each do |decl|
          helper_rel =
            if decl[:kind] == :name
              resolve_helper_override(decl[:value])
            else
              candidate = stageable_constants[decl[:value]]
              candidate if candidate&.start_with?("app/helpers/")
            end
          if helper_rel
            enqueue(helper_rel)
          else
            @errors << "Missing helper #{decl[:value].inspect} declared at #{rel}:#{decl[:line]}."
          end
        end

        # 6. Helper method calls in views, controllers, and helpers -> stage helper that defines them.
        visitor.bare_calls.each do |method_name|
          helpers_defining(method_name).each { |helper_rel| enqueue(helper_rel) }
        end
      end

      def record_model_metadata(rel, visitor)
        model_name = const_from_rel(rel, "app/models/")
        if visitor.sync_scope_column || visitor.sync_scope_policy
          sync_scope = { "column" => visitor.sync_scope_column, "policy" => visitor.sync_scope_policy }
        end

        @model_metadata[model_name] = {
          "name" => model_name,
          "explicit_table_name" => visitor.table_name,
          "table" => nil,
          "file" => rel,
          "superclass" => visitor.superclass,
          "abstract_class" => visitor.abstract_class || model_name == "ApplicationRecord",
          "includes" => visitor.includes,
          "active_record" => false,
          "syncable" => visitor.syncable,
          "sync_window" => visitor.sync_window,
          "unread_sync_window" => visitor.unread_sync_window,
          "sync_scope" => sync_scope,
          "sync_file" => visitor.sync_file
        }
      end

      # Post-BFS inheritance resolution: handles multi-level STI, abstract base
      # models, and Syncable inherited via superclass or concern.
      def resolve_model_inheritance!
        @model_metadata.each do |name, meta|
          chain = superclass_chain(name)
          is_ar = meta["syncable"] ||
            chain.any? { |sup| sup == "ApplicationRecord" || sup == "ActiveRecord::Base" }
          meta["active_record"] = is_ar

          # Propagate Syncable from included concerns or concrete/abstract ancestors.
          meta["syncable"] ||= meta["includes"].any? { |inc| @concern_syncable.include?(inc) } ||
            chain.any? { |sup| @model_metadata.dig(sup, "syncable") }

          # A window is the model's that includes the concern, and no heir's.
          unless meta["sync_window"] || meta["unread_sync_window"]
            meta["includes"].each { |inc| meta.merge!(@concern_windows[inc]) if @concern_windows.key?(inc) }
          end

          # Resolve table name: abstract models own no table; STI children share
          # their highest concrete ActiveRecord ancestor's table.
          next unless is_ar && !meta["abstract_class"]

          owner = chain.reverse.find { |sup| @model_metadata[sup] && !@model_metadata[sup]["abstract_class"] } || name
          meta["table"] = meta["explicit_table_name"] || @model_metadata[owner]["explicit_table_name"] ||
            ActiveSupport::Inflector.tableize(owner)
        end
      end

      def superclass_chain(model_name)
        chain = []
        seen = Set.new([model_name])
        cur = @model_metadata.dig(model_name, "superclass")
        while cur && !seen.include?(cur)
          seen << cur
          chain << cur
          cur = @model_metadata.dig(cur, "superclass")
        end
        chain
      end

      # Warn if a staged concrete model has STI subclasses in app/models/ that weren't staged.
      def check_sti_subclasses!
        return unless @island_mode

        concrete_staged = @model_metadata.reject { |_, meta| meta["abstract_class"] }
        return if concrete_staged.empty?

        unstaged_models = @model_files.reject { |rel| @staged[:models].include?(rel) || rel.start_with?("app/models/concerns/") }
        return if unstaged_models.empty?

        leaf_pattern = word_bounded_union(concrete_staged.keys.map { |name| name.split("::").last }.uniq)
        subclasses_by_parent = Hash.new { |h, k| h[k] = [] }

        unstaged_models.each do |rel|
          source = read_source("#{@source_root_prefix}#{rel}")
          next if ascii_compatible_source?(source) && !(source.include?("<") && leaf_pattern.match?(source))

          superclass = find_in_source(source, SuperclassVisitor.new)
          subclasses_by_parent[superclass] << const_from_rel(rel, "app/models/") if concrete_staged.key?(superclass)
        end

        subclasses_by_parent.each do |parent, kids|
          kids.sort!
          @diagnostics << {
            "level" => "warning",
            "kind" => "sti_subclass",
            "file" => @model_metadata.dig(parent, "file"),
            "line" => 1,
            "message" => "Model #{parent} has unstaged subclass(es) #{kids.join(', ')}. " \
                         "If using STI, add include: { models: #{kids.inspect} }."
          }
        end
      end

      # What +visitor+ finds in +source+, if that parses.
      def find_in_source(source, visitor)
        parsed = Prism.parse(source)
        return unless parsed.success?

        parsed.value.accept(visitor)
        visitor.found
      end

      # The first name +ref+ may go by that is in +known+: its own path from the innermost
      # namespace outwards, then the same for each shorter path.
      def constant_name(ref, known)
        segments = ref[:segments]
        namespace = ref[:top_level] ? [] : ref[:namespace]
        segments.length.downto(1) do |len|
          path = segments.first(len).join("::")
          namespace.length.downto(1) do |depth|
            name = "#{namespace.first(depth).join("::")}::#{path}"
            return name if known.key?(name)
          end
          return path if known.key?(path)
        end
        nil
      end

      def find_rendered(rel, ref)
        resolve_render_target(ref[:target], view_dir_for(rel), partial: ref[:kind] == :partial)
      end

      def resolve_render_target(target, current_dir, partial:)
        cleaned = target.delete_prefix("/")
        return find_view_files(current_dir, cleaned, partial: partial) unless cleaned.include?("/")

        *dirs, leaf = cleaned.split("/")
        find_view_files(dirs.join("/"), leaf, partial: partial)
      end

      def find_view_files(dir, name, partial:)
        prefix = dir.empty? ? "app/views" : "app/views/#{dir}"
        leaf = partial ? "_#{name.delete_prefix('_')}" : name
        # The dot makes a US-ASCII name UTF-8, as the file names are.
        dotted = "#{prefix}/#{leaf}."

        # Raises when the name's encoding can't be compared with the file names'.
        @non_ascii_view&.start_with?(dotted)
        views_by_stem.fetch(dotted.chop, [])
      end

      def view_dir_for(rel)
        if rel.end_with?(".erb")
          dir = File.dirname(rel).delete_prefix("app/views").delete_prefix("/")
          dir == "." ? "" : dir
        elsif rel.start_with?("app/controllers/")
          rel.delete_prefix("app/controllers/").delete_suffix("_controller.rb")
        else
          ""
        end
      end

      def resolve_model_override(entry)
        resolve_override(entry, "app/models/") { ActiveSupport::Inflector.underscore(entry) }
      end

      def resolve_controller_override(entry)
        resolve_override(entry, "app/controllers/") do
          entry.end_with?("_controller") ? entry : "#{ActiveSupport::Inflector.underscore(entry)}_controller"
        end
      end

      def resolve_helper_override(entry)
        resolve_override(entry, "app/helpers/") do
          "#{ActiveSupport::Inflector.underscore(entry).delete_suffix("_helper")}_helper"
        end
      end

      # The file under +dir+ that +entry+ names by path, by constant, or by the stem the block makes of it.
      def resolve_override(entry, dir)
        rel = sanitize_relative_path(entry)
        return rel if rel&.start_with?(dir) && safe_source_file?(rel)

        candidate = stageable_constants[entry]
        return candidate if candidate&.start_with?(dir)

        rel = sanitize_relative_path("#{dir}#{yield}.rb")
        rel if rel && safe_source_file?(rel)
      end

      def resolve_view_override(entry, partial:)
        rel = sanitize_relative_path(entry)
        return [rel] if rel&.start_with?("app/views/") && safe_source_file?(rel)

        entry.include?("..") ? [] : resolve_render_target(entry, "", partial: partial)
      end
    end
  end
end
