require "stringio"
require "rack"

module InstantRecord
  module Native
    module Dev
      # Pages drawn on the device, drawn here: a request as the app writes it
      # for the compiled library, through this app's own router, controllers
      # and views. Only the routes a compiled app would hold are answered.
      module Pages
        NOT_FOUND = ["404\nContent-Type: text/plain; charset=utf-8\n", "This app draws no such page."].freeze

        class << self
          # "VERB /path/:param" for each page a compiled app draws.
          attr_reader :routes

          def routes=(list)
            @routes = list
            @patterns = list.map do |line|
              verb, path = line.split(" ", 2)
              [verb, Regexp.new("\\A/?" + path.split("/").reject(&:empty?).map { |part| part.start_with?(":", "*") ? "[^/]+" : Regexp.escape(part) }.join("/") + "/?\\z")]
            end
          end

          # The head, "status\nName: value\n...", and the body.
          def answer(request)
            env = environment(request.b)
            verb = env["REQUEST_METHOD"] == "HEAD" ? "GET" : env["REQUEST_METHOD"]
            path = env["PATH_INFO"].delete_prefix("/")
            return NOT_FOUND unless (@patterns || []).any? { |wanted, pattern| wanted == verb && pattern.match?(path) }

            status, headers, body = Rails.application.call(env)
            text = +""
            body.each { |part| text << part.to_s.dup.force_encoding(Encoding::UTF_8) }
            raise ArgumentError, "A page drawn on the device is text in UTF-8, and #{env["PATH_INFO"]} is not." unless text.valid_encoding?

            head = +"#{status}\n"
            headers.each do |name, value|
              Array(value).flat_map { |line| line.to_s.split("\n") }.each { |line| head << "#{name}: #{line}\n" }
            end
            [head, text]
          ensure
            body.close if body.respond_to?(:close)
          end

          private

          def environment(request)
            head, body = request.split("\r\n\r\n", 2)
            line, *rest = head.split("\r\n")
            method, target, = line.split(" ", 3)
            path, query = target.to_s.split("?", 2)
            env = {
              "REQUEST_METHOD" => method, "SCRIPT_NAME" => "", "PATH_INFO" => Rack::Utils.unescape_path(path.to_s), "QUERY_STRING" => query.to_s,
              "SERVER_NAME" => "app", "SERVER_PORT" => "80", "SERVER_PROTOCOL" => "HTTP/1.1", "REMOTE_ADDR" => "127.0.0.1",
              "rack.url_scheme" => "http", "rack.input" => StringIO.new(body.to_s.b), "rack.errors" => $stderr,
              # What a controller raises is shown over the screen.
              "action_dispatch.show_exceptions" => :none
            }
            rest.each do |header|
              name, value = header.split(": ", 2)
              key = name.upcase.tr("-", "_")
              env[%w[CONTENT_TYPE CONTENT_LENGTH].include?(key) ? key : "HTTP_#{key}"] = value.to_s.dup.force_encoding(Encoding::UTF_8)
            end
            env["CONTENT_LENGTH"] ||= body.to_s.bytesize.to_s
            env
          end
        end
      end
    end
  end
end
