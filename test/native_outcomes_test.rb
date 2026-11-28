require "test_helper"
require "rails"
require "active_support/ordered_options"
require "rack/mock"
require "instant_record/native_outcomes"

class NativeOutcomesTest < ActiveSupport::TestCase
  GOOD = { install: "0b6ce4a2-1111-4222-8333-944445555666", channel: "stable", number: 20_261_128_120_000, outcome: "left", why: "recalled" }.freeze

  def ask(body, type: "application/json", taker: ->(outcome) { @taken = outcome })
    settings = ActiveSupport::OrderedOptions.new.tap { |options| options.native_outcomes = taker }
    application = Struct.new(:config, :env_config).new(Struct.new(:instant_record).new(settings), {})
    env = Rack::MockRequest.env_for("/instant_record/native/outcomes", method: "POST", input: body.is_a?(String) ? body : JSON.generate(body), "CONTENT_TYPE" => type, "HTTP_COOKIE" => "session=secret")
    before = Rails.application
    Rails.application = application
    InstantRecord::NativeOutcomes.call(env).first
  ensure
    Rails.application = before
  end

  test "an app that did not ask for outcomes has no such address" do
    assert_equal 404, ask(GOOD, taker: nil)
  end

  test "an outcome is given with what it has and nothing more" do
    assert_equal 204, ask(GOOD.merge(email: "a@b.c"))
    assert_equal GOOD, @taken
    assert_equal 204, ask(GOOD.except(:channel).merge(why: ""))
    assert_equal [nil, nil], @taken.values_at(:channel, :why)
  end

  test "what is not one is refused" do
    [{ install: "someone" }, { install: 1 }, { channel: "../x" }, { number: "1" }, { number: -1 }, { number: 10**15 }, { outcome: "x" }, { why: "<b>" }, { why: ["a"] }].each do |bad|
      assert_equal 400, ask(GOOD.merge(bad)), bad.inspect
    end
    ["[]", "no", ""].each { |bad| assert_equal 400, ask(bad) }
    assert_equal 413, ask(GOOD.merge(x: "y" * 2000))
    assert_equal 415, ask(GOOD, type: "text/plain")
    assert_nil @taken
  end
end
