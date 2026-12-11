module InstantRecord
  module Native
    module Dev
      # Who may speak to the development engine: a program on this Mac, and
      # no web page.
      #
      # A page in the developer's browser can reach 127.0.0.1. What it cannot
      # do is leave out what its browser adds (Origin, Sec-Fetch-*, a Referer,
      # cookies), add a header of its own to another origin without asking
      # first, or, once its name is made to point here (DNS rebinding), say
      # in Host that it asked for localhost. A tunnel or proxy that brings
      # others here says so in Forwarded or X-Forwarded-*.
      module Doors
        HOST = /\A(?:localhost|127\.0\.0\.1|\[::1\])(?::(\d{1,5}))?\z/i
        TELLTALES = %w[origin referer cookie forwarded].freeze

        module_function

        # Why a request is refused, or nil. `headers` are by lower-case name.
        def refusal(headers)
          return "This answers a program on this Mac, by a loopback name." unless headers.is_a?(Hash)

          host = nil
          host_count = 0
          odd = nil
          marker = nil
          headers.each do |raw_name, value|
            name = raw_name.to_s.downcase
            if name == "host"
              host = value
              host_count += 1
            elsif odd.nil? && !value.to_s.empty? && (TELLTALES.include?(name) || name.start_with?("sec-", "x-forwarded"))
              odd = name
            elsif name == HEADER.downcase
              marker = value
            end
          end
          return "This answers a program on this Mac, by a loopback name." unless host_count == 1 && valid_host?(host)
          return "This answers no web page and no proxy (#{odd})." if odd
          return "A request carries #{HEADER}." if marker.to_s.strip.empty?

          nil
        end

        # The same headers, out of a Rack environment.
        def headers(env)
          env.each_with_object({}) do |(name, value), found|
            next unless name.is_a?(String) && name.start_with?("HTTP_") && name.bytesize > 5

            found[name.delete_prefix("HTTP_").downcase.tr("_", "-")] = value
          end
        end

        def valid_host?(host)
          match = HOST.match(host.to_s)
          return false unless match
          return true unless match[1]

          port = match[1]
          !port.start_with?("0") && (1..65_535).cover?(port.to_i)
        end
        private_class_method :valid_host?
      end
    end
  end
end
