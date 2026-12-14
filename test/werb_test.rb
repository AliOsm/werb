require "minitest/autorun"
require "tmpdir"
require "open3"
require "bundler"
require "fileutils"
require "zlib"
require "stringio"
require "rubygems/package"
require "werb"
require "werb/builder"
require "werb/cli"
require "werb/dex"
require "werb/apple"
require_relative "../shell/identity"

# Tests never sign with whatever Apple identity the computer running them has.
ENV["WERB_SIGN"] = "off"

class WerbTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  # The smallest valid PNG: one transparent pixel.
  PNG = "\x89PNG\r\n\x1A\n\0\0\0\rIHDR\0\0\0\x01\0\0\0\x01\b\x06\0\0\0\x1F\x15\xC4\x89\0\0\0\rIDATx\x9Cc\0\x01\0\0\x05\0\x01\r\n-\xB4\0\0\0\0IEND\xAEB`\x82".b

  def in_app(config: true)
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(%W[#{dir}/bin #{dir}/config #{dir}/public])
      File.write("#{dir}/bin/rails", "")
      File.write("#{dir}/config/application.rb", "module BlueWhale\nend\n")
      File.binwrite("#{dir}/public/icon.png", PNG)
      if config
        File.write("#{dir}/config/werb.rb", <<~RUBY)
          Werb.configure do |app|
            app.url = "https://app.example.com"
            app.icon = "public/icon.png"
            app.window width: 1000, height: 700
            app.splash background: "#000000", text: "Starting"
          end
        RUBY
      end
      Dir.chdir(dir) { yield dir }
    end
  end

  def test_settings_are_written_one_per_line
    conf = Werb.conf("name" => "Demo", "window" => { "width" => 900 }, "splash" => false, "icon" => nil)
    assert_equal "name=Demo\nwindow.width=900\nsplash=off\n", conf
  end

  def test_config_is_loaded_with_defaults
    in_app do |dir|
      config = Werb::Config.load(dir)
      assert_equal "Blue Whale", config.name
      assert_equal "https://app.example.com", config.url
      assert_equal "com.example.bluewhale", config.identifier
      assert_equal "1.0.0", config.version
      assert_includes config.to_conf, "window.width=1000"
      assert_includes config.to_conf, "splash.text=Starting"
    end
  end

  def test_window_minimums
    in_app do |dir|
      config = configure(dir, "app.window width: 600, height: 750, min_width: 800, min_height: 500")
      app = Werb::Builder.new(config, platform: "linux-x86_64").build[:app]
      identity = Identity.new(app, File.join(app, "desktop.conf"), "Example")
      assert_equal [800, 500], [identity.min_width, identity.min_height]
      assert_equal [800, 750], [identity.width, identity.height]
    end
  end

  def test_window_minimums_are_independent_and_optional
    in_app do |dir|
      %w[min_width min_height].each do |key|
        config = configure(dir, "app.window #{key}: 1200")
        File.write("desktop.conf", config.to_conf)
        identity = Identity.new(dir, "desktop.conf", "Example")
        assert_equal key == "min_width" ? [1200, 760] : [1100, 1200], [identity.width, identity.height]
      end

      defaults = Identity.new(dir, "missing.conf", "Example")
      assert_equal [0, 0], [defaults.min_width, defaults.min_height]
      assert_equal [1100, 760], [defaults.width, defaults.height]
    end
  end

  def test_missing_config_is_explained
    in_app(config: false) do |dir|
      error = assert_raises(Werb::Error) { Werb::Config.load(dir) }
      assert_match(/werb init/, error.message)
    end
  end

  def test_init_writes_a_config_that_loads
    in_app(config: false) do |dir|
      capture_io { Werb::CLI.new.run(%w[init --url https://x.example.com]) }
      config = Werb::Config.load(dir)
      assert_equal "https://x.example.com", config.url
      assert_equal "Blue Whale", config.name
      assert config.icon_path
    end
  end

  def test_targets
    assert_equal ["windows-x86_64"], Werb.resolve_targets(["windows"])
    assert_equal ["linux-arm64"], Werb.resolve_targets(["linux-arm64"])
    assert_equal Werb.available_platforms & Werb::DESKTOP_PLATFORMS, Werb.resolve_targets(["all"])
    assert_raises(Werb::Error) { Werb.resolve_targets(["amiga"]) }
  end

  def test_build_needs_an_address
    in_app do |dir|
      File.write("config/werb.rb", "Werb.configure { |app| app.name = 'X' }\n")
      error = assert_raises(Werb::Error) { builder(dir, "linux-x86_64").build }
      assert_match(/app\.url/, error.message)
    end
  end

  def builder(dir, platform, formats = nil)
    Werb::Builder.new(Werb::Config.load(dir), platform: platform, formats: formats)
  end

  def test_build_assembles_the_app_without_packaging_it
    in_app do |dir|
      result = builder(dir, "windows-x86_64").build
      assert_equal [:app], result.keys
      assert_equal %w[Blue\ Whale.exe WebView2Loader.dll desktop.conf icon.ico icon.png], Dir.children("build/windows-x86_64/Blue Whale").sort
      assert_includes File.read("#{result[:app]}/desktop.conf"), "url=https://app.example.com"
      refute File.exist?("dist")
    end
  end

  def test_windows_setup_program_carries_every_file
    in_app do |dir|
      setup = builder(dir, "windows-x86_64", []).build[:setup]
      assert_equal "dist/Blue Whale-1.0.0-windows-x86_64-setup.exe", setup.delete_prefix("#{File.realpath(dir)}/")
      bytes = File.binread(setup)
      list = bytes.byteslice(-4096, 4096).delete("\0").force_encoding("utf-8")
      assert list.start_with?("WERB-SETUP 1\nname=Blue Whale\nversion=1.0.0\n")
      files = list.scan(/^file=(.+)\|(\d+)\|(\d+)$/)
      assert_equal "Blue Whale.exe", files.first[0]
      assert_equal "0", files.first[1]
      assert_equal 5, files.size
      files.each do |name, start, size|
        assert_equal File.binread("build/windows-x86_64/Blue Whale/#{name}"), bytes.byteslice(start.to_i, size.to_i), name
      end
    end
  end

  def test_windows_zip
    in_app do |dir|
      assert_equal "PK".b, File.binread(builder(dir, "windows-x86_64", ["zip"]).build[:zip], 2)
    end
  end

  def test_linux_deb_tar_and_zip
    { "linux-x86_64" => "amd64", "linux-arm64" => "arm64" }.each do |platform, architecture|
      in_app do |dir|
        result = builder(dir, platform, %w[deb tar zip]).build
        assert_equal %w[blue-whale blue-whale.desktop desktop.conf icon.png], Dir.children(result[:app]).sort
        assert File.executable?("#{result[:app]}/blue-whale") unless Gem.win_platform?
        names = Zlib::GzipReader.open(result[:tar]) { |gz| Gem::Package::TarReader.new(gz).map(&:full_name) }
        assert_includes names, "blue-whale/blue-whale"
        assert_equal "PK".b, File.binread(result[:zip], 2)

        assert_equal "blue-whale_1.0.0_#{architecture}.deb", File.basename(result[:deb])
        deb = File.binread(result[:deb])
        assert deb.start_with?("!<arch>\ndebian-binary   ")
        parts = deb_parts(deb)
        assert_equal %w[debian-binary control.tar.gz data.tar.gz], parts.keys
        control = untar(parts["control.tar.gz"])["./control"]
        assert_includes control, "Package: blue-whale\nVersion: 1.0.0\n"
        assert_includes control, "Architecture: #{architecture}\n"
        assert_includes control, "Depends: libgtk-3-0, libwebkit2gtk-4.1-0\n"
        installed = untar(parts["data.tar.gz"])
        assert_equal File.binread("#{result[:app]}/blue-whale"), installed["./opt/blue-whale/blue-whale"]
        assert_includes installed["./usr/share/applications/blue-whale.desktop"], "Exec=/opt/blue-whale/blue-whale"
        assert installed.key?("./usr/share/pixmaps/blue-whale.png")
      end
    end
  end

  def deb_parts(deb)
    parts, at = {}, 8
    while at < deb.bytesize
      name, size = deb.byteslice(at, 16).strip, deb.byteslice(at + 48, 10).to_i
      parts[name] = deb.byteslice(at + 60, size)
      at += 60 + size + (size.odd? ? 1 : 0)
    end
    parts
  end

  def untar(gz)
    Gem::Package::TarReader.new(Zlib::GzipReader.new(StringIO.new(gz))).to_h { [_1.full_name, _1.read] }
  end

  def test_macos_app_and_packages
    in_app do |dir|
      mac = RbConfig::CONFIG["host_os"].include?("darwin")
      result = builder(dir, "macos-arm64", mac ? %w[dmg zip] : %w[zip]).build
      assert File.file?("#{result[:app]}/Contents/MacOS/BlueWhale")
      assert_includes File.read("#{result[:app]}/Contents/Info.plist"), "com.example.bluewhale"
      assert_includes File.read("#{result[:app]}/Contents/Info.plist"), "<key>MallocSpaceEfficient</key><string>1</string>"
      assert_includes File.read("#{result[:app]}/Contents/Resources/desktop.conf"), "name=Blue Whale"
      assert_equal "PK".b, File.binread(result[:zip], 2)
      assert_operator File.size(result[:dmg]), :>, 100_000 if mac
      error = assert_raises(Werb::Error) { builder(dir, "macos-arm64", ["deb"]) }
      assert_match(/cannot be built as deb/, error.message)
    end
  end

  def test_commands
    in_app do
      out, = capture_io { Werb::CLI.new.run(%w[dist linux-x86_64 --tarz]) }
      assert_match(/Packaged Blue Whale 1\.0\.0 for linux-x86_64/, out)
      assert File.exist?("dist/blue-whale-1.0.0-linux-x86_64.tar.gz")
      out, = capture_io { Werb::CLI.new.run(%w[build windows]) }
      assert_match(/Built Blue Whale/, out)
      assert_raises(Werb::Error) { Werb::CLI.new.run(%w[build linux --deb]) }
      assert_raises(Werb::Error) { Werb::CLI.new.run(%w[dist linux --dmg]) }
    end
  end

  def configure(dir, body)
    File.write("#{dir}/config/werb.rb", "Werb.configure do |app|\n  app.url = \"https://app.example.com\"\n#{body}\nend\n")
    Werb::Config.load(dir)
  end

  def test_mistakes_in_the_config_are_named
    in_app do |dir|
      { 'app.version = "2"' => /app\.version must be three numbers/,
        'app.identifier = "bluewhale"' => /app\.identifier must look like/,
        'app.window min_width: 0' => /app\.window min_width: must be a positive integer/,
        'app.window min_height: -1' => /app\.window min_height: must be a positive integer/,
        'app.window min_width: 12.5' => /app\.window min_width: must be a positive integer/,
        'app.url = "app.example.com"' => /app\.url must start with/,
        'app.homepage = "example.com"' => /app\.homepage must start with/,
        'app.icon = "public/missing.png"' => /app\.icon was not found/,
        'app.icon = "config/application.rb"' => /app\.icon must be a PNG/,
        'app.icon windows: "public/icon.png"' => /app\.icon windows: must be a \.ico/,
        'app.icon amiga: "public/icon.png"' => /does not know the system/,
        'app.categories "Not A Category"' => /app\.categories must be plain names/,
        "app.description = \"two\\nlines\"" => /app\.description must be one line/ }.each do |line, message|
        error = assert_raises(Werb::Error, line) { configure(dir, "  #{line}").validate! }
        assert_match(message, error.message)
        assert_match(/\Awerb\.rb: /, error.message)
      end
    end
  end

  def test_package_details_and_own_icons
    in_app do |dir|
      File.binwrite("public/own.ico", "\0\0\1\0own".b)
      File.binwrite("public/own.icns", "icnsown".b)
      config = configure(dir, <<~RUBY)
        app.publisher = "Whale Ltd"
        app.email = "sea@example.com"
        app.license = "MIT"
        app.homepage = "https://whale.example.com"
        app.categories "Office", "Network"
        app.icon = "public/icon.png"
        app.icon windows: "public/own.ico", macos: "public/own.icns"
      RUBY
      assert_equal "Whale Ltd <sea@example.com>", config.maintainer
      windows = Werb::Builder.new(config, platform: "windows-x86_64", formats: []).build
      assert_equal "\0\0\1\0own".b, File.binread("#{windows[:app]}/icon.ico")
      assert_includes File.binread(windows[:setup]).byteslice(-4096, 4096), "publisher=Whale Ltd\n"
      mac = Werb::Builder.new(config, platform: "macos-arm64").build
      assert_equal "icnsown".b, File.binread("#{mac[:app]}/Contents/Resources/AppIcon.icns")
      linux = Werb::Builder.new(config, platform: "linux-x86_64", formats: ["deb"]).build
      assert_includes File.read("#{linux[:app]}/blue-whale.desktop"), "Categories=Office;Network;"
      control = untar(deb_parts(File.binread(linux[:deb]))["control.tar.gz"])["./control"]
      assert_includes control, "Maintainer: Whale Ltd <sea@example.com>\n"
      assert_includes control, "Homepage: https://whale.example.com\n"
      # The shell is not told what it has no use for.
      refute_includes File.read("#{linux[:app]}/desktop.conf"), "Whale Ltd"
    end
  end

  def test_the_same_input_gives_the_same_packages
    in_app do |dir|
      first = builder(dir, "linux-x86_64", %w[deb tar zip]).build.slice(:deb, :tar, :zip).transform_values { File.binread(_1) }
      sleep 2.1
      FileUtils.touch(Dir["#{dir}/**/*"])
      again = builder(dir, "linux-x86_64", %w[deb tar zip]).build.slice(:deb, :tar, :zip).transform_values { File.binread(_1) }
      assert_equal first.keys, again.keys
      first.each_key { |kind| assert first[kind] == again[kind], "#{kind} differs between two builds" }
    end
  end

  def test_rpm
    in_app do |dir|
      unless ENV["PATH"].split(File::PATH_SEPARATOR).any? { File.executable?(File.join(_1, "rpmbuild")) }
        error = assert_raises(Werb::Error) { builder(dir, "linux-x86_64", ["rpm"]).build }
        assert_match(/needs rpmbuild/, error.message)
        return
      end
      rpm = builder(dir, "linux-x86_64", ["rpm"]).build[:rpm]
      assert_equal "blue-whale-1.0.0-1.x86_64.rpm", File.basename(rpm)
      assert_equal "\xED\xAB\xEE\xDB".b, File.binread(rpm, 4)
    end
  end

  def test_new_creates_an_app_that_is_ready_to_package
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        out, = capture_io { Werb::CLI.new.run(%w[new sea_otter]) }
        assert_match(/werb dev/, out)
        assert_equal %w[.gitignore Gemfile app.rb config.ru public views werb.rb], Dir.children("sea_otter").sort
        assert_equal [256, 256], Werb::Archive.png_size(File.binread("sea_otter/public/icon.png"))
        config = Werb::Config.load("sea_otter")
        assert_equal "Sea Otter", config.name
        assert_equal "bundle exec rackup -o 127.0.0.1 -p %{port}", config.server
        assert_raises(Werb::Error) { Werb::CLI.new.run(%w[new sea_otter]) }
        # Once it has an address it packages, icon and all.
        File.write("sea_otter/werb.rb", File.read("sea_otter/werb.rb").sub('app.url = ""', 'app.url = "https://otter.example.com"'))
        Dir.chdir("sea_otter") { capture_io { Werb::CLI.new.run(%w[dist linux-x86_64 --deb]) } }
        assert File.exist?("sea_otter/dist/sea-otter_1.0.0_amd64.deb")
        refute_includes File.read("sea_otter/build/linux-x86_64/sea-otter/desktop.conf"), "rackup"
      end
    end
  end

  def test_init_knows_rails_sinatra_and_rack
    { { "bin/rails" => "", "config/application.rb" => "module BlueWhale\nend\n" } => ["config/werb.rb", "Rails", nil],
      { "config.ru" => "run App", "Gemfile" => "gem \"sinatra\"" } => ["werb.rb", "Sinatra", "bundle exec rackup -o 127.0.0.1 -p %{port}"],
      { "config.ru" => "run App" } => ["werb.rb", "Rack", "bundle exec rackup -o 127.0.0.1 -p %{port}"],
      { "app.rb" => "", "Gemfile" => "gem 'sinatra'" } => ["werb.rb", "Sinatra", "bundle exec ruby app.rb -o 127.0.0.1 -p %{port}"],
      { "hello.rb" => "" } => ["werb.rb", "Ruby", nil] }.each do |files, (path, framework, server)|
      Dir.mktmpdir do |dir|
        app = File.join(dir, "blue_whale")
        files.each { |name, body| FileUtils.mkdir_p(File.dirname("#{app}/#{name}")) && File.write("#{app}/#{name}", body) }
        Dir.chdir(app) do
          out, = capture_io { Werb::CLI.new.run(%w[init --url https://x.example.com]) }
          assert_match(/Wrote #{Regexp.escape(path)} for “Blue Whale” \(#{framework == "Ruby" ? "web" : framework} app\)/, out)
          config = Werb::Config.load(app)
          assert_equal "Blue Whale", config.name
          server ? assert_equal(server, config.server) : assert_nil(config.server)
          assert config.validate!
          assert_raises(Werb::Error) { Werb::CLI.new.run(%w[init]) }
        end
      end
    end
  end

  def test_configure_reports_readiness
    in_app do
      out, = capture_io { Werb::CLI.new.run(%w[configure --check]) }
      assert_match(/#{Werb.platform}\s+ready: shipped with the gem/, out)
      assert_match(/Windows setup\s+ready: made by werb itself/, out)
      assert_match(%r{config/werb\.rb  ready: Blue Whale 1\.0\.0}, out)
      assert_match(/This computer is ready/, out)
      File.write("config/werb.rb", "Werb.configure { |app| app.url = \"https://x.example.com\"; app.version = \"1\" }\n")
      out, = capture_io { Werb::CLI.new.run(%w[configure --check]) }
      assert_match(/needs attention: werb\.rb: app\.version must be three numbers/, out)
    end
  end

  def test_a_runtime_compiled_here_fills_in_for_a_missing_one
    Dir.mktmpdir do |dir|
      old_home, old_shells = ENV["WERB_HOME"], ENV["WERB_SHELLS"]
      ENV["WERB_HOME"], ENV["WERB_SHELLS"] = "#{dir}/home", "#{dir}/none"
      refute File.file?(Werb.shell_path("linux-x86_64"))
      FileUtils.mkdir_p("#{dir}/home/shells/linux-x86_64")
      File.write("#{dir}/home/shells/linux-x86_64/werb", "x")
      assert_equal "#{dir}/home/shells/linux-x86_64/werb", Werb.shell_path("linux-x86_64")
    ensure
      ENV["WERB_HOME"], ENV["WERB_SHELLS"] = old_home, old_shells
    end
  end

  def test_shells_are_programs_for_their_systems
    starts = { "macos" => "\xCF\xFA\xED\xFE".b, "linux" => "\x7FELF".b, "windows" => "MZ".b, "ios" => "\xCF\xFA\xED\xFE".b, "android" => "\x7FELF".b }
    refute_empty Werb.available_platforms
    Werb.available_platforms.each do |platform|
      start = starts.fetch(platform.split("-").first)
      assert_equal start, File.binread(Werb.shell_path(platform), start.bytesize), platform
      assert_operator File.size(Werb.shell_path(platform)), :<, 700_000, "#{platform} shell grew past 700 KB"
    end
  end

  def test_mobile_targets
    assert_equal ["ios-arm64"], Werb.resolve_targets(["ios"])
    assert_equal ["ios-simulator-arm64"], Werb.resolve_targets(["ios-simulator"])
    assert_equal ["android-arm64"], Werb.resolve_targets(["android"])
    assert_empty Werb.resolve_targets(["all"]).select { Werb.mobile?(_1) }, "`all` means every desktop system"
  end

  def test_mobile_settings
    in_app do |dir|
      config = configure(dir, %(  app.mobile orientation: :portrait, status_bar: :light, background: "#0b1020", edge_to_edge: true))
      assert config.validate!
      assert_includes config.to_conf, "mobile.status_bar=light\n"
      assert_includes config.to_conf, "mobile.edge_to_edge=true\n"
      # Pull to refresh is asked for; the spinner while a page loads is there unless turned off.
      refute_includes config.to_conf, "mobile.loading"
      refute_includes config.to_conf, "mobile.pull_to_refresh"
      config = configure(dir, %(  app.mobile pull_to_refresh: true, loading: false))
      assert config.validate!
      assert_includes config.to_conf, "mobile.pull_to_refresh=true\n"
      assert_includes config.to_conf, "mobile.loading=off\n"
      { %(app.mobile orientation: :sideways) => /orientation: must be :portrait, :landscape, :all/,
        %(app.mobile status_bar: "pink") => /status_bar: must be/,
        %(app.mobile background: "navy") => /background: must be a colour/,
        %(app.mobile colour: "navy") => /does not know colour: \(it knows .*pull_to_refresh, loading, build\)/,
        %(app.mobile loading: "slow") => /loading: must be true or false/,
        %(app.mobile pull_to_refresh: 1) => /pull_to_refresh: must be true or false/,
        %(app.icon ios: "public/missing.png") => /app.icon ios: was not found/ }.each do |line, message|
        error = assert_raises(Werb::Error) { configure(dir, "  #{line}").validate! }
        assert_match message, error.message
      end
    end
  end

  def test_property_lists_are_written_in_ruby
    plist = Werb::IOS.plist("Name" => "A & B", "Families" => [1, 2], "Phone" => true, "Scene" => { "Class" => "RubySceneDelegate" })
    assert_includes plist, "<key>Name</key>\n  <string>A &amp; B</string>"
    assert_includes plist, "<array>\n    <integer>1</integer>\n    <integer>2</integer>\n  </array>"
    assert_includes plist, "<key>Phone</key>\n  <true/>"
    assert_includes plist, "<key>Class</key>\n    <string>RubySceneDelegate</string>"
    if RUBY_PLATFORM.include?("darwin")
      Dir.mktmpdir do |dir|
        File.write("#{dir}/Info.plist", plist)
        assert system("plutil", "-lint", "#{dir}/Info.plist", out: File::NULL), "macOS does not accept the property list"
      end
    end
  end

  # A phone app's icon must be large enough for a phone: a plain red square of 512 pixels.
  def phone_icon(path = "public/icon.png") = File.binwrite(path, Werb::Image.solid(512, 512, "#cc2233").to_png)

  def plist(path) = JSON.parse(IO.popen(["plutil", "-convert", "json", "-o", "-", path], &:read))

  def test_ios_app
    skip "an iOS app is assembled on a Mac" unless RUBY_PLATFORM.include?("darwin")
    in_app do |dir|
      phone_icon
      configure(dir, %(  app.icon = "public/icon.png"\n  app.version = "2.3.4"\n  app.mobile orientation: :portrait, status_bar: :light, build: 56\n  app.splash background: "#0b1020"\n  app.permissions camera: "To scan receipts"))
      app = builder(dir, "ios-simulator-arm64").build[:app]
      assert_equal "\xCF\xFA\xED\xFE".b, File.binread("#{app}/BlueWhale", 4)
      conf = File.read("#{app}/werb.conf")
      assert_includes conf, "url=https://app.example.com\n"
      assert_includes conf, "mobile.status_bar=light\n"
      assert_includes conf, "icon=icon.png\n"
      refute_includes conf, "window."
      refute_includes conf, "splash.system", "a colour was chosen: the splash page must paint it"
      info = plist("#{app}/Info.plist")
      assert_equal "com.example.bluewhale", info["CFBundleIdentifier"]
      assert_equal "BlueWhale", info["CFBundleExecutable"]
      assert_equal ["2.3.4", "56"], info.values_at("CFBundleShortVersionString", "CFBundleVersion")
      assert_equal ["To scan receipts", nil], info.values_at("NSCameraUsageDescription", "NSMicrophoneUsageDescription")
      assert_equal %w[UIInterfaceOrientationPortrait], info["UISupportedInterfaceOrientations"]
      assert_equal "RubySceneDelegate", info.dig("UIApplicationSceneManifest", "UISceneConfigurations", "UIWindowSceneSessionRoleApplication", 0, "UISceneDelegateClassName")
      assert_equal ["iPhoneSimulator"], info["CFBundleSupportedPlatforms"]
      refute info.key?("NSAppTransportSecurity"), "https needs no exception"
      assert system("codesign", "--verify", app, err: File::NULL), "the Simulator app is not signed"

      # Every size of the icon, made in Ruby, opaque, at exactly its size.
      { "AppIcon20x20@2x" => 40, "AppIcon20x20@3x" => 60, "AppIcon29x29@2x" => 58, "AppIcon29x29@3x" => 87, "AppIcon40x40@2x" => 80, "AppIcon40x40@3x" => 120,
        "AppIcon60x60@2x" => 120, "AppIcon60x60@3x" => 180, "AppIcon76x76@2x~ipad" => 152, "AppIcon83.5x83.5@2x~ipad" => 167 }.each do |name, size|
        png = File.binread("#{app}/#{name}.png")
        assert_equal [size, size], Werb::Archive.png_size(png), name
        assert_equal 2, png.getbyte(25), "#{name} must have no alpha channel"
      end
      assert_equal %w[AppIcon20x20 AppIcon29x29 AppIcon40x40 AppIcon60x60], info.dig("CFBundleIcons", "CFBundlePrimaryIcon", "CFBundleIconFiles")
      assert_includes info.dig("CFBundleIcons~ipad", "CFBundlePrimaryIcon", "CFBundleIconFiles"), "AppIcon83.5x83.5"
      # The launch screen: the splash colour everywhere, with the icon in its middle.
      assert_equal({ "UIImageName" => "WerbLaunch" }, info["UILaunchScreen"])
      launch = Werb::Image.read(File.binread("#{app}/WerbLaunch@2x.png"))
      assert_equal [2732, 2732], [launch.width, launch.height]
      assert_equal ["#0b1020", 255], launch.at(0, 0)
      assert_equal ["#cc2233", 255], launch.at(1366, 1366)

      # With Xcode the icon is also there in the form the App Store asks for; without it, not.
      assert_equal Werb::IOS.actool?, File.exist?("#{app}/Assets.car")
      ENV["WERB_NO_ACTOOL"] = "1"
      plain = builder(dir, "ios-simulator-arm64").build[:app]
      assert File.exist?("#{plain}/AppIcon60x60@2x.png")
      refute File.exist?("#{plain}/Assets.car")
      refute plist("#{plain}/Info.plist").dig("CFBundleIcons", "CFBundlePrimaryIcon").key?("CFBundleIconName")
      ENV.delete("WERB_NO_ACTOOL")

      # werb's own colours: the icon alone on the system's background, and a splash page that lets it through.
      configure(dir, %(  app.icon = "public/icon.png"))
      app = builder(dir, "ios-simulator-arm64").build[:app]
      assert_equal [192, 192], Werb::Archive.png_size(File.binread("#{app}/WerbLaunch@2x.png"))
      assert_includes File.read("#{app}/werb.conf"), "splash.system=on\n"
      configure(dir, %(  app.icon = "public/icon.png"\n  app.splash false))
      app = builder(dir, "ios-simulator-arm64").build[:app]
      assert_equal({}, plist("#{app}/Info.plist")["UILaunchScreen"])
      refute File.exist?("#{app}/WerbLaunch@2x.png")
    ensure
      ENV.delete("WERB_NO_ACTOOL")
    end
  end

  def test_ios_release
    skip "an iOS app is assembled on a Mac" unless RUBY_PLATFORM.include?("darwin")
    in_app do |dir|
      phone_icon
      # A development build for iPhones is assembled unsigned, and says so.
      configure(dir, %(  app.icon = "public/icon.png"))
      phone = builder(dir, "ios-arm64")
      assert_equal ["iPhoneOS"], plist("#{phone.build[:app]}/Info.plist")["CFBundleSupportedPlatforms"]
      assert_match(/not signed/, phone.note)

      # The release: an .ipa holding Payload/<Name>.app. Without an identity it is unsigned, and named so.
      ipa = builder(dir, "ios-arm64", []).build[:ipa]
      assert_equal "dist/Blue Whale-1.0.0-ios-unsigned.ipa", ipa.delete_prefix("#{File.realpath(dir)}/")
      names = IO.popen(["unzip", "-Z1", ipa], &:read).lines(chomp: true)
      assert_includes names, "Payload/Blue Whale.app/Info.plist"
      assert_includes names, "Payload/Blue Whale.app/BlueWhale"
      assert_empty names.grep(%r{/\._|__MACOSX}), "no Finder leftovers belong in an .ipa"
      refute_includes names, "Payload/Blue Whale.app/_CodeSignature/CodeResources"

      # Signing itself, proven with the identity that needs no account ("-", ad hoc).
      configure(dir, %(  app.icon = "public/icon.png"\n  app.ios identity: "-"))
      signed = builder(dir, "ios-arm64", %w[ipa zip]).build
      assert_equal "dist/Blue Whale-1.0.0-ios.ipa", signed[:ipa].delete_prefix("#{File.realpath(dir)}/")
      assert File.exist?(signed[:zip])
      assert system("codesign", "--verify", "--strict", signed[:app], err: File::NULL), "the signature does not verify"
      assert_includes IO.popen(["unzip", "-Z1", signed[:ipa]], &:read), "Payload/Blue Whale.app/_CodeSignature/CodeResources"

      # A real identity needs its provisioning profile beside it.
      configure(dir, %(  app.icon = "public/icon.png"\n  app.ios identity: "Apple Distribution: Nobody (XXXXXXXXXX)"))
      assert_match(/needs profile:/, assert_raises(Werb::Error) { builder(dir, "ios-arm64", []).build }.message)
      configure(dir, %(  app.icon = "public/icon.png"\n  app.ios identity: "Apple Distribution: Nobody (XXXXXXXXXX)", profile: "missing.mobileprovision"))
      assert_match(/profile was not found/, assert_raises(Werb::Error) { builder(dir, "ios-arm64", []).build }.message)

      # The Simulator takes a zipped .app, never an .ipa.
      configure(dir, %(  app.icon = "public/icon.png"))
      zip = builder(dir, "ios-simulator-arm64", []).build[:zip]
      assert_equal "dist/Blue Whale-1.0.0-ios-simulator.zip", zip.delete_prefix("#{File.realpath(dir)}/")
      assert_match(/An \.ipa is for iPhones/, assert_raises(Werb::Error) { builder(dir, "ios-simulator-arm64", ["ipa"]).build }.message)
      assert_raises(Werb::Error) { Werb::CLI.new.run(%w[dist ios --dmg]) }

      # A development build may talk to a server on this computer; a release may not even name one.
      File.write("#{dir}/config/werb.rb", %(Werb.configure do |app|\n  app.url = "http://127.0.0.1:3000"\nend\n))
      local = Werb::Config.load(dir)
      assert plist("#{Werb::IOS.new(local, platform: "ios-simulator-arm64", output: "#{dir}/build/sim", dist: "#{dir}/dist").build[:app]}/Info.plist").dig("NSAppTransportSecurity", "NSAllowsLocalNetworking")
      assert_match(/address on this computer/, assert_raises(Werb::Error) { builder(dir, "ios-arm64", []).build }.message)
    end
  end

  def test_images_are_read_resized_and_written_in_ruby
    icon = Werb::Image.read(Werb::Archive.sample_icon(256))
    assert_equal [256, 256], [icon.width, icon.height]
    assert_equal ["#000000", 0], icon.at(0, 0), "the corner of the sample icon is see-through"
    assert_equal 255, icon.at(128, 128).last
    refute icon.opaque?

    # A flat colour stays that colour at any size, up or down.
    flat = Werb::Image.solid(100, 100, "#336699")
    [10, 37, 50, 64, 250].each do |size|
      small = flat.resize(size)
      assert_equal [size, size], [small.width, small.height]
      assert_equal [["#336699", 255]] * 3, [small.at(0, 0), small.at(size / 2, size / 2), small.at(size - 1, size - 1)], "at #{size}"
    end

    # Transparent pixels lend no colour: half red, half nothing, is red at half strength, not dark red.
    half = Werb::Image.new(2, 1, [204, 34, 51, 255, 0, 255, 0, 0].pack("C*")).resize(1, 1)
    assert_equal ["#cc2233", 128], half.at(0, 0)
    odd = Werb::Image.new(3, 3, ([204, 34, 51, 255] * 6 + [0, 255, 0, 0] * 3).pack("C*")).resize(2, 2) # not a whole halving
    assert_equal "#cc2233", odd.at(0, 0).first
    assert_equal "#cc2233", odd.at(1, 1).first
    assert_operator odd.at(1, 1).last, :<, odd.at(0, 0).last

    # Written and read back, with and without alpha; other kinds of PNG are read too.
    assert_equal icon.pixels, Werb::Image.read(icon.to_png).pixels
    over = icon.over("#0b1020")
    assert over.opaque?
    assert_equal ["#0b1020", 255], Werb::Image.read(over.to_png(alpha: false)).at(0, 0)
    assert_equal ["#000000", 0], Werb::Image.read(PNG).at(0, 0) # one pixel, read by the same reader
    chunk = ->(type, data) { [data.bytesize].pack("N") + type + data + [Zlib.crc32(type + data)].pack("N") }
    palette = Werb::Image::SIGNATURE + chunk.call("IHDR", [2, 1, 8, 3, 0, 0, 0].pack("NNC5")) + chunk.call("PLTE", [255, 0, 0, 0, 0, 255].pack("C*")) +
              chunk.call("tRNS", [255, 128].pack("C*")) + chunk.call("IDAT", Zlib::Deflate.deflate("\0\0\1".b)) + chunk.call("IEND", "")
    assert_equal [["#ff0000", 255], ["#0000ff", 128]], [Werb::Image.read(palette).at(0, 0), Werb::Image.read(palette).at(1, 0)]
    filtered = Werb::Image::SIGNATURE + chunk.call("IHDR", [2, 2, 8, 2, 0, 0, 0].pack("NNC5")) +
               chunk.call("IDAT", Zlib::Deflate.deflate([1, 10, 20, 30, 1, 1, 1, 2, 0, 0, 0, 5, 5, 5].pack("C*"))) + chunk.call("IEND", "") # filters "sub" and "up"
    picture = Werb::Image.read(filtered)
    assert_equal [["#0a141e", 255], ["#0b151f", 255], ["#0a141e", 255], ["#101a24", 255]], [picture.at(0, 0), picture.at(1, 0), picture.at(0, 1), picture.at(1, 1)]

    # In the middle of a larger image; rounded corners; a one-colour shape.
    padded = flat.resize(10).centered_on(30)
    assert_equal [["#000000", 0], ["#336699", 255]], [padded.at(0, 0), padded.at(15, 15)]
    assert_equal ["#101114", 255], flat.resize(10).centered_on(30, color: "#101114").at(29, 29)
    round = flat.rounded
    assert_equal [0, 255], [round.at(0, 0).last, round.at(50, 50).last]
    assert_equal ["#ffffff", 255], flat.silhouette.at(3, 3)
  end

  def test_phone_icons_must_be_square_and_large_enough
    in_app do |dir|
      ENV["WERB_HOME"] = "#{dir}/home"
      configure(dir, %(  app.icon = "public/icon.png")) # the one-pixel icon of these tests
      assert_match(/app\.icon must be at least 512 pixels wide for a phone app.*public\/icon\.png is 1/, assert_raises(Werb::Error) { builder(dir, "android-arm64").build }.message)
      File.binwrite("public/icon.png", Werb::Image.solid(600, 512, "#cc2233").to_png)
      assert_match(/app\.icon must be square.*600 by 512/, assert_raises(Werb::Error) { builder(dir, "android-arm64").build }.message)
      File.binwrite("public/icon.png", "\x89PNG\r\n\x1a\nnot really".b)
      assert_match(/could not be read as a PNG/, assert_raises(Werb::Error) { builder(dir, "android-arm64").build }.message)
      phone_icon
      { %(app.icon "public/icon.png", background: "navy") => /app\.icon background: must be a colour/,
        %(app.icon "public/icon.png", monochrome: "missing.png") => /monochrome: was not found/,
        %(app.splash image: "missing.png") => /app\.splash image: was not found/,
        %(app.splash dark: "black") => /app\.splash dark: must be colours/,
        %(app.permissions contacts: "x") => /app\.permissions does not know contacts/,
        %(app.permissions camera: "") => /camera: needs the reason/,
        %(app.splash dark: { background: "black" }) => /app\.splash colours must look like/ }.each do |line, message|
        assert_match message, assert_raises(Werb::Error) { configure(dir, "  #{line}").validate! }.message
      end
      assert configure(dir, %(  app.icon "public/icon.png", background: "#0b1020"\n  app.splash background: "#ffffff", dark: { background: "#000000", color: "#eeeeee" })).validate!
      assert_includes Werb::Config.load(dir).to_conf, "splash.dark.background=#000000\n"
    ensure
      ENV.delete("WERB_HOME")
    end
  end

  # The files of an .apk, by name: [bytes, offset of the bytes in the .apk, stored?].
  def apk_files(apk)
    ending = apk.rindex("PK\x05\x06".b)
    count, _, start = apk.byteslice(ending + 10, 10).unpack("vVV")
    position, files = start, {}
    count.times do
      method, packed, name_size, extra_size, comment_size, offset = apk.byteslice(position + 10, 2).unpack1("v"), apk.byteslice(position + 20, 4).unpack1("V"),
        *apk.byteslice(position + 28, 6).unpack("vvv"), apk.byteslice(position + 42, 4).unpack1("V")
      name = apk.byteslice(position + 46, name_size)
      local_name, local_extra = apk.byteslice(offset + 26, 4).unpack("vv")
      data_at = offset + 30 + local_name + local_extra
      data = apk.byteslice(data_at, packed)
      files[name] = [method == 8 ? Zlib::Inflate.new(-Zlib::MAX_WBITS).inflate(data) : data, data_at, method.zero?]
      position += 46 + name_size + extra_size + comment_size
    end
    [files, start]
  end

  # Checks the signature the way Android does, and answers the certificate that made it.
  def apk_signer(apk)
    _, central_at = apk_files(apk)
    assert_equal "APK Sig Block 42", apk.byteslice(central_at - 16, 16)
    size = apk.byteslice(central_at - 24, 8).unpack1("Q<")
    block_at = central_at - size - 8
    pair = apk.byteslice(block_at + 8, size - 24)
    assert_equal 0x7109871a, pair.byteslice(8, 4).unpack1("V")
    read = lambda do |bytes, at|
      length = bytes.byteslice(at, 4).unpack1("V")
      [bytes.byteslice(at + 4, length), at + 4 + length]
    end
    signers, = read.call(pair, 12)
    signer, = read.call(signers, 0)
    signed, at = read.call(signer, 0)
    signatures, at = read.call(signer, at)
    public_key, = read.call(signer, at)
    signature, = read.call(read.call(signatures, 0).first, 4)
    digests, at = read.call(signed, 0)
    certificates, = read.call(signed, at)
    digest, = read.call(read.call(digests, 0).first, 4)
    certificate = OpenSSL::X509::Certificate.new(read.call(certificates, 0).first)
    assert_equal certificate.public_key.public_to_der, public_key
    assert certificate.public_key.verify(OpenSSL::Digest.new("SHA256"), signature, signed), "the signature does not match"
    ending = apk.byteslice(apk.rindex("PK\x05\x06".b)..)
    ending[16, 4] = [block_at].pack("V")
    assert_equal Werb::Android.content_digest([apk.byteslice(0, block_at), apk.byteslice(central_at...apk.rindex("PK\x05\x06".b)), ending]), digest, "the contents do not match the signed digest"
    certificate
  end

  def test_android_apk_is_assembled_and_signed_in_ruby
    in_app do |dir|
      ENV["WERB_HOME"] = "#{dir}/home"
      phone_icon
      settings = %(  app.permissions camera: "To scan receipts", location: "To find shops"\n  app.icon "public/icon.png", background: "#102030"\n  app.version = "2.3.4"\n  app.mobile orientation: :portrait, status_bar: :light, build: 56\n  app.splash background: "#0b1020", dark: { background: "#000000" })
      configure(dir, settings)
      result = builder(dir, "android-arm64").build
      assert_equal "build/android-arm64/Blue Whale.apk", result[:app].delete_prefix("#{File.realpath(dir)}/")
      apk = File.binread(result[:app])
      files, = apk_files(apk)
      densities = %w[mdpi hdpi xhdpi xxhdpi xxxhdpi]
      assert_equal (%w[AndroidManifest.xml assets/icon.png assets/werb.conf classes.dex lib/arm64-v8a/libwerb.so lib/x86_64/libwerb.so res/drawable-xxhdpi/splash_image.png
                       res/mipmap-anydpi-v26/icon.xml resources.arsc] + densities.flat_map { %W[res/mipmap-#{_1}/icon.png res/mipmap-#{_1}/icon_foreground.png] }).sort, files.keys.sort
      # The launcher icon in every density (48 dp), and the layer of the adaptive icon (108 dp) with the artwork inside its safe middle.
      densities.zip([48, 72, 96, 144, 192], [108, 162, 216, 324, 432]).each do |density, legacy, layer|
        assert_equal [legacy, legacy], Werb::Archive.png_size(files["res/mipmap-#{density}/icon.png"][0])
        foreground = Werb::Image.read(files["res/mipmap-#{density}/icon_foreground.png"][0])
        assert_equal [layer, layer], [foreground.width, foreground.height]
        assert_equal [0, 255], [foreground.at(layer / 5, layer / 2).last, foreground.at(layer / 2, layer / 2).last], "#{density}: clear at the edge, solid in the middle"
      end
      adaptive = files["res/mipmap-anydpi-v26/icon.xml"][0]
      %w[adaptive-icon background foreground drawable].each { assert_includes adaptive, _1.encode("UTF-16LE").b }
      refute_includes adaptive, "monochrome".encode("UTF-16LE").b, "no shape was given for themed icons"
      # The resource table: launch colours for light and dark, the icon's background, the theme with Android 12's launch screen.
      table = files["resources.arsc"][0]
      [[0xff0b1020, "light launch colour"], [0xff000000, "dark launch colour"], [0xff102030, "icon background"]].each do |color, what|
        assert_includes table, [8, 0, 0x1c, color].pack("vCCV"), what
      end
      [Werb::Android::SPLASH_BACKGROUND, Werb::Android::SPLASH_ICON, Werb::Android::WINDOW_BACKGROUND, Werb::Android::THEME_DAY_NIGHT].each { assert_includes table, [_1].pack("V") }
      %w[splash_background icon_background splash_image icon icon_foreground App res/mipmap-anydpi-v26/icon.xml].each { assert_includes table, _1 }
      splash = Werb::Image.read(files["res/drawable-xxhdpi/splash_image.png"][0])
      assert_equal [864, 0, "#cc2233"], [splash.width, splash.at(100, 432).last, splash.at(432, 432).first]
      assert_includes files["assets/werb.conf"][0], "url=https://app.example.com\n"
      assert_includes files["assets/werb.conf"][0], "mobile.status_bar=light\n"
      assert_equal File.binread(Werb.shell("android-arm64")), files["lib/arm64-v8a/libwerb.so"][0]
      # Android runs the library straight from the .apk: stored, and on a 16 KB boundary.
      assert files["lib/arm64-v8a/libwerb.so"][2]
      assert_equal 0, files["lib/arm64-v8a/libwerb.so"][1] % 16_384
      assert_equal [0, File.binread(Werb.shell_path("android-x86_64"))], [files["lib/x86_64/libwerb.so"][1] % 16_384, files["lib/x86_64/libwerb.so"][0]]
      assert_equal 0, files["resources.arsc"][1] % 4
      manifest = files["AndroidManifest.xml"][0]
      assert_equal [0x0003, 8, manifest.bytesize], manifest.unpack("vvV")
      assert_equal Werb::Dex.write, files["classes.dex"][0]
      %w[com.example.bluewhale werb.Screen android.app.lib_name sp_Shell_s_created android.permission.INTERNET android.permission.CAMERA android.permission.ACCESS_FINE_LOCATION].each do |text|
        assert_includes manifest, text.encode("UTF-16LE").b, "the manifest does not name #{text}"
      end
      refute_includes manifest, "usesCleartextTraffic".encode("UTF-16LE").b, "https needs no exception"
      refute_includes manifest, "RECORD_AUDIO".encode("UTF-16LE").b, "the microphone was not asked for"
      assert_includes manifest, "debuggable".encode("UTF-16LE").b, "a development build can be debugged"
      assert_includes manifest, "2.3.4".encode("UTF-16LE").b
      assert_includes manifest, [8, 0, 0x10, 56].pack("vCCV"), "versionCode is the build number"
      assert_equal "/C=US/O=Android/CN=Android Debug", apk_signer(apk).subject.to_s
      assert_match(/debug key/, builder(dir, "android-arm64").tap(&:build).note)
      assert_equal apk, File.binread(builder(dir, "android-arm64").build[:app]), "the same input must give the same .apk"

      # For handing out: the developer's own key, from a PKCS #12 keystore.
      error = assert_raises(Werb::Error) { builder(dir, "android-arm64", []).build }
      assert_match(/app\.android keystore:/, error.message)
      key = OpenSSL::PKey::RSA.new(2048)
      certificate = OpenSSL::X509::Certificate.new
      certificate.subject = certificate.issuer = OpenSSL::X509::Name.parse("/CN=Blue Whale Ltd")
      certificate.public_key, certificate.serial, certificate.not_before, certificate.not_after = key.public_key, 1, Time.now - 60, Time.now + 3600
      certificate.sign(key, OpenSSL::Digest.new("SHA256"))
      File.binwrite("release.p12", OpenSSL::PKCS12.create("secret", "release", key, certificate).to_der)
      configure(dir, settings + %(\n  app.android keystore: "release.p12", password: "secret"))
      release = builder(dir, "android-arm64", []).build[:apk]
      assert_equal "dist/Blue Whale-2.3.4-android.apk", release.delete_prefix("#{File.realpath(dir)}/")
      assert_equal "/CN=Blue Whale Ltd", apk_signer(File.binread(release)).subject.to_s
      released = apk_files(File.binread(release)).first["AndroidManifest.xml"][0]
      refute_includes released, "debuggable".encode("UTF-16LE").b, "a release cannot be debugged"
      refute_includes released, "usesCleartextTraffic".encode("UTF-16LE").b
      assert_includes released, [8, 0, 0x10, 56].pack("vCCV")
      # The release .apk carries the runtime of phones only, which halves it; a setting adds the other.
      assert_equal %w[lib/arm64-v8a/libwerb.so], apk_files(File.binread(release)).first.keys.grep(/\Alib\//)
      assert_operator File.size(release), :<, 600_000
      configure(dir, settings + %(\n  app.android keystore: "release.p12", password: "secret", processors: %w[arm64 x86_64]))
      wide = builder(dir, "android-arm64", []).build[:apk]
      assert_equal %w[lib/arm64-v8a/libwerb.so lib/x86_64/libwerb.so], apk_files(File.binread(wide)).first.keys.grep(/\Alib\//).sort
      configure(dir, settings + %(\n  app.android keystore: "release.p12", password: "secret"))
      # For Google Play: the same app as a bundle (.aab), with the manifest and resources in Google's encoding, signed as a .jar is.
      both = builder(dir, "android-arm64", %w[apk aab]).build
      assert_equal %w[apk aab], both.keys.map(&:to_s)
      assert_equal "dist/Blue Whale-2.3.4-android.aab", both[:aab].delete_prefix("#{File.realpath(dir)}/")
      bundle, = apk_files(File.binread(both[:aab]))
      assert_equal (%w[BundleConfig.pb META-INF/MANIFEST.MF META-INF/WERB.RSA META-INF/WERB.SF base/assets.pb base/assets/icon.png base/assets/werb.conf base/dex/classes.dex
                       base/lib/arm64-v8a/libwerb.so base/lib/x86_64/libwerb.so base/manifest/AndroidManifest.xml base/native.pb base/res/drawable-xxhdpi/splash_image.png
                       base/res/mipmap-anydpi-v26/icon.xml base/resources.pb] + densities.flat_map { %W[base/res/mipmap-#{_1}/icon.png base/res/mipmap-#{_1}/icon_foreground.png] }).sort, bundle.keys.sort
      %w[com.example.bluewhale werb.Screen android.permission.CAMERA 2.3.4 versionCode].each { assert_includes bundle["base/manifest/AndroidManifest.xml"][0], _1 }
      refute_includes bundle["base/manifest/AndroidManifest.xml"][0], "debuggable"
      %w[splash_background icon_foreground App res/mipmap-anydpi-v26/icon.xml].each { assert_includes bundle["base/resources.pb"][0], _1 }
      # Which processor each folder of libraries is for: 3 is arm64-v8a, 5 is x86_64.
      assert_equal "\n\x17\n\rlib/arm64-v8a\x12\x06\n\x04\n\x02\b\x03\n\x14\n\nlib/x86_64\x12\x06\n\x04\n\x02\b\x05".b, bundle["base/native.pb"][0]
      # Every file's digest is in the list, and the list's signature is the release key's.
      listed = bundle["META-INF/MANIFEST.MF"][0]
      bundle.each do |name, (data, _)|
        next if name.start_with?("META-INF/")

        assert_includes listed.gsub("\r\n ", ""), "Name: #{name}\r\nSHA-256-Digest: #{[Digest::SHA256.digest(data)].pack("m0")}\r\n", name
      end
      assert_includes bundle["META-INF/WERB.SF"][0], "SHA-256-Digest-Manifest: #{[Digest::SHA256.digest(listed)].pack("m0")}"
      signed = OpenSSL::PKCS7.new(bundle["META-INF/WERB.RSA"][0])
      assert signed.verify([certificate], OpenSSL::X509::Store.new, bundle["META-INF/WERB.SF"][0], OpenSSL::PKCS7::NOVERIFY | OpenSSL::PKCS7::BINARY), "the bundle's signature does not verify"
      assert_equal "/CN=Blue Whale Ltd", signed.certificates.first.subject.to_s
      assert_match(/cannot be built as aab|Packages are made by/, assert_raises(Werb::Error) { Werb::CLI.new.run(%w[build android --aab]) }.message)
      # A release cannot point at this computer.
      File.write("#{dir}/config/werb.rb", %(Werb.configure do |app|\n  app.url = "http://localhost:3000"\n  app.android keystore: "release.p12", password: "secret"\nend\n))
      assert_match(/address on this computer/, assert_raises(Werb::Error) { builder(dir, "android-arm64", []).build }.message)
      assert_includes apk_files(File.binread(builder(dir, "android-arm64").build[:app])).first["AndroidManifest.xml"][0], "usesCleartextTraffic".encode("UTF-16LE").b
      configure(dir, settings + %(\n  app.android keystore: "release.p12", password: "wrong"))
      assert_match(/could not be opened/, assert_raises(Werb::Error) { builder(dir, "android-arm64", []).build }.message)

      configure(dir, %(  app.identifier = "com.blue-whale.app"))
      assert_match(/only letters, numbers and underscores/, assert_raises(Werb::Error) { builder(dir, "android-arm64").build }.message)
    ensure
      ENV.delete("WERB_HOME")
    end
  end

  def test_android_binary_xml
    xml = Werb::Android.binary_xml(["manifest", { "versionCode" => 7, "package" => "a.b" }, [["application", { "label" => "A", "hasCode" => false, "icon" => Werb::Android::Reference.new(0x7f010000) }, []]]])
    assert_equal [0x0003, 8, xml.bytesize], xml.unpack("vvV")
    # The attribute numbers follow the strings, in the strings' order: label, icon, hasCode, versionCode.
    pool_size = xml.byteslice(12, 4).unpack1("V")
    assert_equal [0x0180, 8, 24, 0x01010001, 0x01010002, 0x0101000c, 0x0101021b], xml.byteslice(8 + pool_size, 24).unpack("vvVV4")
    assert_includes xml, [0x7f010000].pack("V")
    resources = { "color" => { "paper" => { {} => 0xffffffff, { night: true } => 0xff101114 } },
                  "mipmap" => { "icon" => { { density: 640 } => "res/icon.png" } },
                  "style" => { "App" => { {} => Werb::Android::Style.new(0x0103012c, { 0x01010054 => Werb::Android::Reference.new(0x7f010000) }) } } }
    assert_equal [0x7f010000, 0x7f020000, 0x7f030000], [%w[color paper], %w[mipmap icon], %w[style App]].map { Werb::Android.resource_id(resources, *_1) }
    table = Werb::Android.resource_table("a.b", resources)
    assert_equal [0x0002, 12, table.bytesize, 1], table.unpack("vvVV")
    assert_includes table, "res/icon.png"
    assert_includes table, [8, 0, 0x1c, 0xff101114].pack("vCCV")
    assert_includes table, [16, 1, 2, 0x0103012c, 1, 0x01010054, 8, 0, 1, 0x7f010000].pack("vvVVVVvCCV"), "the style, its parent and its one attribute"
  end

  def test_dex_is_written_in_ruby_and_only_declares
    dex = Werb::Dex.write
    assert_equal "dex\n035\0".b, dex.byteslice(0, 8)
    assert_equal dex.bytesize, dex.byteslice(32, 4).unpack1("V")
    assert_equal Zlib.adler32(dex.byteslice(12..)), dex.byteslice(8, 4).unpack1("V")
    assert_equal Digest::SHA1.digest(dex.byteslice(32..)), dex.byteslice(12, 20)
    # Four classes, each a subclass of one of Android's own, whose methods are all native but the constructor.
    assert_equal 4, dex.byteslice(96, 4).unpack1("V")
    %w[Lwerb/Screen; Landroid/app/NativeActivity; Lwerb/Pages; Lwerb/Asks; Lwerb/Downloads; onShowFileChooser onDownloadStart].each { assert_includes dex, _1 }
    # werb.Pages hears of a page starting (the spinner) as well as finishing and failing.
    pages = Werb::Dex::CLASSES.find { _1[:name] == "Lwerb/Pages;" }
    assert_equal %w[shouldOverrideUrlLoading onPageStarted onPageFinished onReceivedError onRenderProcessGone], pages[:methods].map(&:first)
    assert_includes pages[:methods], ["onPageStarted", %w[Landroid/webkit/WebView; Ljava/lang/String; Landroid/graphics/Bitmap;], "V"]
    %w[onPageStarted Landroid/graphics/Bitmap; onProgressChanged].each { assert_includes dex, _1 }
    assert_includes Werb::Dex::CLASSES.find { _1[:name] == "Lwerb/Asks;" }[:methods], ["onProgressChanged", %w[Landroid/webkit/WebView; I], "V"]
    natives = Werb::Dex::CLASSES.sum { _1[:methods].size }
    assert_equal natives, dex.scan([0x81, 0x02, 0x00].pack("C*")).size, "every declared method is public and native, with no code"
    # The only instructions in the file: each constructor calls its parent's and returns.
    assert_equal 4, dex.scan(/\x70\x10..\x00\x00\x0e\x00/mn).size
    assert_operator dex.bytesize, :<, 4096
  end

  # What the phone runtimes are told, and that each system's runtime knows both settings.
  def test_phone_runtimes_know_pull_to_refresh_and_loading
    shared = File.read(File.join(ROOT, "shell/mobile.rb"))
    assert_includes shared, %(Desktop.pull_to_refresh(identity.setting("mobile.pull_to_refresh", "") == "true"))
    assert_includes shared, %(Desktop.loading(identity.setting("mobile.loading", "") != "off"))
    assert_operator shared.index("Desktop.loading("), :<, shared.index("Desktop.open("), "the settings are known before the screen is made"
    %w[mobile_ios.rb mobile_android.rb].each do |name|
      runtime = File.read(File.join(ROOT, "shell", name))
      ["def self.pull_to_refresh(wanted)", "def self.loading(wanted)", "def page_started(", "def loading_over"].each { assert_includes runtime, _1, name }
      # The spinner is put away wherever a load can end: finished, failed, become a download.
      assert_operator runtime.scan(/^\s+loading_over\b/).size, :>=, 3, name
    end
    android = File.read(File.join(ROOT, "shell/mobile_android.rb"))
    # The gesture is JavaScript the runtime runs in each page: one piece of text, self-contained,
    # that only listens (passive) and asks for the reload through an address the runtime answers.
    script = eval(android[/^PULL_SCRIPT = (.*?)\n\n/m, 1]) # the lines of the Ruby string, joined
    assert script.start_with?("(function(){if(window.__werbPull)return;") && script.end_with?("})()")
    assert_equal 4, script.scan("{passive:true}").size
    assert_equal 1, script.scan("location.href='werb:refresh'").size
    refute_match(/preventDefault|"|\\|\n/, script)
    assert_equal script.count("({["), script.count(")}]"), "brackets balance"
    assert_includes android, %(if url == "werb:refresh")
    if system("node", "--version", out: File::NULL, err: File::NULL)
      Dir.mktmpdir do |dir|
        File.write("#{dir}/pull.txt", script)
        assert system("node", "-e", "new Function(require('fs').readFileSync(process.argv[1], 'utf8'))", "#{dir}/pull.txt"), "the script is not valid JavaScript"
      end
    end
  end

  # The macOS shell hands Objective-C a method for each selector it answers; a
  # mismatch in argument count would only show up as a crash on a Mac.
  def test_macos_callbacks_match_their_selectors
    source = File.read("#{ROOT}/shell/desktop_macos.rb", encoding: "UTF-8")
    defs = source.scan(/^\s*def (\w+)\(([^)]*)\)/).to_h { |name, params| [name, params.split(",").size] }
    adds = source.scan(/ObjC\.add_(\w+?)(\d)\(\w+,\s*selector\("([^"]+)"\),\s*method\(:(\w+)\),\s*"([^"]+)"\)/)
    assert_equal source.scan(/ObjC\.add_\w+\(/).size, adds.size
    selectors = adds.map { _1[2] }
    %w[webView:createWebViewWithConfiguration:forNavigationAction:windowFeatures: webViewDidClose: windowWillClose:].each { assert_includes selectors, _1 }

    adds.each do |kind, count, sel, fn, types|
      assert_includes types, "@:", "#{sel} encoding #{types}"
      argc = types.split("@:", 2).last.scan(/@\?|\^.|./).size
      assert_equal({ "event" => "v", "answer" => "@", "question" => "B" }.fetch(kind), types[0], "#{sel} return type")
      assert_equal count.to_i, argc, "#{sel} callback shape"
      assert_equal argc, sel.count(":"), "#{sel} vs #{types}"
      assert_equal argc + 2, defs[fn], "#{sel} -> #{fn}"
    end
  end

  # ── bundled apps (app.bundle) ──

  # A Sinatra-shaped app with a lock file that names no gems, so that it can
  # be bundled without the network.
  def in_bundled_app(settings = "app.bundle true\n  app.server = \"ruby server.rb -o 127.0.0.1 -p %{port}\"")
    Dir.mktmpdir do |dir|
      dir = File.realpath(dir)
      { "Gemfile" => "source \"https://rubygems.org\"\n",
        "Gemfile.lock" => "GEM\n  remote: https://rubygems.org/\n  specs:\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n\nBUNDLED WITH\n   #{Bundler::VERSION}\n",
        "config.ru" => "run ->(env) { [200, {}, [\"hello\"]] }\n", "server.rb" => "puts \"serving\"\n",
        "views/index.erb" => "<h1>Hello</h1>\n", "public/icon.png" => PNG,
        "werb.rb" => "Werb.configure do |app|\n  app.name = \"Sea Otter\"\n  #{settings}\nend\n",
        # what must stay out of the package
        ".git/HEAD" => "ref\n", ".env" => "SECRET=1\n", ".env.production" => "SECRET=2\n", "log/development.log" => "log\n",
        "tmp/pids/server.pid" => "1\n", "node_modules/left-pad/index.js" => "x\n", "test/app_test.rb" => "\n", "spec/app_spec.rb" => "\n",
        "build/old/app" => "x\n", "dist/old.deb" => "x\n", "storage/development.sqlite3" => "db\n", "db/notes.sqlite3" => "db\n",
        "db/notes.sqlite3-wal" => "db\n", "config/master.key" => "key\n", "vendor/bundle/ruby/gem.rb" => "\n", "docs/manual.md" => "\n",
        "art/logo.psd" => "x\n", ".DS_Store" => "x\n",
        # and what must not be mistaken for it
        "app/models/log.rb" => "\n", "lib/test/helper.rb" => "\n", "vendor/assets/app.css" => "\n", "config/credentials.yml.enc" => "x\n",
        "db/schema.rb" => "\n" }.each do |name, body|
        FileUtils.mkdir_p(File.dirname("#{dir}/#{name}"))
        File.binwrite("#{dir}/#{name}", body)
      end
      Dir.chdir(dir) { yield dir }
    end
  end

  def test_bundle_is_one_setting_and_hosted_apps_are_untouched
    in_bundled_app do |dir|
      config = Werb::Config.load(dir)
      assert config.bundled?
      assert config.validate!, "a bundled app needs no address"
      assert_nil config.url
      assert_equal "ruby server.rb -o 127.0.0.1 -p %{port}", config.bundle_server
      assert_nil config.setup
      assert_equal %w[development test], config.bundle_without
    end
    in_bundled_app("app.bundle ignore: [\"docs\", \"*.psd\"], without: [:development, :test, :staging]\n  app.setup = \"ruby setup.rb\"") do |dir|
      config = Werb::Config.load(dir)
      assert_equal "bundle exec rackup -o 127.0.0.1 -p %{port}", config.bundle_server, "a rack app starts with rackup unless app.server says otherwise"
      assert_equal "ruby setup.rb", config.setup
      assert_equal %w[development test staging], config.bundle_without
      assert_includes config.bundle_ignore, "*.psd"
      assert config.validate!
    end
    in_app do |dir|
      config = Werb::Config.load(dir)
      refute config.bundled?
      # The settings file of a hosted app is what it always was: nothing of bundling reaches it.
      assert_equal "url=https://app.example.com\nicon=icon.png\nwindow.width=1000\nwindow.height=700\nsplash.background=#000000\nsplash.text=Starting\nname=Blue Whale\n",
                   File.read("#{builder(dir, "linux-x86_64").build[:app]}/desktop.conf")
      assert_equal %w[blue-whale blue-whale.desktop desktop.conf icon.png], Dir.children("build/linux-x86_64/blue-whale").sort
    end
  end

  def test_rails_and_rack_apps_are_detected_for_bundling
    in_app do |dir|
      File.write("config/werb.rb", "Werb.configure { |app| app.bundle true }\n")
      File.write("Gemfile", "")
      File.write("Gemfile.lock", "")
      config = Werb::Config.load(dir)
      assert_equal "bin/rails server -b 127.0.0.1 -p %{port}", config.bundle_server
      assert_nil config.setup, "no database, nothing to prepare"
      File.write("config/database.yml", "production:\n  adapter: sqlite3\n  database: storage/production.sqlite3\n")
      assert_equal "bin/rails db:prepare", config.setup
      error = assert_raises(Werb::Error) { config.validate! }
      assert_match(%r{config/database\.yml must keep the production database in the user's data folder.*WERB_DATA}m, error.message)
      File.write("config/database.yml", "production:\n  adapter: sqlite3\n  database: <%= File.join(ENV.fetch(\"WERB_DATA\", \"storage\"), \"production.sqlite3\") %>\n")
      assert config.validate!
      FileUtils.mkdir_p("config/environments")
      File.write("config/environments/production.rb", "Rails.application.configure do\n  config.force_ssl = true\nend\n")
      error = assert_raises(Werb::Error) { config.validate! }
      assert_match(/force_ssl or assume_ssl.*config\.force_ssl = ENV\["WERB_DATA"\]\.nil\?/m, error.message)
      File.write("config/environments/production.rb", "Rails.application.configure do\n  # config.force_ssl = true\n  config.force_ssl = ENV[\"WERB_DATA\"].nil?\nend\n")
      assert config.validate!
      File.write("config/werb.rb", "Werb.configure { |app| app.bundle true; app.setup = false }\n")
      assert_nil Werb::Config.load(dir).setup, "app.setup = false turns the Rails default off"
    end
    Dir.mktmpdir do |dir|
      File.write("#{dir}/werb.rb", "Werb.configure { |app| app.bundle true }\n")
      File.write("#{dir}/config.ru", "")
      File.write("#{dir}/Gemfile.lock", "GEM\n  specs:\n    puma (6.4.0)\n    sinatra (4.0.0)\n")
      assert_equal "bundle exec puma -b tcp://127.0.0.1:%{port}", Werb::Config.load(dir).bundle_server
      File.write("#{dir}/Gemfile.lock", "GEM\n  specs:\n    puma (6.4.0)\n    rackup (2.1.0)\n")
      assert_equal "bundle exec rackup -o 127.0.0.1 -p %{port}", Werb::Config.load(dir).bundle_server
    end
  end

  def test_a_hanami_app_is_bundled_with_one_line
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p("#{dir}/config")
      File.write("#{dir}/werb.rb", "Werb.configure { |app| app.bundle true }\n")
      File.write("#{dir}/config/app.rb", "require \"hanami\"\n\nmodule Bookshelf\n  class App < Hanami::App\n  end\nend\n")
      File.write("#{dir}/config.ru", "require \"hanami/boot\"\nrun Hanami.app\n")
      File.write("#{dir}/config/puma.rb", "port ENV.fetch(\"HANAMI_PORT\", 2300)\n")
      File.write("#{dir}/Gemfile", "gem \"hanami\"\n")
      File.write("#{dir}/Gemfile.lock", "GEM\n  specs:\n    hanami (2.2.1)\n    hanami-db (2.2.1)\n    puma (6.4.0)\n    rackup (2.1.0)\n    sqlite3 (2.1.0)\n")
      config = Werb::Config.load(dir)
      assert_equal %w[ruby Hanami], [config.plan.kind, config.plan.framework]
      assert_equal "bundle exec puma -C config/puma.rb -b tcp://127.0.0.1:%{port}", config.bundle_server
      assert_equal "bundle exec hanami db migrate --no-dump", config.setup
      assert_equal %w[development test cli], config.bundle_without, "Hanami's generators stay out of the package"
      assert_equal "sqlite://%{data_url}/production.sqlite", config.plan.table("env")["DATABASE_URL"], "the database goes in the user's data folder"
      assert_equal "production", config.plan.table("env")["HANAMI_ENV"]
      assert config.validate!
      refute config.bundle_ignores?("config/db/migrate/1_create_books.rb")
      assert config.bundle_ignores?("db/bookshelf.sqlite"), "the developer's own database stays out"
      assert config.bundle_ignores?(".env")

      # another database, or none: nothing is assumed
      File.write("#{dir}/Gemfile.lock", "GEM\n  specs:\n    hanami (2.2.1)\n    hanami-db (2.2.1)\n    pg (1.5.0)\n    puma (6.4.0)\n")
      refute Werb::Config.load(dir).plan.table("env").key?("DATABASE_URL")
      File.write("#{dir}/Gemfile.lock", "GEM\n  specs:\n    hanami (2.2.1)\n    puma (6.4.0)\n")
      assert_nil Werb::Config.load(dir).setup
      File.delete("#{dir}/config/puma.rb")
      assert_equal "bundle exec puma -b tcp://127.0.0.1:%{port}", Werb::Config.load(dir).bundle_server
      # what the developer sets wins
      File.write("#{dir}/werb.rb", "Werb.configure { |app| app.bundle without: [\"development\"]; app.server = \"bundle exec rackup -o 127.0.0.1 -p %{port}\"; app.setup = \"bundle exec hanami db prepare\" }\n")
      config = Werb::Config.load(dir)
      assert_equal ["bundle exec rackup -o 127.0.0.1 -p %{port}", "bundle exec hanami db prepare", %w[development]], [config.bundle_server, config.setup, config.bundle_without]
    end
    in_bundled_app { |dir| refute Werb::Config.load(dir).plan.table("env").key?("DATABASE_URL"), "only a Hanami app is given a DATABASE_URL" }
  end

  def test_mistakes_in_a_bundled_app_are_named
    in_bundled_app do |dir|
      set = ->(body) { File.write("#{dir}/werb.rb", "Werb.configure do |app|\n  app.name = \"Sea Otter\"\n#{body}\nend\n") && Werb::Config.load(dir) }
      { "  app.bundle true\n  app.server = \"ruby server.rb\"" => /app\.server must say where the port goes, as %\{port\}/,
        "  app.bundle true\n  app.server = \"ruby server.rb -p %{port}\"" => /app\.server must listen on 127\.0\.0\.1 only/,
        "  app.bundle true\n  app.server = \"ruby server.rb -o 0.0.0.0 -p %{port}\"" => /app\.server must listen on 127\.0\.0\.1 only/,
        "  app.bundle true\n  app.server = \"ruby a.rb -o 127.0.0.1 -p %{port}\\nruby b.rb\"" => /app\.server must be one line/,
        "  app.bundle true\n  app.setup = \"\"" => /app\.setup must be one line of text/,
        "  app.bundle true\n  app.setup = 5" => /app\.setup must be one line of text/,
        "  app.bundle ignore: \"docs\"" => /app\.bundle ignore: must be a list of names/,
        "  app.bundle without: [\"\"]" => /app\.bundle without: must be a list of names/,
        "  app.bundle compress: true" => /app\.bundle does not know "compress"/,
        "  app.url = \"https://x.example.com\"\n  app.setup = \"ruby setup.rb\"" => /app\.setup only applies to a bundled app/ }.each do |body, message|
        error = assert_raises(Werb::Error, body) { set.call(body).validate! }
        assert_match(message, error.message)
        assert_match(/\Awerb\.rb: /, error.message)
      end
      File.delete("config.ru")
      error = assert_raises(Werb::Error) { set.call("  app.bundle true").validate! }
      assert_match(/\Awerb\.rb: app\.bundle needs app\.server/, error.message)
      File.delete("Gemfile.lock")
      error = assert_raises(Werb::Error) { set.call("  app.bundle true\n  app.server = \"ruby server.rb -o 127.0.0.1 -p %{port}\"").validate! }
      assert_match(/\Awerb\.rb: app\.bundle needs a Gemfile and a Gemfile\.lock/, error.message)
    end
  end

  def test_what_stays_out_of_a_bundled_app
    config = Werb::Config.new(".", "bundle" => { "ignore" => ["docs", "*.psd", "/private/"] })
    %w[.git/HEAD .github/workflows/ci.yml log/production.log tmp/cache/x node_modules/a/b.js app/javascript/node_modules/a.js
       test/app_test.rb spec/app_spec.rb build/macos-arm64/x dist/app.dmg storage/production.sqlite3 db/development.sqlite3
       db/development.sqlite3-shm vendor/bundle/ruby/x config/master.key config/credentials/production.key .env .env.local
       .bundle/config coverage/index.html .DS_Store app/.DS_Store docs/manual.md art/logo.psd private/notes.txt].each do |path|
      assert config.bundle_ignores?(path), "#{path} should stay out"
    end
    %w[app/models/log.rb app/views/test/show.erb lib/build/tool.rb lib/tmp.rb vendor/assets/app.css config/credentials.yml.enc
       config/credentials/production.yml.enc db/schema.rb db/migrate/1_create_notes.rb public/assets/app.css app/private/x.rb
       Gemfile.lock config.ru environment.rb].each do |path|
      refute config.bundle_ignores?(path), "#{path} should go in"
    end
    refute Werb::Config.new(".", "bundle" => {}).bundle_ignores?("docs/manual.md"), "only the app's own list names docs"
  end

  def test_gems_that_open_a_library_at_run_time_are_pointed_out
    in_bundled_app do |dir|
      assert_empty Werb::DesktopBundle.notes(Werb::Config.load(dir))
      File.write("Gemfile.lock", "GEM\n  specs:\n    image_processing (1.14.0)\n      ruby-vips (>= 2.0.17, < 3)\n    ruby-vips (2.2.5)\n    sinatra (4.0.0)\n")
      assert_equal ["ruby-vips looks for libvips on the user's computer when it runs; libvips is not in the package."], Werb::DesktopBundle.notes(Werb::Config.load(dir))
    end
  end

  def test_the_data_folder_is_the_users_own_on_each_system
    id = "com.example.seaotter"
    assert_equal "/Users/ada/Library/Application Support/#{id}", Werb::Config.data_folder(id, "macos-arm64", "HOME" => "/Users/ada")
    assert_equal "/home/ada/.local/share/#{id}", Werb::Config.data_folder(id, "linux-x86_64", "HOME" => "/home/ada")
    assert_equal "/home/ada/.local/share/#{id}", Werb::Config.data_folder(id, "linux-arm64", "HOME" => "/home/ada", "XDG_DATA_HOME" => "")
    assert_equal "/data/ada/#{id}", Werb::Config.data_folder(id, "linux-x86_64", "HOME" => "/home/ada", "XDG_DATA_HOME" => "/data/ada")
    assert_equal "C:/Users/ada/AppData/Local/#{id}", Werb::Config.data_folder(id, "windows-x86_64", "LOCALAPPDATA" => "C:\\Users\\ada\\AppData\\Local")
    # The runtime works the same folders out by itself, and never one inside the app.
    shell = File.read("#{ROOT}/shell/shell.rb")
    ["Library/Application Support/\#{identifier}", "XDG_DATA_HOME", ".local/share", "LOCALAPPDATA"].each { assert_includes shell, _1 }
  end

  def test_a_bundled_app_is_built_on_the_system_it_is_for
    in_bundled_app do |dir|
      other = (Werb::PLATFORMS - [Werb.platform]).find { File.file?(Werb.shell_path(_1)) }
      error = assert_raises(Werb::Error) { builder(dir, other).build }
      assert_match(/A bundled app carries the interpreter and the compiled dependencies of the computer that builds it, so #{other} is built on #{other}/, error.message)
      refute File.exist?("build/#{other}"), "nothing is assembled for another system"
    end
  end

  def test_a_bundled_app_holds_the_app_its_interpreter_and_what_starts_them
    skip "no runtime for #{Werb.platform} in this checkout" unless File.file?(Werb.shell_path(Werb.platform))
    in_bundled_app("app.bundle ignore: [\"docs\", \"*.psd\"]\n  app.server = \"ruby server.rb -o 127.0.0.1 -p %{port}\"\n  app.setup = \"bundle exec ruby setup.rb\"\n  app.version = \"1.2.0\"") do |dir|
      result = builder(dir, Werb.platform).build
      root = Werb.platform.start_with?("macos") ? "#{result[:app]}/Contents/Resources" : result[:app]
      conf = File.read("#{root}/desktop.conf").lines(chomp: true).to_h { _1.split("=", 2) }
      version, arch = RbConfig::CONFIG.values_at("ruby_version", "arch")
      windows = Gem.win_platform?
      assert_equal({ "name" => "Sea Otter", "icon" => "icon.png", "bundle" => "on", "identifier" => "com.example.seaotter", "version" => "1.2.0",
                     "server" => "ruby server.rb -o 127.0.0.1 -p %{port}", "setup" => "ruby -rbundler/setup setup.rb",
                     "path" => "app/vendor/bundle/ruby/#{version}/bin|runtime/bin", "folders" => "tmp|tmp/pids|tmp/cache",
                     "unset" => "BUNDLER_SETUP|BUNDLE_BIN_PATH|BUNDLER_VERSION|RUBYOPT|RUBYLIB" }, conf.reject { |key, _| key.start_with?("env.") })
      refute conf.key?("url")
      assert_equal "%{secret}", conf["env.SECRET_KEY_BASE"]
      assert_equal "%{app}/Gemfile", conf["env.BUNDLE_GEMFILE"]
      assert_equal "development:test", conf["env.BUNDLE_WITHOUT"]
      assert_equal "%{root}/runtime/lib/ruby/#{version}:%{root}/runtime/lib/ruby/#{version}/#{arch}", conf["env.RUBYLIB"] unless windows
      refute_includes File.read("#{root}/desktop.conf"), dir, "nothing in the settings names a folder of this computer"

      # the app's files, without what the ignore list names
      inside = Dir.glob("**/*", File::FNM_DOTMATCH, base: "#{root}/app").select { File.file?("#{root}/app/#{_1}") }.reject { _1.start_with?("vendor/bundle/") }.sort
      assert_equal %w[Gemfile Gemfile.lock app/models/log.rb config.ru config/credentials.yml.enc db/schema.rb lib/test/helper.rb public/icon.png server.rb
                      vendor/assets/app.css views/index.erb werb.rb].sort, inside
      assert File.directory?("#{root}/app/vendor/bundle"), "the gems go in a vendor/bundle folder inside the app"
      assert File.exist?("#{dir}/build/#{Werb.platform}/.cache/vendor_bundle"), "dependencies are installed in the build folder, not on this computer"

      # the interpreter, laid out as it lays itself out, and the program that starts the server
      ruby = "#{root}/runtime/bin/#{windows ? "ruby.exe" : "ruby"}"
      assert File.file?(ruby)
      assert File.file?("#{root}/runtime/bin/rubyw.exe") if windows
      assert File.file?("#{root}/runtime/lib/ruby/#{version}/rubygems.rb")
      assert File.file?("#{root}/runtime/lib/ruby/#{version}/#{arch}/rbconfig.rb")
      refute_empty Dir["#{root}/runtime/lib/ruby/gems/#{version}/specifications/default/bundler-*.gemspec"]
      assert File.file?("#{root}/#{windows ? "werb-serve.exe" : "werb-serve"}")
      refute File.exist?("#{root}/werb_boot.rb"), "no script of any language starts the server"
      assert_match(/\A# Left empty by werb/, File.read("#{root}/runtime/lib/ruby/#{version}/rubygems/defaults/operating_system.rb")) unless windows

      # That interpreter runs from where it now is, with nothing of this computer's in its environment.
      env = conf.select { |key, _| %w[env.RUBYLIB env.RUBYOPT env.LD_LIBRARY_PATH].include?(key) }.to_h { |key, value| [key.delete_prefix("env."), value.gsub("%{root}", root)] }
      env = windows ? ENV.to_h.reject { |key, _| key.match?(/\A(RUBY|GEM_|BUNDLE)/i) }.merge(env, "PATH" => "#{ENV["SystemRoot"]}\\System32") : env.merge("HOME" => Dir.home, "PATH" => "/usr/bin:/bin")
      out, status = Open3.capture2e(env, ruby, "-e", "require 'json'; require 'openssl'; require 'psych'; require 'bundler'; print [RbConfig::CONFIG['prefix'], Gem.default_dir, $LOAD_PATH.grep_v(/\\A\#{Regexp.escape(RbConfig::CONFIG['prefix'])}/i)].to_json", unsetenv_others: true)
      assert status.success?, out
      prefix, gems, foreign = JSON.parse(out)
      assert_equal File.realpath("#{root}/runtime").downcase, File.realpath(prefix).downcase, "the interpreter finds itself inside the app"
      assert_equal File.realpath("#{root}/runtime/lib/ruby/gems/#{version}").downcase, File.realpath(gems).downcase
      assert_empty foreign, "nothing outside the app is on its load path"

      if Werb.platform.start_with?("macos")
        binaries = Dir.glob("#{root}/**/*").select { File.file?(_1) && Werb::DesktopBundle::MACH_O.include?(File.binread(_1, 4)) }
        assert_operator binaries.size, :>, 20
        assert_empty Werb::DesktopBundle.outside_macos(binaries), "every program and library loads only from the app and from macOS"
        assert system("codesign", "--verify", "--deep", "--strict", result[:app], err: File::NULL), "the app's signature verifies, nested programs included"
      elsif Werb.platform.start_with?("linux")
        loads = Werb::DesktopBundle.linux_loads(ruby, env["LD_LIBRARY_PATH"])
        refute_empty loads
        loads.each { |name, path| assert name.match?(Werb::DesktopBundle::LINUX_SYSTEM) || path.to_s.start_with?("#{root}/"), "#{name} is loaded from #{path}" }
      end
    end
  end

  # ── the general mechanism: descriptions are data, the engine knows no language ──

  def test_the_engine_names_no_language
    words = /ruby|python|php|node|rails|django|laravel|hanami|sinatra|bundler|gemfile|\bpip\b|composer|npm/i
    %w[lib/werb/desktop_bundle.rb lib/werb/plan.rb shell/serve.rb shell/serve_windows.rb].each do |file|
      code = File.read("#{ROOT}/#{file}", encoding: "UTF-8").lines.reject { _1.strip.start_with?("#") }.join.gsub(/\s#\s.*$/, "")
      # the program that runs werb itself is asked for by its Ruby name, and Ruby's own constants are not a language of an app
      code = code.gsub("RbConfig.ruby", "").gsub("RUBY_PLATFORM", "")
      assert_nil code[words], "#{file} names a language: every language is a description in runtimes.rb"
    end
    Werb::RUNTIMES.each do |kind, description|
      assert_empty description.keys - Werb::Plan::WORDS, "#{kind} is described in the words a developer may use"
      Array(description["rules"]).each { |rule| assert_empty rule.keys - Werb::Plan::WORDS - %w[if], "a rule of #{kind} uses the same words" }
      (description["platforms"] || {}).each_value { |over| assert_empty over.keys - Werb::Plan::WORDS }
    end
  end

  def test_what_runs_an_app_is_found_from_its_start_command_and_its_files
    skip "lays out programs the Unix way" if Gem.win_platform?
    Dir.mktmpdir do |dir|
      dir = File.realpath(dir)
      bin = "#{dir}/tools"
      FileUtils.mkdir_p(["#{dir}/app/venv/bin", bin])
      # programs as a developer's computer has them: real ones, and scripts that name their interpreter
      { "python3.12" => "", "php" => "", "node" => "", "gunicorn" => "#!#{bin}/python3.12\n", "npm" => "#!/usr/bin/env node\n", "composer" => "#!/usr/bin/env php\n" }.each do |name, text|
        File.write("#{bin}/#{name}", text)
        File.chmod(0o755, "#{bin}/#{name}")
      end
      File.write("#{dir}/app/manage.py", "#!/usr/bin/env python3.12\n")
      File.write("#{dir}/app/artisan", "#!/usr/bin/env php\n")
      old = ENV["PATH"]
      ENV["PATH"] = bin
      plan = ->(server, files = {}) do
        files.each { |name, text| File.write("#{dir}/app/#{name}", text) }
        Werb::Plan.new("#{dir}/app", {}, server: server, platform: "linux-x86_64")
      ensure
        files.each_key { File.delete("#{dir}/app/#{_1}") }
      end
      # the first word of the command, traced to an interpreter a description knows
      assert_equal ["python", "#{bin}/python3.12"], plan.call("gunicorn mysite.wsgi -b 127.0.0.1:%{port}").then { [_1.kind, _1.found] }, "a script's first line names its interpreter"
      assert_equal ["python", "#{bin}/python3.12"], plan.call("./manage.py runserver 127.0.0.1:%{port}").then { [_1.kind, _1.found] }, "so does a file of the project"
      assert_equal ["php", "#{bin}/php"], plan.call("php artisan serve --host=127.0.0.1 --port=%{port}").then { [_1.kind, _1.found] }
      assert_equal "php", plan.call("artisan serve --host=127.0.0.1 --port=%{port}").kind
      assert_equal ["node", "#{bin}/node"], plan.call("npm start -- --host 127.0.0.1 --port %{port}").then { [_1.kind, _1.found] }
      assert_equal "node", plan.call("node server.js --host 127.0.0.1 --port %{port}", "Gemfile.lock" => "").kind, "the command says more than the files beside it"
      # no command: the project's own files
      File.delete("#{dir}/app/manage.py", "#{dir}/app/artisan")
      assert_equal "python", plan.call(nil, "requirements.txt" => "django\n").kind
      assert_equal "node", plan.call(nil, "package.json" => "{}").kind
      assert_equal "ruby", plan.call(nil, "package.json" => "{}", "Gemfile.lock" => "").kind, "a Ruby app with a package.json is a Ruby app"
      assert_nil plan.call(nil).kind
      assert_nil plan.call("./start --port %{port} --host 127.0.0.1").kind
      # frameworks are rules over a description, by what the project holds
      FileUtils.mkdir_p("#{dir}/app/mysite")
      File.write("#{dir}/app/mysite/wsgi.py", "")
      File.write("#{dir}/app/mysite/settings.py", "DEBUG = True\n")
      django = plan.call(nil, "manage.py" => "", "requirements.txt" => "Django==5.1\ngunicorn==23.0\n")
      assert_equal ["Django", "mysite", "python -m gunicorn %{project}.wsgi --bind 127.0.0.1:%{port} --threads 4", "python manage.py migrate --noinput"],
                   [django.framework, django.located["project"], django["server"], django["setup"]]
      laravel = plan.call(nil, "artisan" => "", "composer.json" => "{}")
      assert_equal ["Laravel", "php artisan migrate --force", "%{data}/storage"], [laravel.framework, laravel["setup"], laravel.table("env")["LARAVEL_STORAGE_PATH"]]
      # and a project's files are checked in the same way: Django must keep its database in WERB_DATA
      File.write("#{dir}/app/werb.rb", "Werb.configure { |app| app.name = \"Shop\"; app.bundle true }\n")
      File.write("#{dir}/app/manage.py", "")
      File.write("#{dir}/app/requirements.txt", "Django==5.1\n")
      error = assert_raises(Werb::Error) { Werb::Config.load("#{dir}/app").validate! }
      assert_match(%r{mysite/settings\.py must keep the database in the user's data folder.*WERB_DATA}m, error.message)
      File.write("#{dir}/app/mysite/settings.py", "NAME = os.environ.get(\"WERB_DATA\")\n")
      assert Werb::Config.load("#{dir}/app").validate!
    ensure
      ENV["PATH"] = old
    end
  end

  def test_a_builtin_description_says_nothing_a_developer_could_not_write
    in_bundled_app do |dir|
      known = Werb::Plan.new(dir, {}, platform: "linux-x86_64")
      assert_equal "ruby", known.kind
      # the same description, handed over as app.bundle would hand it: no built-in one is consulted
      written = Werb::Plan.new(dir, Werb::RUNTIMES["ruby"].merge("runtime" => Werb::RUNTIMES["ruby"]["runtime"]), platform: "linux-x86_64", runtimes: {})
      assert_equal "custom", written.kind
      Werb::Plan::WORDS.each { |word| assert known[word] == written[word], "#{word} comes out the same" unless %w[rules platforms].include?(word) }
      assert known.framework == written.framework
    end
  end

  # A language werb has never heard of, bundled from werb.rb alone: its "interpreter" is a folder with a program in it.
  def test_any_runtime_can_be_described_in_werb_rb
    skip "starts programs the Unix way" if Gem.win_platform?
    skip "no runtime for #{Werb.platform} in this checkout" unless File.file?(Werb.shell_path(Werb.platform))
    Dir.mktmpdir do |dir|
      dir = File.realpath(dir)
      FileUtils.mkdir_p(["#{dir}/lang/bin", "#{dir}/lang/lib/words", "#{dir}/lang/docs", "#{dir}/shop"])
      File.write("#{dir}/lang/bin/talk", "#!/bin/sh\n# an interpreter: prints what it is told to run, and what it was given\necho \"talk runs $1 with $2 on $SHOP_PORT, data $SHOP_DATA, mode $SHOP_MODE\"\n[ \"$1\" = prepare.talk ] && echo prepared > \"$SHOP_DATA/prepared.txt\"\nexit 0\n")
      File.chmod(0o755, "#{dir}/lang/bin/talk")
      File.write("#{dir}/lang/lib/words/hello.txt", "hello\n")
      File.write("#{dir}/lang/docs/manual.txt", "long\n")
      File.write("#{dir}/shop/shop.talk", "#!/usr/local/odd/place/talk\nserve\n")
      File.write("#{dir}/shop/prepare.talk", "prepare\n")
      File.write("#{dir}/shop/werb.rb", <<~RUBY)
        Werb.configure do |app|
          app.name = "Shop"
          app.bundle runtime: #{"#{dir}/lang".inspect}, exclude: ["docs"], path: ["runtime/bin"],
                     install: ["#{dir}/lang/bin/talk fetch %{stage}"], write: { "app/fetched.txt" => "by the install step\\n" },
                     env: { "SHOP_PORT" => "%{port}", "SHOP_DATA" => "%{data}", "SHOP_MODE" => "production" }, folders: ["uploads"], unset: ["SHOP_DEBUG"]
          app.server = "shop.talk --host 127.0.0.1 --port %{port}"
          app.setup = "talk prepare.talk now"
        end
      RUBY
      config = Werb::Config.load("#{dir}/shop")
      assert_equal "custom", config.plan.kind
      result = Dir.chdir("#{dir}/shop") { Werb::Builder.new(config, platform: Werb.platform).build }
      root = Werb.platform.start_with?("macos") ? "#{result[:app]}/Contents/Resources" : result[:app]
      assert_equal %w[bin/talk lib/words/hello.txt], Dir.glob("**/*", base: "#{root}/runtime").select { File.file?("#{root}/runtime/#{_1}") }.sort, "the runtime folder, without what was excluded"
      assert_equal "by the install step\n", File.read("#{root}/app/fetched.txt")
      assert_equal "#!/usr/bin/env talk\nserve\n", File.read("#{root}/app/shop.talk"), "a script no longer names where its interpreter was on this computer"
      conf = File.read("#{root}/desktop.conf")
      ["server=shop.talk --host 127.0.0.1 --port %{port}", "setup=talk prepare.talk now", "path=runtime/bin", "folders=uploads", "unset=SHOP_DEBUG", "env.SHOP_DATA=%{data}"].each { assert_includes conf, _1 }

      # and it runs: werb-serve, as the runtime starts it, finds the interpreter inside the package by its name
      data = "#{dir}/user data"
      keeper = "#{root}/werb-serve"
      system({ "SHOP_DEBUG" => "1" }, keeper, root, data, "4321", Process.pid.to_s)
      log = File.read("#{data}/server.log")
      assert_includes log, "werb: setting up 1.0.0: talk prepare.talk now"
      assert_includes log, "talk runs prepare.talk with now on 4321, data #{data}, mode production"
      assert_includes log, "werb: starting #{root}/runtime/bin/talk #{root}/app/shop.talk --host 127.0.0.1 --port 4321"
      assert_includes log, "talk runs #{root}/app/shop.talk with --host on 4321"
      assert_equal "prepared\n", File.read("#{data}/prepared.txt")
      assert File.directory?("#{data}/uploads")
      assert_equal "1.0.0", File.read("#{data}/version")

      # a folder of this computer written into the settings is caught before the app leaves
      File.write("#{dir}/shop/werb.rb", File.read("#{dir}/shop/werb.rb").sub('"SHOP_MODE" => "production"', "\"SHOP_MODE\" => #{"#{dir}/lang/mode".inspect}"))
      error = assert_raises(Werb::Error) { Dir.chdir("#{dir}/shop") { Werb::Builder.new(Werb::Config.load("#{dir}/shop"), platform: Werb.platform).build } }
      assert_match(/desktop\.conf in the package names a folder of this computer/, error.message)
    end
  end

  # shell/serve.rb is plain Ruby, so what werb-serve does is tried here as Ruby runs it:
  # first start, same version again, a newer version, a setup that fails.
  def test_first_run_upgrades_and_the_environment_the_server_gets
    skip "starts programs the Unix way" if Gem.win_platform?
    Dir.mktmpdir do |dir|
      dir = File.realpath(dir)
      root, data = "#{dir}/Sea Otter.app/Resources", "#{dir}/Application Support/com.example.seaotter"
      FileUtils.mkdir_p(["#{root}/app/bin", "#{root}/runtime/bin"])
      File.symlink(RbConfig.ruby, "#{root}/runtime/bin/ruby")
      File.write("#{root}/app/server.rb", "File.write(File.join(ENV['WERB_DATA'], 'served.txt'), [ARGV.join(' '), Dir.pwd, *ENV.to_h.slice('PORT', 'WERB_ROOT', 'WERB_DATA', 'WERB_PORT', 'WERB_VERSION', 'WERB_SECRET', 'MODE', 'SECRET_KEY_BASE', 'APP_KEY', 'DATABASE_URL', 'UPLOADS', 'EMPTY', 'BUNDLER_SETUP', 'GEM_HOME').map { |k, v| \"\#{k}=\#{v}\" }].join(\"\\n\"))\n")
      File.write("#{root}/app/bin/prepare", "#!/opt/a/developers/own/ruby\nexit 1 if ENV['WERB_VERSION'] == '9.9.9'\nFile.write(File.join(ENV['WERB_DATA'], 'setups.txt'), \"\#{ENV['WERB_VERSION']} after \#{ENV['WERB_PREVIOUS_VERSION']} \#{ARGV.inspect}\\n\", mode: 'a')\n")
      start = lambda do |version|
        File.write("#{root}/desktop.conf", Werb.conf("name" => "Sea Otter", "bundle" => "on", "version" => version, "server" => "ruby server.rb --port %{port}", "setup" => "bin/prepare \"two words\" %{version}",
                                                     "path" => "runtime/bin", "folders" => "tmp|tmp/pids|storage/framework/views", "unset" => "BUNDLER_SETUP|GEM_HOME",
                                                     "env.MODE" => "production", "env.SECRET_KEY_BASE" => "%{secret}", "env.APP_KEY" => "%{key}", "env.EMPTY" => "",
                                                     "env.DATABASE_URL" => "sqlite://%{data_url}/production.sqlite", "env.UPLOADS" => "%{data}/uploads"))
        FileUtils.rm_f("#{data}/served.txt")
        # as the runtime starts it, from a terminal where a developer's tools are at work
        env = { "GEM_HOME" => "/the/developers/gems", "BUNDLER_SETUP" => "/the/developers/bundler/setup", "RUBYOPT" => nil, "BUNDLE_GEMFILE" => nil }
        system(env, RbConfig.ruby, "--disable-gems", "#{ROOT}/shell/serve.rb", root, data, "4321", Process.pid.to_s, chdir: dir, out: File::NULL, err: ENV["WERB_TEST_TRACE"] ? $stderr : File::NULL)
      end

      assert start.call("1.0.0")
      served = File.read("#{data}/served.txt").lines(chomp: true)
      assert_equal "--port 4321", served[0]
      assert_equal "#{root}/app", served[1], "the server runs in the app's folder"
      env = served.drop(2).to_h { _1.split("=", 2) }
      secret = env["WERB_SECRET"]
      assert_match(/\A\h{128}\z/, secret)
      # the data folder has a space in its name: an address writes it %20, a path as it is
      assert_equal({ "PORT" => "4321", "WERB_ROOT" => root, "WERB_DATA" => data, "WERB_PORT" => "4321", "WERB_VERSION" => "1.0.0", "WERB_SECRET" => secret,
                     "MODE" => "production", "SECRET_KEY_BASE" => secret, "APP_KEY" => secret[0, 32], "EMPTY" => "",
                     "DATABASE_URL" => "sqlite://#{data.gsub(" ", "%20")}/production.sqlite", "UPLOADS" => "#{data}/uploads" }, env)
      refute env.key?("BUNDLER_SETUP") || env.key?("GEM_HOME"), "what the description says to take out of the environment is gone"
      assert_equal secret, File.read("#{data}/secret")
      assert_equal 0o600, File.stat("#{data}/secret").mode & 0o777
      assert File.directory?("#{data}/storage/framework/views"), "the folders the app writes to are made"
      assert_equal "1.0.0", File.read("#{data}/version")
      assert_equal "1.0.0 after  [\"two words\", \"1.0.0\"]\n", File.read("#{data}/setups.txt"), "a script is started by the interpreter inside the app, whatever its first line says"
      log = File.read("#{data}/server.log")
      assert_includes log, "werb: Sea Otter 1.0.0 on port 4321, data in #{data}"
      assert_includes log, "werb: setting up 1.0.0: bin/prepare"
      assert_includes log, "werb: starting #{root}/runtime/bin/ruby server.rb --port 4321"
      File.write("#{data}/notes.sqlite3", "the user's data")

      assert start.call("1.0.0")
      assert_equal 1, File.read("#{data}/setups.txt").lines.size, "the same version is not set up twice"
      assert_includes File.read("#{data}/served.txt"), "WERB_SECRET=#{secret}", "the secret is made once"

      assert start.call("1.1.0")
      assert_equal "1.1.0 after 1.0.0 [\"two words\", \"1.1.0\"]\n", File.read("#{data}/setups.txt").lines.last, "a new version is set up, and told the one before"
      assert_equal "1.1.0", File.read("#{data}/version")
      assert_equal "the user's data", File.read("#{data}/notes.sqlite3"), "what the user has survives a new version"

      refute start.call("9.9.9"), "a setup that fails stops the start"
      refute File.exist?("#{data}/served.txt"), "the server is not started on a half-prepared database"
      assert_equal "1.1.0", File.read("#{data}/version"), "and the setup runs again next time"
      assert_includes File.read("#{data}/server.log"), "the setup command failed"
    end
  end

  # However the window's process ends, the server and what the server started end too.
  def test_the_server_does_not_outlive_the_window
    skip "starts programs the Unix way" if Gem.win_platform?
    keeper = File.join(File.dirname(Werb.shell_path(Werb.platform)), "werb-serve")
    skip "no werb-serve for #{Werb.platform} in this checkout" unless File.file?(keeper)
    Dir.mktmpdir do |dir|
      dir = File.realpath(dir)
      FileUtils.mkdir_p("#{dir}/root/app")
      # a server that starts a helper of its own, as some do
      File.write("#{dir}/root/app/serve", "#!/bin/sh\nsleep 300 &\necho $! > \"$WERB_DATA/child.pid\"\necho $$ > \"$WERB_DATA/server.pid\"\nwait\n")
      File.chmod(0o755, "#{dir}/root/app/serve")
      File.write("#{dir}/root/desktop.conf", "name=T\nversion=1.0.0\nserver=serve %{port}\n")
      alive = ->(pid) { Process.kill(0, pid) && true rescue false }
      [:asked, :window_killed].each do |ending|
        data = "#{dir}/data-#{ending}"
        window = Process.spawn("sleep", "300")
        kept = Process.spawn(keeper, "#{dir}/root", data, "4321", window.to_s)
        sleep 0.1 until File.exist?("#{data}/child.pid") && File.size?("#{data}/server.pid")
        server, child = File.read("#{data}/server.pid").to_i, File.read("#{data}/child.pid").to_i
        assert alive.call(server) && alive.call(child)
        ending == :asked ? Process.kill("TERM", kept) : Process.kill("KILL", window)
        Process.wait(window) if ending == :window_killed
        Process.wait(kept)
        sleep 0.3
        refute alive.call(server), "the server is gone (#{ending})"
        refute alive.call(child), "and so is what the server started (#{ending})"
      ensure
        [window, kept, server, child].compact.each { Process.kill("KILL", _1) rescue nil }
        Process.wait(window) rescue nil
      end
    end
  end

  # The promise of the project: every source file is Ruby.
  def test_every_source_file_is_ruby
    other = Dir.chdir(ROOT) { Dir.glob("{lib,exe,shell,test}/**/*.{c,h,m,mm,cc,cpp,rs,go,js,ts,sh,swift,zig}") }
    assert_empty other
    assert_equal %w[desktop_core.rb desktop_linux.rb desktop_macos.rb desktop_windows.rb identity.rb mobile.rb mobile_android.rb mobile_ios.rb serve.rb serve_windows.rb setup_windows.rb shell.rb], Dir.children("#{ROOT}/shell").sort
    Dir["#{ROOT}/{lib,shell,test}/**/*.rb"].each do |file|
      assert system(RbConfig.ruby, "-c", file, out: File::NULL, err: File::NULL), "#{file} is not valid Ruby"
    end
  end

  def apple_profile(name:, app_id:, kind:, certificate: "CERT-A", expires: "2099-01-01T00:00:00Z")
    <<~XML
      <plist><dict>
        <key>DeveloperCertificates</key><array><data>#{[certificate].pack("m0")}</data></array>
        <key>Entitlements</key><dict>
          <key>application-identifier</key><string>#{app_id}</string>
          <key>get-task-allow</key><#{kind == :development}/>
        </dict>
        <key>ExpirationDate</key><date>#{expires}</date>
        <key>Name</key><string>#{name}</string>
        <key>Platform</key><array><string>iOS</string></array>
        #{"<key>ProvisionedDevices</key><array><string>0000</string></array>" unless kind == :app_store}
        <key>TeamIdentifier</key><array><string>TEAM123456</string></array>
        <key>UUID</key><string>uuid-#{name}</string>
      </dict></plist>
    XML
  end

  def test_apple_identity_and_profile_are_found_for_the_app
    hash = Digest::SHA1.hexdigest("CERT-A").upcase
    identities = Werb::Apple.parse_identities(<<~TEXT)
        1) #{hash} "Apple Development: Ada Lovelace (AAAAAAAAAA)"
        2) #{"B" * 40} "Developer ID Application: Ada Lovelace (TEAM123456)"
           2 valid identities found
    TEXT
    assert_equal ["Apple Development", "Developer ID Application"], identities.map(&:kind)
    assert_equal "Developer ID Application: Ada Lovelace (TEAM123456)", Werb::Apple.developer_id(identities: identities).name
    assert_nil Werb::Apple.developer_id(identities: identities, team: "OTHER")
    twice = identities + [Werb::Apple::Identity.new("C" * 40, "Developer ID Application: Other (OTHER12345)")]
    assert_match(/more than one Developer ID/, assert_raises(Werb::Error) { Werb::Apple.developer_id(identities: twice) }.message)

    any = Werb::Apple.parse_profile(apple_profile(name: "Any app", app_id: "TEAM123456.*", kind: :development), "any")
    own = Werb::Apple.parse_profile(apple_profile(name: "Whale dev", app_id: "TEAM123456.com.example.whale", kind: :development), "own")
    store = Werb::Apple.parse_profile(apple_profile(name: "Whale store", app_id: "TEAM123456.com.example.whale", kind: :app_store), "store")
    foreign = Werb::Apple.parse_profile(apple_profile(name: "Foreign store", app_id: "TEAM123456.com.example.whale", kind: :app_store, certificate: "CERT-Z"), "foreign")
    old = Werb::Apple.parse_profile(apple_profile(name: "Old", app_id: "TEAM123456.com.example.whale", kind: :app_store, expires: "2001-01-01T00:00:00Z"), "old")
    assert_equal %i[development development app_store], [any, own, store].map(&:kind)
    assert_equal "TEAM123456", any.team
    assert any.covers?("com.example.anything")
    refute own.covers?("com.example.other")
    assert old.expired?

    pick = ->(profiles, release:, identifier: "com.example.whale") { Werb::Apple.ios_signing(identifier, release: release, identities: identities, profiles: profiles)&.last&.name }
    # A release takes the App Store profile; a development build the development one made for the app.
    assert_equal "Whale store", pick.call([any, own, store, old, foreign], release: true)
    assert_equal "Whale dev", pick.call([any, own, store], release: false)
    # With no profile made for the app, the one for any app serves, also for a release.
    assert_equal "Any app", pick.call([any, old, foreign], release: true, identifier: "com.example.new")
    # A profile whose certificate is not in the keychain, or that has run out, is no use.
    assert_nil pick.call([old, foreign], release: true)
    assert_match(/need a certificate that is not in the keychain/, Werb::Apple.ios_missing("com.example.whale", identities: identities, profiles: [foreign]))
    assert_match(/no provisioning profile on this Mac covers com.example.new/, Werb::Apple.ios_missing("com.example.new", identities: identities, profiles: [own]))
    assert_match(/no code signing identity/, Werb::Apple.ios_missing("com.example.new", identities: [], profiles: [own]))
  end

  def test_signing_settings_are_checked
    Dir.mktmpdir do |dir|
      File.write("#{dir}/werb.rb", %(Werb.configure do |app|\n  app.url = "https://example.com"\n  app.macos notarise: "werb"\nend\n))
      assert_match(/app.macos does not know notarise/, assert_raises(Werb::Error) { Dir.chdir(dir) { Werb::Config.load.validate! } }.message)
      File.write("#{dir}/werb.rb", %(Werb.configure do |app|\n  app.url = "https://example.com"\n  app.macos identity: "Developer ID Application: A (T)", notarize: "werb"\n  app.ios team: "T"\nend\n))
      assert Dir.chdir(dir) { Werb::Config.load.validate! }
    end
  end

end
