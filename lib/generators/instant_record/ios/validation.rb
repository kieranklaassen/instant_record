require "ipaddr"
require "uri"

module InstantRecord
  module Generators
    module Ios
      module Validation
        WIDGET_SIZES = %w[small medium large extraLarge accessoryCircular accessoryRectangular accessoryInline].freeze
        DEFAULT_WIDGET_SIZES = %w[small medium large].freeze

        private

        # Each widget's name with its sizes, in the order given.
        def widgets
          @widgets ||= options[:widgets].to_s.split(",", -1).map do |given|
            name, sizes = given.strip.split(":", 2)
            parsed_sizes = if sizes.nil?
              DEFAULT_WIDGET_SIZES
            elsif sizes.strip.empty?
              []
            else
              sizes.split("+", -1).map(&:strip)
            end
            [name.to_s, parsed_sizes]
          end
        end

        def check_screen
          return if valid_screen_name?(options[:screen])

          raise Thor::Error, "Name --screen as its file in app/screens, without _screen.rb, in lower case with single underscores between words that start with a letter: #{options[:screen].inspect}"
        end

        def valid_screen_name?(name)
          InstantRecord::Native.class_name(name)
          true
        rescue ArgumentError
          false
        end

        def check_server
          server = options[:server].to_s
          return if valid_server_url?(server)

          raise Thor::Error, "Give --server as an http or https URL without credentials, query, fragment, or unsafe path: #{server.inspect}"
        end

        def valid_server_url?(server)
          return false if server.empty? || server.match?(/[[:space:]]/) || server.match?(/["\\\x00-\x1f\x7f\u0080-\u009f]/)

          match = server.match(%r{\Ahttps?://([^/?#]+)}i)
          return false unless match

          authority = match[1]
          return false if authority.include?("@")

          raw_host, explicit_port = split_server_authority(authority)
          return false unless raw_host

          return false unless valid_server_host?(raw_host)
          if !explicit_port.nil?
            return false unless explicit_port.match?(/\A\d+\z/) && (1..65_535).cover?(explicit_port.to_i)
          end

          uri = begin
            URI.parse(server)
          rescue URI::InvalidURIError
            nil
          end
          return false unless uri.is_a?(URI::HTTP) && uri.host.present? && uri.userinfo.nil? && uri.query.nil? && uri.fragment.nil? &&
            (1..65_535).cover?(uri.port)

          valid_server_path?(uri.path)
        end

        def split_server_authority(authority)
          if authority.start_with?("[")
            parts = authority.match(/\A(\[[^\]]+\])(?::(.*))?\z/)
            return nil unless parts

            parts.captures
          else
            authority.split(":", 2)
          end
        end

        def valid_server_host?(host)
          return false if host.nil? || host.empty? || !host.ascii_only?
          return false if host.match?(/[[:space:]]/) || host.match?(%r{[/\\?#@%\x00-\x1f\x7f\u0080-\u009f]})
          return true unless host.match?(/[:\[\]]/)
          return false unless host.start_with?("[") && host.end_with?("]")

          inner = host[1..-2]
          return false if inner.empty? || !inner.match?(/\A[0-9A-Fa-f:.]+\z/)

          IPAddr.new(inner).ipv6?
        rescue IPAddr::InvalidAddressError
          false
        end

        def valid_server_path?(path)
          stripped = path.to_s.sub(%r{/+\z}, "")
          return true if stripped.empty?
          return false unless stripped.start_with?("/")
          return false if stripped.match?(%r{[\\?#]})

          stripped.delete_prefix("/").split("/", -1).all? do |segment|
            next false if segment.empty? || segment == "." || segment == ".."

            decoded = decode_validated_percent_encoding(segment)
            next false if decoded.nil? || decoded == "." || decoded == ".."

            !decoded.match?(%r{[/\\?#]})
          end
        end

        def decode_validated_percent_encoding(segment)
          decoded = URI.decode_uri_component(segment)
          return nil unless decoded.valid_encoding?
          return nil if decoded.each_codepoint.any? { |cp| cp < 0x20 || cp == 0x7F || (0x80..0x9F).cover?(cp) }

          decoded
        rescue ArgumentError
          nil
        end

        def server_url
          raw = options[:server].to_s.sub(%r{/+\z}, "")
          raw.sub(%r{\A(https?)://([^/?#]+)}i) do
            scheme = Regexp.last_match(1).downcase
            authority = Regexp.last_match(2)
            host, port = split_server_authority(authority)
            next "#{scheme}://#{authority}" unless host && (port.nil? || port.match?(/\A\d+\z/))

            "#{scheme}://#{host.downcase}#{":#{port.to_i}" if port}"
          end
        end

        def check_mount_path
          mount_path
        end

        def mount_path
          app = Rails.application if defined?(Rails) && Rails.respond_to?(:application)
          config = app&.config
          ir = config.instant_record if config.respond_to?(:instant_record)
          configured = ir.mount_path if ir.respond_to?(:mount_path)
          return InstantRecord::DEFAULT_MOUNT_PATH unless configured.is_a?(String)
          if !configured.valid_encoding? || !configured.ascii_only?
            raise Thor::Error, "Invalid config.instant_record.mount_path: #{configured.inspect}"
          end
          return InstantRecord::DEFAULT_MOUNT_PATH if configured.match?(/\A[[:space:]]*\z/)

          if configured.match?(/[[:space:]]/) || configured.match?(/["\\?#\x00-\x1f\x7f]/)
            raise Thor::Error, "Invalid config.instant_record.mount_path: #{configured.inspect}"
          end

          normalized = configured.sub(%r{/+\z}, "")
          if normalized.empty?
            raise Thor::Error, "Invalid config.instant_record.mount_path (must not be root '/'): #{configured.inspect}"
          end
          normalized = "/#{normalized}" unless normalized.start_with?("/")

          unless valid_mount_path?(normalized)
            raise Thor::Error, "Invalid config.instant_record.mount_path: #{configured.inspect}"
          end

          normalized
        end

        def valid_mount_path?(path)
          return false unless path.start_with?("/") && !path.end_with?("/") && path.ascii_only?

          uri = begin
            URI.parse("http://localhost#{path}")
          rescue URI::InvalidURIError
            nil
          end
          return false unless uri.is_a?(URI::HTTP) && uri.host == "localhost" && uri.userinfo.nil? &&
            uri.query.nil? && uri.fragment.nil? && uri.path == path

          valid_server_path?(path)
        end

        def check_bundle_id
          unless bundle_id.match?(/\A[A-Za-z][A-Za-z0-9-]*(\.[A-Za-z0-9-]+)*\z/)
            raise Thor::Error, "A bundle identifier has letters, digits, dots and dashes: #{bundle_id}"
          end
        end

        def check_widgets
          names = widgets.map(&:first)
          unless names.any? && names.all? { |name| name.match?(/\A[a-z][a-z0-9]*(_[a-z][a-z0-9]*)*\z/) && name.length <= 64 }
            raise Thor::Error, "Name each widget as its file in app/screens, without _widget_screen.rb: --widgets stock,orders"
          end
          raise Thor::Error, "An app can have 80 widgets" if names.size > 80
          raise Thor::Error, "Name each widget once" if names.uniq.size != names.size
          widgets.each do |name, sizes|
            odd = sizes - WIDGET_SIZES
            raise Thor::Error, "No widget is #{odd.first.inspect} (#{name}). The sizes are #{WIDGET_SIZES.join(", ")}" if odd.any?
            raise Thor::Error, "Give #{name} a size: #{name}:small" if sizes.empty?
            raise Thor::Error, "Name each size once (#{name})" if sizes.uniq.size != sizes.size
          end
        end
      end
    end
  end
end
