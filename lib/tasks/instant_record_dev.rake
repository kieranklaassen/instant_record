namespace :instant_record do
  # Not `environment`: the engine's own process boots the app, as the client.
  task dev_environment: [] do
    require "instant_record/native/dev/command"
    abort "instant_record:dev runs in a local environment, and this is #{Rails.env}." unless Rails.env.local?
  end

  desc "Run this app's Ruby screens and pages for a debug build of its iPhone app, with the local database, drawn again at each save (PORT=3000)"
  task dev: :dev_environment do
    status = InstantRecord::Native::Dev::Command.new(root: Rails.root, port: ENV.fetch("PORT", "3000").to_i).run
    exit status unless status == 0
  rescue ArgumentError => e
    abort e.message
  end

  namespace :dev do
    switch = lambda do |offline|
      reply = InstantRecord::Native::Dev::Command.switch(Rails.root, offline: offline)
      abort "No development engine runs. Start bin/rails instant_record:dev." unless reply
      puts offline ? "Offline: the app has no network." : "Online."
    end

    desc "Simulate having no network in the apps the development engine answers"
    task(offline: :dev_environment) { switch.call(true) }

    desc "Give the apps the development engine answers their network back"
    task(online: :dev_environment) { switch.call(false) }

    desc "Remove the development engine's replicas, with the writes still queued in them"
    task reset: :dev_environment do
      puts "Removed #{InstantRecord::Native::Dev::Command.reset(Rails.root)} replicas."
    rescue ArgumentError => e
      abort e.message
    end

    desc "Draw each screen under CRuby and in the compiled library, and list where they differ (config/native_samples.yml, DATABASE=, SCREEN=, LIBRARY=)"
    task parity: :dev_environment do
      require "instant_record/native/dev/parity"
      exit 1 unless InstantRecord::Native::Dev::Parity.run(root: Rails.root)
    rescue InstantRecord::Native::Dev::Parity::Unready => e
      abort e.message
    end
  end
end
