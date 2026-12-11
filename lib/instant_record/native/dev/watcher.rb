module InstantRecord
  module Native
    module Dev
      # Looks at the app's files ten times a second and says which were saved,
      # added or removed. It asks the file system and needs no library.
      class Watcher
        KINDS = %w[.rb .erb .haml .slim .builder .jbuilder .html .css .yml .yaml].freeze
        OTHERS = %w[config/routes.rb config/routes/**/*.rb config/locales/**/*.{rb,yml} db/schema.rb].freeze
        # What the folders hold is listed again when one of them changed, and
        # once a second for a file system whose times are coarse.
        FOLDERS = %w[app/**/ config/routes/**/ config/locales/**/].freeze
        PARENTS = %w[app config config/routes config/locales db].freeze
        LISTED = 10
        # A bundler writes here, and no page changes by it.
        BUILT = %w[/node_modules/ /assets/builds/].freeze

        def initialize(root, every: 0.1, &changed)
          @root = root.to_s
          @every = every
          @changed = changed
          @lock = Mutex.new
          @wake = ConditionVariable.new
          @stopped = false
          @thread = nil
        end

        def start
          loop do
            stopping = nil
            @lock.synchronize do
              if @thread&.alive?
                return @thread unless @stopped
                if @thread.equal?(Thread.current)
                  @stopped = false
                  return @thread
                end
                stopping = @thread
              else
                @stopped = false
                @seen = look
                @thread = Thread.new do
                  while wait_for_next
                    begin
                      check
                    rescue StandardError => error
                      warn "Watching files: #{error.message}"
                    end
                  end
                end
                return @thread
              end
            end
            stopping.join
          end
        end

        def stop
          thread = @lock.synchronize do
            @stopped = true
            @wake.broadcast
            @thread
          end
          return unless thread
          return if thread.equal?(Thread.current)

          thread.join
          @lock.synchronize { @thread = nil if @thread.equal?(thread) }
        end

        # One look. Files still being written are given a moment.
        def check
          unless @seen
            @seen = look
            return
          end
          now = look
          return if now == @seen

          3.times do
            sleep 0.02
            later = look
            break if later == now

            now = later
          end
          paths = (now.keys | @seen.keys).reject { |path| now[path] == @seen[path] }
          @seen = now
          @changed.call(paths) if paths.any?
        end

        private

        def wait_for_next
          @lock.synchronize do
            return false if @stopped

            @wake.wait(@lock, @every)
            !@stopped
          end
        end

        def look
          listed.each_with_object({}) do |relative, found|
            path = File.join(@root, relative)
            stat = File.stat(path)
            found[path] = [stat.mtime.to_r, stat.size, stat.ino] if stat.file?
          rescue SystemCallError
            next
          end
        end

        def listed
          @looks = (@looks || 0) + 1
          return @files if @files && @looks < LISTED && @folders.all? { |folder, time| changed_at(folder) == time }

          # Before what is in them, so that what comes meanwhile is found next.
          # A folder made before its parent's time was read is in the second
          # list, and while folders keep coming the next look lists them again.
          @looks = LISTED
          names = folders
          3.times do
            @folders = names.to_h { |folder| [folder, changed_at(folder)] }
            known, names = names, folders
            break @looks = 0 if names == known
          end
          files = Dir.glob("app/**/*", base: @root).select { |path| KINDS.include?(File.extname(path)) && BUILT.none? { |part| path.include?(part) } }
          OTHERS.each { |pattern| files.concat(Dir.glob(pattern, base: @root)) }
          @files = files
        end

        def folders = PARENTS + FOLDERS.flat_map { |pattern| Dir.glob(pattern, base: @root) }

        def changed_at(folder)
          File.mtime(File.join(@root, folder))
        rescue SystemCallError
          nil
        end
      end
    end
  end
end
