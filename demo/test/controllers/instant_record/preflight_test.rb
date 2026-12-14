require "test_helper"

module InstantRecord
  # What a page on another origin asks before it sends a sync request. The test
  # environment has no forgery protection, and every real one has: it is on here.
  class PreflightTest < ActionDispatch::IntegrationTest
    setup do
      @forgery_protection = ActionController::Base.allow_forgery_protection
      ActionController::Base.allow_forgery_protection = true
    end

    teardown { ActionController::Base.allow_forgery_protection = @forgery_protection }

    test "every endpoint that takes a preflight answers it under forgery protection" do
      paths = Engine.routes.routes.select { |route| route.verb == "OPTIONS" }.map { |route| route.path.spec.to_s.delete_suffix("(.:format)") }
      assert_includes paths, "/events"

      paths.each do |path|
        options "/instant_record#{path.sub(":type", "Issue").sub(":id", "one")}",
          headers: { "Origin" => "https://app.example", "Access-Control-Request-Method" => "GET" }

        assert_response :no_content, path
        assert_equal "*", response.headers["access-control-allow-origin"], path
      end
    end

    test "the change stream is read from another origin" do
      get "/instant_record/events", headers: { "Origin" => "https://app.example" }

      assert_response :success
      assert_equal "*", response.headers["access-control-allow-origin"]
    end

    test "the preflight of the stream opens no other door" do
      post "/instant_record/sync_notices/one/dismiss"
      assert_response :unprocessable_entity

      post "/instant_record/mutations", params: { mutations: [] }
      assert_response :unsupported_media_type
    end
  end
end
