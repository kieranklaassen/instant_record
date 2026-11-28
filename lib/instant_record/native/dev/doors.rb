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
        HOST = /\A(?:localhost|127\.0\.0\.1|\[::1\])(?::\d{1,5})?\z/i
        TELLTALES = %w[origin referer cookie forwarded].freeze

        module_function

        # Why a request is refused, or nil. `headers` are by lower-case name.
        def refusal(headers)
          return "This answers a program on this Mac, by a loopback name." unless HOST.match?(headers["host"].to_s)
          odd, = headers.find { |name, value| !value.to_s.empty? && (TELLTALES.include?(name) || name.start_with?("sec-", "x-forwarded")) }
          return "This answers no web page and no proxy (#{odd})." if odd
          return "A request carries #{HEADER}." if headers[HEADER.downcase].to_s.empty?

          nil
        end

        # The same headers, out of a Rack environment.
        def headers(env)
          env.each_with_object({}) do |(name, value), found|
            found[name.delete_prefix("HTTP_").downcase.tr("_", "-")] = value if name.start_with?("HTTP_")
          end
        end
      end
    end
  end
end
