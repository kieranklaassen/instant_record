require "test_helper"
require "instant_record/inertia"
require "instant_record/native"
require "active_support/core_ext/string/output_safety"

# A page and a screen each write their own JSON strings, and to the same bytes.
class JsonQuoteTest < ActiveSupport::TestCase
  QUOTES = { page: InstantRecord::Inertia::Page, node: InstantRecord::Native::Node }.freeze

  QUOTES.each do |name, quoter|
    test "#{name}: what JSON does not take as it is, is escaped" do
      assert_equal '""', quoter.quote("")
      assert_equal '"\u0000"', quoter.quote("\0")
      assert_equal '"\u001f "', quoter.quote("\x1f ")
      assert_equal '"\r"', quoter.quote("\r")
      assert_equal '"\n\t\"\\\\"', quoter.quote("\n\t\"\\")
      (0..0x1f).each { |code| assert_equal code.chr, JSON.parse(quoter.quote(code.chr)) }
    end

    test "#{name}: all else goes through, markup and line separators too" do
      text = "</script> & 'café' ☕ 👋 \x7f\u2028\u2029"

      assert_equal "\"#{text}\"", quoter.quote(text)
    end

    test "#{name}: binary text keeps its bytes" do
      quoted = quoter.quote("\xff\"\n\x80".b)

      assert_equal "\"\xff\\\"\\n\x80\"".b, quoted
      assert_equal Encoding::BINARY, quoted.encoding
    end

    test "#{name}: a SafeBuffer is quoted as the text it holds" do
      quoted = quoter.quote("<b>\"&\"</b>\n".html_safe)

      assert_instance_of String, quoted
      assert_equal '"<b>\"&\"</b>\n"', quoted
    end

    test "#{name}: broken UTF-8 raises under CRuby" do
      assert_raises(ArgumentError) { quoter.quote("a\xff") }
    end

    # The compiled app has an `ord` for a broken byte, which CRuby refuses.
    test "#{name}: broken UTF-8 goes through where its bytes have an ord" do
      broken = +"\"\xff"
      byte = +"\xff"
      byte.define_singleton_method(:ord) { 255 }
      broken.define_singleton_method(:each_char) { |&block| ["\"", byte].each(&block) }

      assert_equal "\"\\\"\xff\"".b, quoter.quote(broken).b
    end
  end
end
