require "test_helper"
require "tmpdir"
require "instant_record/native/release"

class NativeReleaseTest < ActiveSupport::TestCase
  Release = InstantRecord::Native::Release

  def in_site
    Dir.mktmpdir do |dir|
      site = File.join(dir, "site")
      FileUtils.mkdir_p(File.join(site, "assets"))
      File.write(File.join(site, "index.html"), "<h1>one</h1>")
      File.write(File.join(site, "index.html.br"), "x")
      File.write(File.join(site, "service-worker.js"), "x")
      File.write(File.join(site, "assets/a.css"), "a{}")
      File.write(File.join(site, "instant_record.manifest.json"), JSON.generate("local_routes" => [{ "method" => "get", "path" => "/todo(.:format)" }]))
      yield dir, site, File.join(dir, "out")
    end
  end

  test "a release lists its files and routes, and its signature is the key's" do
    in_site do |dir, site, out|
      public_half = Release.write_key(File.join(dir, "key"))
      assert_equal 0o600, File.stat(File.join(dir, "key")).mode & 0o777
      assert_equal 32, Base64.decode64(public_half).bytesize
      made = Release.new(site: site, out: out, key: File.read(File.join(dir, "key")), number: 7).write

      signed = JSON.parse(File.read(File.join(out, "release.json")))
      text = signed["list"]
      list = JSON.parse(text)
      assert_equal 7, list["number"]
      assert_equal ["GET /todo"], list["routes"]
      assert_equal %w[assets/a.css index.html instant_record.manifest.json], list["files"].keys
      assert_equal 3, made[:files]
      list["files"].each { |path, digest| assert_equal File.binread(File.join(site, path)), File.binread(File.join(out, "files", digest)) }
      key = OpenSSL::PKey.read(File.read(File.join(dir, "key")))
      assert key.verify(nil, Base64.decode64(signed["signature"]), text)
    end
  end

  test "a release says which database it can use, when its site does" do
    in_site do |dir, site, out|
      Release.write_key(File.join(dir, "key"))
      write = lambda do |number|
        Release.new(site: site, out: out, key: File.read(File.join(dir, "key")), number: number).write
        JSON.parse(JSON.parse(File.read(File.join(out, "release.json")))["list"])
      end
      refute write.call(1).key?("database")
      File.write(File.join(site, "instant-record-release.json"), JSON.generate("version" => "a"))
      refute write.call(2).key?("database")
      File.write(File.join(site, "instant-record-release.json"), JSON.generate("version" => "a", "schema" => "abc"))
      assert_equal "#{Release::DATABASE}-abc", write.call(3)["database"]
    end
  end

  test "the Swift package and the gem agree on how records are kept" do
    swift = File.read(File.expand_path("../native/ios/InstantRecordNative/Sources/InstantRecordNative/Releases.swift", __dir__))
    assert_equal Release::DATABASE, swift[/static let database = (\d+)/, 1].to_i
  end

  test "a key is not written over, and a site that is not there is said" do
    in_site do |dir, _site, out|
      Release.write_key(File.join(dir, "key"))
      assert_raises(ArgumentError) { Release.write_key(File.join(dir, "key")) }
      assert_raises(ArgumentError) { Release.new(site: "/nowhere", out: out, key: File.read(File.join(dir, "key"))).write }
    end
  end
end
