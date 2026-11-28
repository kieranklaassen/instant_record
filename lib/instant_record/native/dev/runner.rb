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
          @thread = Thread.new { Thread.handle_interrupt(Stuck => :never) { work } }
        end

        def run(&job) = @jobs << job

        # The same, and wait for what it gives.
        def wait(&job)
          done = Queue.new
          run do
            done << [job.call, nil]
          rescue Exception => error # rubocop:disable Lint/RescueException
            done << [nil, error]
          end
          value, error = done.pop
          raise error if error

          value
        end

        # Stop the job that runs, if it has run for longer than any should.
        def interrupt
          @lock.synchronize { @thread.raise(Stuck) if @since && Process.clock_gettime(Process::CLOCK_MONOTONIC) - @since > @patience }
        end

        def stop
          @jobs << nil
          @thread.join(2)
        end

        private

        def work
          while (job = @jobs.pop)
            @lock.synchronize { @since = Process.clock_gettime(Process::CLOCK_MONOTONIC) }
            begin
              Thread.handle_interrupt(Stuck => :immediate) { job.call }
            rescue Exception => error # rubocop:disable Lint/RescueException -- one job's failure is not the next one's
              warn "#{error.class}: #{error.message}\n  #{Array(error.backtrace).first(5).join("\n  ")}"
            end
            @lock.synchronize { @since = nil }
            # One that came as the job ended is not the next one's.
            begin
              Thread.handle_interrupt(Stuck => :immediate) { Thread.pass } if Thread.pending_interrupt?
            rescue Stuck
              nil
            end
          end
        end
      end
    end
  end
end
