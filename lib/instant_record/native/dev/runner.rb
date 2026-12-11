module InstantRecord
  module Native
    module Dev
      # One thread that runs every job, in order, as the app's engine thread
      # does on the phone.
      class Runner
        # Ruby that did not end was made to. Not a StandardError: the app's
        # own rescue is not for it.
        class Stuck < Exception # rubocop:disable Lint/InheritException
          def message = "This did not end, and was stopped by a save."
        end

        def initialize(patience: 10)
          @patience = patience
          @jobs = Queue.new
          @lock = Mutex.new
          @since = nil
          @stopped = false
          @thread = Thread.new { Thread.handle_interrupt(Stuck => :never) { work } }
        end

        def run(&job)
          @lock.synchronize do
            return false if @stopped

            @jobs << [job, nil]
            true
          end
        end

        # The same, and wait for what it gives.
        def wait(&job)
          if Thread.current.equal?(@thread)
            raise RuntimeError, "The runner has stopped." if @lock.synchronize { @stopped }

            return job.call
          end

          done = Queue.new
          @lock.synchronize do
            raise RuntimeError, "The runner has stopped." if @stopped

            @jobs << [job, done]
          end
          result = done.pop
          raise RuntimeError, "The runner has stopped." if result.nil?

          value, error = result
          raise error if error

          value
        end

        # Stop the job that runs, if it has run for longer than any should.
        def interrupt
          @lock.synchronize { @thread.raise(Stuck) if @since && Process.clock_gettime(Process::CLOCK_MONOTONIC) - @since > @patience }
        end

        def stop
          @lock.synchronize do
            @stopped = true
            @jobs.close
          end
          return nil if Thread.current.equal?(@thread)

          unless @thread.join(0.2)
            @lock.synchronize { @thread.raise(Stuck) if @since }
            unless @thread.join(2)
              @thread.kill
              @thread.join(1)
            end
          end
          nil
        end

        private

        def work
          current_done = nil
          loop do
            break if @lock.synchronize { @stopped }

            entry = @jobs.pop
            break unless entry

            job, done = entry
            current_done = done
            @lock.synchronize { @since = Process.clock_gettime(Process::CLOCK_MONOTONIC) }
            begin
              result = Thread.handle_interrupt(Stuck => :immediate) { job.call }
              done << [result, nil] if done
              current_done = nil
            rescue Exception => error # rubocop:disable Lint/RescueException -- one job's failure is not the next one's
              if done
                done << [nil, error]
              else
                warn "#{error.class}: #{error.message}\n  #{Array(error.backtrace).first(5).join("\n  ")}"
              end
              current_done = nil
            end
            @lock.synchronize { @since = nil }
            # One that came as the job ended is not the next one's.
            begin
              Thread.handle_interrupt(Stuck => :immediate) { Thread.pass } if Thread.pending_interrupt?
            rescue Stuck
              nil
            end
          end
        ensure
          @lock.synchronize { @since = nil }
          current_done&.close
          drain_jobs
        end

        def drain_jobs
          loop do
            entry = @jobs.pop(true)
            entry[1]&.close
          end
        rescue ThreadError
          nil
        end
      end
    end
  end
end
