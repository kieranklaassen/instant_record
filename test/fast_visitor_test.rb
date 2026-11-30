require "test_helper"
require "instant_record/compiler"

class FastVisitorTest < ActiveSupport::TestCase
  FastVisitor = InstantRecord::Compiler::FastVisitor

  SOURCE = <<~'RUBY'
    class Outer::Thing < Base
      LIMIT = 3
      module Inner
        CODE = "x #{1 + 2.0} #{3r}"
      end
    end

    def self.build(x, y = LIMIT, *rest, z:, k: "k", **options, &block)
      return y, *rest if x
      unless z then nil else self end
    rescue ArgumentError, TypeError => @error
      false
    rescue => Outer::LAST
      k
    else
      true
    ensure
      @done = (x && y || z)
    end

    build(1, k: :k) { |p, q = 2; local| [p, { q => @@count }, __FILE__, __LINE__, __ENCODING__] }
    map { _1 + @done }
    a = /re/ =~ $stdin ? $1 : $&
    for @item in [a] do end
    begin
      ::Top.call
    rescue => LAST
    rescue => local
    rescue Outer, *others => caught[:error]
      if a then 1 elsif 2 then 3 else 4 end
    end

    class Empty; end
    module Nothing; end
    def nothing
      return
    end
    def none; end
    begin
    rescue
    else
    ensure
    end
    begin; end
    if a; end
    unless a; end
    "#{}"
    ()
    map {}
    map { |;only| }
  RUBY

  # Only the parameters FastVisitor leaves out.
  SKIPPED = [
    Prism::RequiredParameterNode,
    Prism::RestParameterNode,
    Prism::KeywordRestParameterNode,
    Prism::BlockParameterNode,
    Prism::BlockLocalVariableNode
  ].freeze

  test "visits the nodes Prism::Visitor visits, in its order" do
    expected = visits(Prism::Visitor).reject { |node| SKIPPED.include?(node.class) }
    assert_equal expected.map { |node| describe_node(node) }, visits(FastVisitor).map { |node| describe_node(node) }
  end

  test "the compared source holds every node FastVisitor handles itself" do
    handled = FastVisitor.instance_methods(false).grep(/\Avisit_.*_node\z/)
    compared = visits(Prism::Visitor).map { |node| :"visit_#{node.type}" }
    assert_empty handled - compared
  end

  private

  def visits(base)
    visited = []
    recorder = Class.new(base) do
      Prism::Visitor.instance_methods(false).grep(/\Avisit_.*_node\z/).each do |name|
        define_method(name) do |node|
          visited << node
          super(node)
        end
      end
    end
    parsed = Prism.parse(SOURCE)
    assert parsed.success?
    parsed.value.accept(recorder.new)
    visited
  end

  def describe_node(node) = [node.type, node.location.start_offset, node.location.end_offset]
end
