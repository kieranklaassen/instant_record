require_relative "config/environment"

# Who asked for what, which is how the runner knows the Mac app by.
use(Class.new do
  def initialize(app) = @app = app

  def call(env)
    $stdout.puts "ASKED #{env["PATH_INFO"]} BY #{env["HTTP_USER_AGENT"]}"
    $stdout.flush
    @app.call(env)
  end
end)

run Rails.application
