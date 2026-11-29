module Proof
  # A run that was asked for wrongly.
  Refused = Class.new(StandardError)

  # One thing a person would want proven. Its checks are the test methods of
  # `tests`, a class in the app's UI tests, or the runner's own when it has none.
  Scenario = Struct.new(:key, :title, :rails, :app, :tests, :devices, :needs, :device_ready, :drawn_by, :generate, keyword_init: true) do
    def compiled? = needs.any?
    def checks(root = ROOT)
      return MAC_CHECKS if tests.nil?

      folder = File.join(root, "apps", rails, "native/ios", app, "#{app}UITests")
      source = Dir[File.join(folder, "*.swift")].map { |file| File.read(file) }.find { |text| text.match?(/class #{tests}\b/) }
      raise "No class #{tests} in #{folder}" unless source

      source[/class #{tests}\b.*?(?=^(?:final )?class |\z)/m].scan(/func (test\w+)/).flatten
    end
  end

  ROOT = File.expand_path("..", __dir__)
  MAC_CHECKS = %w[testTheMacAppBuilds testTheMacAppLaunchesAndLoadsItsFirstPage].freeze

  DEVICES = {
    "iPhone" => { type: "com.apple.CoreSimulator.SimDeviceType.iPhone-17", runtime: /SimRuntime\.iOS-\d+-\d+\z/ },
    "iPad" => { type: "com.apple.CoreSimulator.SimDeviceType.iPad-A16", runtime: /SimRuntime\.iOS-\d+-\d+\z/ },
    "iPhone Duo" => { type: "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo", runtime: /SimRuntime\.iOS-27-2-iPhone19-4\z/ }
  }.freeze

  SHOP = %w[Shop --hybrid].freeze
  STORE = %w[Store --hybrid --screen catalog --widgets stock].freeze
  BRANCH = %w[Branch --hybrid --screen catalog].freeze
  NOTES = %w[Notes --screen notes --standalone].freeze

  SCENARIOS = [
    { key: "hybrid", title: "Rails pages under native tabs and bars", rails: "shop", app: "Shop", tests: "HybridProof", generate: SHOP, drawn_by: "the server" },
    { key: "gallery", title: "Controls in Ruby screens", rails: "shop", app: "Shop", tests: "GalleryProof", generate: SHOP, drawn_by: "the server", devices: ["iPhone", "iPad", "iPhone Duo"] },
    { key: "mac", title: "The Mac app", rails: "shop", app: "Shop", tests: nil, generate: SHOP, drawn_by: "the server", devices: ["Mac"] },
    { key: "compiled", title: "A compiled app with no server", rails: "shop", app: "Store", tests: "CompiledProof", generate: STORE, needs: [:native], device_ready: true, drawn_by: "the library" },
    { key: "synced", title: "A compiled app with a server", rails: "shop", app: "Store", tests: "SyncedProof", generate: STORE, needs: [:native], drawn_by: "the library" },
    { key: "widgets", title: "Widgets on disk", rails: "shop", app: "Store", tests: "WidgetProof", generate: STORE, needs: [:native], drawn_by: "the library" },
    { key: "accounts", title: "Changing account", rails: "shop", app: "Branch", tests: "AccountsProof", generate: BRANCH, needs: [:native], drawn_by: "the library" },
    { key: "release", title: "A release over the air", rails: "shop", app: "Branch", tests: "ReleaseProof", generate: BRANCH, needs: [:native, :wasm], drawn_by: "the release" },
    { key: "broken_release", title: "A release that must not be used", rails: "shop", app: "Branch", tests: "BrokenReleaseProof", generate: BRANCH, needs: [:native, :wasm], drawn_by: "the library" },
    { key: "standalone", title: "An app with no server, from the generator", rails: "standalone", app: "Notes", tests: "StandaloneProof", generate: NOTES, needs: [:native], device_ready: true, drawn_by: "the library" }
  ].map { |given| Scenario.new(**{ devices: ["iPhone"], needs: [], device_ready: false }.merge(given)) }.freeze

  # What each key stands for, in the order given. No name means all of them.
  def self.choose(names)
    return SCENARIOS if names.empty?

    unknown = names - SCENARIOS.map(&:key)
    raise Refused, "No scenario is named #{unknown.join(", ")}. They are #{SCENARIOS.map(&:key).join(", ")}." if unknown.any?

    SCENARIOS.select { |scenario| names.include?(scenario.key) }
  end
end
