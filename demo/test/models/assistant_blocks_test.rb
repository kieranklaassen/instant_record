require "test_helper"

class AssistantBlocksTest < ActiveSupport::TestCase
  test "a reply is one block for each paragraph, list and fence, in order" do
    reply = "First.\n\n- one\n- two\n\n1. eggs\n2. flour\n\n```ruby\nIssue.open\n  .count\n```\n\nLast."

    assert_equal [
      ["p", "First."], ["ul", "one\ntwo"], ["ol", "eggs\nflour"], ["code", "Issue.open\n  .count"], ["p", "Last."]
    ], AssistantBlocks.of(reply)
  end

  test "a fence without a language keeps its first line, and a line that only looks numbered is a paragraph" do
    assert_equal [["code", "SELECT 1"], ["p", "3.14 is close. Enough."]], AssistantBlocks.of("```SELECT 1\n```\n3.14 is close. Enough.")
    assert_equal [], AssistantBlocks.of("")
  end
end
