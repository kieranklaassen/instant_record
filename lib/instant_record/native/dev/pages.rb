require "stringio"
require "rack"

module InstantRecord
  module Native
    module Dev
      # Pages drawn on the device, drawn here: a request as the app writes it
      # for the compiled library, through this app's own router, controllers
      # and views. Only the routes a compiled app would hold are answered.
      module Pages
        BAD_REQUEST = ["400\nContent-Type: text/plain; charset=utf-8\n", "Bad Request"].freeze
        NOT_FOUND = ["404\nContent-Type: text/plain; charset=utf-8\n", "This app draws no such page."].freeze
        HEADER_NAME = /\A[!#$%&'*+\-.^_`|~0-9A-Za-z]+\z/
        METHOD_NAME = /\A[A-Z]+\z/
        CONTENT_LENGTH = /\A[0-9]+\z/
        OWS = /\A[ \t]+|[ \t]+\z/

        class << self
          # "VERB /path/:param" for each page a compiled app draws.
          attr_reader :routes

          def routes=(list)
            @routes = list
            @patterns = Array(list).map do |line|
              verb, path = line.split(" ", 2)
              segments = path.to_s.split("/").reject(&:empty?).map do |part|
                if part.start_with?("*")
                  ".+"
                elsif part.start_with?(":")
                  "[^/]+"
                else
                  Regexp.escape(part)
                end
              end
              [verb, Regexp.new("\\A/?" + segments.join("/") + "/?\\z")]
            end
          end

          # The head, "status\nName: value\n...", and the body.
          def answer(request)
            env = environment(request.to_s.b)
            return BAD_REQUEST unless env

            verb = env["REQUEST_METHOD"] == "HEAD" ? "GET" : env["REQUEST_METHOD"]
            path = env["PATH_INFO"].delete_prefix("/")
            return NOT_FOUND unless (@patterns || []).any? { |wanted, pattern| wanted == verb && pattern.match?(path) }

            status, headers, body = Rails.application.call(env)
            text = +"".b
            body.each { |part| text << part.to_s.b }
            text.force_encoding(Encoding::UTF_8)
            raise ArgumentError, "A page drawn on the device is text in UTF-8, and #{env["PATH_INFO"]} is not." unless text.valid_encoding?

            head = +"#{status.to_i}\n"
            headers.each do |name, value|
              header_name = name.to_s
              next unless HEADER_NAME.match?(header_name)

              Array(value).each { |line| head << "#{header_name}: #{line.to_s.delete("\r\n\0")}\n" }
            end
            [head, text]
          ensure
            body.close if body.respond_to?(:close)
          end

          private

          def environment(request)
            head, body = request.split("\r\n\r\n", 2)
            line, *rest = head.to_s.split("\r\n")
            return nil if line.nil? || line.empty? || line.match?(/[\r\n\0]/)

            method, target, = line.split(/ /, 3)
            return nil unless method && target && METHOD_NAME.match?(method) && target.start_with?("/")

            raw_path, query = target.split("?", 2)
            return nil if raw_path.match?(/%(?![0-9A-Fa-f]{2})/)

            path = Rack::Utils.unescape_path(raw_path).dup.force_encoding(Encoding::UTF_8)
            return nil unless valid_text?(path)

            query_string = query.to_s.dup.force_encoding(Encoding::UTF_8)
            return nil unless valid_http_field?(query_string)

            env = {
              "REQUEST_METHOD" => method.dup.force_encoding(Encoding::UTF_8), "SCRIPT_NAME" => "", "PATH_INFO" => path, "QUERY_STRING" => query_string,
              "SERVER_NAME" => "app", "SERVER_PORT" => "80", "SERVER_PROTOCOL" => "HTTP/1.1", "REMOTE_ADDR" => "127.0.0.1",
              "rack.url_scheme" => "http", "rack.input" => StringIO.new(body.to_s.b), "rack.errors" => $stderr,
              # What a controller raises is shown over the screen.
              "action_dispatch.show_exceptions" => :none
            }
            rest.each do |header|
              next if header.empty?

              name, value = header.split(":", 2)
              next if value.nil? || !HEADER_NAME.match?(name)

              raw_value = value.dup.force_encoding(Encoding::UTF_8)
              return nil unless valid_http_field?(raw_value)

              cleaned = raw_value.gsub(OWS, "")
              key = name.upcase.tr("-", "_")
              case key
              when "CONTENT_LENGTH"
                return nil if env.key?("CONTENT_LENGTH") || !CONTENT_LENGTH.match?(cleaned)

                env["CONTENT_LENGTH"] = cleaned
              when "CONTENT_TYPE"
                env["CONTENT_TYPE"] = cleaned
              else
                merge_header(env, "HTTP_#{key}", cleaned)
              end
            end
            env["CONTENT_LENGTH"] ||= body.to_s.bytesize.to_s
            env
          rescue ArgumentError
            nil
          end

          def merge_header(env, rack_key, cleaned)
            existing = env[rack_key]
            return env[rack_key] = cleaned if existing.nil? || existing.empty?
            return if cleaned.empty?

            separator = rack_key == "HTTP_COOKIE" ? "; " : ", "
            env[rack_key] = "#{existing}#{separator}#{cleaned}"
          end

          def valid_http_field?(value)
            valid_text?(value) && !value.match?(/[\r\n]/)
          end

          def valid_text?(value)
            value.valid_encoding? && !value.include?("\0")
          end
        end
      end
    end
  end
end
