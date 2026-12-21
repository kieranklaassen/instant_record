require "fileutils"
require "json"
require "securerandom"

module InstantRecord
  module Native
    class Ship
      # What has reached phones: the commit last deployed, released and built.
      # One file, kept in git. What was made here and not yet deployed or
      # uploaded is pending until a person says it was (confirm), since nothing
      # here can see that.
      class Marker
        FILE = "config/instant_record_shipped.json"
        KINDS = %w[deploy release build].freeze

        attr_reader :data

        def initialize(root)
          @path = File.join(root.to_s, FILE)
          @data = File.file?(@path) ? JSON.parse(File.read(@path)) : {}
          raise ArgumentError, "#{FILE} is not an object" unless @data.is_a?(Hash)
        rescue JSON::ParserError
          raise ArgumentError, "#{FILE} is not JSON. It decides what is safe to ship, so it is not guessed at"
        end

        def [](kind) = @data[kind.to_s]

        # The commit a kind of change last reached phones with. A build carries
        # a release's pages too, and every ship is deployed.
        def since(route)
          case route
          when :build then newest(self[:build])
          when :release then newest(self[:release], self[:build])
          else newest(self[:deploy], self[:release], self[:build])
          end
        end

        def pending = @data["pending"]

        # What phones may have: each build's schema and migrations, and those
        # not confirmed too, since a pending one may have been uploaded.
        # Releases' too, whose own records and writes wait on phones that have
        # not been opened.
        def schemas
          all = Array(@data["builds"]) + Array(@data["releases"]) + [(pending if pending && pending["kind"] != "deploy")]
          all.compact.select { |entry| entry["schema"] }.map { |entry| entry.slice("schema", "versions") }.uniq
        end

        # A release that was signed beside all this: its schema is on phones.
        def noted(**entry)
          keep("release", entry.transform_keys(&:to_s))
          write
        end

        # Phones left it for what they had. Its changes have not reached them.
        def recalled(number)
          if pending.is_a?(Hash) && pending["kind"] == "release" && pending["number"] == number
            keep("release", pending.except("kind"))
            @data.delete("pending")
          end
          list = Array(@data["releases"])
          current_matches = self[:release].is_a?(Hash) && self[:release]["number"] == number
          return unless list.any? { |entry| entry.is_a?(Hash) && entry["number"] == number } || current_matches

          updated = list.map do |entry|
            if entry.is_a?(Hash) && entry["number"] == number
              entry.merge("recalled" => true)
            elsif entry.is_a?(Hash)
              entry.dup
            else
              entry
            end
          end
          @data["releases"] = updated if @data.key?("releases")
          left = updated.reject { |entry| !entry.is_a?(Hash) || entry["recalled"] || !present_commit?(entry) }.last
          left ? @data["release"] = left.dup : @data.delete("release")
          write
        end

        def pend(kind, **entry)
          stage(kind, entry)
          write
        end

        # It had reached phones before this file was kept.
        def record(kind, **entry)
          stage(kind, entry)
          confirm
        end

        # The pending one was deployed, or uploaded.
        def confirm
          entry = pending or raise ArgumentError, "Nothing is pending in #{FILE}"
          raise ArgumentError, "#{FILE} has a pending #{entry["kind"].inspect}" unless KINDS.include?(entry["kind"])

          kind = entry["kind"]
          shipped = entry.except("kind")
          @data[kind] = shipped.dup
          @data["deploy"] = shipped.slice("commit", "at")
          # Phones keep old builds for as long as they like. Take one out of
          # this list by hand once the app no longer answers it.
          keep(kind, shipped)
          @data.delete("pending")
          write
          kind
        end

        # Nothing came of it.
        def drop
          raise ArgumentError, "Nothing is pending in #{FILE}" unless pending

          @data.delete("pending")
          write
        end

        private

        def stage(kind, entry)
          raise ArgumentError, "Choose of #{KINDS.join(", ")}: #{kind}" unless KINDS.include?(kind.to_s)
          raise ArgumentError, "#{FILE} has something pending. Confirm it or drop it first" if pending

          @data["pending"] = entry.transform_keys(&:to_s).merge("kind" => kind.to_s)
        end

        def keep(kind, entry)
          return if kind == "deploy"

          @data["#{kind}s"] = Array(@data["#{kind}s"]) + [entry.dup]
        end

        def present_commit?(entry)
          commit = entry["commit"]
          commit.is_a?(String) && !commit.empty?
        end

        def timestamp(value)
          case value
          when Integer then value
          when Float then value.finite? ? value.to_i : 0
          when String, Time then value.to_i
          else 0
          end
        end

        def newest(*entries)
          entries
            .select { |entry| entry.is_a?(Hash) && present_commit?(entry) }
            .max_by { |entry| timestamp(entry["at"]) }
            &.[]("commit")
        end

        def write
          payload = "#{JSON.pretty_generate(@data)}\n"
          dir = File.dirname(@path)
          FileUtils.mkdir_p(dir)
          candidate = File.join(dir, ".#{File.basename(@path)}.#{Process.pid}.#{SecureRandom.hex(8)}.tmp")
          tmp = nil
          File.open(candidate, File::WRONLY | File::CREAT | File::EXCL) do |file|
            tmp = candidate
            file.write(payload)
          end
          File.rename(tmp, @path)
          tmp = nil
        ensure
          FileUtils.rm_f(tmp) if tmp
        end
      end
    end
  end
end
