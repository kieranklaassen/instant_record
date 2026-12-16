module InstantRecord
  module Native
    module Dev
      class Server
        private

        def begin_call(input)
          call = Call.new(SecureRandom.hex(16), Queue.new, Queue.new, 0, nil, false)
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
          number = answer_number(input["number"])
          call, error = accept_answer(input["call"].to_s, number, input["answer"].to_s)
          return { "ok" => false, "error" => error } if error

          call.said.pop || STOPPED
        end

        # An answer that comes too late is not the next question's, and a
        # phone that missed one is not waited for again.
        def ask(call, request)
          number = @lock.synchronize do
            return "0\n" if @stopped || call.gone

            call.number += 1
            call.waiting = call.number
          end

          unless deliver(call.said, { "call" => call.id, "number" => number, "wants" => request })
            expire_call(call)
            return "0\n"
          end

          until_then = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @patience
          while (left = until_then - Process.clock_gettime(Process::CLOCK_MONOTONIC)).positive?
            reply = call.heard.pop(timeout: left)
            break if reply.nil? && (call.heard.closed? || @lock.synchronize { call.gone })
            next unless reply

            answered_number, answer = reply
            return answer if answered_number == number
          end

          collect_late_or_expire(call, number) || "0\n"
        end

        def collect_late_or_expire(call, number)
          @lock.synchronize do
            if !call.gone && call.waiting.nil?
              reply = pop_now(call.heard)
              return reply[1] if reply && reply[0] == number
            end
            call.waiting = nil
            call.gone = true
            nil
          end
        end

        def pop_now(queue)
          queue.pop(true)
        rescue ThreadError
          nil
        end

        def accept_answer(id, number, answer)
          @lock.synchronize do
            call = @calls[id]
            return [nil, "That call has ended."] if call.nil? || call.gone
            return [nil, "That call is not waiting for that answer."] if number.nil? || call.waiting != number

            call.waiting = nil
            return [nil, "That call has ended."] unless deliver(call.heard, [number, answer])

            [call, nil]
          end
        end

        def answer_number(value)
          case value
          when Integer
            value if value.positive?
          when String
            value.to_i if /\A[1-9]\d*\z/.match?(value)
          end
        end

        def register_call(call)
          @lock.synchronize do
            return false if @stopped

            @calls[call.id] = call
            true
          end
        end

        def finish_call(call, answer)
          @lock.synchronize do
            @calls.delete(call.id)
            call.waiting = nil
            call.gone = true
          end
          deliver(call.said, answer)
          call.heard.close
          call.said.close
        end

        def abort_call(call)
          @lock.synchronize { @calls.delete(call.id) }
          close_call(call)
        end

        def expire_call(call)
          @lock.synchronize do
            call.waiting = nil
            call.gone = true
          end
        end

        def close_call(call)
          expire_call(call)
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
