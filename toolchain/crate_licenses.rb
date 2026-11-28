# Writes toolchain/licenses/roundhouse-crates.txt: every crate in the Roundhouse
# binary with its licence, and the licence texts as the crates carry them.
#
#   ruby toolchain/crate_licenses.rb path/to/roundhouse aarch64-apple-darwin
require "json"
require "open3"

checkout, target = ARGV
abort "Usage: ruby toolchain/crate_licenses.rb ROUNDHOUSE_CHECKOUT RUST_TARGET" unless checkout && target

output, status = Open3.capture2("cargo", "metadata", "--offline", "--format-version", "1", "--filter-platform", target, chdir: checkout)
abort "cargo metadata failed" unless status.success?

metadata = JSON.parse(output)
nodes = metadata["resolve"]["nodes"].to_h { |node| [node["id"], node] }
packages = metadata["packages"].to_h { |package| [package["id"], package] }
root = metadata["resolve"]["root"]
seen = {}
waiting = [root]
while (id = waiting.pop)
  next if seen[id]

  seen[id] = true
  # What is linked: not what tests or build scripts use.
  nodes[id]["deps"].each { |dep| waiting << dep["pkg"] if dep["dep_kinds"].any? { |kind| kind["kind"].nil? } }
end

linked = (seen.keys - [root]).map { |id| packages[id] }.sort_by { |package| [package["name"], package["version"]] }
texts = Hash.new { |hash, text| hash[text] = [] }
silent = []
linked.each do |package|
  dir = File.dirname(package["manifest_path"])
  files = []
  # A crate of a workspace may keep its licence at the workspace's root.
  3.times do
    files = Dir.glob(File.join(dir, "{LICENSE,LICENCE,COPYING,NOTICE,UNLICENSE,license}*")).select { |path| File.file?(path) }
    break if files.any? || File.basename(dir) == "checkouts"

    dir = File.dirname(dir)
  end
  name = "#{package['name']} #{package['version']}"
  silent << name if files.empty?
  files.sort.each { |file| texts[File.read(file).gsub("\r\n", "\n").strip] << "#{name} (#{File.basename(file)})" }
end

File.open(File.join(__dir__, "licenses/roundhouse-crates.txt"), "w") do |out|
  out.puts "Crates linked into the roundhouse binary, from cargo metadata for #{target}.", ""
  linked.each { |package| out.puts "#{package['name']} #{package['version']}: #{package['license'] || 'not stated'}" }
  out.puts "", "Crates that carry no licence file: #{silent.join(', ')}. Their licence is the one above." if silent.any?
  texts.each do |text, names|
    out.puts "", "=" * 72, names.join(", "), "=" * 72, "", text
  end
end
puts "#{linked.size} crates, #{texts.size} texts"
