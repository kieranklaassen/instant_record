module InstantRecord
  class Compiler
    class NativeBuild
      INCLUDED_SOURCE_GLOB = "**/*.{c,h,hh,hpp,inc,def}"
      private_constant :INCLUDED_SOURCE_GLOB

      private

      def cross_runtime(runtime)
        members = cross_runtime_members
        build_cross_runtime_archive(members, runtime)
        cross_package_objects
      end

      def cross_runtime_members
        lib = File.join(spinel_home, "lib")
        regexp_dir = File.join(lib, "regexp")
        regexp_includes = ["-I#{regexp_dir}", "-I#{File.join(regexp_dir, 'shim')}"]
        runtime_cflags = self.class::RUNTIME_CFLAGS
        re_src_paths = self.class.makefile_list(spinel_home, "RE_SRC")
        re_src_full = re_src_paths.map { |path| File.join(spinel_home, path) }

        regexp_headers = [[
          "spinel_regexp_headers",
          directory_headers_digest(regexp_dir, pattern: INCLUDED_SOURCE_GLOB, exclude: re_src_full)
        ]]
        lib_headers = spinel_lib_headers

        re_members = re_src_paths.map do |path|
          keyed_object(
            name: "re_#{sanitize_cache_name(path.delete_suffix('.c'))}",
            source: File.join(spinel_home, path),
            cflags: runtime_cflags,
            includes: regexp_includes,
            extra_inputs: regexp_headers
          )
        end

        rt_members = self.class.makefile_list(spinel_home, "RT_MEMBERS").map do |member|
          keyed_object(
            name: "rt_#{sanitize_cache_name(member)}",
            source: File.join(lib, "#{member}.c"),
            cflags: runtime_cflags,
            includes: ["-I#{lib}", *regexp_includes],
            extra_inputs: lib_headers
          )
        end

        re_members + rt_members
      end

      def build_cross_runtime_archive(members, runtime)
        archive_key = cache_key(
          "archive",
          name: "libspinel_rt",
          cflags: self.class::RUNTIME_CFLAGS,
          members: members.map { |member| [member[:name], member[:key]] }
        )
        cached_archive = File.join(object_cache_dir, "libspinel_rt-#{archive_key}.a")

        fetch_cached_file(cached_archive) do |tmp_archive|
          objects = members.map { |member| compile_keyed_object(**member) }
          @runner.run(["ar", "rcs", tmp_archive, *objects])
        end

        copy_atomically(cached_archive, runtime)
      end

      def cross_package_objects
        lib = File.join(spinel_home, "lib")
        lib_headers = spinel_lib_headers
        runtime_cflags = self.class::RUNTIME_CFLAGS

        PACKAGES.map do |name|
          folder = File.join(spinel_home, "packages", name)
          source = File.join(folder, "sp_#{name}.c")
          pkg_headers = lib_headers + [[
            "package_#{name}_headers",
            directory_headers_digest(folder, pattern: INCLUDED_SOURCE_GLOB, exclude: [source])
          ]]
          cached_object(
            name: "sp_#{sanitize_cache_name(name)}",
            source: source,
            cflags: runtime_cflags,
            includes: ["-I#{lib}", "-I#{folder}"],
            extra_inputs: pkg_headers
          )
        end
      end
    end
  end
end
