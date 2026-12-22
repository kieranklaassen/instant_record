module InstantRecord
  module Native
    module Dev
      # Puts the parts together, and says in the terminal what happens.
      class Engine
        def initialize(app, root)
          @app = app
          @root = root
          @runner = Runner.new
          @redraws = {}
          @count = 0
          @lock = Mutex.new
          @runtime = Plan.new(app, root, say: method(:say)).runtime(folder: File.realpath(Dev.replicas(root)))
          @server = Server.new(call: method(:call), drawn: method(:drawn))
          @watcher = Watcher.new(root) { |paths| saved(paths) }
        end

        def run
          previous_traps = nil
          @runner.wait do
            Bridge.install
            @app.executor.wrap { begin_app }
          end
          @server.start
          @watcher.start
          Dev.announce(@root, url: @server.url, key: @server.key)
          previous_traps = %w[TERM INT].to_h { |signal| [signal, trap(signal) { exit }] }
          say "The development engine is ready. Open the debug app, then save a file in app/."
          # What this was started by is gone, so this goes too, and the
          # server that went with it.
          parent = ENV.fetch("INSTANT_RECORD_DEV_PARENT", Process.ppid).to_i
          sleep 1 while Process.ppid == parent
          server = ENV["INSTANT_RECORD_DEV_SERVER"].to_i
          Process.kill("-TERM", server) if server > 1
        rescue Errno::ESRCH, Errno::EPERM
          nil
        ensure
          previous_traps&.each { |signal, handler| trap(signal, handler) }
          shutdown
        end

        private

        def shutdown
          [@watcher, @server, @runner].each do |part|
            part&.stop
          rescue StandardError
            nil
          end
          Dev.withdraw(@root)
        end

        def say(line) = $stdout.puts("[native] #{line}")

        def begin_app
          @runtime.load_app
        rescue *Runtime::FAILURES => error
          # The next good save puts it right.
          say "The app does not load: #{@runtime.describe(error)}"
          @runtime.broken(error)
        end

        def call(input, network, &answer)
          id, entry = input["session"].to_s, input["entry"].to_s
          enqueued = @runner.run do
            said = @app.executor.wrap { @runtime.call(id, entry, input["input"].to_s, &network) }
            # It is printed, so it is one line of plain words.
            say "#{input["label"].to_s.gsub(/[^[:print:]]/, "")[0, 80]} connected." if entry == "boot" && said.ok
            say "The app uses its compiled library: #{said.error}" if said.reads == "none"
            answer.call({ "ok" => said.ok, "out" => said.out, "notice" => said.notice, "reads" => said.reads, "error" => said.error, "offline" => @server.offline })
          rescue Exception => error # rubocop:disable Lint/RescueException -- the phone waits for an answer
            answer.call({ "ok" => false, "error" => "#{error.class}: #{error.message}" })
            raise
          end
          answer.call(Server::STOPPED) unless enqueued
        end

        def saved(paths)
          at = paths.filter_map { |path| mtime(path) }.max || Time.now
          # A screen that never ends is what this save may put right.
          @runner.interrupt
          @runner.run do
            whole = @app.executor.wrap { @runtime.changes(paths) }
            names = paths.map { |path| path.delete_prefix("#{@root}/") }
            number = remember(at, names)
            say "#{names.first(3).join(", ")}: #{whole ? "reloaded in #{elapsed_ms(at)} ms" : @runtime.trouble}"
            @server.tell("type" => "redraw", "number" => number)
          end
        end

        def remember(at, names)
          @lock.synchronize do
            @redraws.shift while @redraws.size >= 20
            @count += 1
            @redraws[@count] = { at: at, names: names }
            @count
          end
        end

        def drawn(number)
          redraw = @lock.synchronize { @redraws[number] } or return
          say "#{redraw[:names].first}: on the screen #{elapsed_ms(redraw[:at])} ms after the save"
        end

        def mtime(path)
          File.mtime(path)
        rescue SystemCallError
          nil
        end

        def elapsed_ms(since)
          [((Time.now - since) * 1000).round, 0].max
        end
      end
    end
  end
end
