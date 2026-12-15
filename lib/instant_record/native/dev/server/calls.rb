module InstantRecord
  module Native
    module Dev
      class Server
        private

        def begin_call(input)
          call = Call.new(SecureRandom.hex(16), Queue.new, Queue.new, 0, false)
          return STOPPED unless register_call(call)

          network = ->(request) { ask(call, request) }
          dispatched = false
          begin
            @call.call(input, network) do |answer|
              finish_call(call, answer)
            end
            dispatched = true
          rescue StandardError => error
            return { "ok" => false, "error" => "#{error.class}: #{error.message}" }
          ensure
            abort_call(call) unless dispatched
          end
          call.said.pop || STOPPED
        end

        def continue(input)
          call = @lock.synchronize { @calls[input["call"].to_s] }
          return { "ok" => false, "error" => "That call has ended." } unless call && deliver(call.heard, [input["number"].to_i, input["answer"].to_s])

          call.said.pop || STOPPED
        end

        # An answer that comes too late is not the next question's, and a
        # phone that missed one is not waited for again.
        def ask(call, request)
          return "0\n" if call.gone

          call.number += 1
          return "0\n" unless deliver(call.said, { "call" => call.id, "number" => call.number, "wants" => request })

          until_then = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @patience
          while (left = until_then - Process.clock_gettime(Process::CLOCK_MONOTONIC)).positive?
            reply = call.heard.pop(timeout: left)
            break if call.gone || (reply.nil? && call.heard.closed?)
            next unless reply

            number, answer = reply
            return answer if number == call.number
          end
          call.gone = true
          "0\n"
        end

        def register_call(call)
          @lock.synchronize do
            return false if @stopped

            @calls[call.id] = call
            true
          end
        end

        def finish_call(call, answer)
          @lock.synchronize { @calls.delete(call.id) }
          deliver(call.said, answer)
          close_call(call)
        end

        def abort_call(call)
          @lock.synchronize { @calls.delete(call.id) }
          close_call(call)
        end

        def close_call(call)
          call.gone = true
          call.heard.close
          call.said.close
        end

        def deliver(queue, value)
          queue << value
          true
        rescue ClosedQueueError
          false
        end
      end
    end
  end
end
