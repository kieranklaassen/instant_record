require "fileutils"
require "json"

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
          when :build then self[:build]&.fetch("commit")
          when :release then newest(self[:release], self[:build])
          else newest(self[:deploy], self[:release], self[:build])
          end
        end

        def pending = @data["pending"]

        # Schemas phones may have: each build's, and those not confirmed too,
        # since a pending one may have been uploaded. Releases' too, whose own
        # records and writes wait on phones that have not been opened.
        def schemas
          all = Array(@data["builds"]) + Array(@data["releases"]) + [(pending if pending && pending["kind"] != "deploy")]
          all.compact.filter_map { |entry| entry["schema"] }.uniq
        end

        def pend(kind, **entry)
          raise ArgumentError, "#{FILE} has something pending. Confirm it or drop it first" if pending

          @data["pending"] = { "kind" => kind.to_s, **entry.transform_keys(&:to_s) }
          write
        end

        # It had reached phones before this file was kept.
        def record(kind, **entry)
          raise ArgumentError, "Choose of #{KINDS.join(", ")}: #{kind}" unless KINDS.include?(kind.to_s)
          raise ArgumentError, "#{FILE} has something pending. Confirm it or drop it first" if pending

          @data["pending"] = { "kind" => kind.to_s, **entry.transform_keys(&:to_s) }
          confirm
        end

        # The pending one was deployed, or uploaded.
        def confirm
          entry = pending or raise ArgumentError, "Nothing is pending in #{FILE}"
          raise ArgumentError, "#{FILE} has a pending #{entry["kind"].inspect}" unless KINDS.include?(entry["kind"])

          kind = entry["kind"]
          shipped = entry.except("kind")
          @data[kind] = shipped
          @data["deploy"] = shipped.slice("commit", "at")
          # Phones keep old builds for as long as they like. Take one out of
          # this list by hand once the app no longer answers it.
          @data["builds"] = (Array(@data["builds"]) + [shipped]).last(50) if kind == "build"
          @data["releases"] = (Array(@data["releases"]) + [shipped]).last(50) if kind == "release"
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

        def newest(*entries) = entries.compact.max_by { |entry| entry["at"].to_i }&.fetch("commit")

        def write
          FileUtils.mkdir_p(File.dirname(@path))
          File.write("#{@path}.tmp", "#{JSON.pretty_generate(@data)}\n")
          File.rename("#{@path}.tmp", @path)
        end
      end
    end
  end
end
