# ShellBuildJob needs it, and an app may not load it.
require "active_job/railtie"
require "instant_record/routing"
require "instant_record/sync_scope"
require "instant_record/sync_endpoint"
require "instant_record/change_clocks"
require "instant_record/files"
require "instant_record/outbox_upcaster"
require "instant_record/shell"
require "instant_record/native_config"
require "instant_record/native_outcomes"

module InstantRecord
  class Engine < ::Rails::Engine
    isolate_namespace InstantRecord

    config.instant_record = ActiveSupport::OrderedOptions.new
    config.instant_record.mount_path = DEFAULT_MOUNT_PATH
    config.instant_record.build_on_precompile = false
    config.instant_record.shell_snapshot = nil
    # Serve a native app's screens over HTTP for development (NativeScreensController).
    config.instant_record.native_dev = false
    # What is called with each outcome of a release on a phone
    # (NativeOutcomesController). Nothing is taken while it is nil.
    config.instant_record.native_outcomes = nil
    # Where files this app has of its own go, by glob, for instant_record:ship:
    # { "lib/reports/**" => :deploy, "marketing/**" => :none }.
    config.instant_record.ship = nil
    # Optional island name (for monoliths declaring multiple local_first(:name) blocks)
    # and explicit manifest include overrides for dynamic Ruby patterns.
    config.instant_record.island = nil
    config.instant_record.include = nil

    initializer "instant_record.routing", before: :add_routing_paths do
      require "action_dispatch/routing/mapper"
      unless ::ActionDispatch::Routing::Mapper.include?(InstantRecord::Routing)
        ::ActionDispatch::Routing::Mapper.include(InstantRecord::Routing)
      end
    end

    # `render inertia: ..., live: { prop: Model }` where the app has inertia_rails.
    config.after_initialize do
      if defined?(::InertiaRails::Renderer)
        require "instant_record/inertia"
        require "instant_record/inertia/renderer"
        ::InertiaRails::Renderer.prepend(InstantRecord::Inertia::Renderer)
      end
    end

    # A style a screen misspells is told of while it is written, once each.
    # The phone's Node has no such check, and neither has a server.
    config.after_initialize do
      if Rails.env.local?
        require "instant_record/native/vocabulary"
        root = Rails.root.to_s + "/"
        InstantRecord::Native::Vocabulary.watch { |said, at| Rails.logger&.warn("[instant_record] #{said}#{at && " (#{at.path.delete_prefix(root)}:#{at.lineno})"}") }
      end
    end

    # A record that declares sync_file takes its file with it when it goes.
    config.to_prepare { InstantRecord::Files.forget_on_destroy }

    initializer "instant_record.helpers" do
      ActiveSupport.on_load(:action_view) do
        include InstantRecord::SyncNoticesHelper
        include InstantRecord::NativeHelper
      end
    end

    initializer "instant_record.compiled_site" do |app|
      host = app.config.instant_record.compiled_host
      if host.present?
        require "instant_record/compiled_site"
        app.middleware.insert_after Rack::Sendfile, InstantRecord::CompiledSite, host: host,
          root: app.root.join("public/instant_record_compiled/current").to_s,
          sync_path: app.config.instant_record.mount_path || DEFAULT_MOUNT_PATH
      end
    end

    # How long GET /events tails for new changes before closing (the client
    # reconnects from its cursor). Clients may request less via ?window=.
    #
    # 25s is sized for Puma, where every open stream holds a request thread —
    # short windows are what keep a small thread pool from starving. Under a
    # fiber-per-request server (Falcon) streams are cheap and the window can be
    # minutes; Mercure, the dedicated SSE hub, defaults to 600s. Whatever the
    # length, the cursor makes the close/reopen lossless.
    config.instant_record.sse_window_seconds = 25.0

    # Idle heartbeat: an SSE comment written when nothing else has been for
    # this long. Two jobs. Reverse proxies kill connections they think are
    # idle (commonly at 60-100s), and a comment resets that clock. And a
    # vanished client — closed laptop, dropped network — is only discovered
    # when a write fails; on a quiet stream the heartbeat is that write, so a
    # dead peer's fiber is collected within one interval instead of surviving
    # to the end of the window. Comments are invisible to clients: EventSource
    # ignores them by spec, and the gem's own parser skips blocks with no
    # `data:` line. 0 disables.
    config.instant_record.sse_heartbeat_seconds = 15.0

    initializer "instant_record.migrations" do |app|
      unless app.root == root
        config.paths["db/migrate"].expanded.each do |path|
          app.config.paths["db/migrate"] << path unless app.config.paths["db/migrate"].include?(path)
        end
      end
    end

    # Auto-mount the sync endpoints on the server. Set
    # `config.instant_record.mount_path = false` to mount manually,
    # or to another string to change the path.
    initializer "instant_record.mount" do |app|
      next if InstantRecord.browser?

      mount_path = app.config.instant_record.mount_path
      next unless mount_path

      InstantRecord.config.endpoint = mount_path if mount_path.is_a?(String) && InstantRecord.config.endpoint == DEFAULT_MOUNT_PATH

      app.routes.append do
        mount InstantRecord::Engine => mount_path
      end
    end
  end
end
