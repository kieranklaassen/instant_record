require "fileutils"
require "json"
require "securerandom"

module InstantRecord
  module Native
    # The development engine: this app's screens, models and pages under
    # CRuby on the developer's Mac, over a SQLite replica for each simulator,
    # answering a debug build of the app as its compiled library would
    # (bin/rails instant_record:dev, docs/ios/getting-started.md).
    #
    # It is a second Rails process, booted as the client: which half of a
    # model or screen is there (server_only, client_only) is decided as its
    # class loads, so one process cannot be both the server and the phone.
    # Nothing here is compiled into an app.
    module Dev
      # What every request to it carries. A web page cannot send it to another
      # origin without asking first, and nobody here says yes.
      HEADER = "X-Instant-Record-Development".freeze
      KEY_HEADER = "X-Instant-Record-Key".freeze

      class << self
        def folder(root) = File.join(root.to_s, "tmp/instant_record/dev")
        def key_file(root) = File.join(folder(root), "engine.json")
        def lock_file(root) = File.join(folder(root), "engine.lock")
        def replicas(root) = File.join(folder(root), "replicas")

        # A folder nobody else on this Mac can look into.
        def prepare(root)
          FileUtils.mkdir_p(replicas(root), mode: 0o700)
          File.chmod(0o700, folder(root))
        end

        # Where the engine listens and the key that opens it, for those who
        # can read this developer's files.
        def announce(root, url:, key:)
          prepare(root)
          # Held for as long as this process lives, and let go however it ends.
          lock = File.open(lock_file(root), File::RDWR | File::CREAT, 0o600)
          raise ArgumentError, "The development engine already runs for this app." unless lock.flock(File::LOCK_EX | File::LOCK_NB)

          (@locks ||= {})[root.to_s] = lock
          path = key_file(root)
          FileUtils.rm_f(path)
          File.open(path, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |file|
            file.write(JSON.generate("url" => url, "key" => key))
          end
          path
        end

        def withdraw(root)
          lock = @locks&.delete(root.to_s) or return
          FileUtils.rm_f(key_file(root))
          lock.close
        end

        # The engine now running for this app, or nil. A file that others can
        # read, or whose process is gone, is no engine.
        def running(root)
          path = key_file(root)
          stat = File.stat(path)
          return unless stat.file? && stat.owned? && (stat.mode & 0o077).zero?

          held = File.open(lock_file(root)) { |lock| !lock.flock(File::LOCK_SH | File::LOCK_NB) }
          state = JSON.parse(File.read(path)) if held
          state if state.is_a?(Hash) && state["url"].is_a?(String) && state["key"].is_a?(String)
        rescue SystemCallError, JSON::ParserError
          nil
        end
      end
    end
  end
end

require "instant_record/native/dev/doors"
