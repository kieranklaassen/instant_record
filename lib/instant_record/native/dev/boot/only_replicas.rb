module InstantRecord
  module Native
    module Dev
      module Boot
        # No connection of this process may be the server's. A model that
        # connects by itself is given an empty file. What Active Record itself
        # is connected to is the replica that is open, in every role, also
        # after a class that says `connects_to` was loaded again.
        module OnlyReplicas
          class << self
            attr_reader :folder

            def in(folder)
              @folder = File.realpath(folder)
              @roles = {}
              ActiveRecord::ConnectionAdapters::ConnectionHandler.prepend(self)
            end

            def ours?(config)
              return false unless folder && config.adapter == "sqlite3"

              resolved = resolve(config.database.to_s)
              prefix = folder.end_with?("/") ? folder : "#{folder}/"
              !resolved.nil? && resolved.start_with?(prefix)
            end

            def check(config)
              abort "The development engine holds only its own SQLite files, and something is connected to #{config.adapter} #{config.database}." unless ours?(config)
            end

            # Open a file, for everything that asks Active Record::Base.
            def open(path)
              @current = path
              ActiveRecord::Base.establish_connection(file(path))
              (@roles.keys - [[ActiveRecord::Base.current_role, ActiveRecord::Base.current_shard]]).each do |role, shard|
                ActiveRecord::Base.connection_handler.establish_connection(file(path), owner_name: ActiveRecord::Base, role: role, shard: shard)
              end
            end

            # A schema is read into a file that nobody works in yet.
            def building(path)
              before, @current = @current, path
              ActiveRecord::Base.establish_connection(file(path))
              yield
            ensure
              @current = before
              ActiveRecord::Base.remove_connection
            end

            def for(config, owner, role, shard)
              if owner.to_s == "ActiveRecord::Base" || (owner.respond_to?(:primary_class?) && owner.primary_class?)
                @roles[[role, shard]] = true if role && shard
                return @current ? file(@current) : config
              end
              ours?(ActiveRecord::Base.configurations.resolve(config)) ? config : elsewhere
            rescue ActiveRecord::AdapterNotSpecified, ArgumentError
              elsewhere
            end

            private

            def file(path) = { adapter: "sqlite3", database: path }

            def elsewhere = file(File.join(folder, "none", "elsewhere.sqlite3"))

            def resolve(path)
              return nil if path.empty? || path.include?("\0") || path == ":memory:" || path.start_with?("file:")

              absolute = path.start_with?("/") ? path : File.join(Dir.pwd, path)
              File.realpath(absolute)
            rescue Errno::ENOENT
              resolve_missing(absolute)
            rescue SystemCallError
              nil
            end

            def resolve_missing(absolute)
              queue = absolute.split("/").reject(&:empty?)
              current = "/"
              hops = 0
              until queue.empty?
                segment = queue.shift
                next if segment == "."

                if segment == ".."
                  current = File.dirname(current)
                  next
                end

                candidate = current == "/" ? "/#{segment}" : "#{current}/#{segment}"
                if File.symlink?(candidate)
                  hops += 1
                  return nil if hops > 40

                  target = File.readlink(candidate)
                  current = "/" if target.start_with?("/")
                  queue.unshift(*target.split("/").reject(&:empty?))
                else
                  current = candidate
                end
              end
              current
            rescue SystemCallError
              nil
            end
          end

          def establish_connection(config, owner_name: ActiveRecord::Base, role: nil, shard: nil, **options)
            places = { role: role, shard: shard }.compact
            super(OnlyReplicas.for(config, owner_name, role || ActiveRecord::Base.current_role, shard || ActiveRecord::Base.current_shard), owner_name: owner_name, **places, **options)
          end
        end
      end
    end
  end
end
