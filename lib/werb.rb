require "json"
require "rbconfig"
require_relative "werb/version"
require_relative "werb/plan"

module Werb
  class Error < StandardError; end

  # The settings file: config/werb.rb where the app has a config folder
  # (Rails), werb.rb at the top of the app otherwise (Sinatra, Rack, …).
  CONFIG_PATHS = %w[config/werb.rb werb.rb].freeze
  CONFIG_PATH = "werb.rb" # how messages name it

  def self.config_path(root = Dir.pwd) = CONFIG_PATHS.find { File.file?(File.join(root, _1)) }
  def self.new_config_path(root = Dir.pwd) = File.directory?(File.join(root, "config")) ? CONFIG_PATHS[0] : CONFIG_PATHS[1]
  ROOT = File.expand_path("..", __dir__)

  # "macos-arm64", "linux-x86_64", "windows-x86_64", ...
  def self.platform
    os = case RbConfig::CONFIG["host_os"]
         when /darwin/ then "macos"
         when /linux/ then "linux"
         when /mswin|mingw/ then "windows"
         else RbConfig::CONFIG["host_os"]
         end
    cpu = RbConfig::CONFIG["host_cpu"].sub(/\Aaarch64\z/, "arm64").sub(/\A(amd64|x64)\z/, "x86_64")
    "#{os}-#{cpu}"
  end

  # The native shell for a platform: the program that opens the window and
  # draws the app. One prebuilt shell is needed per platform.
  DESKTOP_PLATFORMS = %w[macos-arm64 macos-x86_64 windows-x86_64 linux-x86_64 linux-arm64].freeze
  # Phones and tablets. The Simulator is a platform of its own: it runs on the Mac.
  MOBILE_PLATFORMS = %w[ios-arm64 ios-simulator-arm64 android-arm64 android-x86_64].freeze
  PLATFORMS = (DESKTOP_PLATFORMS + MOBILE_PLATFORMS).freeze

  def self.mobile?(platform) = platform.start_with?("ios", "android")

  def self.shells_dir = ENV["WERB_SHELLS"] || File.join(ROOT, "shells")

  # Platforms this copy of the gem carries a shell for.
  def self.available_platforms
    PLATFORMS.select { |platform| File.file?(shell_path(platform)) }
  end

  # Where `werb configure` keeps Spinel and what it compiles on this machine.
  def self.home = ENV["WERB_HOME"] || File.join(Dir.home, ".werb")

  # The Spinel revision the runtime is written against.
  SPINEL_REVISION = "a93fdcb7cf574757f514d56adebaddfe9810648e"

  # A runtime comes from the gem; one compiled on this machine by
  # `werb configure` fills in where the gem has none.
  def self.shell_path(platform)
    name = platform.start_with?("windows") ? "werb.exe" : "werb"
    shipped = File.join(shells_dir, platform, name)
    local = File.join(home, "shells", platform, name)
    File.file?(shipped) || !File.file?(local) ? shipped : local
  end

  # The program that starts and stops a bundled app's server (shell/serve.rb), beside the runtime.
  def self.keeper(platform = self.platform)
    path = File.join(File.dirname(shell(platform)), platform.start_with?("windows") ? "werb-serve.exe" : "werb-serve")
    return path if File.file?(path)

    raise Error, "This version of the gem has no werb-serve for #{platform}, which a bundled app needs."
  end

  def self.shell(platform = self.platform)
    path = shell_path(platform)
    return path if File.file?(path)

    available = available_platforms
    raise Error, "No runtime for #{platform} in this version of the gem (available: #{available.empty? ? "none" : available.join(", ")}). `werb configure` can compile one on a #{platform.split("-").first} machine."
  end

  # "windows" → "windows-x86_64"; "all" → every platform a shell exists for.
  def self.resolve_targets(names)
    names = [platform] if names.empty?
    names.flat_map do |name|
      # "all" is every desktop system; phones are asked for by name.
      next available_platforms & DESKTOP_PLATFORMS if name == "all"
      next [name] if PLATFORMS.include?(name)

      matches = PLATFORMS.select { |candidate| candidate.start_with?("#{name}-") }
      raise Error, "Unknown target #{name.inspect}. Use macos, windows, linux, ios, android, all, or one of: #{PLATFORMS.join(", ")}." if matches.empty?

      # Prefer this machine's processor, then whichever shell exists. (Not for
      # phones: a phone's processor is not this machine's, and one Android app
      # carries the runtime for every processor anyway.)
      cpu = mobile?(matches.first) ? "arm64" : platform.split("-").last
      [matches.find { _1.end_with?(cpu) && File.file?(shell_path(_1)) } || matches.find { File.file?(shell_path(_1)) } || matches.first]
    end.uniq
  end

  # What config/werb.rb sets:
  #
  #   Werb.configure do |app|
  #     app.name = "Alkimist"
  #     app.url  = "https://app.example.com"
  #     app.window width: 1200, height: 800
  #   end
  class Settings
    attr_accessor :name, :url, :identifier, :version, :server,
                  :description, :publisher, :email, :license, :homepage, :copyright
    attr_accessor :setup
    attr_writer :icon
    alias author= publisher=

    def initialize
      @window, @splash, @icons, @categories, @bundle = {}, {}, {}, nil, nil
      @mobile, @ios, @android, @icon_art, @permissions, @macos = {}, {}, {}, {}, {}, {}
    end

    # app.bundle true                    ship the app itself: its files, its server, its interpreter and dependencies
    # app.bundle ignore: ["docs", "*.psd"]   the same, leaving these files out as well
    # app.bundle without: ["development", "test", "staging"]   gem groups left out
    # app.bundle runtime: "/folder/of/an/interpreter", install: [...], env: {...}
    #                                    a language werb does not know, in the words of runtimes.rb
    def bundle(enabled = true, **options)
      @bundle = enabled ? (@bundle || {}).merge(options.transform_keys(&:to_s)) : nil
    end
    alias bundle= bundle

    # app.icon = "public/icon.png"          one PNG, converted for every system
    # app.icon macos: "art/app.icns", windows: "art/app.ico", linux: "art/app.png"
    #                                       your own file for a system, used as it is
    # app.icon "art/icon.png", background: "#0b1020", monochrome: "art/shape.png"
    #                                       on phones: the colour behind the icon where a system
    #                                       shapes or fills it, and a one-colour shape for
    #                                       Android's themed icons
    def icon(path = nil, background: nil, monochrome: nil, **systems)
      @icon = path if path
      @icon_art["background"] = background if background
      @icon_art["monochrome"] = monochrome if monochrome
      @icons.merge!(systems.transform_keys(&:to_s))
      @icon
    end

    # app.categories "Office", "Network"    sections of the Linux applications menu
    def categories(*names) = @categories = names.flatten.map(&:to_s)
    def category=(name)
      @categories = [name.to_s]
    end

    # app.window width: 1200, height: 800, min_width: 800, min_height: 500
    def window(**options) = @window.merge!(options.transform_keys(&:to_s))

    # app.splash background: "#0b1020", color: "#ffffff", text: "Starting…", html: "desktop/splash.html"
    # app.splash false     no splash: a hosted app is requested directly, which shows
    #                      its first page sooner but leaves the window empty until then.
    def splash(enabled = true, **options)
      options = options.transform_keys(&:to_s)
      options["dark"] = options["dark"].transform_keys(&:to_s) if options["dark"].is_a?(Hash)
      @splash = enabled ? (@splash || {}).merge(options) : false
    end

    # app.mobile orientation: :portrait, status_bar: :light, background: "#0b1020"
    #   orientation:  :portrait, :landscape or :all (the default)
    #   status_bar:   :light or :dark text, :hidden; left out, it follows light and dark mode
    #   background:   the colour behind the status bar and while launching (default: the splash background)
    #   edge_to_edge: true to draw the page under the status bar and home indicator
    #                 (for pages that use env(safe-area-inset-top) themselves)
    #   pull_to_refresh: true to load the page again when it is pulled down from its top
    #   loading:      false for no spinner in the middle of the screen while a page loads
    #   build:        the build number, when a store wants one beside the version
    def mobile(**options) = @mobile.merge!(options.to_h { |key, value| [key.to_s, value.is_a?(Symbol) ? value.to_s : value] })

    # app.permissions camera: "To scan receipts", microphone: "To record voice notes"
    #   What the page may ask the phone for, each with the reason shown to the
    #   user (iOS shows it; Android asks in its own words): camera, microphone,
    #   location, photos (saving pictures to the library, iOS).
    def permissions(**reasons) = @permissions.merge!(reasons.transform_keys(&:to_s))

    # iOS apps are signed with the identity and provisioning profile werb finds
    # on this Mac for app.identifier. To choose yourself:
    # app.ios team: "TEAMID"                 when the Mac has profiles of several teams
    # app.ios identity: "Apple Distribution: Your Company (TEAMID)", profile: "ios/app.mobileprovision"
    # app.ios sign: false                    leave it unsigned
    def ios(**options) = @ios.merge!(options.transform_keys(&:to_s))

    # `werb dist macos` signs with the Developer ID in your keychain. To choose yourself:
    # app.macos identity: "Developer ID Application: Your Company (TEAMID)"
    # app.macos notarize: "werb"             a keychain profile from `xcrun notarytool store-credentials werb`
    # app.macos sign: false                  ad hoc only
    def macos(**options) = @macos.merge!(options.transform_keys(&:to_s))

    # app.android keystore: "android/release.p12", password: ENV["ANDROID_KEYSTORE_PASSWORD"]
    # app.android processors: %w[arm64 x86_64]   the release .apk also for x86_64 (emulators, some Chromebooks)
    def android(**options) = @android.merge!(options.transform_keys(&:to_s))

    def to_h
      settings = { "name" => name, "url" => url, "server" => server, "identifier" => identifier, "version" => version, "icon" => icon,
                   "description" => description, "publisher" => publisher, "email" => email, "license" => license,
                   "homepage" => homepage, "categories" => @categories, "copyright" => copyright, "icons" => @icons, "icon_art" => @icon_art, "permissions" => @permissions,
                   "window" => @window, "splash" => @splash, "mobile" => @mobile, "ios" => @ios, "android" => @android, "macos" => @macos }.reject { |_, value| value.nil? || value == {} }
      settings["bundle"] = @bundle if @bundle
      settings["setup"] = setup unless setup.nil?
      settings
    end
  end

  # Settings in the form the native shell reads: one `key=value` per line,
  # nested settings as `window.width=1200`. The shell is deliberately too small
  # to carry a JSON or Ruby reader.
  def self.conf(settings, prefix = "")
    settings.flat_map do |key, value|
      case value
      when Hash  then conf(value, "#{prefix}#{key}.").lines(chomp: true)
      when false then "#{prefix}#{key}=off"
      when nil   then []
      else "#{prefix}#{key}=#{value.to_s.gsub(/\s*\n\s*/, " ")}"
      end
    end.join("\n") + "\n"
  end

  def self.configure
    @settings = Settings.new
    yield @settings
    @settings
  end

  # Settings from config/werb.rb, with a default for everything but the address.
  # The file is plain Ruby, so it can read ENV or branch as it likes; it is run
  # by itself, without booting Rails.
  class Config
    attr_reader :root, :data

    def self.load(root = Dir.pwd)
      relative = Werb.config_path(root) or raise Error, "#{CONFIG_PATH} not found. Run `werb init` first."
      path = File.join(root, relative)

      Werb.instance_variable_set(:@settings, nil)
      Kernel.load(path)
      settings = Werb.instance_variable_get(:@settings)
      raise Error, "#{CONFIG_PATH} must call Werb.configure { |app| ... }." unless settings

      new(root, settings.to_h)
    rescue ScriptError, StandardError => e
      raise if e.is_a?(Error)

      raise Error, "#{CONFIG_PATH} could not be loaded: #{e.message}"
    end

    def initialize(root, data)
      @root, @data = root, data
    end

    # What the shell needs once it runs; the rest only describes the package.
    SHELL_KEYS = %w[name url icon window splash mobile].freeze

    # The settings in the form the native shell reads.
    def to_conf = Werb.conf(shell_data)
    def shell_data = data.slice(*SHELL_KEYS).merge("name" => name)

    # How `werb dev` starts the app on this computer; %{port} is filled in.
    def server = data["server"]

    # A bundled app (app.bundle) carries the web app itself, with its server,
    # Ruby, gems and database, and runs with no network and nothing installed.
    def bundled? = data.key?("bundle")

    # What is never copied into a bundled app, written as in a .gitignore:
    # "/log" is that folder at the top of the app, "node_modules" and "*.psd"
    # match at any depth.
    BUNDLE_IGNORE = %w[.git .github .DS_Store node_modules *.sqlite3 *.sqlite3-* *.sqlite *.sqlite-* .env .env.*
                       /.bundle /log /tmp /test /spec /coverage /build /dist /storage /vendor/bundle
                       /config/master.key /config/credentials/*.key].freeze

    def bundle_ignore = BUNDLE_IGNORE + (bundled? ? plan.list("ignore") : []) + Array(bundle_options["ignore"]).map(&:to_s)

    # What bundling this app comes to (plan.rb): the description of its
    # language, with this project's rules applied.
    def plan(platform = Werb.platform)
      Plan.new(root, bundle_options, server: server, platform: platform)
    end

    # Dependency groups left out, where the language has them (Bundler's).
    def bundle_without = plan.list("without").map(&:to_s)
    def bundle_options = data["bundle"].is_a?(Hash) ? data["bundle"] : {}

    # Whether a path inside the app folder ("config/master.key") stays out of the bundle.
    def bundle_ignores?(relative, ignore = bundle_ignore)
      parts = relative.split("/")
      ignore.any? do |pattern|
        pattern = pattern.delete_suffix("/")
        if pattern.include?("/")
          # the path itself, or a folder it is in
          (1..parts.size).any? { File.fnmatch?(pattern.delete_prefix("/"), parts.first(_1).join("/"), File::FNM_PATHNAME | File::FNM_DOTMATCH) }
        else
          parts.any? { File.fnmatch?(pattern, _1, File::FNM_DOTMATCH) }
        end
      end
    end

    # How a bundled app starts its server: app.server, or what the app's kind suggests.
    def bundle_server = server || plan["server"]

    # Run once after installing and again after each new version, before the
    # server starts: app.setup, or the command that brings this kind of app's
    # database up to date.
    def setup
      return data["setup"] || nil if data.key?("setup")

      plan["setup"] if bundled?
    end

    # Where a bundled app keeps what it writes (its database, its log), as the
    # runtime works it out on each system. The app's own folder is read-only.
    def self.data_folder(identifier, system, env = ENV)
      case system
      when /\Amacos/ then File.join(env["HOME"].to_s, "Library/Application Support", identifier)
      when /\Awindows/ then File.join(env["LOCALAPPDATA"].to_s.tr("\\", "/"), identifier)
      else File.join(env["XDG_DATA_HOME"].to_s.empty? ? File.join(env["HOME"].to_s, ".local/share") : env["XDG_DATA_HOME"], identifier)
      end
    end

    def description = data["description"] || "#{name} desktop app"
    def homepage    = data["homepage"]
    def categories  = data["categories"] || ["Utility"]
    def copyright   = data["copyright"]
    def license     = data["license"] || "Proprietary"
    def publisher   = data["publisher"] || name
    def maintainer  = "#{publisher} <#{data["email"] || "nobody@localhost"}>"

    ICON_KINDS = { "macos" => %w[.icns], "windows" => %w[.ico], "linux" => %w[.png .svg], "ios" => %w[.png], "android" => %w[.png] }.freeze
    MOBILE_OPTIONS = { "orientation" => %w[portrait landscape all], "status_bar" => %w[light dark hidden] }.freeze

    # Your own icon file for one system ("macos", "windows", "linux"), if config/werb.rb names one.
    def icon_for(system)
      path = (data["icons"] || {})[system]
      path && File.join(root, path)
    end

    # Checked before anything is built, so that a mistake in config/werb.rb is
    # reported in its own words rather than as a broken package.
    def validate!
      { "name" => name, "description" => description, "publisher" => publisher, "license" => license }.each do |field, value|
        problem("app.#{field} must be one line of text") if value.to_s.strip.empty? || value.match?(/[\r\n\0]/) || value.bytesize > 500
      end
      problem("app.name must contain letters or numbers") unless name.match?(/[A-Za-z0-9]/)
      if bundled?
        validate_bundle!
      else
        problem("app.setup only applies to a bundled app (add app.bundle true)") if data["setup"]
        problem("app.url must be set to your app's address (for example https://app.example.com)") if url.to_s.empty?
      end
      problem("app.url must start with https:// or http://") unless url.to_s.empty? || url.match?(%r{\Ahttps?://\S+\z})
      problem("app.homepage must start with https:// or http://") if homepage && !homepage.match?(%r{\Ahttps?://\S+\z})
      problem("app.identifier must look like com.example.app") unless identifier.match?(/\A[A-Za-z][A-Za-z0-9-]*(\.[A-Za-z0-9-]+)+\z/)
      problem("app.version must be three numbers, such as 1.2.0") unless version.match?(/\A\d+\.\d+\.\d+\z/)
      %w[min_width min_height].each do |key|
        value = data.dig("window", key)
        next if value.nil? || (value.is_a?(Integer) && value.positive?)

        problem("app.window #{key}: must be a positive integer")
      end
      problem("app.categories must be plain names such as Utility or Office") if categories.empty? || categories.any? { !_1.match?(/\A[A-Za-z][A-Za-z0-9-]*\z/) }
      if data["icon"]
        path = File.join(root, data["icon"])
        problem("app.icon was not found: #{data["icon"]}") unless File.file?(path)
        problem("app.icon must be a PNG image") unless File.binread(path, 8) == "\x89PNG\r\n\x1a\n".b
      end
      (data["icons"] || {}).each do |system, relative|
        kinds = ICON_KINDS[system] or problem("app.icon does not know the system #{system.inspect} (use macos, windows, linux, ios, android)")
        problem("app.icon #{system}: was not found: #{relative}") unless File.file?(File.join(root, relative))
        problem("app.icon #{system}: must be a #{kinds.join(" or ")} file") unless kinds.include?(File.extname(relative).downcase)
      end
      art = data["icon_art"] || {}
      problem("app.icon background: must be a colour such as \"#0b1020\"") if art["background"] && !art["background"].to_s.match?(/\A#\h{6}\z/)
      problem("app.icon monochrome: was not found: #{art["monochrome"]}") if art["monochrome"] && !File.file?(File.join(root, art["monochrome"]))
      if data["splash"].is_a?(Hash)
        splash = data["splash"]
        problem("app.splash image: was not found: #{splash["image"]}") if splash["image"] && !File.file?(File.join(root, splash["image"]))
        problem("app.splash dark: must be colours, such as dark: { background: \"#0b1020\", color: \"#ffffff\" }") unless splash["dark"].nil? || splash["dark"].is_a?(Hash)
        [splash["background"], splash["color"], *(splash["dark"].is_a?(Hash) ? splash["dark"].values : [])].compact.each do |color|
          problem("app.splash colours must look like \"#0b1020\" (#{color.inspect} does not)") unless color.to_s.match?(/\A#\h{6}\z/)
        end
      end
      permissions.each do |name, reason|
        problem("app.permissions does not know #{name}: (it knows #{PERMISSIONS.join(", ")})") unless PERMISSIONS.include?(name)
        problem("app.permissions #{name}: needs the reason shown to the user, as text") if reason.to_s.strip.empty? || reason.to_s.match?(/[\r\n\0]/)
      end
      { "ios" => %w[identity profile team sign], "macos" => %w[identity team notarize sign], "android" => %w[keystore password processors] }.each do |system, known|
        unknown = (data[system] || {}).keys - known
        problem("app.#{system} does not know #{unknown.first}: (it knows #{known.join(", ")})") unless unknown.empty?
      end
      mobile = data["mobile"] || {}
      unknown = mobile.keys - %w[orientation status_bar background edge_to_edge pull_to_refresh loading build]
      problem("app.mobile does not know #{unknown.first}: (it knows orientation, status_bar, background, edge_to_edge, pull_to_refresh, loading, build)") unless unknown.empty?
      MOBILE_OPTIONS.each do |option, values|
        problem("app.mobile #{option}: must be #{values.map { ":#{_1}" }.join(", ")}") if mobile[option] && !values.include?(mobile[option])
      end
      problem("app.mobile background: must be a colour such as \"#0b1020\"") if mobile["background"] && !mobile["background"].to_s.match?(/\A#\h{6}\z/)
      problem("app.mobile edge_to_edge: must be true or false") unless [nil, true, false].include?(mobile["edge_to_edge"])
      problem("app.mobile pull_to_refresh: must be true or false") unless [nil, true, false].include?(mobile["pull_to_refresh"])
      problem("app.mobile loading: must be true or false") unless [nil, true, false].include?(mobile["loading"])
      problem("app.mobile build: must be a whole number") if mobile["build"] && !mobile["build"].to_s.match?(/\A\d+\z/)
      self
    end

    def validate_bundle!
      options = data["bundle"]
      unknown = options.keys - Plan::OPTIONS - Plan::WORDS
      problem("app.bundle does not know #{unknown.first.inspect} (it takes ignore:, without:, and the words that describe a runtime: #{Plan::WORDS.first(8).join(", ")}, …)") unless unknown.empty?
      (Plan::OPTIONS + Plan::LISTS).each do |key|
        value = options[key]
        next if value.nil? || %w[checks notes rules].include?(key)

        problem("app.bundle #{key}: must be a list of names, such as #{key == "ignore" ? '["docs", "*.psd"]' : '["development", "test"]'}") unless value.is_a?(Array) && value.all? { (_1.is_a?(String) || _1.is_a?(Symbol)) && !_1.to_s.strip.empty? && !_1.to_s.match?(/[\r\n\0|]/) }
      end
      Plan::TABLES.each { |key| problem("app.bundle #{key}: must be a table, such as { \"NAME\" => \"value\" }") unless options[key].nil? || options[key].is_a?(Hash) }
      if options.key?("runtime")
        problem("app.bundle runtime: must be the folder of the interpreter on this computer") unless options["runtime"].is_a?(String) && !options["runtime"].strip.empty?
      elsif !plan.known?
        problem("app.bundle does not recognise what runs this app. Describe it: app.bundle runtime: \"/folder/of/the/interpreter\", install: [...], env: {...} (README: Bundled apps)")
      end
      command = bundle_server
      problem("app.bundle needs app.server, the command that starts the app (for example \"bundle exec rackup -o 127.0.0.1 -p %{port}\")") if command.to_s.strip.empty?
      problem("app.server must be one line of text") if !command.is_a?(String) || command.match?(/[\r\n\0]/)
      if server
        # A command the developer wrote must say both; a default is known to.
        problem("app.server must say where the port goes, as %{port} (for example \"bundle exec rackup -o 127.0.0.1 -p %{port}\")") unless command.include?("%{port}")
        problem("app.server must listen on 127.0.0.1 only in a bundled app (for example \"bundle exec rackup -o 127.0.0.1 -p %{port}\")") unless command.match?(/127\.0\.0\.1|localhost/)
      end
      problem("app.setup must be one line of text, such as \"bin/rails db:prepare\"") if data["setup"] && (!data["setup"].is_a?(String) || data["setup"].strip.empty? || data["setup"].match?(/[\r\n\0]/))
      # What this kind of app must (or must not) say in its own files.
      plan.list("checks").each do |check|
        file = check["file"].to_s.gsub(/%\{(\w+)\}/) { plan.located[$1].to_s }
        text = plan.read(file)
        failed = if check["exists"] then text.nil?
                 elsif text.nil? || (check["if"] && !text.match?(Regexp.new(check["if"]))) then false
                 else (check["must"] && !text.match?(Regexp.new(check["must"]))) || (check["must_not"] && text.match?(Regexp.new(check["must_not"])))
                 end
        raise Error, check["say"].to_s.gsub(/%\{(\w+)\}/) { plan.located[$1].to_s } if failed
      end
    end

    def problem(message) = raise(Error, "#{CONFIG_PATH}: #{message}.")
    # "Blue Whale" → "blue-whale": the program and package name on Linux.
    def slug = name.downcase.gsub(/[^a-z0-9]+/, "-").gsub(/\A-|-\z/, "").then { _1.size < 2 ? "app-#{_1}" : _1 }

    def name       = data["name"] || Config.guess_name(root)
    def url        = data["url"]
    def version    = data["version"] || "1.0.0"
    def identifier = data["identifier"] || "com.example.#{name.downcase.gsub(/[^a-z0-9]+/, "")}"
    # The one PNG every system's icon is made from.
    def icon_path  = Config.existing(root, data["icon"], "public/icon.png", "public/apple-touch-icon.png")
    PERMISSIONS = %w[camera microphone location photos].freeze
    # What the page may ask the phone for: { "camera" => "the reason shown" }.
    def permissions = data["permissions"] || {}
    def icon_background = (data["icon_art"] || {})["background"]
    def icon_monochrome_path = Config.existing(root, (data["icon_art"] || {})["monochrome"])
    # The splash settings as a Hash ({} when there are none), or false for `app.splash false`.
    def splash = data["splash"] == false ? false : (data["splash"] || {})
    def splash_image_path = splash ? Config.existing(root, splash["image"]) : nil
    def splash_html_path = data["splash"].is_a?(Hash) ? Config.existing(root, data["splash"]["html"]) : nil

    # True when app.url points at this computer: fine while developing, an
    # error in something handed out.
    def local_url? = url.to_s.match?(%r{\Ahttps?://(localhost|127\.\d+\.\d+\.\d+|10\.0\.2\.2|\[::1\])([:/]|\z)})

    def self.existing(root, *candidates)
      candidates.compact.map { File.join(root, _1) }.find { File.file?(_1) }
    end

    # "module Alkimist" in config/application.rb, else the folder name.
    def self.guess_name(root)
      application = File.join(root, "config/application.rb")
      from_module = File.read(application)[/^module (\w+)/, 1] if File.exist?(application) && File.exist?(File.join(root, "bin/rails"))
      (from_module || File.basename(File.expand_path(root))).gsub(/([a-z])([A-Z])/, '\1 \2').tr("_-", "  ").split.map(&:capitalize).join(" ")
    end
  end
end
