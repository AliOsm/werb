require "fileutils"
require "tmpdir"
require "open3"
require_relative "archive"
require_relative "setup"
require_relative "ios"
require_relative "apple"
require_relative "android"
require_relative "desktop_bundle"

module Werb
  # Assembles the installable app: the shell, the settings and the icon.
  # Nothing of the web app itself is included (it stays on the server), unless
  # the settings ask for a bundled app (app.bundle): see desktop_bundle.rb.
  class Builder
    # The package kinds each system can be built as; the first is the default.
    FORMATS = { "macos" => %w[dmg zip], "windows" => %w[setup zip], "linux" => %w[deb rpm tar zip],
                "ios" => %w[ipa zip], "android" => %w[apk aab] }.freeze

    def self.formats_for(platform) = FORMATS.fetch(platform.split("-").first)

    # `build` assembles the app itself under output/<platform>/. `dist` also
    # wraps it for handing out, as any of FORMATS for this platform (none
    # named means the default), under dist/.
    def initialize(config, output: "build", dist: "dist", platform: Werb.platform, formats: nil, log: nil)
      @config, @platform, @log = config, platform, log
      @build = File.expand_path(output)
      @output, @dist = File.join(File.expand_path(output), platform), File.expand_path(dist)
      @formats = formats.nil? ? [] : (formats.empty? ? [default_format] : formats)
      FileUtils.mkdir_p(@dist) unless @formats.empty?
      unknown = @formats - Builder.formats_for(platform)
      raise Error, "#{platform} cannot be built as #{unknown.join(", ")} (it can be: #{Builder.formats_for(platform).join(", ")})." unless unknown.empty?
    end

    # A .dmg can only be made on a Mac, so elsewhere a macOS app is zipped.
    def default_format
      return "zip" if @platform.start_with?("macos") && !mac_host?
      return "zip" if @platform.include?("simulator") # an .ipa is for iPhones

      Builder.formats_for(@platform).first
    end

    def build
      @config.validate!
      DesktopBundle.check_host!(@platform) if @config.bundled?
      case @platform
      when /\Amacos/   then build_macos
      when /\Awindows/ then build_windows
      when /\Alinux/   then build_linux
      when /\Aios/     then (@mobile = IOS.new(@config, platform: @platform, output: @output, dist: @dist, formats: @formats)).build
      when /\Aandroid/ then (@mobile = Android.new(@config, platform: @platform, output: @output, dist: @dist, formats: @formats)).build
      else raise Error, "Unknown platform #{@platform}."
      end
    end

    # Something the developer should know about what was just built, or nil.
    def note
      if @mobile.respond_to?(:note) && @mobile.note
        @mobile.note
      elsif @note
        @note
      elsif @mobile.respond_to?(:debug_signed?) && @mobile.debug_signed?
        "signed with a debug key: it installs on emulators and on your own phone. `werb dist android` signs it with your key (docs/mobile.md)."
      end
    end

    private

    def build_macos
      shell = Werb.shell(@platform)
      app = File.join(@output, "#{@config.name}.app")
      FileUtils.rm_rf(app)
      FileUtils.mkdir_p(@output)
      macos, resources = File.join(app, "Contents/MacOS"), File.join(app, "Contents/Resources")
      FileUtils.mkdir_p([macos, resources])

      executable = @config.name.gsub(/[^A-Za-z0-9]+/, "")
      FileUtils.cp(shell, File.join(macos, executable))
      FileUtils.chmod(0o755, File.join(macos, executable))

      File.write(File.join(resources, "desktop.conf"), Werb.conf(packaged_settings(resources)))
      has_icon = write_icns(File.join(resources, "AppIcon.icns"))
      File.write(File.join(app, "Contents/Info.plist"), info_plist(executable, has_icon))

      developer = sign_macos(app)

      base = "#{File.join(@dist, @config.name)}-#{@config.version}-#{@platform}"
      result = { app: app }
      @formats.each do |format|
        FileUtils.rm_f("#{base}.#{format}")
        case format
        when "dmg"
          result[:dmg] = disk_image(app, "#{base}.dmg")
          run("codesign", "--force", "--timestamp", "--sign", developer, result[:dmg]) if developer
        when "zip"
          mac_host? ? run("ditto", "-c", "-k", "--keepParent", app, "#{base}.zip") : Archive.zip(app, "#{base}.zip")
          result[:zip] = "#{base}.zip"
        end
      end
      notarize(app, result) if developer
      result
    end

    def macos_signing = @config.data["macos"] || {}

    # Signs the macOS app. `werb build` signs "ad hoc", which lets it run on
    # this Mac. `werb dist` is for other people's Macs, so it signs with your
    # Developer ID when the keychain has one (or app.macos identity: names
    # one), with the hardened runtime and a timestamp, as notarization asks.
    # Answers the Developer ID used, or nil.
    def sign_macos(app)
      return unless mac_host?

      wanted = macos_signing["identity"]
      developer = wanted unless wanted == "-"
      if developer.nil? && wanted.nil? && !@formats.empty? && macos_signing["sign"] != false
        found = Apple.developer_id(team: macos_signing["team"])
        developer, name = found.hash, found.name if found
      end
      unless developer
        run("codesign", "--force", "--deep", "--sign", "-", app)
        @note = "signed ad hoc (no Developer ID in the keychain): it runs on this Mac; other Macs will warn before opening it. See Signing in the README." unless @formats.empty? || wanted || macos_signing["sign"] == false
        return
      end
      run("codesign", "--force", "--options", "runtime", "--timestamp", "--sign", developer, app)
      @note = "signed as #{name || developer}." + (macos_signing["notarize"] ? "" : " Not notarized: other Macs will still warn. Set app.macos notarize: to the name of a notarytool keychain profile (README, Signing).")
      developer
    end

    # Sends each package to Apple's notary service and attaches the answer,
    # so other Macs open the app without a warning. app.macos notarize: names
    # a keychain profile made once with `xcrun notarytool store-credentials`.
    def notarize(app, result)
      profile = macos_signing["notarize"] or return
      packages = result.slice(:dmg, :zip).values
      packages.each do |package|
        run("xcrun", "notarytool", "submit", package, "--keychain-profile", profile.to_s, "--wait")
        run("xcrun", "stapler", "staple", package) if package.end_with?(".dmg")
      end
      @note = "signed and notarized by Apple (#{packages.map { File.basename(_1) }.join(", ")})." unless packages.empty?
    end

    # The usual macOS download: a disk image showing the app beside a
    # shortcut to Applications, to drag one onto the other.
    def disk_image(app, destination)
      raise Error, "A .dmg can only be made on a Mac. Use --zip here." unless mac_host?

      Dir.mktmpdir do |dir|
        FileUtils.cp_r(app, dir, preserve: true)
        File.symlink("/Applications", File.join(dir, "Applications"))
        run("hdiutil", "create", "-volname", @config.name, "-srcfolder", dir, "-fs", "HFS+", "-format", "UDZO", "-imagekey", "zlib-level=9", "-ov", destination)
      end
      destination
    end

    # Windows: a folder holding the program, its settings and its icon.
    def build_windows
      folder = fresh_folder(@config.name)
      shell = Werb.shell(@platform)
      FileUtils.cp(shell, File.join(folder, "#{@config.name}.exe"))
      # The WebView2 loader travels with the shell when it was not linked in.
      Dir[File.join(File.dirname(shell), "*.dll")].each { FileUtils.cp(_1, folder) }
      settings = packaged_settings(folder)
      if (ico = windows_icon)
        File.binwrite(File.join(folder, "icon.ico"), ico)
      end
      File.write(File.join(folder, "desktop.conf"), Werb.conf(settings))
      base = "#{File.join(@dist, @config.name)}-#{@config.version}-#{@platform}"
      result = { app: folder }
      @formats.each do |format|
        case format
        when "zip"   then result[:zip] = Archive.zip(folder, "#{base}.zip")
        when "setup" then result[:setup] = Setup.write(folder, "#{base}-setup.exe", @config)
        end
      end
      result
    end

    # Linux: a folder holding the program, its settings, its icon and a launcher entry.
    def build_linux
      folder = fresh_folder(@config.slug)
      executable = @config.slug
      FileUtils.cp(Werb.shell(@platform), File.join(folder, executable))
      FileUtils.chmod(0o755, File.join(folder, executable))
      settings = packaged_settings(folder)
      File.write(File.join(folder, "desktop.conf"), Werb.conf(settings))
      File.write(File.join(folder, "#{executable}.desktop"), <<~ENTRY)
        [Desktop Entry]
        Type=Application
        Name=#{@config.name}
        Exec=#{executable}
        Icon=#{settings["icon"] ? File.basename(settings["icon"], ".*") : executable}
        Terminal=false
        Categories=#{@config.categories.join(";")};
      ENTRY
      base = "#{File.join(@dist, @config.slug)}-#{@config.version}-#{@platform}"
      result = { app: folder }
      @formats.each do |format|
        case format
        when "deb" then result[:deb] = debian_package(folder, executable, settings)
        when "rpm" then result[:rpm] = rpm_package(folder, executable, settings)
        when "tar" then result[:tar] = Archive.tar_gz(folder, "#{base}.tar.gz")
        when "zip" then result[:zip] = Archive.zip(folder, "#{base}.zip")
        end
      end
      result
    end

    # What a Linux package installs, as [absolute path, mode, contents]: the
    # app under /opt, with an entry and an icon for the applications menu.
    def linux_files(folder, executable, settings)
      home = "/opt/#{executable}"
      files = [executable, "desktop.conf", settings["icon"], settings.dig("splash", "html")].compact.uniq.map do |name|
        [File.join(home, name), name == executable ? 0o755 : 0o644, File.binread(File.join(folder, name))]
      end
      # A bundled app: everything else in the folder (the web app, what runs it), file by file.
      if @config.bundled?
        listed = files.map { _1[0] }
        Dir.glob(File.join(folder, "**", "*"), File::FNM_DOTMATCH).select { File.file?(_1) }.sort.each do |path|
          inside = File.join(home, path.delete_prefix("#{folder}/"))
          files << [inside, File.stat(path).mode & 0o777, File.binread(path)] unless listed.include?(inside) || path.end_with?(".desktop")
        end
      end
      icon = settings["icon"] && File.extname(settings["icon"])
      files << ["/usr/share/pixmaps/#{executable}#{icon}", 0o644, File.binread(File.join(folder, settings["icon"]))] if icon
      files << ["/usr/share/applications/#{executable}.desktop", 0o644, <<~ENTRY]
        [Desktop Entry]
        Type=Application
        Name=#{@config.name}
        Comment=#{@config.description}
        Exec=#{home}/#{executable}
        Icon=#{icon ? executable : "application-x-executable"}
        Terminal=false
        Categories=#{@config.categories.join(";")};
      ENTRY
      files
    end

    # A .deb for Debian and Ubuntu, written here in Ruby.
    def debian_package(folder, executable, settings)
      architecture = @platform.end_with?("arm64") ? "arm64" : "amd64"
      files = linux_files(folder, executable, settings)
      control = <<~CONTROL
        Package: #{executable}
        Version: #{@config.version}
        Section: utils
        Priority: optional
        Architecture: #{architecture}
        Maintainer: #{@config.maintainer}
        Installed-Size: #{(files.sum { _3.bytesize } / 1024.0).ceil}
        Depends: libgtk-3-0, libwebkit2gtk-4.1-0
        #{"Homepage: #{@config.homepage}\n" if @config.homepage}Description: #{@config.description.lines.first.to_s.strip}
      CONTROL
      Archive.deb(File.join(@dist, "#{executable}_#{@config.version}_#{architecture}.deb"), control: control, files: files)
    end

    # An .ico can hold at most 256 pixels. A larger icon is scaled down where
    # this machine has a tool for it (macOS); elsewhere the .ico is left out.
    def windows_icon
      own = @config.icon_for("windows")
      return File.binread(own) if own

      icon = @config.icon_path
      return nil unless icon && File.extname(icon).casecmp?(".png")

      png = File.binread(icon)
      width, = Archive.png_size(png)
      if width && width > 256 && mac_host?
        Dir.mktmpdir do |dir|
          small = File.join(dir, "icon-256.png")
          run("sips", "-z", "256", "256", icon, "--out", small)
          png = File.binread(small)
        end
      end
      Archive.ico(png)
    end

    # An .rpm for Fedora, RHEL and openSUSE. Unlike the other packages this
    # one needs a tool: rpmbuild.
    def rpm_package(folder, executable, settings)
      rpmbuild = ENV.fetch("PATH", "").split(File::PATH_SEPARATOR).map { File.join(_1, "rpmbuild") }.find { File.executable?(_1) }
      raise Error, "An .rpm needs rpmbuild. Install it (Debian/Ubuntu: apt install rpm · Fedora: dnf install rpm-build · macOS: brew install rpm), or use --deb or --tar." unless rpmbuild

      architecture = @platform.end_with?("arm64") ? "aarch64" : "x86_64"
      files = linux_files(folder, executable, settings)
      Dir.mktmpdir do |dir|
        stage = File.join(dir, "stage")
        files.each do |path, mode, body|
          FileUtils.mkdir_p(File.dirname(stage + path))
          File.binwrite(stage + path, body)
          File.chmod(mode, stage + path)
        end
        spec = File.join(dir, "#{executable}.spec")
        File.write(spec, <<~SPEC)
          %global debug_package %{nil}
          %global __os_install_post %{nil}
          %global _build_id_links none
          Name: #{executable}
          Version: #{@config.version}
          Release: 1
          Summary: #{@config.description.gsub("%", "%%")}
          License: #{@config.license.gsub("%", "%%")}
          #{"URL: #{@config.homepage}\n" if @config.homepage}BuildArch: #{architecture}
          AutoReqProv: no
          Requires: gtk3, webkit2gtk4.1

          %description
          #{@config.description.gsub("%", "%%")}

          %install
          cp -a "#{stage}/." "%{buildroot}/"

          %files
          #{files.map { |path, mode, _| "%attr(#{mode.to_s(8)}, root, root) \"#{path}\"" }.join("\n")}
          %dir /opt/#{executable}
        SPEC
        run(rpmbuild, "-bb", "--target", architecture, "--define", "_topdir #{dir}/rpmbuild", "--define", "_rpmdir #{dir}/out", spec)
        built = Dir[File.join(dir, "out", "**", "*.rpm")].first or raise Error, "rpmbuild did not produce an .rpm."
        destination = File.join(@dist, File.basename(built))
        FileUtils.mv(built, destination)
        destination
      end
    end

    def fresh_folder(name)
      folder = File.join(@output, name)
      FileUtils.rm_rf(folder)
      FileUtils.mkdir_p(folder)
      folder
    end

    def mac_host? = Werb.platform.start_with?("macos")

    # The settings as the shell reads them from inside the app, with files copied alongside.
    def packaged_settings(resources)
      settings = @config.shell_data.merge("url" => @config.url)
      if @config.bundled?
        # The app itself goes in; the window shows its own server, not an address.
        settings.delete("url")
        settings.merge!(DesktopBundle.new(@config, platform: @platform, cache: File.join(@output, ".cache"), skip: [@build, @dist], log: @log).install(resources))
      end
      own = @platform.start_with?("linux") && @config.icon_for("linux")
      if (icon = own || @config.icon_path)
        FileUtils.cp(icon, File.join(resources, "icon#{File.extname(icon)}"))
        settings["icon"] = "icon#{File.extname(icon)}"
      else
        settings.delete("icon")
      end
      if (html = @config.splash_html_path)
        FileUtils.cp(html, File.join(resources, "splash.html"))
        settings["splash"] = settings["splash"].merge("html" => "splash.html")
      end
      settings
    end

    def write_icns(destination)
      if (own = @config.icon_for("macos"))
        FileUtils.cp(own, destination)
        return true
      end

      icon = @config.icon_path
      return false unless icon && File.extname(icon).casecmp?(".png")

      unless mac_host?
        icns = Archive.icns(File.binread(icon))
        File.binwrite(destination, icns) if icns
        return !icns.nil?
      end

      Dir.mktmpdir do |dir|
        iconset = File.join(dir, "AppIcon.iconset")
        FileUtils.mkdir_p(iconset)
        # Sizes above the source image would only be blurry copies that add weight.
        source = Open3.capture2e("sips", "-g", "pixelWidth", icon).first[/pixelWidth: (\d+)/, 1].to_i
        [16, 32, 128, 256, 512].select { |size| size == 16 || size <= source }.each do |size|
          run("sips", "-z", size.to_s, size.to_s, icon, "--out", File.join(iconset, "icon_#{size}x#{size}.png"))
          next if size * 2 > source && size > 16

          run("sips", "-z", (size * 2).to_s, (size * 2).to_s, icon, "--out", File.join(iconset, "icon_#{size}x#{size}@2x.png"))
        end
        run("iconutil", "-c", "icns", iconset, "-o", destination)
      end
      true
    end

    # MallocSpaceEfficient asks macOS's allocator to favour memory over speed.
    # The app's own process does little work, so it loses nothing and comes out
    # about 2 MB (8%) lighter.
    def info_plist(executable, has_icon)
      entries = {
        "CFBundleName" => @config.name, "CFBundleDisplayName" => @config.name,
        "CFBundleIdentifier" => @config.identifier, "CFBundleExecutable" => executable,
        "CFBundleShortVersionString" => @config.version, "CFBundleVersion" => @config.version,
        "CFBundlePackageType" => "APPL", "LSMinimumSystemVersion" => "11.0",
        "LSApplicationCategoryType" => "public.app-category.productivity"
      }
      entries["NSHumanReadableCopyright"] = @config.copyright if @config.copyright
      entries["CFBundleIconFile"] = "AppIcon" if has_icon
      strings = entries.map { |key, value| "  <key>#{key}</key><string>#{escape(value)}</string>" }.join("\n")
      <<~PLIST
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        #{strings}
          <key>NSHighResolutionCapable</key><true/>
          <key>LSEnvironment</key><dict><key>MallocSpaceEfficient</key><string>1</string></dict>
        </dict></plist>
      PLIST
    end

    def escape(text) = text.to_s.gsub("&", "&amp;").gsub("<", "&lt;").gsub(">", "&gt;")

    def run(*command)
      output, status = Open3.capture2e(*command)
      raise Error, "#{command.first} failed: #{output.strip}" unless status.success?
    end
  end
end
