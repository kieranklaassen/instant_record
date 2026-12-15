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
    end
  end
end

require_relative "boot/only_replicas"
require_relative "boot/plan"
require_relative "boot/engine"
