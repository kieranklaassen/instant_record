require "test_helper"
require "instant_record/native/dev"

# Where a debug build of the app learns of the development engine.
class NativeDevEngineTest < ActionDispatch::IntegrationTest
  setup { host! "localhost" }

  test "it answers with a file's path, and not what is in it, while an engine runs" do
    running do
      ask
      assert_response :success
      assert_equal({ "path" => "/somewhere/engine.json" }, response.parsed_body)
      assert_nil response.headers["access-control-allow-origin"]
      assert_equal "no-store", response.headers["cache-control"]
    end
  end

  test "it answers nothing while none runs" do
    running(nil) { ask }
    assert_response :not_found
  end

  test "it answers nothing to a web page, a proxy, another machine or another name" do
    running do
      [{ "HTTP_ORIGIN" => "http://localhost" }, { "HTTP_SEC_FETCH_SITE" => "same-origin" }, { "HTTP_COOKIE" => "a=b" }, { "HTTP_REFERER" => "http://localhost/" },
        { "HTTP_X_FORWARDED_FOR" => "127.0.0.1" }, { "HTTP_FORWARDED" => "for=127.0.0.1" }, { "REMOTE_ADDR" => "203.0.113.7" },
        { "HTTP_HOST" => "evil.test" }, { "HTTP_HOST" => "evil.test", "HTTP_X_FORWARDED_HOST" => "localhost" }, { "HTTP_X_INSTANT_RECORD_DEVELOPMENT" => "" }].each do |headers|
        ask headers
        assert_includes [403, 404], response.status, headers.inspect
      end
      ask "CONTENT_TYPE" => "text/plain"
      assert_response :unsupported_media_type
      options "/instant_record/native/dev"
      assert_response :not_found
    end
  end

  test "it answers nothing outside a local environment" do
    running do
      Rails.env = "production"
      ask
      assert_response :not_found
    ensure
      Rails.env = "test"
    end
  end

  private

  def running(state = { "pid" => Process.pid })
    dev = InstantRecord::Native::Dev
    before = { running: dev.method(:running), key_file: dev.method(:key_file) }
    dev.define_singleton_method(:running) { |_root| state }
    dev.define_singleton_method(:key_file) { |_root| "/somewhere/engine.json" }
    yield
  ensure
    before.each { |name, method| dev.define_singleton_method(name, method) }
  end

  def ask(headers = {})
    post "/instant_record/native/dev", params: "{}", headers: { "CONTENT_TYPE" => "application/json", "HTTP_X_INSTANT_RECORD_DEVELOPMENT" => "1" }.merge(headers)
  end
end
