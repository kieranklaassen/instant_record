require "test_helper"
require "tmpdir"
require "instant_record/native/release_stages"

class NativeReleaseStagesTest < ActiveSupport::TestCase
  Release = InstantRecord::Native::Release
  Stages = InstantRecord::Native::ReleaseStages
  Patch = InstantRecord::Native::ReleasePatch

  FIXTURES = File.expand_path("../native/ios/InstantRecordNative/Tests/InstantRecordNativeTests/Fixtures/releases", __dir__)
  # For tests alone: it signs nothing an app trusts.
  KEY = OpenSSL::PKey.read(["302e020100300506032b657004220420#{"42" * 32}"].pack("H*")).private_to_pem
  NOW = Time.utc(2026, 11, 28, 12)

  def in_out
    Dir.mktmpdir { |dir| yield File.join(dir, "out"), dir }
  end

  def release(dir, number, files, requires: 1, everyone: false, before: nil)
    site = File.join(dir, "site-#{number}")
    { "index.html" => "<h1>#{number}</h1>" }.merge(files).each do |path, text|
      FileUtils.mkdir_p(File.dirname(File.join(site, path)))
      File.binwrite(File.join(site, path), text)
    end
    Release.new(site: site, out: File.join(dir, "out"), key: KEY, number: number, requires: requires, everyone: everyone, before: before).write
  end

  def big(seed) = Random.new(seed).bytes(40_000)
  def changed(text) = text.dup.tap { |copy| copy[9_000, 20] = "here there are other bytes, and more of them" }

  def stages(out, now = NOW) = Stages.new(out: out, key: KEY, now: now)

  test "a list's shares, sequence and date" do
    in_out do |out, dir|
      release(dir, 1, {})
      release(dir, 2, {})
      stages(out).offer(1)
      list = stages(out).offer(2, percent: 10)
      assert_equal [[2, 10], [1, 100]], list["releases"].map { |entry| entry.values_at("number", "percent") }
      assert_equal "stable", list["channel"]
      assert_equal 2, list["requires"]
      assert_equal NOW.to_i + 90 * 86_400, list["until"]
      assert_equal NOW.to_i + 1, list["sequence"], "two in one second"
      assert_operator stages(out, NOW - 86_400).offer(2, percent: 20)["sequence"], :>, list["sequence"], "a clock set back"
      assert_equal 2, stages(out).latest("stable")
    end
  end

  test "what is not signed by the key is neither read nor written over" do
    in_out do |out, dir|
      release(dir, 1, {})
      stages(out).offer(1)
      other = Stages.new(out: out, key: OpenSSL::PKey.generate_key("ED25519").private_to_pem)
      assert_raises(ArgumentError) { other.offer(1) }
      assert_raises(ArgumentError) { stages(out).offer(9) }
      assert_raises(ArgumentError) { stages(out).offer(1, channel: "../x") }
      [0, 101].each { |percent| assert_raises(ArgumentError) { stages(out).offer(1, percent: percent) } }
      File.write(File.join(out, "channels/stable.json"), "{}")
      assert_raises(ArgumentError) { stages(out).recall(1) }
    end
  end

  test "apps that name no channel are offered what everyone is, and not what is recalled" do
    in_out do |out, dir|
      legacy = -> { Release.read(File.join(out, "release.json"), KEY)&.fetch("number") }
      release(dir, 1, {})
      stages(out).offer(1)
      release(dir, 2, {})
      stages(out).offer(2, percent: 10)
      assert_equal 1, legacy.call
      stages(out).offer(2)
      assert_equal 2, legacy.call
      stages(out).recall(2)
      assert_equal 1, legacy.call
      stages(out).recall(1)
      assert_nil legacy.call
    end
  end

  test "a recalled release is recalled in every channel, also a new one, and is not offered again" do
    in_out do |out, dir|
      release(dir, 1, {})
      release(dir, 2, {})
      stages(out).offer(1, channel: "beta")
      stages(out).offer(1)
      stages(out).recall(1)
      assert_equal [[], [1]], stages(out).list("beta").values_at("releases", "recalled")
      assert_equal [[], [1]], stages(out).list("stable").values_at("releases", "recalled")
      assert_raises(ArgumentError) { stages(out).offer(1) }
      assert_equal [1], stages(out).offer(2, channel: "alpha")["recalled"]
      before = stages(out).list("beta")["sequence"]
      stages(out).renew
      assert_operator stages(out).list("beta")["sequence"], :>, before
      assert_equal [1], stages(out).list("beta")["recalled"]
      assert_raises(ArgumentError) { stages(out).recall(77) }
    end
  end

  test "what all are offered stays in the list" do
    in_out do |out, dir|
      (1..8).each { |number| release(dir, number, {}) }
      stages(out).offer(1)
      (2..8).each { |number| stages(out).offer(number, percent: 10) }
      assert_equal [8, 7, 6, 5, 4, 1], stages(out).list("stable")["releases"].map { |entry| entry["number"] }
    end
  end

  test "one that a channel no longer lists can still be recalled" do
    in_out do |out, dir|
      (1..7).each { |number| release(dir, number, {}); stages(out).offer(number) }
      refute_includes stages(out).list("stable")["releases"].map { |entry| entry["number"] }, 1
      stages(out).recall(1)
      assert_equal [1], stages(out).list("stable")["recalled"]
    end
  end

  test "a release from before there were channels is recalled by its number, and one that never was is not" do
    in_out do |out, dir|
      release(dir, 5, {})
      stages(out).offer(5, channel: "beta")
      stages(out).recall(3)
      assert_equal [3], stages(out).list("beta")["recalled"]
      assert_nil stages(out).list("stable")
      [6, 0, -1].each { |number| assert_raises(ArgumentError) { stages(out).recall(number) } }
    end
  end

  test "with no stable list, a recall still takes the one apps with no channel are offered" do
    in_out do |out, dir|
      release(dir, 5, {})
      stages(out).offer(5, channel: "beta")
      FileUtils.cp(File.join(out, "lists/5.json"), File.join(out, "release.json"))
      stages(out).recall(5)
      refute File.exist?(File.join(out, "release.json"))
    end
  end

  test "a list signed by a clock that was ahead does not make the next one end before it" do
    in_out do |out, dir|
      release(dir, 5, {})
      ahead = Time.now + 200 * 86_400
      Stages.new(out: out, key: KEY, now: ahead).offer(5)
      stages(out).recall(5)
      assert_equal ahead.to_i, stages(out).list("stable")["issued"]
      assert_equal ahead.to_i + 90 * 86_400, stages(out).list("stable")["until"]
    end
  end

  test "who is among the first stays in as the share grows, and is not the same for each release" do
    ids = (1..2000).map { |id| "phone-#{id}" }
    first = ids.select { |id| Stages.among?(id, 5, 10) }
    assert_in_delta 200, first.size, 60
    assert_empty first - ids.select { |id| Stages.among?(id, 5, 50) }
    assert_equal ids, ids.select { |id| Stages.among?(id, 5, 100) }
    refute_equal first, ids.select { |id| Stages.among?(id, 6, 10) }
  end

  test "patches are made against the release before, of the file that is alike by name, when worth it" do
    in_out do |out, dir|
      old = big(1)
      release(dir, 1, { "app-0123abcd.wasm" => old, "a.css" => "a{}", "other.js" => big(2) })
      made = release(dir, 2, { "app-4567cdef.wasm" => changed(old), "a.css" => "b{}", "other.js" => big(3) }, before: stages(out).release(1))
      assert_equal 1, made[:patches], "a small file, and one with nothing in common, are fetched whole"
      list = stages(out).release(2)
      digest, patch = list["patches"].first
      assert_equal list["files"]["app-4567cdef.wasm"], digest
      bytes = File.binread(File.join(out, "files", patch["patch"]))
      assert_equal patch["patch"], Digest::SHA256.hexdigest(bytes)
      assert_operator bytes.bytesize, :<, 1000
      assert_equal changed(old), Patch.apply(old, bytes)
      assert_equal 1, list["requires"], "an app that knows no patches fetches whole files"
    end
  end

  test "a patch gives the file for any two files" do
    random = Random.new(7)
    200.times do
      old = random.bytes(random.rand(2000))
      new = old.dup
      random.rand(5).times { new[random.rand(new.bytesize + 1), random.rand(50)] = random.bytes(random.rand(80)) }
      assert_equal new, Patch.apply(old, Patch.make(old, new))
    end
    assert_equal "", Patch.apply("", Patch.make("", ""))
    assert_equal "\0" * 100_000, Patch.apply("\0" * 64, Patch.make("\0" * 64, "\0" * 100_000))
  end

  test "a damaged patch is refused and not followed" do
    patch = Patch.make(big(1), changed(big(1)))
    ["", "IRP1", patch[0...-5], "IRP2#{patch[4..]}"].each { |bad| assert_raises(Patch::Invalid, Zlib::Error) { Patch.apply(big(1), bad) } }
    assert_raises(Patch::Invalid) { Patch.apply("short", patch) }
  end

  # What Swift's tests read: releases and lists as Ruby signs them.
  def write_fixtures(dir)
    out = File.join(dir, "out")
    old = big(1)
    FileUtils.mkdir_p(File.join(dir, "seen"))
    keep = ->(name) { FileUtils.cp(File.join(out, "channels/stable.json"), File.join(dir, "seen/#{name}.json")) }
    release(dir, 1, { "app-0123abcd.wasm" => old })
    stages(out).offer(1)
    keep.call("one")
    release(dir, 2, { "app-4567cdef.wasm" => changed(old) }, before: stages(out).release(1))
    stages(out).offer(2, percent: 10)
    keep.call("two-for-some")
    stages(out).offer(2)
    keep.call("two")
    stages(out).recall(2)
    keep.call("recalled")
    FileUtils.rm_rf(File.join(out, "channels"))
    FileUtils.mv(Dir[File.join(out, "*")], dir)
    FileUtils.rm_rf([out, *Dir[File.join(dir, "site-*")]])
    ids = (1..40).map { |id| "phone-#{id}" }
    File.write(File.join(dir, "among.json"), JSON.generate(ids.to_h { |id| [id, Stages.among?(id, 20_261_128_120_000, 30)] }))
    File.write(File.join(dir, "key.pub"), Release.public_key(KEY))
  end

  test "the app's fixtures are what Ruby signs (UPDATE_FIXTURES=1 writes them)" do
    Dir.mktmpdir do |dir|
      write_fixtures(dir)
      if ENV["UPDATE_FIXTURES"]
        FileUtils.rm_rf(FIXTURES)
        FileUtils.cp_r(dir, FIXTURES)
        FileUtils.chmod(0o755, FIXTURES)
      end
      # A patch's bytes are zlib's to choose, so its digest is not compared.
      plain = lambda do |file|
        list = Release.read(file, KEY)
        assert list, "#{file} is not signed by the test key"
        list.except("patches")
      end
      (Dir[File.join(dir, "{seen,lists}/*.json")] + [File.join(dir, "release.json")]).each do |file|
        assert_equal plain.(file), plain.(file.sub(dir, FIXTURES))
      end
      %w[among.json key.pub].each { |name| assert_equal File.read(File.join(dir, name)), File.read(File.join(FIXTURES, name)) }
      _, patch = Release.read(File.join(FIXTURES, "lists/2.json"), KEY)["patches"].first
      assert_equal changed(big(1)), Patch.apply(big(1), File.binread(File.join(FIXTURES, "files", patch["patch"])))
    end
  end
end
