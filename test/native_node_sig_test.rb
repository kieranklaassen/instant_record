require "test_helper"

# The phone's compilers type Node from sig/instant_record/native.rbs. A method
# with no `def` line there has its type inferred, and an inferred hash can be
# one of anything: `materialize_props` was, which typed @props so that Spinel
# refused the native build.
class NativeNodeSigTest < ActiveSupport::TestCase
  root = File.expand_path("..", __dir__)
  SOURCES = %w[lib/instant_record/native/node.rb lib/instant_record/native/node/writer.rb].map { |rel| File.join(root, rel) }
  TYPES = File.join(root, "sig/instant_record/native.rbs")

  test "every method of Node has a def line of its own in the phone's types" do
    node = File.read(TYPES)[/^    class Node\n(.*?)^    end$/m, 1]
    assert node, "sig/instant_record/native.rbs has no class Node"

    names = SOURCES.flat_map { |path| File.read(path).scan(/^\s*def ((?:self\.)?\w+[?!]?)/).flatten }.uniq
    assert_includes names, "materialize_props"
    # The @rbs lines at the top of the class type what it sets.
    (names - ["initialize"]).each do |name|
      assert_match(/^\s*def #{Regexp.escape(name)}: /, node, "#{name} has no def line in sig/instant_record/native.rbs")
    end
  end
end
