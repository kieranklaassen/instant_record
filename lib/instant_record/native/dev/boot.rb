require "instant_record/native/dev"
require "instant_record/native/dev/server"
require "instant_record/native/dev/runner"
require "instant_record/native/dev/watcher"

module InstantRecord
  module Native
    module Dev
      # The engine's process. It is started with the app's config/application
      # read and nothing more (Command), makes the process the client, boots
      # the app, and listens.
      module Boot
        # The router and controllers are asked directly. Who may ask is
        # decided at the engine's door and by the app's LocalPages.
        UNNEEDED = %w[ActionDispatch::HostAuthorization ActionDispatch::SSL ActionDispatch::Reloader ActionDispatch::ShowExceptions
          ActionDispatch::DebugExceptions ActionDispatch::Static ActiveRecord::Migration::CheckPending WebConsole::Middleware].freeze

        # No connection of this process may be the server's: a model that
        # connects by itself is refused what is not a file in the engine's folder.
        module OnlyReplicas
          def self.folder = @folder

          def self.in(folder)
            @folder = File.realpath(folder)
            ActiveRecord::ConnectionAdapters::ConnectionHandler.prepend(self)
          end

          def self.check(config)
            path = File.expand_path(config.database.to_s)
            inside = path.start_with?("#{folder}/") && !path.include?("..")
            return if config.adapter == "sqlite3" && inside

            raise ActiveRecord::AdapterNotSpecified, "The development engine holds only its own SQLite files, and something connects to #{config.adapter} #{config.database}"
          end

          def establish_connection(config, **options)
            OnlyReplicas.check(ActiveRecord::Base.configurations.resolve(config))
            super
          end
        end

        module_function

        def run
          Engine.new(Rails.application, prepare).run
        end

        # The app, booted as the client. Gives its root.
        def prepare
          app = Rails.application
          root = app.root.to_s
          abort "The development engine runs in a local environment, and this is #{Rails.env}." unless Rails.env.local?

          Dev.prepare(root)
          $stdout.sync = true
          become_client(app, Dev.folder(root))
          app.initialize!
          require "instant_record/native/dev/runtime"
          require "instant_record/compiler"
          check_connections
          ActionController::Base.allow_forgery_protection = false if defined?(ActionController::Base)
          ActionMailer::Base.perform_deliveries = false if defined?(ActionMailer::Base)
          root
        end

        def become_client(app, folder)
          ENV.delete_if { |name, _| name == "DATABASE_URL" || name.end_with?("_DATABASE_URL") }
          InstantRecord::Host.define_singleton_method(:browser?) { true }
          folder = File.realpath(folder)
          safe = { Rails.env => replaced(app, folder) }
          app.config.define_singleton_method(:database_configuration) { safe }
          app.config.paths["log"] = "log/instant_record_dev.log"
          UNNEEDED.each { |name| app.config.middleware.delete(name.safe_constantize) if name.safe_constantize }
          ActiveSupport.on_load(:active_record) { OnlyReplicas.in(folder) }
        end

        # Every database the app names, as an empty file here.
        def replaced(app, folder)
          named = app.config.database_configuration[Rails.env]
          names = named.is_a?(Hash) && named.values.any? && named.values.all?(Hash) ? named.keys : ["primary"]
          FileUtils.mkdir_p(File.join(folder, "none"), mode: 0o700)
          names.to_h { |name| [name, { "adapter" => "sqlite3", "database" => File.join(folder, "none", "#{name.to_s.gsub(/\W/, "_")}.sqlite3") }] }
        end

        def check_connections
          ActiveRecord::Base.configurations.configs_for(env_name: Rails.env, include_hidden: true).each { |config| OnlyReplicas.check(config) }
          ActiveRecord::Base.connection_handler.connection_pool_list(:all).each { |pool| OnlyReplicas.check(pool.db_config) }
        end
      end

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
              routes: manifest.local_routes.map { |route| "#{route["method"]} #{route["path"]}" }.uniq }
          rescue InstantRecord::Compiler::BuildError => error
            @say.call("A build of this app would stop: #{error.message.lines.first&.strip}")
            { models: discovered, routes: [] }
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

      # Puts the parts together, and says in the terminal what happens.
      class Engine
        def initialize(app, root)
          @app = app
          @root = root
          @runner = Runner.new
          @redraws = {}
          @count = 0
          @lock = Mutex.new
          @runtime = Plan.new(app, root, say: method(:say)).runtime(folder: File.realpath(Dev.replicas(root)))
          @server = Server.new(call: method(:call), drawn: method(:drawn))
          @watcher = Watcher.new(root) { |paths| saved(paths) }
        end

        def run
          @runner.wait do
            Bridge.install
            @app.executor.wrap { begin_app }
          end
          @server.start
          @watcher.start
          Dev.announce(@root, url: @server.url, key: @server.key)
          at_exit { Dev.withdraw(@root) }
          %w[TERM INT].each { |signal| trap(signal) { exit } }
          say "The development engine is ready. Open the debug app, then save a file in app/."
          # What this was started by is gone, so this goes too.
          parent = Process.ppid
          sleep 1 while Process.ppid == parent
        end

        private

        def say(line) = $stdout.puts("[native] #{line}")

        def begin_app
          @runtime.load_app
        rescue *Runtime::FAILURES => error
          # The next good save puts it right.
          say "The app does not load: #{@runtime.describe(error)}"
          @runtime.broken(error)
        end

        def call(input, network, &answer)
          id, entry = input["session"].to_s, input["entry"].to_s
          @runner.run do
            said = @app.executor.wrap { @runtime.call(id, entry, input["input"].to_s, &network) }
            # It is printed, so it is one line of plain words.
            say "#{input["label"].to_s.gsub(/[^[:print:]]/, "")[0, 80]} connected." if entry == "boot" && said.ok
            answer.call({ "ok" => said.ok, "out" => said.out, "notice" => said.notice, "reads" => said.reads, "error" => said.error })
          rescue Exception => error # rubocop:disable Lint/RescueException -- the phone waits for an answer
            answer.call({ "ok" => false, "error" => "#{error.class}: #{error.message}" })
            raise
          end
        end

        def saved(paths)
          at = paths.filter_map { |path| File.mtime(path) if File.exist?(path) }.max || Time.now
          @runner.run do
            whole = @app.executor.wrap { @runtime.changes(paths) }
            names = paths.map { |path| path.delete_prefix("#{@root}/") }
            number = @lock.synchronize do
              @redraws.delete(@redraws.keys.first) if @redraws.size > 20
              @count += 1
              @redraws[@count] = { at: at, names: names }
              @count
            end
            say "#{names.first(3).join(", ")}: #{whole ? "reloaded in #{((Time.now - at) * 1000).round} ms" : @runtime.trouble}"
            @server.tell("type" => "redraw", "number" => number)
          end
        end

        def drawn(number)
          redraw = @lock.synchronize { @redraws[number] } or return
          say "#{redraw[:names].first}: on the screen #{((Time.now - redraw[:at]) * 1000).round} ms after the save"
        end
      end
    end
  end
end
