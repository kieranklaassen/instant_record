require "instant_record/compiler/entry_builder"

# The host's side of the bridge, as native_shim.c is in a compiled app: named
# slots in memory. Asking for the network answers with what `exchange` gives.
module NativeHost
  SLOTS = {} # rubocop:disable Style/MutableConstant

  class << self
    attr_accessor :exchange

    def ir_host_take(name) = SLOTS.fetch(name, "")

    def ir_host_give(name, value)
      SLOTS[name] = value.to_s
      SLOTS["response"] = exchange ? exchange.call(value.to_s).to_s : "0\n" if name == "request"
      nil
    end
  end
end

module NativeScreens
  # As a compiled app says it, whatever is wrong with the name.
  def self.find(name, params)
    found =
      begin
        InstantRecord::Native.class_name(name).safe_constantize
      rescue ArgumentError
        nil
      end
    raise ArgumentError, "No screen named #{name}" unless found.is_a?(Class) && found < InstantRecord::Native::Screen

    found.new(params)
  end
end

module InstantRecord
  module Native
    module Dev
      # The Ruby a compiled app's entry points run (EntryBuilder), evaluated
      # here: what syncs under CRuby is the text Spinel compiles. Only what
      # names the compiled web server is another's (Pages).
      module Bridge
        source = Compiler::EntryBuilder.bridge(
          "NativeBridge",
          read: ->(name) { %(NativeHost.ir_host_take("#{name}")) },
          write: ->(name) { "NativeHost.ir_host_give(\"#{name}\", " },
          entries: Compiler::EntryBuilder.fill(Compiler::EntryBuilder::NATIVE_ENTRIES, { "routes" => "" })
        )
        TOPLEVEL_BINDING.eval(source, "instant_record/compiler/entry_builder (bridge)")

        METHODS = { "request" => "handle_request", "sync" => "handle_sync", "stream" => "handle_stream" }.freeze
        ENTRIES = %w[request sync_plan sync stream history cursor notices branch_outbox branch_replay render action routes].freeze

        # These two speak to a compiled app's own web server and SQLite.
        class << ::NativeBridge
          def handle_request
            InstantRecord::Client.clear_events
            out = nil
            reads = InstantRecord::ReadTracker.track do
              InstantRecord::Client.capture_local_changes { out = InstantRecord::Native::Dev::Pages.answer(NativeHost.ir_host_take("in")) }
            end
            head, body = out
            json = InstantRecord::ReadTracker.serialize(reads)
            head += "X-Instant-Record-Reads: #{json}\n" unless json.empty?
            NativeHost.ir_host_give("out", "#{head}\n#{body}")
            0
          end

          def routes
            NativeHost.ir_host_give("out", InstantRecord::Native::Dev::Pages.routes.join("\n"))
            0
          end
        end

        Answer = Struct.new(:ok, :out, :notice, :reads, :error, keyword_init: true)

        module_function

        # What InstantRecord asks its host, answered as a compiled app's is.
        def install
          host = InstantRecord::Host
          host.define_singleton_method(:browser?) { true }
          host.define_singleton_method(:read_channel) { |name| NativeHost.ir_host_take(name) }
          host.define_singleton_method(:write_channel) { |name, body| NativeHost.ir_host_give(name, body) }
        end

        # One entry point, as ir_call runs it.
        def call(entry, input, exchange = nil)
          raise ArgumentError, "No entry named #{entry}" unless ENTRIES.include?(entry)

          slots = NativeHost::SLOTS
          slots.clear
          slots["in"] = input.to_s
          NativeHost.exchange = exchange
          ::NativeBridge.public_send(METHODS.fetch(entry, entry))
          Answer.new(ok: true, out: slots.fetch("out", ""), notice: slots.fetch("notify", ""), reads: slots.fetch("reads", ""), error: "")
        ensure
          NativeHost.exchange = nil
          NativeHost::SLOTS.clear
        end
      end
    end
  end
end
