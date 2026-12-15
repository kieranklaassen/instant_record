module InstantRecord
  module Native
    module Dev
      # What a compiled app would hold, its models and the pages it draws, and
      # how its code is read again.
      class Plan
        def initialize(app, root, say: ->(line) { warn line })
          @app = app
          @root = root
          @say = say
        end

        def runtime(folder:) = Runtime.new(root: @root, folder: folder, models: -> { made[:models] }, routes: -> { made[:routes] }, reload: method(:reload))

        private

        def made
          @made ||= begin
            settings = @app.config.instant_record
            manifest = InstantRecord::Compiler.manifest(root: @root, island: settings.island, overrides: settings.include, native: true, migration_paths: @app.config.paths["db/migrate"].existent)
            { models: InstantRecord::Compiler::EntryBuilder.app_models(manifest: manifest, models: discovered),
              routes: @routes = manifest.local_routes.map { |route| "#{route["method"]} #{route["path"]}" }.uniq }
          rescue InstantRecord::Compiler::BuildError => error
            @say.call("A build of this app would stop: #{error.message.lines.first&.strip}")
            # The pages on show are still this app's.
            { models: discovered, routes: @routes || [] }
          end
        end

        # Not what was synced before this reload, whose classes are gone.
        def discovered = InstantRecord::Host.discover_syncable_models.map(&:name).uniq.sort

        def reload(paths)
          # Which models sync, and which pages are local, may be another's now.
          @made = nil if paths.any? { |path| path.include?("/app/models/") || path.include?("/app/controllers/") || !path.include?("/app/") }
          InstantRecord.sync
          @app.reloaders.each(&:execute)
          @app.reloader.reload!
          ActionView::LookupContext::DetailsKey.clear if defined?(ActionView::LookupContext)
        end
      end
    end
  end
end
