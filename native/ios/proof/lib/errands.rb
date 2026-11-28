require "sqlite3"

module Proof
  # What a test asks to have done outside the simulator. An errand that cannot
  # be done raises Trouble, and the test fails with its words.
  class Errands
    NUMBERS = { "two" => 20, "broken" => 30, "foreign" => 40 }.freeze
    RELEASES = "Library/Application Support/instant-record-releases"

    def initialize(server:, simulator:, bundle:, app:, release: nil, key: nil)
      @server, @simulator, @bundle, @app, @release, @key = server, simulator, bundle, app, release, key
      @found = nil
    end

    # What an errand found out that the table should say.
    def fact(check) = (@found if check == "testAModelThatIsNotSyncableKeepsNoOutbox")

    def do(request)
      case request
      when "server-down" then @server&.down
      when "server-up" then @server&.up
      when /\Aholds (.+?)(?: of owner (\w+))?\z/
        name, owner = $1, $2
        eventually("the server never held #{[name, owner].compact.join(", of ")} (#{products})") { products.any? { |one| one["name"] == name && (owner.nil? || one["owner"] == owner) } }
      when /\Alacks (.+)\z/ then raise Trouble, "the server holds #{$1}" if products.any? { |one| one["name"] == $1 } || orders.include?($1)
      when /\Ahas order (.+)\z/ then raise Trouble, "the server has no order #{$1}" unless orders.include?($1)
      when "release none" then FileUtils.rm_rf(File.join(@app, "public/native_release"))
      when /\Arelease (two|broken|foreign)\z/ then publish($1)
      when /\Ataken (two)\z/ then eventually("release #{$1} was never in use (#{state})", 150) { read("current") == NUMBERS[$1].to_s }
      when /\Arefused (two|broken)\z/ then refused($1)
      when /\Anot-taken (foreign)\z/
        raise Trouble, "a release signed with another key is in use" if read("current") == NUMBERS[$1].to_s
        raise Trouble, "its files were kept" if File.exist?(File.join(releases, NUMBERS[$1].to_s))
        # It was asked for, or the test proves nothing.
        raise Trouble, "the app never asked for it" unless File.read(@server.log).scan("ASKED /native_release/release.json").size > @asked.to_i
      when /\Adamage (two)\z/ then damage($1)
      when "widgets" then @widgets = widgets
      when "widgets-changed" then eventually("the snapshots do not each count one more: #{@widgets}, then #{widgets}", 30) { widgets == @widgets.transform_values(&:succ) }
      when "outbox" then outbox
      else raise Trouble, "nobody knows how to do that"
      end
    end

    private

    def orders = JSON.parse(@server.get("/probe/orders"))
    def products = JSON.parse(@server.get("/probe/products"))

    def publish(which)
      key = which == "foreign" ? OpenSSL::PKey.generate_key("ED25519").private_to_pem : @key
      @asked = File.read(@server.log).scan("ASKED /native_release/release.json").size
      @release.release(number: NUMBERS.fetch(which), key: key, into: @app, broken: which == "broken")
    end

    def releases = File.join(@simulator.folder(@bundle), RELEASES)

    def read(name)
      file = File.join(releases, name)
      File.read(file).strip if File.file?(file)
    end

    def state = %w[current previous opening refused].map { |name| "#{name} #{(read(name) || "none").tr("\n", " ")}" }.join(", ")

    def refused(which)
      number = NUMBERS.fetch(which).to_s
      eventually("release #{which} was not refused (#{state})", 90) { read("refused").to_s.split.include?(number) }
      raise Trouble, "it is refused and still in use" if read("current") == number
    end

    # The installed files of a release that has not been seen to open.
    def damage(which)
      raise Trouble, "it has been seen to open already (#{state})" unless read("opening")

      wasms = Dir[File.join(releases, NUMBERS.fetch(which).to_s, "**/*.wasm")]
      raise Trouble, "it has no WebAssembly" if wasms.empty?

      wasms.each { |file| File.binwrite(file, "this is not WebAssembly") }
    end

    def widgets
      folder = File.join(@simulator.folder(@bundle, "group.#{@bundle}"), "InstantRecordWidgets")
      found = {}
      eventually("no snapshot for each size in #{folder}", 30) do
        found = %w[small medium large].to_h { |size| [size, (File.read(File.join(folder, "stock.#{size}.json")) rescue nil)] }
        found.values.all?
      end
      raise Trouble, "a snapshot is not a screen" unless found.values.all? { |json| JSON.parse(json)["kind"] == "screen" && json.include?("Stock") }

      # The number each draws, which is how many products there are.
      found.transform_values { |json| Integer(json[/"text":"(\d+)"/, 1] || json[/:"(\d+)"/, 1]) }
    end

    def outbox
      file = File.join(@simulator.folder(@bundle), "Library/Application Support/app.sqlite3")
      raise Trouble, "the app has no database at #{file}" unless File.file?(file)

      database = SQLite3::Database.new(file, readonly: true)
      tables = database.execute("SELECT name FROM sqlite_master WHERE type = 'table'").flatten
      raise Trouble, "the app wrote no notes" unless tables.include?("notes") && database.get_first_value("SELECT count(*) FROM notes").positive?

      waiting = tables.include?("instant_record_outbox") ? database.get_first_value("SELECT count(*) FROM instant_record_outbox") : nil
      notes = database.get_first_value("SELECT count(*) FROM notes")
      @found = (waiting ? "#{notes} rows written, #{waiting} in instant_record_outbox" : "#{notes} rows written, and there is no outbox table")
      raise Trouble, "#{waiting} writes wait in the outbox" if waiting.to_i.positive?
    ensure
      database&.close
    end

    def eventually(why, seconds = 60)
      limit = Sh.now + seconds
      until yield
        raise Trouble, why if Sh.now > limit

        sleep 0.5
      end
    end
  end
end
