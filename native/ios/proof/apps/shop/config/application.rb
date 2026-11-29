require_relative "boot"
require "rails"
require "active_model/railtie"
require "active_job/railtie"
require "active_record/railtie"
require "action_controller/railtie"
require "action_view/railtie"
Bundler.require(*Rails.groups)

module Shop
  class Application < Rails::Application
    config.load_defaults 8.1
    config.eager_load = false
    config.consider_all_requests_local = true
    config.secret_key_base = "a fixture that holds nothing"
    config.hosts.clear
    config.logger = ActiveSupport::Logger.new($stdout)
    # The proof's Ruby screens are asked of this server when no library is linked.
    config.instant_record.native_dev = true
    config.instant_record.sse_window_seconds = 5.0
  end
end
