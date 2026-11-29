require "test_helper"

# What the guides link to is there, and what they name is the gem's.
class DocsTest < ActiveSupport::TestCase
  ROOT = File.expand_path("..", __dir__)
  PAGES = Dir.chdir(ROOT) { Dir["README.md", "docs/README.md", "docs/{guides,ios}/*.md", "compiled/README.md", "native/ios/README.md"] }

  test "every link leads to a page, and to a heading of it" do
    wrong = PAGES.flat_map do |page|
      prose(page).scan(/\]\(([^)\s]+)\)/).flatten.reject { |to| to.match?(/\A(https?:|mailto:)/) }.filter_map do |to|
        path, anchor = to.split("#", 2)
        target = path.empty? ? page : File.join(File.dirname(page), path)
        next "#{page}: #{to}" unless File.exist?(File.join(ROOT, target))

        "#{page}: #{to}" if anchor && target.end_with?(".md") && !headings(target).include?(anchor)
      end
    end
    assert_empty wrong
  end

  test "every guide is in the index" do
    index = prose("docs/README.md")
    Dir.chdir(File.join(ROOT, "docs")) { Dir["guides/*.md"] }.each { |guide| assert_includes index, "(#{guide})" }
  end

  test "every option is in the configuration guide" do
    guide = File.read(File.join(ROOT, "docs/guides/configuration.md"))
    options = File.read(File.join(ROOT, "lib/instant_record/configuration.rb")).scan(/attr_accessor :(\w+)/).flatten
    options += File.read(File.join(ROOT, "lib/instant_record/engine.rb")).scan(/config\.instant_record\.(\w+) =/).flatten
    options.uniq.each { |option| assert_includes guide, "`#{option}`" }
  end

  test "every task that is named exists" do
    tasks = Dir[File.join(ROOT, "lib/tasks/*.rake")].flat_map { |file| File.read(file).scan(/(?:task|namespace)[ (]:?(\w+)/).flatten }
    PAGES.each do |page|
      File.read(File.join(ROOT, page)).scan(/instant_record((?::[a-z_]+)+)/).flatten.each do |name|
        next if page.start_with?("native/") || name == ":install" || name == ":ios"

        (name.split(":").reject(&:empty?)).each { |part| assert_includes tasks, part, "#{page}: instant_record#{name}" }
      end
    end
  end

  private

  def prose(page) = File.read(File.join(ROOT, page)).gsub(/^```.*?^```/m, "").gsub(/`[^`\n]*`/) { |code| code.include?("](") ? "" : code }

  # As GitHub makes them.
  def headings(page)
    prose(page).scan(/^#+ (.+)$/).flatten.map { |text| text.downcase.gsub(/\[([^\]]*)\]\([^)]*\)/, '\1').gsub(/[^\p{Word}\- ]/, "").tr(" ", "-") }
  end
end
