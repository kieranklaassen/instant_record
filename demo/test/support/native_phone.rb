require "open3"

# compiled/pipeline/native/host.c, with a test as its driver.
class NativePhone
  ENDPOINT = "http://www.example.com/instant_record"

  attr_writer :online, :headers
  attr_reader :unanswered

  # `database` is the file to boot on, or nil for a host that has not booted.
  def initialize(binary, database, session, folder: File.dirname(database), headers: {})
    @session = session
    @online = true
    @headers = headers
    @unanswered = []
    @input, @output, @wait = Open3.popen2(binary, database || "-", chdir: folder)
    @input.binmode
    @output.binmode
    reply
  end

  def call(entry, input = "")
    @input.write("call #{entry} #{input.bytesize}\n#{input}")
    @input.flush
    reply
  end

  def render(screen, params) = JSON.parse(call("render", JSON.generate(screen: screen, params: params)).first)
  def tap(screen, params, action, args = {}, values = {}) = call("action", JSON.generate(screen: screen, params: params, action: action, args: args, values: values))
  def sync(endpoint = ENDPOINT) = call("sync", endpoint)
  def pending = call("cursor").first[/pending=(\d+)/, 1].to_i
  def cursor = call("cursor").first[/cursor=(\d+)/, 1].to_i
  def identity = call("cursor").first[/identity=(\S*)/, 1].to_s

  def boot(database) = send_path("boot", database)
  def open(database) = send_path("open", database)

  # The files the host process holds open, as the kernel lists them.
  def open_files = Dir.children("/proc/#{@wait.pid}/fd").filter_map { |fd| File.readlink("/proc/#{@wait.pid}/fd/#{fd}") rescue nil }

  # What the phone's own app does: fetch what a pass will ask for while the
  # library is free, then run the pass answering from those replies alone.
  # The block runs between the two, where a tap would.
  def prepared_sync
    plan = JSON.parse(call("sync_plan").first)
    who = identity.empty? ? "" : "&identity=#{identity}"
    wanted = []
    wanted << ["POST", "#{ENDPOINT}/mutations", plan["push"]] unless plan["push"].empty?
    wanted << ["GET", "#{ENDPOINT}/bootstrap", ""] if plan["bootstrap"]
    wanted << ["GET", "#{ENDPOINT}/events?after=#{cursor}&window=0#{who}", ""] unless plan["bootstrap"]
    @prepared = wanted.to_h { |verb, url, body| [[verb, url, body], fetch(verb, url, body)] }
    yield if block_given?
    sync
  ensure
    @prepared = nil
  end

  def close
    @input.close
    @wait.value
  end

  private

  def reply
    loop do
      head = @output.gets.to_s.split
      case head.first
      when "ok"
        return [@output.read(head[1].to_i), @output.read(head[2].to_i)].map { |text| text.force_encoding(Encoding::UTF_8) }
      when "exchange"
        answer = exchange(@output.read(head[1].to_i))
        @input.write("#{answer.bytesize}\n#{answer}")
        @input.flush
      when "error" then raise @output.read(head[1].to_i)
      else raise "The native host stopped: #{head.inspect}"
      end
    end
  end

  def send_path(verb, path)
    @input.write("#{verb} #{path.bytesize}\n#{path}")
    @input.flush
    reply
  end

  def exchange(request)
    line, body = request.split("\n", 2)
    verb, url = line.split(" ", 2)
    return fetch(verb, url, body) unless @prepared
    @prepared.fetch([verb, url, body.to_s]) do
      @unanswered << line
      "0\n"
    end
  end

  def fetch(verb, url, body)
    return "0\n" unless @online
    path = URI(url).request_uri
    if verb == "GET"
      @session.get path, headers: @headers
    else
      @session.post path, params: body, headers: @headers.merge("CONTENT_TYPE" => "application/json")
    end
    "#{@session.response.status}\n#{@session.response.body}"
  end
end
