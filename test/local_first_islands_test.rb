require "test_helper"
require "action_controller"
require "instant_record/routing"
require "instant_record/compiler"
require "fileutils"
require "json"
require "tmpdir"

class LocalFirstIslandsTest < ActiveSupport::TestCase
  GEM_ROOT = File.expand_path("..", __dir__)
  PIPELINE_DIR = File.join(GEM_ROOT, "compiled/pipeline")

  test "local_first route DSL yields transparently on ActionDispatch::Routing::Mapper" do
    route_set = ActionDispatch::Routing::RouteSet.new
    route_set.draw do
      local_first(:tasks, include: { models: ["SubTask"] }, server_routes: ["GET /health"]) do
        namespace :todo do
          resources :issues, only: [:index, :create]
          root "issues#index"
        end
      end
      get "/billing", to: "billing#index"
    end

    assert_equal "/todo", route_set.url_helpers.todo_root_path
    assert_equal "/todo/issues", route_set.url_helpers.todo_issues_path
    assert_equal "/billing", route_set.url_helpers.billing_path

    drawn = route_set.routes.map { |r| [r.verb, r.path.spec.to_s, r.defaults] }
    assert_includes drawn, ["GET", "/todo(.:format)", { controller: "todo/issues", action: "index" }]
    assert_includes drawn, ["POST", "/todo/issues(.:format)", { controller: "todo/issues", action: "create" }]
    assert_includes drawn, ["GET", "/billing(.:format)", { controller: "billing", action: "index" }]
  end

  test "compiles a single route subtree from a monolith and skips unrelated models, controllers, views, helpers, and migrations" do
    Dir.mktmpdir do |dir|
      app_root = File.join(dir, "monolith")
      build_monolith_fixture(app_root)

      staged_dir = File.join(dir, "staged")
      manifest_path = File.join(dir, "instant_record.manifest.json")
      result = InstantRecord::Compiler::AppStage.stage(
        source: app_root,
        target: staged_dir,
        manifest_path: manifest_path
      )
      manifest = result.manifest

      assert_equal "island", manifest.mode
      assert_equal %w[Comment Task], manifest.synced_model_names
      assert_equal({ "limit" => 25, "partition_by" => "task_id" }, manifest.sync_windows["Comment"])
      assert_equal({ "column" => "workspace_id", "policy" => false }, manifest.sync_scopes["Task"])

      # Staged files include only reachable island files.
      assert File.file?(File.join(staged_dir, "app/controllers/application_controller.rb"))
      assert File.file?(File.join(staged_dir, "app/controllers/tasks_controller.rb"))
      assert File.file?(File.join(staged_dir, "app/models/application_record.rb"))
      assert File.file?(File.join(staged_dir, "app/models/task.rb"))
      assert File.file?(File.join(staged_dir, "app/models/comment.rb"))
      assert File.file?(File.join(staged_dir, "app/models/concerns/taggable.rb"))
      assert File.file?(File.join(staged_dir, "app/views/tasks/index.html.erb"))
      assert File.file?(File.join(staged_dir, "app/views/tasks/_row.html.erb"))
      assert File.file?(File.join(staged_dir, "app/views/shared/_badge.html.erb"))
      assert File.file?(File.join(staged_dir, "app/helpers/tasks_helper.rb"))
      assert File.file?(File.join(staged_dir, "app/helpers/badge_helper.rb"))

      # Unrelated monolith billing/admin files are NOT staged.
      refute File.exist?(File.join(staged_dir, "app/controllers/billing/invoices_controller.rb"))
      refute File.exist?(File.join(staged_dir, "app/models/invoice.rb"))
      refute File.exist?(File.join(staged_dir, "app/models/stripe_customer.rb"))
      refute File.exist?(File.join(staged_dir, "app/views/billing/invoices/index.html.erb"))
      refute File.exist?(File.join(staged_dir, "app/helpers/billing_helper.rb"))
      refute File.exist?(File.join(staged_dir, "app/services/stripe_client.rb"))
      refute File.exist?(File.join(staged_dir, "app/jobs/invoice_pdf_job.rb"))

      # Rewritten config/routes.rb keeps only the local_first island routes.
      rewritten_routes = File.read(File.join(staged_dir, "config/routes.rb"))
      assert_includes rewritten_routes, "resources :tasks"
      refute_includes rewritten_routes, "local_first"
      refute_includes rewritten_routes, "invoices"
      assert Prism.parse(rewritten_routes).success?, "Rewritten routes.rb must be valid Ruby"

      # Manifest partitions local vs server routes accurately.
      local_paths = manifest.local_routes.map { |r| [r["method"], r["path"]] }
      server_paths = manifest.server_routes.map { |r| [r["method"], r["path"]] }
      assert_includes local_paths, ["GET", "/tasks"]
      assert_includes local_paths, ["POST", "/tasks"]
      assert_includes server_paths, ["GET", "/billing/invoices"]
      assert_includes server_paths, ["POST", "/billing/webhooks"]

      # Reachable migrations exclude the Postgres-only billing migration so BrowserMigrations succeeds!
      assert_equal [
        "db/migrate/20261120000001_create_tasks.rb",
        "db/migrate/20261120000002_create_comments.rb"
      ], manifest.staged["migrations"]

      plan = InstantRecord::Compiler::BrowserMigrations.plan(
        root: app_root,
        only_files: result.trace.migrations
      )
      assert_equal %w[20261120000001 20261120000002], plan["migrations"].keys
    end
  end

  test "a synced table keeps its foreign keys to synced tables only, and the app's own schema keeps them all" do
    Dir.mktmpdir do |dir|
      app_root = File.join(dir, "monolith")
      build_monolith_fixture(app_root)
      schema = File.join(app_root, "db/schema.rb")
      synced = %(  add_foreign_key "comments", "tasks", on_delete: :cascade\n)
      outside = %(  add_foreign_key "invoices", "stripe_customers"\n  add_foreign_key "invoices", "tasks"\n)
      unfilled = %(  add_foreign_key "tasks", "stripe_customers", column: "payer_id"\n  add_foreign_key "comments", "invoices"\n)
      bare = File.read(schema)
      whole = bare.sub(/^end\s*\z/, "#{synced}#{unfilled}#{outside}end\n")
      refute_equal bare, whole
      File.write(schema, whole)

      staged = File.join(dir, "staged")
      InstantRecord::Compiler::AppStage.stage(source: app_root, target: staged)

      assert_equal bare.sub(/^end\s*\z/, "#{synced}#{outside}end\n"), File.read(File.join(staged, "db/schema.rb"))
      assert_equal whole, File.read(schema)
    end
  end

  test "supports named islands, STI and computed-partial include overrides via routes DSL and config/instant_record.yml" do
    Dir.mktmpdir do |dir|
      app_root = File.join(dir, "monolith")
      build_monolith_fixture(app_root)

      # Add STI subclass and a dynamically rendered partial + a second named island.
      File.write(File.join(app_root, "app/models/urgent_task.rb"), <<~RUBY)
        class UrgentTask < Task
        end
      RUBY
      File.write(File.join(app_root, "app/views/tasks/_dynamic_card.html.erb"), "<div>card</div>\n")
      File.write(File.join(app_root, "app/views/tasks/index.html.erb"), <<~ERB)
        <% @tasks.each do |task| %>
          <%= render partial: "row" %>
          <%= render partial: task.card_partial %>
        <% end %>
      ERB
      File.write(File.join(app_root, "config/routes.rb"), <<~RUBY)
        Rails.application.routes.draw do
          local_first(:tasks, include: { partials: ["tasks/dynamic_card"] }) do
            resources :tasks, only: [:index, :create]
          end

          local_first(:billing) do
            namespace :billing do
              resources :invoices, only: [:index]
            end
          end
        end
      RUBY

      # Without STI override, tracer warns about UrgentTask subclass and dynamic partial.
      without_sti = InstantRecord::Compiler::AppStage.analyze(source: app_root, island: :tasks)
      assert_equal "tasks", without_sti.manifest.island
      refute_includes without_sti.trace.models, "app/models/urgent_task.rb"
      assert_includes without_sti.trace.views, "app/views/tasks/_dynamic_card.html.erb"
      assert_any_diagnostic(without_sti.manifest.diagnostics, kind: "sti_subclass", match: /UrgentTask/)
      assert_any_diagnostic(without_sti.manifest.diagnostics, kind: "render", match: /Dynamic partial render/)

      # With config/instant_record.yml island override, UrgentTask is staged cleanly and warning clears.
      File.write(File.join(app_root, "config/instant_record.yml"), <<~YAML)
        islands:
          tasks:
            include:
              models:
                - UrgentTask
            server_routes:
              - POST /tasks/export
      YAML

      with_sti = InstantRecord::Compiler::AppStage.analyze(source: app_root, island: :tasks)
      assert_includes with_sti.trace.models, "app/models/urgent_task.rb"
      refute with_sti.manifest.diagnostics.any? { |d| d["kind"] == "sti_subclass" }
      assert_includes with_sti.manifest.server_routes.map { |r| [r["method"], r["path"]] }, ["POST", "/tasks/export"]
      assert_includes with_sti.manifest.server_routes.map { |r| [r["method"], r["path"]] }, ["GET", "/billing/invoices"]

      # Unknown island raises a crisp diagnostic listing declared islands.
      error = assert_raises(InstantRecord::Compiler::BuildError) do
        InstantRecord::Compiler::AppStage.analyze(source: app_root, island: :nonexistent)
      end
      assert_match(/Unknown local_first island "nonexistent"/, error.message)
      assert_match(/billing, tasks/, error.message)
    end
  end

  test "raises crisp missing-symbol diagnostics for unstaged services, missing controllers, missing partials, and invalid overrides" do
    Dir.mktmpdir do |dir|
      app_root = File.join(dir, "monolith")
      build_monolith_fixture(app_root)

      # 1. Reference to unstaged app/services/stripe_client.rb outside server_only.
      File.write(File.join(app_root, "app/controllers/tasks_controller.rb"), <<~RUBY)
        class TasksController < ApplicationController
          def index
            @tasks = Task.all
            StripeClient.ping
          end
        end
      RUBY

      err = assert_raises(InstantRecord::Compiler::BuildError) do
        InstantRecord::Compiler::AppStage.analyze(source: app_root)
      end
      assert_match(/Missing symbol StripeClient referenced at app\/controllers\/tasks_controller\.rb:4/, err.message)
      assert_match(/app\/services\/stripe_client\.rb/, err.message)
      assert_match(/server_only do/, err.message)

      # 2. Missing partial rendered from view.
      File.write(File.join(app_root, "app/controllers/tasks_controller.rb"), <<~RUBY)
        class TasksController < ApplicationController
          def index
            @tasks = Task.all
          end
        end
      RUBY
      File.write(File.join(app_root, "app/views/tasks/index.html.erb"), '<%= render "does_not_exist" %>')

      err = assert_raises(InstantRecord::Compiler::BuildError) do
        InstantRecord::Compiler::AppStage.analyze(source: app_root)
      end
      assert_match(/Missing partial "does_not_exist" rendered at app\/views\/tasks\/index\.html\.erb:1/, err.message)

      # 3. Missing route controller.
      File.write(File.join(app_root, "app/views/tasks/index.html.erb"), '<%= render "row" %>')
      File.write(File.join(app_root, "config/routes.rb"), <<~RUBY)
        Rails.application.routes.draw do
          local_first do
            get "/ghost", to: "ghosts#index"
          end
        end
      RUBY

      err = assert_raises(InstantRecord::Compiler::BuildError) do
        InstantRecord::Compiler::AppStage.analyze(source: app_root)
      end
      assert_match(/Missing controller for local_first route GET \/ghost -> ghosts#index/, err.message)

      # 4. Invalid explicit include override.
      File.write(File.join(app_root, "config/routes.rb"), <<~RUBY)
        Rails.application.routes.draw do
          local_first(include: { models: ["GhostModel"] }) do
            resources :tasks, only: [:index]
          end
        end
      RUBY

      err = assert_raises(InstantRecord::Compiler::BuildError) do
        InstantRecord::Compiler::AppStage.analyze(source: app_root)
      end
      assert_match(/Explicit include\.models entry "GhostModel" was not found/, err.message)
    end
  end

  test "EntryBuilder consumes manifest for synced models, sync_window, and sync_scope" do
    Dir.mktmpdir do |dir|
      emit = File.join(dir, "emit")
      FileUtils.mkdir_p(emit)
      File.write(File.join(emit, "main.rb"), <<~RUBY)
        require_relative "boot"
        if ARGV.length > 0 && ARGV[0] == "sidekiq"
          puts "sidekiq"
        end
      RUBY

      manifest = InstantRecord::Compiler::Manifest.new(
        "schema_version" => 1,
        "mode" => "island",
        "models" => [
          {
            "name" => "Comment",
            "table" => "comments",
            "file" => "app/models/comment.rb",
            "sync_window" => { "limit" => 25, "partition_by" => "task_id" },
            "sync_scope" => nil,
            "sync_file" => false
          },
          {
            "name" => "Task",
            "table" => "tasks",
            "file" => "app/models/task.rb",
            "sync_window" => nil,
            "sync_scope" => { "column" => "workspace_id", "policy" => false },
            "sync_file" => false
          }
        ],
        "local_routes" => [],
        "server_routes" => []
      )

      InstantRecord::Compiler::EntryBuilder.write_wasm_entry(
        emit_dir: emit,
        demo: false,
        manifest: manifest,
        migration_plan: { "version" => 1, "baseline" => nil, "migrations" => {} },
        pipeline_dir: PIPELINE_DIR
      )

      entry = File.read(File.join(emit, "main_wasm.rb"))
      assert_includes entry, "Comment.sync_window(limit: 25, partition_by: :task_id)"
      assert_includes entry, "Task.sync_scope(:workspace_id)"
      assert_includes entry, "InstantRecord.sync(Comment, Task)"
    end
  end

  test "real demo manifest discovers all demo server routes and local routes cleanly" do
    manifest = InstantRecord::Compiler.manifest(root: File.join(GEM_ROOT, "demo"))

    assert_equal "island", manifest.mode
    assert_equal %w[AssistantChat AssistantTurn AuthNote Channel ChatUser Issue MailEntry Message Note], manifest.synced_model_names

    server_pairs = manifest.server_routes.map { |r| [r["method"], r["path"]] }
    assert_includes server_pairs, ["POST", "/slack/reset"]
    assert_includes server_pairs, ["GET", "/auth/session"]
    assert_includes server_pairs, ["POST", "/auth/session"]
    assert_includes server_pairs, ["POST", "/auth/session/sign_out"]
    assert_includes server_pairs, ["POST", "/email/incoming"]
    assert_includes server_pairs, ["GET", "/receipts/probe"]

    local_pairs = manifest.local_routes.map { |r| [r["method"], r["path"]] }
    assert_includes local_pairs, ["GET", "/"]
    assert_includes local_pairs, ["GET", "/todo"]
    assert_includes local_pairs, ["GET", "/slack"]
    assert_includes local_pairs, ["GET", "/slack/channels/:id"]
    assert_includes local_pairs, ["GET", "/email"]
    assert_includes local_pairs, ["POST", "/email"]
    assert_includes local_pairs, ["GET", "/assistant"]
    assert_includes local_pairs, ["GET", "/auth"]
    assert_includes local_pairs, ["GET", "/migrate"]
    assert_includes local_pairs, ["GET", "/console"]
    assert_includes local_pairs, ["GET", "/receipts"]
    assert_includes local_pairs, ["GET", "/receipts/probe"]
    refute_includes local_pairs, ["GET", "/source"]
    refute_includes local_pairs, ["POST", "/slack/reset"]
    refute_includes local_pairs, ["GET", "/auth/session"]
  end

  test "hardens edge cases: path traversal, status renders, abstract base models, brace blocks, and on: :collection" do
    Dir.mktmpdir do |dir|
      app_root = File.join(dir, "monolith")
      build_monolith_fixture(app_root)

      # Abstract base class between ApplicationRecord and Task, plus render with status: :unprocessable_entity
      File.write(File.join(app_root, "app/models/tenant_record.rb"), <<~RUBY)
        class TenantRecord < ApplicationRecord
          self.abstract_class = true
        end
      RUBY
      File.write(File.join(app_root, "app/models/task.rb"), <<~RUBY)
        class Task < TenantRecord
          include InstantRecord::Syncable
          include Taggable
          sync_scope :workspace_id
          has_many :comments
        end
      RUBY
      File.write(File.join(app_root, "app/views/tasks/new.html.erb"), "<form>new</form>\n")
      File.write(File.join(app_root, "app/controllers/tasks_controller.rb"), <<~RUBY)
        class TasksController < ApplicationController
          def index; @tasks = Task.all; end
          def create
            render :new, status: :unprocessable_entity
          end
        end
      RUBY
      File.write(File.join(app_root, "config/routes.rb"), <<~RUBY)
        Rails.application.routes.draw do
          namespace(:work) {
            local_first {
              resources :tasks, controller: "/tasks", only: [:index, :create] do
                get :recent, on: :collection
              end
            }
          }
        end
      RUBY

      result = InstantRecord::Compiler::AppStage.analyze(
        source: app_root,
        overrides: { include: { helpers: [:tasks_helper] }, server_routes: ["POST /export"] }
      )
      assert_includes result.trace.views, "app/views/tasks/new.html.erb"
      assert_includes result.trace.models, "app/models/tenant_record.rb"
      assert_includes result.manifest.staged["migrations"], "db/migrate/20261120000001_create_tasks.rb"
      assert_includes result.manifest.local_routes.map { |r| [r["method"], r["path"]] }, ["GET", "/work/tasks/recent"]
      assert_includes result.manifest.server_routes.map { |r| [r["method"], r["path"]] }, ["POST", "/export"]
      assert Prism.parse(result.route_analysis.local_routes_source).success?

      # Path traversal in include.files is rejected cleanly.
      secret = File.join(dir, "secret.txt")
      File.write(secret, "secret")
      err = assert_raises(InstantRecord::Compiler::BuildError) do
        InstantRecord::Compiler::AppStage.analyze(source: app_root, overrides: { include: { files: ["../secret.txt"] } })
      end
      assert_match(/does not exist inside/, err.message)

      # Path traversal in draw(:...) is rejected cleanly.
      File.write(File.join(app_root, "config/routes.rb"), "Rails.application.routes.draw { draw(:'../../secret') }\n")
      assert_raises(InstantRecord::Compiler::BuildError) do
        InstantRecord::Compiler::RouteAnalyzer.analyze(source_root: app_root)
      end
    end
  end

  test "compiles a monolith island via config/instant_record.yml routes with minimal application.rb, scoped schema.rb, references migrations, and isolated ActionController::Base" do
    Dir.mktmpdir do |dir|
      app_root = File.join(dir, "monolith")
      build_monolith_fixture(app_root)

      # Host config/application.rb has server-only middleware and ActiveStorage config.
      File.write(File.join(app_root, "config/application.rb"), <<~RUBY)
        require_relative "boot"
        require "rails/all"

        module BigMonolith
          class Application < Rails::Application
            config.load_defaults 8.1
            config.time_zone = "UTC"
            require_relative "../lib/custom_middleware"
            config.middleware.use CustomMiddleware
            config.active_storage.resolve_model_to_route = :rails_storage_proxy
          end
        end
      RUBY

      # Host ApplicationController and layout reference server-only monolith constants.
      File.write(File.join(app_root, "app/controllers/application_controller.rb"), <<~RUBY)
        class ApplicationController < ActionController::Base
          before_action { StripeClient.ping }
        end
      RUBY
      File.write(File.join(app_root, "app/views/layouts/application.html.erb"), "<%= StripeClient.ping %>\n")

      # Host config/routes.rb has NO local_first block at all.
      File.write(File.join(app_root, "config/routes.rb"), <<~RUBY)
        Rails.application.routes.draw do
          get "/billing", to: "billing/invoices#index"
        end
      RUBY

      # Island controller inherits directly from ActionController::Base and renders plain JSON (no views).
      File.write(File.join(app_root, "app/controllers/local_pages_controller.rb"), <<~RUBY)
        class LocalPagesController < ActionController::Base
          def index
            render plain: PageProjection.all.to_json
          end

          def show
            render plain: PageProjection.find_by(key: params[:key]).to_json
          end
        end
      RUBY
      File.write(File.join(app_root, "app/models/page_projection.rb"), <<~RUBY)
        class PageProjection < ApplicationRecord
          include InstantRecord::Syncable
        end
      RUBY

      # Declarative routes in config/instant_record.yml activate island mode.
      File.write(File.join(app_root, "config/instant_record.yml"), <<~YAML)
        routes:
          - GET /local_pages => local_pages#index
          - path: /local_pages/:key
            to: local_pages#show
      YAML

      # Postgres db/schema.rb has unrelated tables, pg extension, and NO instant_record_* tables.
      File.write(File.join(app_root, "db/schema.rb"), <<~RUBY)
        ActiveRecord::Schema[8.1].define(version: 2026_12_01_190000) do
          enable_extension "pg_catalog.plpgsql"

          create_table "invoices", force: :cascade do |t|
            t.jsonb "metadata", default: {}, null: false
          end

          create_table "page_projections", id: :string, force: :cascade do |t|
            t.bigint "user_id", null: false
            t.string "key", null: false
            t.integer "server_version", default: 0, null: false
            t.string "sync_state", default: "synced", null: false
            t.datetime "created_at", null: false
            t.datetime "updated_at", null: false
          end

          add_foreign_key "invoices", "stripe_customers"
          add_foreign_key "page_projections", "users", on_delete: :cascade
        end
      RUBY

      # Island migration uses t.references with foreign_key: { on_delete: :cascade }.
      File.write(File.join(app_root, "db/migrate/20261201190000_create_page_projections.rb"), <<~RUBY)
        class CreatePageProjections < ActiveRecord::Migration[8.1]
          def change
            create_table :page_projections, id: :string do |t|
              t.references :user, null: false, foreign_key: { on_delete: :cascade }, index: false
              t.string :key, null: false
              t.integer :server_version, default: 0, null: false
              t.string :sync_state, default: "synced", null: false
              t.timestamps
              t.index %i[user_id key], unique: true
            end
          end
        end
      RUBY

      staged_dir = File.join(dir, "staged")
      result = InstantRecord::Compiler::AppStage.stage(source: app_root, target: staged_dir)

      assert_equal "island", result.manifest.mode
      assert_equal %w[PageProjection], result.manifest.synced_model_names
      assert_equal %w[app/controllers/local_pages_controller.rb], result.trace.controllers
      assert_equal %w[app/models/application_record.rb app/models/page_projection.rb], result.trace.models
      assert_empty result.trace.views
      assert_empty result.trace.helpers
      refute File.exist?(File.join(staged_dir, "app/controllers/application_controller.rb"))
      refute File.exist?(File.join(staged_dir, "app/views/layouts/application.html.erb"))

      # Minimal config/application.rb preserves module name and safe settings while dropping middleware.
      staged_app = File.read(File.join(staged_dir, "config/application.rb"))
      assert_includes staged_app, "module BigMonolith"
      assert_includes staged_app, "config.load_defaults 8.1"
      assert_includes staged_app, 'config.time_zone = "UTC"'
      refute_includes staged_app, "middleware"
      refute_includes staged_app, "active_storage"
      assert Prism.parse(staged_app).success?

      # Scoped db/schema.rb keeps page_projections, injects all 5 framework tables, drops invoices/pg_extension/FKs.
      staged_schema = File.read(File.join(staged_dir, "db/schema.rb"))
      assert_includes staged_schema, 'create_table "page_projections"'
      %w[
        instant_record_outbox
        instant_record_sync_metadata
        instant_record_sync_notices
        instant_record_changes
        instant_record_applied_mutations
      ].each do |table|
        assert_includes staged_schema, %(create_table "#{table}")
      end
      refute_includes staged_schema, "enable_extension"
      refute_includes staged_schema, 'create_table "invoices"'
      refute_includes staged_schema, "add_foreign_key"
      assert Prism.parse(staged_schema).success?

      # BrowserMigrations compiles t.references with foreign_key hash cleanly.
      assert_equal ["db/migrate/20261201190000_create_page_projections.rb"], result.manifest.staged["migrations"]
      plan = InstantRecord::Compiler::BrowserMigrations.plan(root: app_root, only_files: result.trace.migrations)
      assert_equal %w[20261201190000], plan["migrations"].keys
      assert_includes plan["migrations"]["20261201190000"].first, '"user_id" integer NOT NULL'

      # Scoped SchemaLock writes & verifies only island migrations, and survives unrelated host schema bumps.
      InstantRecord::Compiler.lock_schema(root: app_root)
      verify_ok = InstantRecord::Compiler.verify_schema(root: app_root)
      assert verify_ok.ok?, verify_ok.to_s

      # Bump db/schema.rb version for an unrelated host migration.
      File.write(File.join(app_root, "db/schema.rb"), File.read(File.join(app_root, "db/schema.rb")).sub("2026_12_01_190000", "2026_12_05_000000"))
      verify_after_host_bump = InstantRecord::Compiler.verify_schema(root: app_root)
      assert verify_after_host_bump.ok?, verify_after_host_bump.to_s
    end
  end

  test "RouteAnalyzer unwraps local_first nested inside conditional if/unless blocks" do
    Dir.mktmpdir do |dir|
      app_root = File.join(dir, "monolith")
      build_monolith_fixture(app_root)
      File.write(File.join(app_root, "config/routes.rb"), <<~RUBY)
        Rails.application.routes.draw do
          if Rails.configuration.x.instant_record
            local_first do
              resources :tasks, only: [:index]
            end
          end

          if Rails.env.development?
            get "/dev_only", to: "billing/invoices#index"
          end
        end
      RUBY

      analysis = InstantRecord::Compiler::RouteAnalyzer.analyze(source_root: app_root)
      assert analysis.has_local_first
      assert_equal [["GET", "/tasks"]], analysis.local_routes.map { |r| [r["method"], r["path"]] }
      assert_includes analysis.local_routes_source, "resources :tasks, only: [:index]"
      refute_includes analysis.local_routes_source, "if Rails.configuration"
      refute_includes analysis.local_routes_source, "dev_only"
      assert Prism.parse(analysis.local_routes_source).success?
    end
  end

  test "large island dumps keep the full parser's schema after pruning unreachable columns" do
    columns = (1..1_200).map { |n| "    t.string \"field_#{n}\", null: false\n" }.join
    schema = <<~RUBY.sub("COLUMNS\n", columns)
      ActiveRecord::Schema[8.1].define(version: 1) do
        create_table "invoices" do |t|
      COLUMNS
        end
        create_table "tasks" do |t|
          t.string "title"
        end
        add_index "tasks", "title", name: "by_title"
      end
    RUBY

    stage = InstantRecord::Compiler::AppStage
    reachable = Set["tasks"]
    assert_equal schema.sub(columns, ""), stage.send(:compact_schema_dump, schema, reachable)
    malformed = schema.delete_suffix("end\n")
    assert_same malformed, stage.send(:compact_schema_dump, malformed, reachable)
    assert_same schema, stage.send(:compact_schema_dump, schema, Set["invoices", "tasks"])

    Dir.mktmpdir do |dir|
      app = File.join(dir, "app")
      build_monolith_fixture(app)
      schema_path = File.join(app, "db/schema.rb")
      target = File.join(dir, "staged")
      staged_path = File.join(target, "db/schema.rb")
      File.write(schema_path, schema)
      stage.stage(source: app, target: target)
      pruned_result = File.binread(staged_path)
      assert_includes pruned_result, 't.string "title"'
      assert_includes pruned_result, 'add_index "tasks", "title"'
      refute_includes pruned_result, '"invoices"'

      # Leading whitespace makes the dump header ineligible but leaves the Ruby equivalent.
      File.write(schema_path, " " + schema)
      stage.stage(source: app, target: target)
      assert_equal File.binread(staged_path), pruned_result
    end
  end

  private

  def assert_any_diagnostic(diagnostics, kind:, match:)
    found = diagnostics.find { |d| d["kind"] == kind && match.match?(d["message"]) }
    assert found, "Expected diagnostic kind=#{kind.inspect} matching #{match.inspect}, got: #{diagnostics.inspect}"
  end

  def build_monolith_fixture(root)
    %w[
      app/controllers/billing
      app/models/concerns
      app/views/layouts
      app/views/tasks
      app/views/shared
      app/views/billing/invoices
      app/helpers
      app/services
      app/jobs
      config/routes
      db/migrate
    ].each { |rel| FileUtils.mkdir_p(File.join(root, rel)) }

    File.write(File.join(root, "Gemfile"), "source 'https://rubygems.org'\n")
    File.write(File.join(root, "config/routes.rb"), <<~RUBY)
      Rails.application.routes.draw do
        get "up" => "rails/health#show"

        local_first do
          resources :tasks, only: [:index, :create]
        end

        draw(:billing)
      end
    RUBY
    File.write(File.join(root, "config/routes/billing.rb"), <<~RUBY)
      namespace :billing do
        resources :invoices, only: [:index]
        post "webhooks", to: "invoices#webhook"
      end
    RUBY

    File.write(File.join(root, "app/controllers/application_controller.rb"), "class ApplicationController < ActionController::Base\nend\n")
    File.write(File.join(root, "app/models/application_record.rb"), "class ApplicationRecord < ActiveRecord::Base\nend\n")
    File.write(File.join(root, "app/helpers/application_helper.rb"), "module ApplicationHelper\nend\n")
    File.write(File.join(root, "app/views/layouts/application.html.erb"), "<html><body><%= yield %></body></html>\n")

    # Local-first island: tasks + comments + taggable concern + shared partial + badge helper.
    File.write(File.join(root, "app/controllers/tasks_controller.rb"), <<~RUBY)
      class TasksController < ApplicationController
        extend InstantRecord::RuntimeScoped
        server_only do
          before_action { StripeClient.ping }
        end

        def index
          @tasks = Task.all
        end

        def create
          Task.create!(title: params[:title])
        end
      end
    RUBY
    File.write(File.join(root, "app/models/concerns/taggable.rb"), "module Taggable\nend\n")
    File.write(File.join(root, "app/models/task.rb"), <<~RUBY)
      class Task < ApplicationRecord
        include InstantRecord::Syncable
        include Taggable

        sync_scope :workspace_id
        has_many :comments

        server_only do
          after_create_commit { InvoicePdfJob.perform_later(id) }
        end
      end
    RUBY
    File.write(File.join(root, "app/models/comment.rb"), <<~RUBY)
      class Comment < ApplicationRecord
        include InstantRecord::Syncable
        sync_window limit: 25, partition_by: :task_id
        belongs_to :task
      end
    RUBY
    File.write(File.join(root, "app/helpers/tasks_helper.rb"), "module TasksHelper\n  def task_label(t) = t.title\nend\n")
    File.write(File.join(root, "app/helpers/badge_helper.rb"), "module BadgeHelper\n  def render_badge_text(s) = s.upcase\nend\n")
    File.write(File.join(root, "app/views/tasks/index.html.erb"), '<%= render "row" %>')
    File.write(File.join(root, "app/views/tasks/_row.html.erb"), '<%= render "shared/badge" %>')
    File.write(File.join(root, "app/views/shared/_badge.html.erb"), '<%= render_badge_text("ok") %>')

    # Unrelated monolith billing slice.
    File.write(File.join(root, "app/controllers/billing/invoices_controller.rb"), <<~RUBY)
      module Billing
        class InvoicesController < ApplicationController
          def index
            @invoices = Invoice.all
          end
        end
      end
    RUBY
    File.write(File.join(root, "app/models/invoice.rb"), "class Invoice < ApplicationRecord\n  belongs_to :stripe_customer\nend\n")
    File.write(File.join(root, "app/models/stripe_customer.rb"), "class StripeCustomer < ApplicationRecord\nend\n")
    File.write(File.join(root, "app/views/billing/invoices/index.html.erb"), "<h1>Billing</h1>\n")
    File.write(File.join(root, "app/helpers/billing_helper.rb"), "module BillingHelper\nend\n")
    File.write(File.join(root, "app/services/stripe_client.rb"), "class StripeClient\n  def self.ping = true\nend\n")
    File.write(File.join(root, "app/jobs/invoice_pdf_job.rb"), "class InvoicePdfJob\nend\n")

    # Migrations: tasks + comments are SQLite-portable; billing uses Postgres-only DDL that would fail BrowserMigrations!
    File.write(File.join(root, "db/schema.rb"), <<~RUBY)
      ActiveRecord::Schema[8.1].define(version: 2026_11_20_000003) do
      end
    RUBY
    File.write(File.join(root, "db/migrate/20261120000001_create_tasks.rb"), <<~RUBY)
      class CreateTasks < ActiveRecord::Migration[8.1]
        def change
          create_table :tasks, id: :string do |t|
            t.string :title
          end
        end
      end
    RUBY
    File.write(File.join(root, "db/migrate/20261120000002_create_comments.rb"), <<~RUBY)
      class CreateComments < ActiveRecord::Migration[8.1]
        def change
          create_table :comments, id: :string do |t|
            t.string :task_id
            t.text :body
          end
        end
      end
    RUBY
    File.write(File.join(root, "db/migrate/20261120000003_create_invoices_pg_only.rb"), <<~RUBY)
      class CreateInvoicesPgOnly < ActiveRecord::Migration[8.1]
        def change
          create_table :invoices do |t|
            t.string :stripe_id
          end
          add_foreign_key :invoices, :stripe_customers
        end
      end
    RUBY
  end
end
