namespace :instant_record do
  ship_settings = -> { Rails.application.config.instant_record }
  ship_migrations = -> { Rails.application.config.paths["db/migrate"].existent }

  # What the device's pages are made of. Nil, which is everything, for an app
  # compiled whole and for one whose routes cannot be read.
  ship_staged = lambda do
    require "instant_record/compiler"
    manifest = InstantRecord::Compiler.manifest(
      root: Rails.root, island: ENV["INSTANT_RECORD_ISLAND"].presence || ship_settings.call.island,
      overrides: ship_settings.call.include, native: true, migration_paths: ship_migrations.call
    )
    manifest.island? ? manifest.staged.values.flatten + Array(manifest.data["includes"]&.fetch("files", [])) : nil
  rescue StandardError => e
    warn "The app's pages on the device could not be read (#{e.message.lines.first&.strip}), so all of it is taken for theirs."
    nil
  end

  ship = lambda do
    require "instant_record/native/ship"
    InstantRecord::Native::Ship.new(root: Rails.root, staged: ship_staged.call, rules: ship_settings.call.ship)
  end

  ship_stages = lambda do
    require "instant_record/native/release_stages"
    key = ENV.fetch("INSTANT_RECORD_RELEASE_KEY") { Rails.root.join("config/native_release.key").to_s }
    abort "No key at #{key}. Run bin/rails instant_record:release_key." unless File.file?(key)
    InstantRecord::Native::ReleaseStages.new(out: Rails.root.join("public/native_release"), key: File.read(key))
  end

  ship_problems = lambda do |marker|
    require "instant_record/native/ship/schema_safety"
    Rails.application.eager_load!
    InstantRecord::Native::Ship::SchemaSafety.new(
      root: Rails.root, phones: marker.schemas, models: InstantRecord.syncable_models.map(&:name),
      baseline: ship_settings.call.compiled_migration_baseline, migration_paths: ship_migrations.call
    ).problems
  end

  ship_schema = lambda do
    safety = InstantRecord::Native::Ship::SchemaSafety
    { schema: safety.version(Rails.root), versions: safety.versions(Rails.root) }.compact
  end

  ship_percent = lambda do
    Integer(ENV.fetch("PERCENT", "10"), exception: false)&.then { |percent| percent if percent.between?(1, 100) } or abort "PERCENT is from 1 to 100"
  end

  number_given = -> { Integer(ENV["NUMBER"].to_s, exception: false) or abort "Give NUMBER=, as the release said it when it was signed." }

  desc "Say how what changed since it was last shipped reaches a phone. ACT=1 compiles and signs a release, or builds an archive (CHANNEL=stable PERCENT=10). Never deploys or uploads"
  task ship: :environment do
    act = ENV["ACT"] == "1"
    shipping = ship.call
    marker = shipping.marker
    abort "#{marker.class::FILE} has a #{marker.pending["kind"]} pending, of #{marker.pending["commit"].to_s[0, 10]}. Run bin/rails instant_record:shipped once it has reached phones, or with DROP=1 if it never will." if marker.pending

    shipping.require_one_app
    decision = shipping.decide
    puts decision
    next if decision.route == :none

    require "instant_record/native/ship/schema_safety"
    percent = ship_percent.call if decision.route == :release
    channel = ENV.fetch("CHANNEL", "stable")
    number = InstantRecord::Native::Release.next_number
    problems = decision.route == :deploy || decision.first ? [] : ship_problems.call(marker)
    problems.each { |problem| puts "Schema: #{problem}" }
    abort "Refused: a release with this schema is not safe for phones on an older build, or with writes queued. Add what they need, or ship it in steps." if problems.any? && decision.route == :release
    puts "An App Store build does not make it safe for the phones that stay on an older one." if problems.any?

    unless act
      case decision.route
      when :deploy then puts "Would do nothing here. Deploy: #{shipping.deploy_command}"
      when :release then puts "Would compile, and sign release #{number} for #{percent}% of #{channel}. Then deploy: #{shipping.deploy_command}"
      when :build
        puts "Would set built to #{number}, build the library and archive the app. Then deploy, and upload it." if shipping.projects.any?
        puts "There is no Xcode project here to archive." if shipping.projects.empty?
      end
      puts "This was a dry run. ACT=1 does it."
      next
    end

    shipping.require_secret(ENV.fetch("INSTANT_RECORD_RELEASE_KEY") { Rails.root.join("config/native_release.key").to_s })
    shipping.require_clean
    entry = { commit: shipping.head, at: Time.now.to_i, **ship_schema.call }
    # A compile takes minutes, and what is checked out may have changed.
    same = lambda do
      shipping.require_clean
      raise InstantRecord::Native::Ship::Refused, "Another commit is checked out than when this began" if shipping.head != entry[:commit]
    end
    case decision.route
    when :deploy
      marker.pend(:deploy, **entry)
      puts "Deploy: #{shipping.deploy_command}"
    when :release
      stages = ship_stages.call
      before = stages.latest(channel)
      least = [shipping.built, before].compact.max.to_i
      abort "A number only rises, and phones have #{least}" if number <= least
      # Asked before the minutes it takes to compile.
      abort "A channel's name has small letters, digits and dashes: #{channel}" unless channel.match?(InstantRecord::Native::ReleaseStages::CHANNEL)
      Rake::Task["instant_record:compile"].invoke
      same.call
      made = InstantRecord::Native::Release.new(
        site: ENV.fetch("SITE") { Rails.root.join("tmp/instant_record/compiled/web/dist").to_s }, out: Rails.root.join("public/native_release"),
        key: File.read(ENV.fetch("INSTANT_RECORD_RELEASE_KEY") { Rails.root.join("config/native_release.key").to_s }),
        number: number, everyone: false, before: before && stages.release(before)
      ).write
      # Recorded first: what is offered must not be forgotten.
      marker.pend(:release, **entry, number: number)
      stages.offer(number, channel: channel, percent: percent)
      puts "Release #{number}: #{made[:files]} files, #{made[:bytes]} bytes, #{made[:patches]} patches, for #{percent}% of #{channel}."
      puts "Deploy public/native_release: #{shipping.deploy_command}"
      puts "Later: bin/rails instant_record:release:offer NUMBER=#{number} CHANNEL=#{channel} PERCENT=100, or instant_record:release:recall NUMBER=#{number}, and deploy."
    when :build
      project = shipping.project
      undo = shipping.fill_built(number)
      filled = shipping.swift.to_h { |path| [path, File.read(path)] }
      begin
        Rake::Task["instant_record:native"].invoke("iphoneos") if shipping.library?
        command = shipping.archive_command(project, number)
        puts command.shelljoin
        system(*command) or raise InstantRecord::Native::Ship::Refused, "The archive was not built"
        # But for built, as it was when this began.
        undo.call
        same.call
        filled.each { |path, text| File.write(path, text) }
        marker.pend(:build, **entry, number: number)
      rescue Exception # rubocop:disable Lint/RescueException -- an abort or Ctrl-C too
        undo.call
        raise
      end
      puts "Archived #{shipping.archive_path(File.basename(project, ".xcodeproj"), number)}."
      puts "Deploy first: #{shipping.deploy_command}"
      puts "Then upload it, from Xcode's Organizer or with an ExportOptions.plist of yours: #{shipping.upload_command(project, number)}"
    end
    puts "When it has reached phones: bin/rails instant_record:shipped, and commit #{marker.class::FILE}#{" with built" if decision.route == :build}."
  rescue ArgumentError => e
    abort e.message
  end

  desc "What instant_record:ship made has been deployed or uploaded. DROP=1: it never will be. KIND=build records HEAD as shipped before"
  task shipped: :environment do
    require "instant_record/native/ship/schema_safety"
    shipping = ship.call
    if ENV["DROP"] == "1"
      pending = shipping.marker.pending
      # It is signed and offered: a later deploy would send it.
      if pending && pending["kind"] == "release"
        stages = ship_stages.call
        stages.recall(pending["number"]) if stages.release(pending["number"]) && stages.channels.any?
        shipping.marker.recalled(pending["number"])
      else
        shipping.marker.drop
      end
      puts "Dropped#{", and recalled #{pending["number"]}" if pending && pending["kind"] == "release"}."
    elsif ENV["KIND"].present?
      shipping.marker.record(ENV["KIND"], commit: shipping.head, at: Time.now.to_i, **ship_schema.call, number: ENV["NUMBER"].presence&.to_i || shipping.built)
      puts "Recorded #{shipping.head[0, 10]} as the last #{ENV["KIND"]}. Commit #{shipping.marker.class::FILE}."
    else
      puts "Recorded the #{shipping.marker.confirm}. Commit #{shipping.marker.class::FILE}."
    end
  rescue ArgumentError => e
    abort e.message
  end

  # For instant_record:release, in an app that keeps the record: what it signs
  # meets the same phones.
  task release_check: :environment do
    require "instant_record/native/ship"
    require "instant_record/native/ship/schema_safety"
    marker = InstantRecord::Native::Ship::Marker.new(Rails.root)
    next if marker.data.empty?

    problems = ship_problems.call(marker)
    abort "Refused: a release with this schema is not safe for phones on an older build, or with writes queued.\n#{problems.join("\n")}" if problems.any?
    marker.noted(at: Time.now.to_i, **ship_schema.call)
  rescue ArgumentError => e
    abort e.message
  end

  namespace :release do
    desc "Offer a signed release to a share of a channel: NUMBER= CHANNEL=stable PERCENT=100"
    task offer: :environment do
      list = ship_stages.call.offer(number_given.call, channel: ENV.fetch("CHANNEL", "stable"), percent: ENV.fetch("PERCENT", "100"))
      list["releases"].each { |entry| puts "#{entry["number"]}: #{entry["percent"]}% of #{list["channel"]}" }
      puts "Deploy public/native_release."
    rescue ArgumentError => e
      abort e.message
    end

    desc "Recall a release: phones leave it at their next check. NUMBER="
    task recall: :environment do
      ship_stages.call.recall(number_given.call)
      require "instant_record/native/ship"
      InstantRecord::Native::Ship::Marker.new(Rails.root).recalled(number_given.call)
      puts "Recalled #{ENV["NUMBER"]} in every channel. Deploy public/native_release."
    rescue ArgumentError => e
      abort e.message
    end

    desc "Sign each channel's list again, so that it is good for 90 more days"
    task renew: :environment do
      stages = ship_stages.call
      stages.renew
      puts "Signed #{stages.channels.join(", ")} again. Deploy public/native_release."
    rescue ArgumentError => e
      abort e.message
    end
  end
end
