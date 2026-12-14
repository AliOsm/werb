require "fileutils"
require "open3"
require "shellwords"
require_relative "plan"

module Werb
  # Puts the web app itself inside the package (app.bundle): its files, its
  # dependencies, and the interpreter that runs it, made able to run from
  # wherever the app is installed. It knows no language. What to carry and how
  # is said by a plan (plan.rb), which comes from a description in
  # runtimes.rb or from the developer's own in werb.rb. Beside the runtime it
  # lays out:
  #
  #   app/         the app's files, with its dependencies where its own tool puts them
  #   runtime/     the interpreter, copied from this computer
  #   libs/        shared libraries the programs in the package load, from outside the system
  #   werb-serve   starts the server and stops it (shell/serve.rb)
  #
  # Nothing is downloaded but what the app's own install step fetches, and
  # nothing is installed outside the build folder.
  class DesktopBundle
    # Libraries every Linux system has: the C library's own family and the
    # loader. Everything else a program names is copied into the package.
    LINUX_SYSTEM = /\A(linux-vdso|linux-gate|ld-linux|ld-musl|libc|libm|libdl|libpthread|librt|libresolv|libutil|libnsl|libanl|libBrokenLocale)[.-]/
    MACH_O = ["\xCF\xFA\xED\xFE".b, "\xCE\xFA\xED\xFE".b, "\xCA\xFE\xBA\xBE".b, "\xBE\xBA\xFE\xCA".b].freeze
    ELF = ["\x7FELF".b].freeze
    # Where a script may name its interpreter and find it on any computer.
    SYSTEM_PROGRAMS = %w[/usr/bin/ /bin/ /usr/sbin/ /sbin/].freeze

    def initialize(config, platform:, cache:, skip: [], log: nil)
      @config, @platform, @cache, @skip, @log = config, platform, cache, skip, log
      @plan = config.plan(platform)
    end

    # A bundled app carries this computer's interpreter and what was compiled here.
    def self.check_host!(platform)
      return if platform == Werb.platform

      raise Error, "A bundled app carries the interpreter and the compiled dependencies of the computer that builds it, so #{platform} is built on #{platform} " \
                   "(this is #{Werb.platform}). Build it there, or in CI on each system."
    end

    # What the developer should know about this app after building, one line each.
    def self.notes(config) = config.plan.list("notes").select { config.plan.holds?(_1["if"]) }.map { _1["say"] }

    # Fills `folder` (where desktop.conf goes) and answers the settings
    # werb-serve needs to start the server.
    def install(folder)
      DesktopBundle.check_host!(@platform)
      @folder, @app, @runtime = folder, File.join(folder, "app"), File.join(folder, "runtime")
      @written, @repointed = [], []
      step("Copying the app") { copy_app }
      step("Finding what runs it") { investigate }
      unless @plan.list("install").empty?
        step("Bringing in its dependencies") { install_dependencies }
      end
      @plan.list("prune").each { |pattern| Dir.glob(File.join(@app, fill(pattern)), File::FNM_DOTMATCH).each { FileUtils.rm_rf(_1) } }
      step("Copying #{@plan.name || "the runtime"}#{" from #{@source}" if @source}") { copy_runtime }
      keeper = Werb.keeper(@platform)
      FileUtils.cp(keeper, File.join(folder, File.basename(keeper)))
      File.chmod(0o755, File.join(folder, File.basename(keeper)))
      step("Making it run from anywhere") do
        point_scripts_at_the_package
        relocate
      end
      settings = boot_settings
      verify(settings)
      settings
    end

    # The app's own files, without what the ignore list names.
    def copy_app
      ignore = @config.bundle_ignore
      DesktopBundle.copy_tree(@config.root, @app) do |relative, path|
        @config.bundle_ignores?(relative, ignore) || @skip.any? { path == _1 || path.start_with?("#{_1}/") }
      end
    end

    # Copies a folder, following links so that the copy stands alone. The
    # block answers true for what to leave out.
    def self.copy_tree(source, destination, relative = "", &skip)
      FileUtils.mkdir_p(destination)
      Dir.children(source).sort.each do |name|
        from, to, inside = File.join(source, name), File.join(destination, name), relative.empty? ? name : "#{relative}/#{name}"
        # debugging symbols (.dSYM) are of no use to the app; a link to nothing cannot be copied
        next if name.end_with?(".dSYM") || skip&.call(inside, from) || !File.exist?(from)

        if File.directory?(from)
          copy_tree(from, to, inside, &skip)
        elsif File.file?(from)
          FileUtils.cp(from, to)
          File.chmod((File.stat(from).mode & 0o777) | 0o600, to)
        end
      end
    end

    # A pattern as a description writes it, as an expression: * stays inside a
    # name, ** crosses folders, and a folder that fits takes all it holds.
    def self.pattern(glob)
      body = Regexp.escape(glob.delete_suffix("/")).gsub("\\*\\*/", "(?:.*/)?").gsub("\\*\\*", ".*").gsub("\\*", "[^/]*").gsub("\\?", "[^/]")
      Regexp.new("\\A#{body}(?:/.*)?\\z")
    end

    # The interpreter, its answers to the description's questions, and the
    # developer's tools the install step names: everything %{name} can stand for.
    def investigate
      @values = { "stage" => @app, "runtime" => "%{root}/runtime", "without" => @plan.list("without").join(":") }.merge(@plan.located.compact)
      @program = find_program
      @values["program"] = @program if @program
      @plan.table("tools").each do |name, command|
        @values[name] = Plan.which(command) or raise Error, "#{command} was not found on this computer; this kind of app is installed with it."
      end
      @plan.table("probe").each do |name, arguments|
        raise Error, "No interpreter was found for this app (looked for #{@plan.list("program").join(", ")}). Name it: app.bundle program: [\"/path/to/it\"]." unless @program

        output, status = Open3.capture2e(clean_environment, @program, *arguments, chdir: @config.root)
        raise Error, "#{@program} #{arguments.join(" ")} failed:\n#{output.lines.last(10).join}" unless status.success?

        @values[name] = output.strip.tr("\\", "/")
      end
      @source = @plan["runtime"] && File.realpath(fill(@plan["runtime"]))
    rescue Errno::ENOENT
      raise Error, "The runtime folder #{fill(@plan["runtime"])} does not exist on this computer."
    end

    # The interpreter this project uses: the one its start command led to,
    # else the description's candidates: a path inside the project, the
    # program running this command if it goes by that name, a name on PATH.
    def find_program
      candidates = [@plan.found, *@plan.list("program")].compact
      candidates.each do |candidate|
        path = if candidate.start_with?("/") then candidate
               elsif candidate.include?("/") then File.join(@config.root, candidate)
               elsif File.basename(RbConfig.ruby, ".exe") == candidate then RbConfig.ruby
               else Plan.which(candidate)
               end
        return path if path && File.file?(path)
      end
      nil
    end

    # %{name} in a description's value, for the names known while building;
    # the others are left for werb-serve to fill in when the app runs.
    def fill(text) = text.to_s.gsub(/%\{(\w+)\}/) { @values.key?($1) ? @values[$1] : $& }

    # The install step: the app's own tool, run on the copy of the app, never
    # on the developer's folder. Folders it fills are kept between builds.
    def install_dependencies
      kept = @plan.list("cache").to_h { [File.join(@app, _1), File.join(@cache, _1.tr("/", "_"))] }
      kept.each { |inside, saved| DesktopBundle.copy_tree(saved, inside) if File.directory?(saved) }
      environment = clean_environment.merge(@plan.table("install_env").transform_values { fill(_1) })
      @plan.list("install").each do |command|
        words = Shellwords.split(command).map { fill(_1) } # a path with a space in it stays one word
        output, status = Open3.capture2e(environment, *words, chdir: @app)
        raise Error, "#{command.gsub("%{program} ", "")} failed:\n#{output.lines.last(25).join}" unless status.success?
      end
      kept.each do |inside, saved|
        FileUtils.rm_rf(saved)
        DesktopBundle.copy_tree(inside, saved) if File.directory?(inside)
      end
    end

    # This command's own environment, without what the description says a
    # developer's tools may have put there.
    def clean_environment
      patterns = @plan.list("install_unset")
      ENV.keys.select { |name| patterns.any? { File.fnmatch?(_1, name) } }.to_h { [_1, nil] }
    end

    # The interpreter's folder into runtime/, with the description's other
    # folders, second names and written files.
    def copy_runtime
      if @source
        include = @plan.list("include").map { DesktopBundle.pattern(fill(_1)) }
        exclude = @plan.list("exclude").map { DesktopBundle.pattern(fill(_1)) }
        wanted = ->(relative) { include.empty? || include.any? { relative.match?(_1) } }
        # A folder is entered when something in it may be wanted: it fits a pattern, or a pattern begins with it.
        starts = @plan.list("include").map { fill(_1)[/\A[^*?]*/] }
        within = ->(relative) { starts.any? { _1.start_with?("#{relative}/") || "#{relative}/".start_with?(_1) } }
        DesktopBundle.copy_tree(@source, @runtime) do |relative, path|
          next true if exclude.any? { relative.match?(_1) }

          File.directory?(path) ? !(wanted.call(relative) || within.call(relative)) : !wanted.call(relative)
        end
      end
      @plan.table("carry").each do |place, source|
        source = fill(source)
        DesktopBundle.copy_tree(source, File.join(@folder, fill(place))) if File.directory?(source) && !Dir.empty?(source)
      end
      @plan.table("copy").each do |copy, original|
        copy, original = File.join(@folder, fill(copy)), File.join(@folder, fill(original))
        FileUtils.cp(original, copy, preserve: true) if File.file?(original) && !File.exist?(copy)
      end
      @plan.table("write").each do |place, text|
        path = File.join(@folder, fill(place))
        FileUtils.mkdir_p(File.dirname(path))
        File.binwrite(path, fill(text))
        File.chmod(0o755, path) if text.start_with?("#!")
        @written << path
      end
      # Folders with nothing in them are of no use, and some packages cannot carry them.
      Dir.glob(File.join(@runtime, "**/"), File::FNM_DOTMATCH).sort.reverse_each { Dir.rmdir(_1) if Dir.empty?(_1) } if File.directory?(@runtime)
    end

    # A script installed by the app's tool names its interpreter by where it
    # was on this computer. `env` and the name alone find the one in the
    # package, which is first on the server's PATH (werb-serve also starts a
    # script by its interpreter's name).
    def point_scripts_at_the_package
      package_files.each do |path|
        next unless File.binread(path, 2) == "#!"

        text = File.binread(path)
        line = text.lines.first.chomp
        words = line[2..].strip.split
        next if words.empty? || !words[0].start_with?("/") || SYSTEM_PROGRAMS.any? { words[0].start_with?(_1) }

        File.binwrite(path, text.sub(line, "#!/usr/bin/env #{[File.basename(words[0]), *words.drop(1)].join(" ")}"))
        @repointed << path
      end
    end

    # The files this class brought into the package. The runtime itself and
    # its settings are the builder's, and what the runtime loads (the system's
    # web view) is the system's.
    def package_files
      Dir.glob(File.join(@folder, "{app,runtime,libs}", "**", "*"), File::FNM_DOTMATCH).select { File.file?(_1) && !File.symlink?(_1) }.sort +
        Dir.glob(File.join(@folder, "werb-serve*"))
    end

    def binaries(magic) = package_files.select { File.size(_1) >= 4 && magic.include?(File.binread(_1, 4)) }

    # Every program and library in the package must find what it loads inside
    # the package or in the operating system itself, never in the developer's
    # folders.
    def relocate
      @library_folders = []
      if @platform.start_with?("macos") then relocate_macos
      elsif @platform.start_with?("linux") then relocate_linux
      end
    end

    # What a macOS program or library loads, as `otool -L` lists it (its own name left out).
    def self.macos_loads(path)
      output, status = Open3.capture2e("otool", "-L", path)
      raise Error, "otool could not read #{path}: #{output.strip}" unless status.success?

      own = Open3.capture2e("otool", "-D", path).first.lines.drop(1).map(&:strip)
      output.lines.drop(1).reject { _1.end_with?(":\n") }.map { _1.strip.sub(/ \(compatibility version.*\z/, "") }.uniq - own
    end

    def self.macos_system?(library) = library.start_with?("/usr/lib/", "/System/")

    # How one file of the package names another: from its own folder.
    def self.beside(binary, target)
      "@loader_path/" + Pathname.new(target).relative_path_from(Pathname.new(File.dirname(binary))).to_s
    end

    # macOS: each library a program names is found: in the package already
    # (the interpreter's own, carried with it), or on this computer, from where
    # it is copied into libs/. The name is rewritten to say where the library
    # is from the program's own folder (@loader_path), so the package can be
    # anywhere. Done with the tools macOS has: otool, install_name_tool, codesign.
    def relocate_macos
      require "pathname"
      libs = File.join(@folder, "libs")
      pending, seen, copied, @origins = binaries(MACH_O), {}, {}, {}
      until pending.empty?
        binary = pending.shift
        next if seen[binary]

        seen[binary] = true
        changes = []
        DesktopBundle.macos_loads(binary).each do |library|
          next if DesktopBundle.macos_system?(library)

          target = in_package(library, binary)
          unless target
            source = on_this_computer(library, binary) or raise Error, "#{inside(binary)} loads #{library}, which was not found on this computer, so the app would not run elsewhere."
            target = copied[File.realpath(source)] ||= begin
              FileUtils.mkdir_p(libs)
              copy = File.join(libs, File.basename(library))
              copy = File.join(libs, "#{copied.size}-#{File.basename(library)}") if File.exist?(copy)
              FileUtils.cp(source, copy)
              File.chmod(0o755, copy)
              @origins[copy] = source
              pending << copy
              copy
            end
          end
          name = DesktopBundle.beside(binary, target)
          changes += ["-change", library, name] unless name == library
        end
        # A library's own name is of no use here, and would keep a folder of this computer in the file.
        changes += ["-id", File.basename(binary)] if Open3.capture2e("otool", "-D", binary).first.lines.size > 1
        run(["install_name_tool", *changes, binary]) unless changes.empty?
        # Changing a program invalidates its signature, and Apple Silicon runs nothing unsigned.
        run(["codesign", "--force", "--sign", "-", binary])
      end
      # An app or framework carried inside (an interpreter may be one) is signed as a whole, innermost first.
      Dir.glob(File.join(@folder, "**", "*.{app,framework}")).select { File.directory?(_1) }.sort_by { -_1.length }.each do |nested|
        run(["codesign", "--force", "--sign", "-", nested])
      end
      # A folder laid out as a framework's version (the interpreter's own may
      # be) is sealed by the program at its top: that seal is made last, when
      # nothing under it changes any more.
      Dir.glob(File.join(@folder, "**", "_CodeSignature")).map { File.dirname(_1) }.sort_by { -_1.length }.each do |sealed|
        Dir.children(sealed).map { File.join(sealed, _1) }.select { File.file?(_1) && File.size(_1) >= 4 && MACH_O.include?(File.binread(_1, 4)) }.each do |program|
          run(["codesign", "--force", "--sign", "-", program])
        end
      end
    end

    def inside(path) = path.delete_prefix("#{@folder}/")

    # The file of the package a load name stands for, if it is carried
    # already: named from the program's own folder, or by where it was in the
    # interpreter's folder on this computer.
    def in_package(library, binary)
      candidates = []
      if library.start_with?("@loader_path/")
        candidates << File.expand_path(library.delete_prefix("@loader_path/"), File.dirname(binary))
      elsif library.start_with?("@")
        name = library.sub(%r{\A@\w+/}, "")
        candidates << File.expand_path(name, File.dirname(binary))
        candidates += Dir.glob(File.join(@folder, "**", File.basename(name))).sort_by(&:length)
      elsif @source
        real = File.exist?(library) ? File.realpath(library) : library
        [library, real].each { |path| candidates << File.join(@runtime, path.delete_prefix("#{@source}/")) if path.start_with?("#{@source}/") }
      end
      candidates.find { File.file?(_1) }
    end

    # The file on this computer a load name stands for. A name that begins
    # with @ is looked for from where the program itself was on this computer:
    # beside it, and in the folders the program says to search (its rpaths).
    def on_this_computer(library, binary)
      return library if File.file?(library)
      return unless library.start_with?("@")

      was = @origins[binary] || (@source && binary.start_with?("#{@runtime}/") ? File.join(@source, binary.delete_prefix("#{@runtime}/")) : binary)
      here = File.dirname(File.exist?(was) ? File.realpath(was) : was)
      name = library.sub(%r{\A@\w+/}, "")
      searched = Open3.capture2e("otool", "-l", binary).first.scan(/cmd LC_RPATH\n.*\n\s+path (.+?) \(offset/).flatten
                      .map { _1.sub(/\A@(loader_path|executable_path)/, here) }
      [here, *searched, *(@source ? [File.join(@source, "lib"), @source] : [])].flat_map { [File.join(_1, name), File.join(_1, File.basename(name))] }.find { File.file?(_1) }
    end

    # Mach-O files that load something from neither the system nor the package: { file => [libraries] }.
    def self.outside_macos(files)
      files.to_h do |file|
        [file, macos_loads(file).reject { |library| macos_system?(library) || (library.start_with?("@loader_path/") && File.file?(File.expand_path(library.delete_prefix("@loader_path/"), File.dirname(file)))) }]
      end.reject { |_, names| names.empty? }
    end

    # Linux: the libraries the programs load, other than the C library's own,
    # are found with ldd, which every system has. One carried with the
    # interpreter stays where it is; another is copied into libs/. werb-serve
    # starts the server with LD_LIBRARY_PATH naming those folders.
    def relocate_linux
      libs = File.join(@folder, "libs")
      origin = [@source && File.join(@source, "lib"), @source].compact.join(":")
      binaries(ELF).each do |binary|
        DesktopBundle.linux_loads(binary, origin).each do |name, path|
          next if name.match?(LINUX_SYSTEM) || File.exist?(File.join(libs, name))

          carried = path && @source && path.start_with?("#{@source}/") && File.join(@runtime, path.delete_prefix("#{@source}/"))
          carried ||= Dir.glob(File.join(@runtime, "**", name)).first
          if carried && File.file?(carried)
            @library_folders |= [File.dirname(carried)]
            next
          end
          raise Error, "#{inside(binary)} loads #{name}, which was not found on this computer, so the app would not run elsewhere." unless path && File.file?(path)

          FileUtils.mkdir_p(libs)
          FileUtils.cp(path, File.join(libs, name))
          File.chmod(0o755, File.join(libs, name))
          @library_folders |= [libs]
        end
      end
      # Debugging symbols are most of an interpreter built from source. Where
      # the system has `strip`, they are left behind; what the programs need to
      # find each other stays.
      if Plan.which("strip")
        binaries(ELF).each { system("strip", "--strip-unneeded", _1, out: File::NULL, err: File::NULL) }
      end
    end

    # What a Linux program or library loads, with everything those load in
    # turn, as ldd resolves it: { "libssl.so.3" => "/usr/lib/…/libssl.so.3" }.
    def self.linux_loads(path, library_path = nil)
      output, = Open3.capture2e({ "LD_LIBRARY_PATH" => library_path }, "ldd", path)
      output.lines.to_h do |line|
        name, found = line.strip.split(" => ", 2)
        name = name.to_s.split.first.to_s
        [File.basename(name), found ? found[/\A(\S+) \(0x/, 1] : (name.start_with?("/") ? name : nil)]
      end.reject { |name, _| name.empty? || name == "statically" || name == "not" }
    end

    # What werb-serve reads from desktop.conf (shell/serve.rb lists the keys).
    def boot_settings
      separator = @platform.start_with?("windows") ? ";" : ":"
      environment = @plan.table("env").transform_values { |value| value.is_a?(Array) ? value.map { fill(_1) }.join(separator) : fill(value) }
      unless @library_folders.empty?
        environment["LD_LIBRARY_PATH"] = @library_folders.map { "%{root}/#{inside(_1)}" }.join(":")
      end
      commands = [@config.bundle_server, @config.setup].map do |command|
        next unless command

        command = fill(command)
        @plan.table("aliases").each { |beginning, replacement| break command = replacement + command.delete_prefix(beginning) if command.start_with?(beginning) }
        command
      end
      { "bundle" => "on", "identifier" => @config.identifier, "version" => @config.version, "server" => commands[0], "setup" => commands[1],
        "path" => join(@plan.list("path")), "folders" => join(@plan.list("folders")), "unset" => join(@plan.list("unset")) }.compact
        .merge(environment.transform_keys { "env.#{_1}" })
    end

    def join(list) = (list.map { fill(_1) }.join("|") unless list.empty?)

    # Afterwards: nothing in the package may load a library from outside it
    # and the system, and nothing werb wrote may name a folder of this computer.
    def verify(settings)
      loose = if @platform.start_with?("macos") then DesktopBundle.outside_macos(binaries(MACH_O))
              elsif @platform.start_with?("linux")
                path = @library_folders.join(":")
                binaries(ELF).to_h { |binary| [binary, DesktopBundle.linux_loads(binary, path).reject { |name, found| name.match?(LINUX_SYSTEM) || found.to_s.start_with?("#{@folder}/") }.keys] }.reject { |_, names| names.empty? }
              else {}
              end
      raise Error, "These files still load libraries from outside the app:\n#{loose.map { |file, names| "  #{inside(file)}: #{names.join(", ")}" }.join("\n")}" unless loose.empty?

      here = [@config.root, @source, File.dirname(@folder), Dir.home].compact.map { File.expand_path(_1) }.uniq
      texts = { "desktop.conf" => Werb.conf(settings) }
      @written.each { texts[inside(_1)] = File.binread(_1) }
      @repointed.each { texts[inside(_1)] = File.open(_1, "rb", &:gets).to_s }
      texts.each do |name, text|
        found = here.find { text.include?(_1) }
        raise Error, "#{name} in the package names a folder of this computer (#{found}), so the app would not run elsewhere. Write it with %{app}, %{root} or %{data}." if found
      end
    end

    private

    def step(title)
      @log&.call(title)
      yield
    end

    def run(command)
      output, status = Open3.capture2e(*command)
      raise Error, "#{command.first} failed:\n#{output.lines.last(25).join}" unless status.success?

      output
    end
  end
end
