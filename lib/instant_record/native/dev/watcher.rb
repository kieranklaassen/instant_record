module InstantRecord
  module Native
    module Dev
      # Looks at the app's files ten times a second and says which were saved,
      # added or removed. It asks the file system and needs no library.
      class Watcher
        KINDS = %w[.rb .erb .haml .slim .builder .jbuilder .html .css .yml .yaml].freeze
        OTHERS = %w[config/routes.rb config/routes/**/*.rb config/locales/**/*.{rb,yml} db/schema.rb].freeze
        # A bundler writes here, and no page changes by it.
        BUILT = %w[/node_modules/ /assets/builds/].freeze

        def initialize(root, every: 0.1, &changed)
          @root = root.to_s
          @every = every
          @changed = changed
        end

        def start
          @seen = look
          @thread = Thread.new do
            loop do
              sleep @every
              check
            rescue StandardError => error
              warn "Watching files: #{error.message}"
            end
          end
        end

        def stop = @thread&.kill

        # One look. Files still being written are given a moment.
        def check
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

        def look
          files = Dir.glob("app/**/*", base: @root).select { |path| KINDS.include?(File.extname(path)) && BUILT.none? { |part| path.include?(part) } }
          OTHERS.each { |pattern| files.concat(Dir.glob(pattern, base: @root)) }
          files.each_with_object({}) do |relative, found|
            path = File.join(@root, relative)
            stat = File.stat(path)
            found[path] = [stat.mtime.to_r, stat.size, stat.ino] if stat.file?
          rescue SystemCallError
            next
          end
        end
      end
    end
  end
end
