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

        # No connection of this process may be the server's. A model that
        # connects by itself is given an empty file. What Active Record itself
        # is connected to is the replica that is open, in every role, also
        # after a class that says `connects_to` was loaded again.
        module OnlyReplicas
          class << self
            attr_reader :folder

            def in(folder)
              @folder = File.realpath(folder)
              @roles = {}
              ActiveRecord::ConnectionAdapters::ConnectionHandler.prepend(self)
            end

            def ours?(config)
              return false unless folder && config.adapter == "sqlite3"

              resolved = resolve(config.database.to_s)
              prefix = folder.end_with?("/") ? folder : "#{folder}/"
              !resolved.nil? && resolved.start_with?(prefix)
            end

            def check(config)
              abort "The development engine holds only its own SQLite files, and something is connected to #{config.adapter} #{config.database}." unless ours?(config)
            end

            # Open a file, for everything that asks Active Record::Base.
            def open(path)
              @current = path
              ActiveRecord::Base.establish_connection(file(path))
              (@roles.keys - [[ActiveRecord::Base.current_role, ActiveRecord::Base.current_shard]]).each do |role, shard|
                ActiveRecord::Base.connection_handler.establish_connection(file(path), owner_name: ActiveRecord::Base, role: role, shard: shard)
              end
            end

            # A schema is read into a file that nobody works in yet.
            def building(path)
              before, @current = @current, path
              ActiveRecord::Base.establish_connection(file(path))
              yield
            ensure
              @current = before
              ActiveRecord::Base.remove_connection
            end

            def for(config, owner, role, shard)
              if owner.to_s == "ActiveRecord::Base" || (owner.respond_to?(:primary_class?) && owner.primary_class?)
                @roles[[role, shard]] = true if role && shard
                return @current ? file(@current) : config
              end
              ours?(ActiveRecord::Base.configurations.resolve(config)) ? config : elsewhere
            rescue ActiveRecord::AdapterNotSpecified, ArgumentError
              elsewhere
            end

            private

            def file(path) = { adapter: "sqlite3", database: path }

            def elsewhere = file(File.join(folder, "none", "elsewhere.sqlite3"))

            def resolve(path)
              return nil if path.empty? || path.include?("\0") || path == ":memory:" || path.start_with?("file:")

              absolute = path.start_with?("/") ? path : File.join(Dir.pwd, path)
              File.realpath(absolute)
            rescue Errno::ENOENT
              resolve_missing(absolute)
            rescue SystemCallError
              nil
            end

            def resolve_missing(absolute)
              queue = absolute.split("/").reject(&:empty?)
              current = "/"
              hops = 0
              until queue.empty?
                segment = queue.shift
                next if segment == "."

                if segment == ".."
                  current = File.dirname(current)
                  next
                end

                candidate = current == "/" ? "/#{segment}" : "#{current}/#{segment}"
                if File.symlink?(candidate)
                  hops += 1
                  return nil if hops > 40

                  target = File.readlink(candidate)
                  current = "/" if target.start_with?("/")
                  queue.unshift(*target.split("/").reject(&:empty?))
                else
                  current = candidate
                end
              end
              current
            rescue SystemCallError
              nil
            end
          end

          def establish_connection(config, owner_name: ActiveRecord::Base, role: nil, shard: nil, **options)
            places = { role: role, shard: shard }.compact
            super(OnlyReplicas.for(config, owner_name, role || ActiveRecord::Base.current_role, shard || ActiveRecord::Base.current_shard), owner_name: owner_name, **places, **options)
          end
        end

        # A job that client code asks for would be the server's to run, and a
        # compiled app has none.
        module NoJobs
          def enqueue(*) = false
        end

        # These go to the queue without asking each job.
        module NoBulkJobs
          def perform_all_later(*) = nil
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
          keep_to_itself
          root
        end

        # Mail, jobs, caches and cables of a server's reach others.
        def keep_to_itself
          ActionMailer::Base.perform_deliveries = false if defined?(ActionMailer::Base)
          if defined?(ActiveJob::Base)
            ActiveJob::Base.prepend(NoJobs)
            ActiveJob.singleton_class.prepend(NoBulkJobs)
          end
          # Also where an app set it itself, and where it was read from.
          Rails.cache = ActiveSupport::Cache::MemoryStore.new
          ActionController::Base.cache_store = Rails.cache if defined?(ActionController::Base)
          ActionView::PartialRenderer.collection_cache = Rails.cache if defined?(ActionView::PartialRenderer)
          ActionCable.server.config.cable = { "adapter" => "async" } if defined?(ActionCable) && ActionCable.respond_to?(:server)
        end

        def become_client(app, folder)
          folder = File.realpath(folder)
          # A configuration may ask for an address that goes next.
          safe = { Rails.env => replaced(app, folder) }
          ENV.delete_if { |name, _| name == "DATABASE_URL" || name.end_with?("_DATABASE_URL") }
          InstantRecord::Host.define_singleton_method(:browser?) { true }
          app.config.define_singleton_method(:database_configuration) { safe }
          app.config.define_singleton_method(:cache_store) { :memory_store }
          app.config.paths["log"] = "log/instant_record_dev.log"
          UNNEEDED.each { |name| app.config.middleware.delete(name.safe_constantize) if name.safe_constantize }
          ActiveSupport.on_load(:active_record) { OnlyReplicas.in(folder) }
        end

        # Every database the app names, as an empty file here.
        def replaced(app, folder)
          named =
            begin
              app.config.database_configuration[Rails.env]
            rescue StandardError
              # Only the names were wanted.
              nil
            end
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
          previous_traps = nil
          @runner.wait do
            Bridge.install
            @app.executor.wrap { begin_app }
          end
          @server.start
          @watcher.start
          Dev.announce(@root, url: @server.url, key: @server.key)
          previous_traps = %w[TERM INT].to_h { |signal| [signal, trap(signal) { exit }] }
          say "The development engine is ready. Open the debug app, then save a file in app/."
          # What this was started by is gone, so this goes too, and the
          # server that went with it.
          parent = ENV.fetch("INSTANT_RECORD_DEV_PARENT", Process.ppid).to_i
          sleep 1 while Process.ppid == parent
          server = ENV["INSTANT_RECORD_DEV_SERVER"].to_i
          Process.kill("-TERM", server) if server > 1
        rescue Errno::ESRCH, Errno::EPERM
          nil
        ensure
          previous_traps&.each { |signal, handler| trap(signal, handler) }
          shutdown
        end

        private

        def shutdown
          [@watcher, @server, @runner].each do |part|
            part&.stop
          rescue StandardError
            nil
          end
          Dev.withdraw(@root)
        end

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
          enqueued = @runner.run do
            said = @app.executor.wrap { @runtime.call(id, entry, input["input"].to_s, &network) }
            # It is printed, so it is one line of plain words.
            say "#{input["label"].to_s.gsub(/[^[:print:]]/, "")[0, 80]} connected." if entry == "boot" && said.ok
            say "The app uses its compiled library: #{said.error}" if said.reads == "none"
            answer.call({ "ok" => said.ok, "out" => said.out, "notice" => said.notice, "reads" => said.reads, "error" => said.error, "offline" => @server.offline })
          rescue Exception => error # rubocop:disable Lint/RescueException -- the phone waits for an answer
            answer.call({ "ok" => false, "error" => "#{error.class}: #{error.message}" })
            raise
          end
          answer.call(Server::STOPPED) unless enqueued
        end

        def saved(paths)
          at = paths.filter_map { |path| File.mtime(path) if File.exist?(path) }.max || Time.now
          # A screen that never ends is what this save may put right.
          @runner.interrupt
          @runner.run do
            whole = @app.executor.wrap { @runtime.changes(paths) }
            names = paths.map { |path| path.delete_prefix("#{@root}/") }
            number = remember(at, names)
            say "#{names.first(3).join(", ")}: #{whole ? "reloaded in #{((Time.now - at) * 1000).round} ms" : @runtime.trouble}"
            @server.tell("type" => "redraw", "number" => number)
          end
        end

        def remember(at, names)
          @lock.synchronize do
            @redraws.shift while @redraws.size >= 20
            @count += 1
            @redraws[@count] = { at: at, names: names }
            @count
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
