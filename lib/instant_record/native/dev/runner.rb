module InstantRecord
  module Native
    module Dev
      # One thread that runs every job, in order, as the app's engine thread
      # does on the phone.
      class Runner
        def initialize
          @jobs = Queue.new
          @thread = Thread.new do
            while (job = @jobs.pop)
              begin
                job.call
              rescue Exception => error # rubocop:disable Lint/RescueException -- one job's failure is not the next one's
                warn "#{error.class}: #{error.message}\n  #{Array(error.backtrace).first(5).join("\n  ")}"
              end
            end
          end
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

        def stop
          @jobs << nil
          @thread.join(2)
        end
      end
    end
  end
end
