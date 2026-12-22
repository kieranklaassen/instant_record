require "erb"
require "fileutils"
require "json"
require "rbconfig"
require "sqlite3"
require "yaml"
require "instant_record/native/dev"

module InstantRecord
  module Native
    module Dev
      # Draws each screen twice from one set of rows, under CRuby and in the
      # compiled library, and lists where the two trees differ: CRuby takes
      # Ruby the compiler reads otherwise. What a screen is opened with is in
      # config/native_samples.yml, through ERB:
      #
      #   product:
      #     - { id: "<%= Product.first.id %>" }
      #
      # A screen that is not there is drawn once, with no params. A widget is
      # drawn for each family. A screen that shows the time of day differs.
      class Parity
        class Unready < StandardError; end

        SAMPLES = "config/native_samples.yml".freeze
        FAMILIES = %w[small medium large accessoryRectangular].freeze
        COMPILED = %w[app/screens app/widgets app/models].freeze
        BUSY_TIMEOUT_MS = 5000
        CHILD = 'require "./config/application"; require "instant_record/native/dev/boot"; require "instant_record/native/dev/parity"; InstantRecord::Native::Dev::Parity.child'.freeze

        Case = Struct.new(:screen, :params) do
          def input = JSON.generate("screen" => screen, "params" => params)
          def to_s = params.empty? ? screen : "#{screen} #{params.map { |name, value| "#{name}=#{value}" }.join(" ")}"
        end

        class << self
          # In a process of its own, which is the client (Boot).
          def run(root:)
            library = library(root)
            raise Unready, "No compiled library at #{library}. Run bin/rails instant_record:native, with no target: parity runs it on this Mac." unless File.executable?(library)

            system(RbConfig.ruby, "-e", CHILD, chdir: root.to_s)
          end

          def library(root) = ENV["LIBRARY"] || File.join(root.to_s, "tmp/instant_record/compiled/.build-native/host")

          def child
            root = Boot.prepare
            require "instant_record/mcp"
            exit new(root: root, folder: Dev.folder(root), library: library(root), database: ENV["DATABASE"], only: ENV["SCREEN"]).run ? 0 : 1
          rescue Unready => error
            abort error.message
          end

          # Where two trees differ, a line for each, in the order they are drawn.
          def differences(ruby, compiled, at = "screen")
            return [] if ruby == compiled
            return ["#{at}: #{ruby.inspect} under CRuby, #{compiled.inspect} compiled"] unless ruby.is_a?(Hash) && compiled.is_a?(Hash)

            found = []
            (ruby.keys | compiled.keys).each do |key|
              next if key == "children" || ruby[key] == compiled[key]

              mine, theirs = ruby[key], compiled[key]
              if mine.is_a?(Hash) && theirs.is_a?(Hash)
                (mine.keys | theirs.keys).each { |name| found << "#{at} #{key}.#{name}: #{mine[name].inspect} under CRuby, #{theirs[name].inspect} compiled" if mine[name] != theirs[name] }
              else
                found << "#{at} #{key}: #{mine.inspect} under CRuby, #{theirs.inspect} compiled"
              end
            end
            mine = ruby["children"].nil? ? [] : ruby["children"]
            theirs = compiled["children"].nil? ? [] : compiled["children"]
            unless mine.is_a?(Array) && theirs.is_a?(Array)
              found << "#{at} children: #{ruby["children"].inspect} under CRuby, #{compiled["children"].inspect} compiled" unless ruby["children"] == compiled["children"]
              return found
            end
            [mine.size, theirs.size].max.times do |n|
              left, right = mine[n], theirs[n]
              next if left == right && n < mine.size && n < theirs.size

              node = left.is_a?(Hash) ? left : right
              kind = node.is_a?(Hash) ? node["kind"] : nil
              place = "#{at} > #{kind}[#{n}]"
              if n >= mine.size || n >= theirs.size
                found << "#{place}: only #{n < mine.size ? "under CRuby" : "compiled"}"
              else
                found.concat(differences(left, right, place))
              end
            end
            found
          end
        end

        def initialize(root:, folder:, library:, database: nil, only: nil, out: $stdout, runtime: nil, host: nil)
          @root = root
          @folder = File.join(folder, "parity")
          @library = library
          @database = database
          @only = only
          @out = out
          @runtime = runtime
          @host = host || ->(path) { Mcp::HostProcess.new(binary: @library, database: path) }
        end

        def run
          FileUtils.rm_rf(@folder)
          FileUtils.mkdir_p(@folder, mode: 0o700)
          source = @database || latest_replica
          raise Unready, "No database at #{source}" if @database && !File.file?(@database)

          @out.puts source ? "Rows from #{source}" : "No replica yet, so every screen is drawn with no rows. Open the app with bin/rails instant_record:dev first, or give DATABASE=."
          copy(source, "cruby") if source
          if (stale = newer)
            @out.puts "The library is older than #{stale}. Build it again before trusting this."
          end
          boot
          copy(path("cruby"), "library")
          compare
        ensure
          FileUtils.rm_rf(@folder)
        end

        private

        def path(name) = File.join(@folder, "#{name}.sqlite3")

        def latest_replica
          dir = Dev.replicas(@root)
          entries =
            begin
              Dir.children(dir)
            rescue SystemCallError
              return nil
            end
          entries.filter_map do |entry|
            next if entry.start_with?(".") || !entry.end_with?(".sqlite3")

            file = File.join(dir, entry)
            file_mtime = mtime(file)
            next unless file_mtime

            stamp = [file_mtime, mtime("#{file}-wal")].compact.max
            [stamp, file]
          end.max&.last
        end

        def copy(from, name)
          db = SQLite3::Database.new(from, readonly: true)
          db.busy_timeout = BUSY_TIMEOUT_MS
          db.execute("VACUUM INTO ?", [path(name)])
        ensure
          db&.close
        end

        # A source that was saved after the library was built.
        def newer
          built = mtime(@library) or return nil
          saved = source_files.find do |file|
            file_mtime = mtime(file)
            file_mtime && file_mtime > built
          end
          saved&.delete_prefix("#{@root}/")
        end

        def source_files
          COMPILED.flat_map do |folder|
            dir = File.join(@root, folder)
            Dir.glob("**/*.rb", base: dir).map { |relative| File.join(dir, relative) }
          rescue SystemCallError
            []
          end
        end

        def mtime(file)
          File.mtime(file)
        rescue SystemCallError
          nil
        end

        def boot
          require "instant_record/native/dev/runtime"
          @runtime ||= Plan.new(Rails.application, @root).runtime(folder: File.realpath(@folder))
          Bridge.install
          @runtime.load_app
          answer = @runtime.call("parity", "boot", "cruby")
          raise Unready, answer.error unless answer.ok
        end

        def compare
          host = @host.call(path("library"))
          cases = samples
          raise Unready, "No screen named #{@only}" if cases.empty?

          odd = cases.reject { |one| same?(one, host) }
          @out.puts odd.empty? ? "#{cases.size} drawn the same." : "#{odd.size} of #{cases.size} differ."
          odd.empty?
        ensure
          host&.close
        end

        def same?(one, host)
          ruby = @runtime.call("parity", "render", one.input)
          mine =
            if ruby.ok
              begin
                JSON.parse(ruby.out)
              rescue JSON::ParserError => error
                "raised #{error.message.lines.first.to_s.strip}"
              end
            else
              "raised #{ruby.error.lines.first.to_s.strip}"
            end
          theirs =
            begin
              JSON.parse(host.call("render", one.input).out)
            rescue StandardError => error
              "raised #{error.message.lines.first.to_s.strip}"
            end
          # Both refuse it. Each has words of its own for that.
          if mine.is_a?(String) && theirs.is_a?(String)
            @out.puts "- #{one}: neither draws it (#{mine})"
            return false
          end
          found = self.class.differences(mine, theirs)
          @out.puts found.empty? ? "= #{one}" : "! #{one}\n#{found.first(20).map { |line| "    #{line}\n" }.join}#{"    and #{found.size - 20} more\n" if found.size > 20}"
          found.empty?
        end

        def samples
          given = read_samples
          names = Compiler::EntryBuilder.discover_screens(@root).map(&:first)
          odd = given.keys - names
          raise Unready, "#{SAMPLES} names #{odd.first}, which is no screen in app/screens" if odd.any?

          names = [@only] & names if @only
          names.flat_map do |name|
            params = given.fetch(name, [{}])
            params = params.product(FAMILIES).map { |one, family| { "family" => family }.merge(one) } if name.end_with?("_widget")
            params.map { |one| Case.new(name, one) }
          end
        end

        def read_samples
          file = File.join(@root, SAMPLES)
          return {} unless File.file?(file)

          parsed = YAML.safe_load(ERB.new(File.read(file)).result, filename: file) || {}
          valid = parsed.is_a?(Hash) && parsed.values.all? { |list| list.is_a?(Array) && list.all?(Hash) }
          raise Unready, "#{SAMPLES} gives each screen a list of params, each a name and a value" unless valid

          parsed.transform_values { |list| list.map { |one| one.to_h { |name, value| [name.to_s, value.to_s] } } }
        end
      end
    end
  end
end
