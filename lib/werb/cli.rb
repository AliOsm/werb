require "optparse"
require "fileutils"
require_relative "../werb"
require_relative "builder"

module Werb
  class CLI
    HELP = <<~TEXT
      werb: ship your web app as a native desktop and mobile app

        werb new my_app                           create a new app, ready to run
        werb init --url https://app.example.com   add werb to the web app in this folder (any language)
        werb dev                                  open this app in a desktop window, served from this folder
        werb preview                              open the address from werb.rb in a desktop window
        werb build [macos] [windows] [linux]      assemble the app into build/ (default: this system)
        werb dist  [macos] [windows] [linux]      package it for handing out, into dist/
        werb configure                            set up Spinel and check this computer is ready (--check: only check)

      On phones (docs/mobile.md):

        werb dev ios                              run this app in the iOS Simulator, served from this folder
        werb preview ios                          show the address from werb.rb in the iOS Simulator
        werb build ios                            assemble the iPhone app into build/ (ios-simulator: for the Simulator)
        werb dist ios                             the release, as an .ipa (signed with the Apple identity and profile found on this Mac)
        werb dev ios --device "iPhone 17"         choose the simulator, by name or identifier
        werb dev android                          run this app on the connected Android emulator or phone (needs adb)
        werb preview android                      show the address from werb.rb there
        werb build android                        assemble the .apk into build/, signed with a debug key
        werb dist android                         the release, signed with your key (app.android keystore:), into dist/
        werb dist ios android                     both at once

      Packages made by `werb dist` (the first of each line is the default):

        macos     --dmg  --zip
        windows   --setup  --zip
        linux     --deb  --tar  --zip
        ios       --ipa  --zip (ios-simulator: --zip)
        android   --apk  --aab (for Google Play)

      For example:  werb dist linux --deb --tar      werb dist all
    TEXT

    def self.start(argv)
      new.run(argv)
    rescue Error, OptionParser::ParseError => e
      warn "werb: #{e.message}"
      exit 1
    rescue Interrupt
      # Ctrl-C is how `werb dev` is stopped: leave quietly, as a shell expects (130).
      exit 130
    end

    def run(argv)
      case argv.shift
      when "new"     then new_app(argv)
      when "init"    then init(argv)
      when "dev"     then dev(argv)
      when "preview" then preview(argv)
      when "build"   then build(argv, package: false)
      when "dist"    then build(argv, package: true)
      when "configure" then configure(argv)
      when "version", "--version" then puts VERSION
      else puts HELP
      end
    end

    private

    # How `werb dev` starts each kind of Ruby web app. Rails has none: the
    # shell starts it itself, so its splash shows while Rails boots.
    def detect_framework
      gems = File.exist?("Gemfile") ? File.read("Gemfile") : ""
      script = %w[app.rb main.rb server.rb].find { File.exist?(_1) }
      if File.exist?("bin/rails") then ["Rails", nil]
      elsif File.exist?("config.ru") then [gems[/sinatra|hanami|roda|padrino/i]&.capitalize || "Rack", "bundle exec rackup -o 127.0.0.1 -p %{port}"]
      elsif script && gems.match?(/sinatra/i) then ["Sinatra", "bundle exec ruby #{script} -o 127.0.0.1 -p %{port}"]
      else ["Ruby", nil]
      end
    end

    def config_text(name:, url:, icon:, server:, framework:)
      start = if framework == "Rails" then "# `werb dev` starts Rails by itself. To start it another way:\n  # app.server = \"bin/rails server -b 127.0.0.1 -p %{port}\""
              elsif server then "# How `werb dev` starts the app on this computer.\n  app.server = #{server.inspect}"
              else "# How `werb dev` starts the app on this computer, for example:\n  # app.server = \"bundle exec rackup -o 127.0.0.1 -p %{port}\""
              end
      <<~RUBY
        # Everything about the desktop app. Run `werb dev` to try it,
        # `werb build` to assemble it and `werb dist` to package it.
        Werb.configure do |app|
          app.name = #{name.inspect}

          # The address of your deployed app. The desktop app shows this address;
          # none of your code or data ships inside it.
          app.url = #{url.to_s.inspect}

          #{start}

          # To ship the app itself instead, with its server, Ruby, gems and
          # database inside, so that it runs with no network (README: Bundled apps):
          # app.bundle true

          app.identifier = #{"com.example.#{name.downcase.gsub(/[^a-z0-9]+/, "")}".inspect}
          app.version = "1.0.0"

          app.window width: 1200, height: 800

          # A square PNG, 256 pixels or larger. It becomes the app's icon on every system.
          #{icon ? "app.icon = #{icon.inspect}" : '# app.icon = "public/icon.png"'}

          # The splash shows the icon and name while the app loads. To change it:
          # app.splash background: "#0b1020", color: "#ffffff", text: "Starting…"
          # app.splash html: "app/views/desktop/splash.html"
          # app.splash false   # request the app directly: faster, but an empty window until it loads

          # Shown by installers and app stores of each system (`werb dist`).
          app.description = #{"#{name} desktop app".inspect}
          # app.publisher = "Your Company"
          # app.email     = "hello@example.com"
          # app.homepage  = "https://example.com"
          # app.copyright = "© #{Time.now.year} Your Company"
          # app.license   = "Proprietary"
          # app.categories "Utility"    # Linux menu sections: Office, Network, Development, …
          # app.icon macos: "art/app.icns", windows: "art/app.ico"   # your own file for one system

          # On phones (`werb dev ios`, `werb build android`, …; see docs/mobile.md).
          # app.mobile orientation: :portrait, status_bar: :light, background: "#0b1020"
          # app.permissions camera: "To scan receipts", location: "To find shops near you"
          # Apple signing is found on your Mac. To choose yourself:
          # app.ios identity: "Apple Distribution: Your Company (TEAMID)", profile: "ios/app.mobileprovision"
          # app.macos identity: "Developer ID Application: Your Company (TEAMID)", notarize: "werb"
          # app.android keystore: "android/release.p12", password: ENV["ANDROID_KEYSTORE_PASSWORD"]
        end
      RUBY
    end

    # Adds werb to the Ruby web app in this folder: Rails, Sinatra, any Rack app.
    def init(argv)
      options = {}
      OptionParser.new do |parser|
        parser.on("--url URL") { options[:url] = _1 }
        parser.on("--name NAME") { options[:name] = _1 }
        parser.on("--force") { options[:force] = true }
      end.parse!(argv)
      existing = Werb.config_path
      raise Error, "#{existing} already exists (use --force to replace it)." if existing && !options[:force]

      path = existing || Werb.new_config_path
      framework, server = detect_framework
      name = options[:name] || Config.guess_name(Dir.pwd)
      icon = Config.existing(Dir.pwd, "public/icon.png") && "public/icon.png"
      File.write(path, config_text(name: name, url: options[:url], icon: icon, server: server, framework: framework))
      puts "Wrote #{path} for “#{name}” (#{framework == "Ruby" ? "web" : framework} app)."
      puts "Set app.url to your app's address before building." if options[:url].to_s.empty?
      puts "Set app.server so that `werb dev` can start the app (any command works: Django, Laravel, Node, …)." if framework == "Ruby"
      puts "No public/icon.png found: set app.icon to give the app an icon." unless icon
    end

    # Creates a new app, ready for `werb dev`: a small Sinatra app with its werb.rb.
    def new_app(argv)
      folder = argv.shift or raise Error, "Name the app: werb new my_app"
      raise Error, "#{folder} already exists." if File.exist?(folder)

      name = File.basename(folder).tr("_-", "  ").split.map(&:capitalize).join(" ")
      FileUtils.mkdir_p(%W[#{folder}/views #{folder}/public])
      Dir.chdir(folder) do
        File.binwrite("public/icon.png", Archive.sample_icon)
        File.write("Gemfile", "source \"https://rubygems.org\"\n\ngem \"sinatra\"\ngem \"puma\"\ngem \"rackup\"\ngem \"werb\"\n")
        File.write("config.ru", "require_relative \"app\"\n\nrun Sinatra::Application\n")
        File.write("app.rb", "require \"sinatra\"\n\nset :public_folder, File.join(__dir__, \"public\")\n\nget \"/\" do\n  erb :index\nend\n")
        File.write("views/index.erb", <<~HTML)
          <!doctype html>
          <html>
            <head>
              <meta charset="utf-8">
              <title>#{name}</title>
              <style>
                body { margin: 0; min-height: 100vh; display: grid; place-items: center; font: 16px system-ui, sans-serif; background: #0b1020; color: #fff; }
                main { text-align: center; }
                img { width: 96px; height: 96px; border-radius: 22px; }
                code { background: #ffffff22; padding: 2px 6px; border-radius: 6px; }
              </style>
            </head>
            <body>
              <main>
                <img src="/icon.png" alt="">
                <h1>#{name}</h1>
                <p>Edit <code>views/index.erb</code> and reload.</p>
                <p>It is <%= Time.now.strftime("%H:%M") %> on your computer.</p>
              </main>
            </body>
          </html>
        HTML
        File.write(".gitignore", "/build/\n/dist/\n")
        File.write("werb.rb", config_text(name: name, url: nil, icon: "public/icon.png", framework: "Sinatra",
                                          server: "bundle exec rackup -o 127.0.0.1 -p %{port}"))
      end
      puts "Created #{folder}: a Sinatra app with its werb.rb.", "", "  cd #{folder}", "  bundle install", "  werb dev", "",
           "When it is deployed, set app.url in werb.rb and run `werb dist`."
    end

    def preview(argv)
      url = Config.load.url.to_s.then { _1.empty? ? raise(Error, "Set app.url in #{CONFIG_PATH} first.") : _1 }
      return open_window(url) unless MOBILE.include?(argv.first)

      system, options = mobile_options(argv)
      run_on(system, Config.load, url, options)
    end

    MOBILE = %w[ios android].freeze

    # "ios --device NAME" → ["ios", { device: "NAME" }], leaving a start path in argv.
    def mobile_options(argv)
      system, options = argv.shift, {}
      OptionParser.new do |parser|
        parser.on("--device NAME", "the simulator or emulator to use, by name or identifier") { options[:device] = _1 }
        parser.on("--no-window", "do not bring the Simulator app forward") { options[:quiet] = true }
        parser.on("--no-wait", "start the app and return, instead of staying with it") { options[:detach] = true }
      end.parse!(argv)
      [system, options]
    end

    # Runs the app on a simulated phone, showing `url`.
    def run_on(system, config, url, options)
      return run_on_android(config, url, options) if system == "android"

      platform = "ios-simulator-arm64"
      raise Error, "The iOS Simulator needs a Mac with Apple Silicon." unless Werb.platform == "macos-arm64"
      raise Error, "The iOS Simulator comes with Xcode, which was not found. Install Xcode, then run: sudo xcode-select -s /Applications/Xcode.app" unless Kernel.system("xcrun", "--find", "simctl", out: File::NULL, err: File::NULL)

      device = Simulator.pick(options[:device] || ENV["WERB_SIMULATOR"])
      puts "Starting #{device["name"]}…" if Simulator.boot(device)
      Kernel.system("open", "-g", "-a", "Simulator") unless options[:quiet]
      app = IOS.new(config, platform: platform, output: File.join(File.expand_path("build"), platform), dist: File.expand_path("dist"), url: url).build[:app]
      Simulator.install(device, app)
      puts "#{config.name} is running in #{device["name"]}, showing #{url}"
      Simulator.launch(device, config.identifier, wait: !options[:detach])
    end

    def run_on_android(config, url, options)
      platform = "android-arm64"
      serial = Emulator.pick(options[:device] || ENV["WERB_ANDROID_DEVICE"])
      apk = Android.new(config, platform: platform, output: File.join(File.expand_path("build"), platform), dist: File.expand_path("dist"), url: url).build[:app]
      # The app reaches a server on this computer through adb, under the same address.
      local = url[%r{\Ahttp://127\.0\.0\.1:(\d+)}, 1]
      Emulator.launch(serial, apk, config.identifier, port: local)
      puts "#{config.name} is running on #{serial}, showing #{url}"
      Emulator.wait(serial, config.identifier) unless options[:detach]
    end

    # `werb dev`: the app from this folder, in a desktop window; `werb dev ios`: on a simulated phone.
    def dev(argv)
      if MOBILE.include?(argv.first)
        phone, options = mobile_options(argv)
        config = Config.load
        command = config.server || (File.exist?("bin/rails") ? "bin/rails server -b 127.0.0.1 -p %{port}" : nil)
        raise Error, "Set app.server in #{CONFIG_PATH} so that `werb dev #{phone}` can start the app (for example \"bundle exec rackup -o 127.0.0.1 -p %{port}\")." unless command

        return with_server(config.name, command) { |port| run_on(phone, config, "http://127.0.0.1:#{port}#{argv.first || "/"}", options) }
      end

      config = Werb.config_path && Config.load
      return open_window(Dir.pwd, *argv) if config&.server.nil? && File.exist?("bin/rails")
      raise Error, "Set app.server in #{CONFIG_PATH} so that `werb dev` can start the app (for example \"bundle exec rackup -o 127.0.0.1 -p %{port}\")." unless config&.server

      with_server(config.name, config.server) { |port| system(settings_handoff, Werb.shell, "http://127.0.0.1:#{port}#{argv.first || "/"}") }
    end

    # Starts the app's own server on a free local port, yields the port once
    # it answers, and stops the server afterwards.
    def with_server(name, command)
      require "socket"
      port = TCPServer.open("127.0.0.1", 0) { _1.addr[1] }
      server = Process.spawn({ "PORT" => port.to_s }, command.gsub("%{port}", port.to_s), **(Gem.win_platform? ? {} : { pgroup: true }))
      begin
        puts "Starting #{name} on port #{port}…"
        deadline = Time.now + 60
        until listening?(port)
          raise Error, "The app stopped before it was ready. Run it by hand to see why: #{command.gsub("%{port}", port.to_s)}" if Process.wait(server, Process::WNOHANG)
          raise Error, "The app did not answer on port #{port} within a minute." if Time.now > deadline

          sleep 0.1
        end
        yield port
      ensure
        stop_server(server)
      end
    end

    # Ends the app's server (and what it started) and waits for it to be gone,
    # so nothing it says on its way out lands after the next prompt. Ctrl-C
    # during the wait is ignored: stopping is already under way.
    def stop_server(server)
      group = Gem.win_platform? ? server : -server
      Process.kill(Gem.win_platform? ? "KILL" : "TERM", group)
      30.times do
        return if Process.wait(server, Process::WNOHANG)

        sleep 0.1
      rescue Interrupt
        next
      end
      Process.kill("KILL", group)
      Process.wait(server)
    rescue SystemCallError, Interrupt
      nil
    end

    def listening?(port)
      TCPSocket.open("127.0.0.1", port).close
      true
    rescue SystemCallError
      false
    end

    # The shell cannot read Ruby, so the settings are handed to it as a temporary settings file.
    def settings_handoff
      return {} unless Werb.config_path

      require "tmpdir"
      handoff = File.join(Dir.tmpdir, "werb-#{Process.pid}.conf")
      File.write(handoff, Config.load.to_conf)
      { "WERB_CONFIG" => handoff }
    end

    # Starts the shell on a folder (embedded) or an address (hosted).
    def open_window(target, *rest) = exec(settings_handoff, Werb.shell, target, *rest)

    # `werb configure`: sets up Spinel on this computer (under ~/.werb), compiles
    # the runtime with it, and reports what is ready. The developer installs
    # nothing by hand. --check only reports.
    def configure(argv)
      check = false
      OptionParser.new do |parser|
        parser.on("--check", "only report; download and build nothing") { check = true }
        parser.on("--spinel") {} # the old name for what is now the default
      end.parse!(argv)
      trouble = nil
      unless check
        begin
          compile_runtime
        rescue Error => e
          trouble = e.message
        end
      end

      puts "werb #{VERSION} on #{Werb.platform}", "", "Spinel (compiles werb's Ruby runtime to a native program):"
      spinel = ENV["WERB_SPINEL"] || File.join(Werb.home, "spinel", "spinel")
      puts "  " + if File.executable?(spinel) then "ready: #{spinel}"
                  elsif trouble then "not set up: #{trouble}"
                  else "not set up: run `werb configure`"
                  end
      puts "  The runtimes shipped with the gem work without it." unless File.executable?(spinel)
      puts "", "Runtimes (the compiled program inside every app):"
      PLATFORMS.each do |platform|
        path = Werb.shell_path(platform)
        source = path.start_with?(Werb.shells_dir) ? "shipped with the gem" : "compiled on this computer"
        puts format("  %-20s %s", platform, File.file?(path) ? "ready: #{source}, #{(File.size(path) / 1024.0).round} KB" : "not available")
      end
      puts "", "Packages `werb dist` can make here:"
      host_mac = Werb.platform.start_with?("macos")
      { "macOS   .dmg" => host_mac ? tool("hdiutil") : "needs a Mac (elsewhere a macOS app is zipped)",
        "macOS   signing" => host_mac ? (mobile_tool { Apple.developer_id }&.then { "ready: #{_1.name}" } || "ad hoc only: no Developer ID in the keychain (the app runs on this Mac; others warn)") : "needs a Mac",
        "Windows setup" => "ready: made by werb itself",
        "Linux   .deb" => "ready: made by werb itself",
        "Linux   .rpm" => tool("rpmbuild", "install rpm (apt install rpm · dnf install rpm-build · brew install rpm)"),
        "any     .zip .tar.gz" => "ready: made by werb itself",
        "Android .apk .aab" => "ready: made and signed by werb itself (your key: app.android keystore:)",
        "Android emulator/phone" => mobile_tool { Emulator.adb }&.then { "ready: uses #{_1}" } || "not available: `werb dev android` needs adb (Android SDK platform-tools); building does not",
        "iOS     .app .ipa" => host_mac ? "ready: made by werb itself" : "needs a Mac",
        "iOS     signing" => host_mac ? (mobile_tool { Apple.ios_signing(Config.load.identifier, release: true) }&.then { |identity, profile| "ready: #{identity.name}, profile #{profile.name.inspect}" } || "not found for this app: werb looks in the keychain and the profiles on this Mac (docs/mobile.md)") : "needs a Mac",
        "iOS     App Store icon" => host_mac ? (IOS.actool? ? "ready: uses Xcode's actool" : "not available: needs Xcode (without it the icon goes in as plain images)") : "needs a Mac",
        "iOS     Simulator" => host_mac && Kernel.system("xcrun", "--find", "simctl", out: File::NULL, err: File::NULL) ? "ready: uses Xcode's simctl" : "not available: needs a Mac with Xcode" }.each { |name, state| puts format("  %-24s %s", name, state) }
      puts "", "Settings:"
      if (path = Werb.config_path)
        config = Config.load
        problem = begin
          config.validate!
          nil
        rescue Error => e
          e.message
        end
        puts "  #{path}  #{problem ? "needs attention: #{problem}" : "ready: #{config.name} #{config.version}"}"
      else
        puts "  no werb.rb here: run `werb init` in your app, or `werb new my_app`"
      end
      ready = File.file?(Werb.shell_path(Werb.platform))
      puts "", ready ? "This computer is ready: `werb dev`, `werb build`, `werb dist`." : "There is no runtime for #{Werb.platform} yet, and one could not be compiled here (see Spinel above)."
      exit 1 unless ready
    end

    def mobile_tool
      yield
    rescue Error
      nil
    end

    def tool(name, hint = "not found")
      found = ENV.fetch("PATH", "").split(File::PATH_SEPARATOR).any? { File.executable?(File.join(_1, name)) }
      found ? "ready: uses #{name}" : "not available: #{hint}"
    end

    # Fetches Spinel at the revision the runtime is written against, builds it,
    # and compiles the runtime (shell/*.rb) for this computer. Everything stays
    # under ~/.werb. Only needed where the gem ships no runtime, or to work on
    # the runtime itself.
    def compile_runtime
      raise Error, "setting Spinel up on Windows is not automated yet" if Gem.win_platform?

      spinel = ENV["WERB_SPINEL"]
      unless spinel
        %w[git make cc].each { |name| raise Error, "it needs #{name} (macOS: xcode-select --install · Debian/Ubuntu: apt install build-essential git)" unless tool(name).start_with?("ready") }
        folder = File.join(Werb.home, "spinel")
        already = File.executable?(File.join(folder, "spinel")) && `git -C "#{folder}" rev-parse HEAD 2>/dev/null`.strip == SPINEL_REVISION
        unless already || File.directory?(File.join(folder, ".git"))
          FileUtils.mkdir_p(Werb.home)
          run_step "Downloading Spinel", "git", "clone", "--quiet", "https://github.com/matz/spinel.git", folder
        end
        unless already
          run_step "Selecting the Spinel revision werb is written against", "git", "-C", folder, "checkout", "--quiet", SPINEL_REVISION
          run_step "Building Spinel (a few minutes)", "make", "-C", folder, "deps"
          # Spinel's optional packages do not all build everywhere and are not needed.
          system("make", "-C", folder, "-k", "-j4", out: File::NULL, err: File::NULL)
        end
        spinel = File.join(folder, "spinel")
        raise Error, "Spinel did not build; run `make -C #{folder}` to see why" unless File.executable?(spinel)
      end
      if Werb.platform.start_with?("linux") && !system("pkg-config", "--exists", "gtk+-3.0", "webkit2gtk-4.1", err: File::NULL)
        raise Error, "the Linux runtime needs the GTK and WebKitGTK headers (Debian/Ubuntu: apt install pkg-config libgtk-3-dev libwebkit2gtk-4.1-dev)"
      end
      output = File.join(Werb.home, "shells", Werb.platform, "werb")
      FileUtils.mkdir_p(File.dirname(output))
      compiler = ENV["SPINEL_CC"] ? ["--cc=#{ENV["SPINEL_CC"]}"] : []
      run_step "Compiling the runtime for #{Werb.platform}", spinel, File.join(Werb::ROOT, "shell", "shell.rb"), "-O", "z", "--gc=none", *compiler, "-o", "#{output}.new"
      system("strip", "#{output}.new")
      File.rename("#{output}.new", output)
      puts "Runtime compiled: #{output}", ""
    end

    def run_step(title, *command)
      puts "#{title}…"
      require "open3"
      output, status = Open3.capture2e(*command)
      raise Error, "#{title} failed:\n#{output.lines.last(15).join}" unless status.success?
    end

    # `werb build linux` assembles the app; `werb dist linux --deb` also packages it.
    def build(argv, package:)
      output, dist, targets, formats = "build", "dist", [], []
      OptionParser.new do |parser|
        parser.on("--output DIR", "where the app is assembled (default: build)") { output = _1 }
        parser.on("--dist DIR", "where packages go (default: dist)") { dist = _1 }
        parser.on("--target NAMES", "macos, windows, linux, ios, android, all (comma-separated)") { targets.concat(_1.split(",")) }
        Builder::FORMATS.values.flatten.uniq.each { |format| parser.on("--#{format}") { formats << format } }
        parser.on("--tarz", "--targz", "the same as --tar") { formats << "tar" }
      end.parse!(argv)
      raise Error, "Packages are made by `werb dist` (for example: werb dist #{argv.join(" ")} --#{formats.first})." unless package || formats.empty?

      config = Config.load
      platforms = Werb.resolve_targets(targets + argv)
      unusable = formats.uniq - platforms.flat_map { Builder.formats_for(_1) }
      raise Error, "--#{unusable.first} does not apply to #{platforms.join(", ")}." unless unusable.empty?

      platforms.each do |platform|
        # Each system takes the packages named for it, or its default.
        wanted = (formats.uniq & Builder.formats_for(platform) if package)
        builder = Builder.new(config, output: output, dist: dist, platform: platform, formats: wanted, log: ->(step) { puts "#{step}…" })
        result = builder.build
        puts "#{package ? "Packaged" : "Built"} #{config.name} #{config.version} for #{platform}, #{config.bundled? ? "with the app and what runs it inside" : "showing #{config.url}"}"
        result.each_value { |path| puts "  #{path.delete_prefix("#{Dir.pwd}/")}  (#{megabytes(path)} MB)" }
        DesktopBundle.notes(config).each { puts "  Note: #{_1}" } if config.bundled?
        note = File.join(File.dirname(Werb.shell(platform)), "UNTESTED")
        puts "  Note: #{File.read(note).strip}" if File.exist?(note)
        puts "  Note: #{builder.note}" if builder.note
      end
    end

    def megabytes(path)
      bytes = File.directory?(path) ? Dir[File.join(path, "**/*")].select { File.file?(_1) }.sum { File.size(_1) } : File.size(path)
      (bytes / 1_048_576.0).round(1)
    end
  end
end
