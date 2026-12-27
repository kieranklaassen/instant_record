require "pathname"
require "instant_record/native/dev/runner"
require "instant_record/native/dev/replica"
require "instant_record/native/dev/bridge"
require "instant_record/native/dev/pages"

module InstantRecord
  module Native
    module Dev
      # The app as one or more phones call it. It is used from one thread, as
      # the compiled library is: Runner sees to that.
      #
      # `changes` reloads what was saved and says whether the app is whole
      # again. A file that does not parse is found before anything is
      # unloaded, so sync goes on meanwhile. A class that raises as it loads
      # leaves nothing to go on with, and every call says so until a good save.
      class Runtime
        # One app on one phone, since its launch.
        Session = Struct.new(:id, :path, :memory, keyword_init: true)

        # What draws. The others sync, and go on with the classes before.
        DRAWS = %w[render action request].freeze
        FAILURES = [StandardError, ScriptError, SystemStackError, Runner::Stuck].freeze
        LOADED = %w[app/models app/screens app/widgets].freeze
        # There is no database for the app here, and its library has one.
        NO_REPLICA = [Replica::Unreadable, Errno::ENOENT].freeze
        UNKNOWN = "The development engine was started again.".freeze

        attr_reader :trouble

        # `models` and `routes` say, at each reload, what the compiled app
        # would sync and draw.
        def initialize(root:, folder:, models:, routes:, reload: -> {})
          @root = root.to_s.sub(%r{(?<!\A)/+\z}, "")
          @folder = folder
          @models = models
          @routes = routes
          @reload = reload
          @sessions = {}
          @trouble = nil
          @serious = false
          @current = nil
          @connected = nil
          @waiting = []
        end

        # One call. `input` of "boot" and "open" is a replica's name. A block
        # answers when the app asks for the network.
        def call(id, entry, input, &exchange)
          return failed(@trouble) if @trouble && (@serious || DRAWS.include?(entry))
          return failed(UNKNOWN, reads: "unknown") unless entry == "boot" || @sessions[id]

          session = @sessions[id] ||= Session.new(id: id, memory: {})
          case entry
          when "boot", "open" then open(session, input)
          else
            enter(session)
            Bridge.call(entry, input, exchange)
          end
        rescue *FAILURES => error
          # A phone that could not boot has no session to speak of.
          if entry == "boot"
            deleted = @sessions.delete(id)
            if deleted && @current.equal?(deleted)
              @current = nil
              forget
            end
          end
          failed(describe(error), reads: entry == "boot" && NO_REPLICA.any? { |kind| kind === error } ? "none" : "")
        end

        # Files were saved. True when every screen can be asked for again.
        def changes(saved)
          # With what was saved while something did not parse.
          paths = @waiting = (@waiting | saved)
          unparsable = paths.filter_map { |path| syntax_error(path) }.first
          if unparsable
            @trouble = unparsable
            # What was already broken stays so.
            return false
          end
          @trouble = nil
          @serious = false
          @reload.call(paths)
          load_app
          @connected = nil if @connected && schema_changed?(paths)
          settle_models if @connected
          @waiting = []
          true
        rescue *FAILURES => error
          broken(error)
          false
        end

        # The app did not load at all. The next good save puts it right.
        def broken(error)
          @trouble = describe(error)
          @serious = true
        end

        # Load what a phone would hold, so that a mistake in any of it is said
        # at the save that made it.
        def load_app
          loader = Rails.autoloaders.main
          LOADED.each do |folder|
            full = File.join(@root, folder)
            loader.eager_load_dir(full) if File.directory?(full) && loader.dirs.include?(full)
          end
          names = @models.call
          InstantRecord.sync(*names.map(&:constantize))
          Pages.routes = @routes.call
          InstantRecord::Client.streaming = false
        end

        # What went wrong, and where in the app.
        def describe(error)
          prefix = root_prefix
          prefixes = ["#{prefix}app/", "#{prefix}lib/"]
          line = error.is_a?(SyntaxError) ? nil : (error.backtrace || []).find { |entry| entry.start_with?(*prefixes) }
          message = prefix.empty? || prefix == "/" ? error.message.to_s : error.message.to_s.gsub(prefix, "")
          # Ruby's detailed message may already hold the line.
          [("#{error.class}: " unless error.is_a?(SyntaxError)), message, ("\n#{line.delete_prefix(prefix)[/\A[^:]+:\d+/]}" if line)].compact.join
        end

        private

        def failed(message, reads: "")
          Bridge::Answer.new(ok: false, out: "", notice: "", reads: reads, error: message.to_s)
        end

        def open(session, name)
          previous = session.path
          begin
            session.path = prepared(name)
            resume(session)
            connect(session.path)
          rescue *FAILURES => error
            # Its screens go on working in the one it had.
            session.path = previous
            @connected = nil
            if previous
              begin
                enter(session)
              rescue *FAILURES
                @connected = nil
              end
            end
            raise error
          end
          InstantRecord::Client.forget_database
          Bridge::Answer.new(ok: true, out: "", notice: "", reads: "", error: "")
        end

        def prepared(name)
          replica = Replica.new(folder: @folder, name: name, schema: File.join(@root, "db/schema.rb"), synced_tables: InstantRecord.syncable_models.map(&:table_name))
          @connected = nil
          replica.prepare
          replica.path
        end

        def enter(session)
          resume(session)
          return if @connected == session.path

          # The schema may have changed since.
          connect(prepared(File.basename(session.path, ".sqlite3")))
          # The end of a half event would write the cursor that asks for a bootstrap by its absence.
          InstantRecord::Client.reset_stream unless InstantRecord::Client.bootstrapped?
        end

        # Put back what the client held in memory for this phone.
        def resume(session)
          return if @current.equal?(session)

          @current.memory = remembered if @current
          forget
          session.memory.each { |name, value| InstantRecord::Client.instance_variable_set(name, value) }
          @current = session
        end

        def connect(path)
          Boot::OnlyReplicas.open(path)
          @connected = path
          settle_models
        end

        # The seams are the process's. The rest is one phone's.
        OURS = %i[@transport @notifier @streaming].freeze
        private_constant :OURS

        def remembered
          (InstantRecord::Client.instance_variables - OURS).to_h { |name| [name, InstantRecord::Client.instance_variable_get(name)] }
        end

        def forget
          (InstantRecord::Client.instance_variables - OURS).each { |name| InstantRecord::Client.remove_instance_variable(name) }
        end

        # As a compiled app does at `open`: a set of models that has changed
        # means there are rows it was never sent.
        def settle_models
          set = InstantRecord.syncable_models.map(&:name).sort.join(",")
          known = InstantRecord::SyncMetadata.get("compiled_models")
          return if known == set

          InstantRecord::SyncMetadata.where(key: "cursor").delete_all unless known.nil?
          InstantRecord::SyncMetadata.set("compiled_models", set)
        end

        def root_prefix
          return "" if @root.empty?
          return "/" if @root == "/"

          "#{@root}/"
        end

        def schema_changed?(paths)
          return false unless paths.any? { |path| path.to_s.include?("schema.rb") }

          expected = Pathname(File.join(@root, "db/schema.rb")).cleanpath.to_s
          paths.any? do |path|
            clean = Pathname(path.to_s).cleanpath.to_s
            clean == expected || clean == "db/schema.rb"
          end
        end

        def syntax_error(path)
          return unless path.end_with?(".rb") && File.file?(path)

          result = Prism.parse_file(path)
          return if result.success?

          error = result.errors.first
          "SyntaxError: #{error.message}\n#{path.delete_prefix(root_prefix)}:#{error.location.start_line}"
        rescue Errno::ENOENT, Errno::EISDIR, Errno::ENOTDIR
          nil
        end
      end
    end
  end
end
