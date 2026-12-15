module InstantRecord
  module Native
    module SdkAudit
      # docs/ios/coverage.md.
      module Page
        TITLES = { "views" => "Views", "modifiers" => "Modifiers", "frameworks" => "Frameworks" }.freeze

        module_function

        def write(coverage)
          out = +"# What of iOS #{coverage.sdk} is covered\n\n"
          out << "Written by `bundle exec rake native:audit` from `native/ios/coverage.yml`. Change that file and not this one. [The audit](audit.md) has the patterns and the reasons.\n\n"
          out << "Deprecated names are left out. A modifier is listed once, however many forms it has, and one that is covered may not be so in every form.\n\n"
          out << "| | #{KINDS.map { |kind| TITLES[kind] }.join(" | ")} | |\n|---|#{"---:|" * KINDS.size}---|\n"
          STATUSES.each { |status, means| out << "| #{status} | #{KINDS.map { |kind| coverage.of(kind, status).size }.join(" | ")} | #{means} |\n" }
          out << "| all | #{KINDS.map { |kind| coverage.entries(kind).size }.join(" | ")} | |\n"
          out << "\nA bare name is a method of a [Ruby screen](ruby-screens.md). `styled` names go to `.styled(name, value)` on any element, `gesture` names are called on one, `capability` is [the device's](capabilities.md), and `page` is a helper of a [Rails page](rails-pages.md).\n"
          KINDS.each { |kind| out << section(coverage, kind) }
          out
        end

        def section(coverage, kind)
          out = +"\n## #{TITLES[kind]}\n"
          STATUSES.each_key do |status|
            entries = coverage.of(kind, status).sort_by { |entry| entry.name.downcase }
            next if entries.empty?

            out << "\n### #{TITLES[kind]}: #{status}\n\n"
            noted, bare = entries.partition { |entry| !entry.note.empty? }
            unless noted.empty?
              out << "| | #{status == "covered" ? "By" : "Why"} |\n|---|---|\n"
              noted.each { |entry| out << "| `#{entry.name}` | #{status == "covered" ? entry.note.split(",").map { |claim| "`#{claim.strip}`" }.join(", ") : entry.note} |\n" }
            end
            next if bare.empty?

            out << "\n" unless noted.empty?
            out << bare.map { |entry| "`#{entry.name}`" }.join(", ") << "\n"
          end
          out
        end
      end
    end
  end
end
