require "rake/testtask"
require "fileutils"

Rake::TestTask.new(:test) do |t|
  t.libs << "lib" << "test"
  t.pattern = "test/*_test.rb"
  t.warning = false
end

task default: :test

# The shell is Ruby (shell/*.rb) compiled to a native program by Spinel
# (https://github.com/matz/spinel). Point SPINEL at its `spinel` command.
SPINEL = ENV["SPINEL"] || "vendor/spinel/spinel"
WINDOWS = RUBY_PLATFORM.match?(/mingw|mswin/)

desc "Build the shell for this system into build/"
task :shell do
  FileUtils.mkdir_p("build")
  output = WINDOWS ? "build/werb.exe" : "build/werb"
  # SPINEL_CC names the C compiler Spinel drives, where the default one is too old for -Oz.
  compiler = ENV["SPINEL_CC"] ? ["--cc=#{ENV["SPINEL_CC"]}"] : []
  sh SPINEL, "shell/shell.rb", "-O", "z", "--gc=none", *compiler, "-o", output
  sh "strip", output
  puts "#{output}: #{File.size(output)} bytes"
  # The program that keeps a bundled app's server (shell/serve.rb), beside it.
  keeper = WINDOWS ? "build/werb-serve.exe" : "build/werb-serve"
  sh SPINEL, "shell/serve.rb", "-O", "z", "--gc=none", *compiler, "-o", keeper
  sh "strip", keeper
  puts "#{keeper}: #{File.size(keeper)} bytes"
end

namespace :shell do
  desc "Build the Windows shell from macOS or Linux (needs mingw-w64 and a Spinel built for it)"
  task :windows do
    spinel  = ENV["SPINEL_MINGW"] || "vendor/spinel-mingw/bin/spinel"
    runtime = ENV["SPINEL_MINGW_RUNTIME"] || "vendor/spinel-mingw-lto/lib"
    out = "build/windows-x86_64"
    FileUtils.mkdir_p(out)
    sh spinel, "shell/shell.rb", "-O", "z", "--gc=none", "--cc=x86_64-w64-mingw32-gcc", "-c", "--force", "-o", "#{out}/shell_gen.c"
    sh "x86_64-w64-mingw32-gcc", *%w[-Os -flto -Wno-lto-type-mismatch -ffunction-sections -fno-jump-tables -ffp-contract=off],
       "-I#{runtime}", "-I#{runtime}/regexp", "-I#{runtime}/win32",
       *%w[-D_FILE_OFFSET_BITS=64 -DWIN32_LEAN_AND_MEAN -D_WIN32_WINNT=0x0A00 -DWINVER=0x0A00 -mcmodel=small
           -D_UCRT -D__MSVCRT_VERSION__=0xE00 -DSP_INT_OVERFLOW_MODE_RAISE],
       "#{out}/shell_gen.c", "#{runtime}/libspinel_rt_nogc.a", "-static", "-L#{runtime}/win32",
       *%w[-lm -lole32 -loleaut32 -lcrypt32 -luser32 -lws2_32 -lbcrypt -lwinpthread -lucrt
           -Wl,--stack,8388608 -Wl,--gc-sections -mwindows -s],
       "-o", "#{out}/werb.exe"
    puts "#{out}/werb.exe: #{File.size("#{out}/werb.exe")} bytes"
    sh spinel, "shell/serve.rb", "-O", "z", "--gc=none", "--cc=x86_64-w64-mingw32-gcc", "-c", "--force", "-o", "#{out}/serve_gen.c"
    sh "x86_64-w64-mingw32-gcc", *%w[-Os -flto -Wno-lto-type-mismatch -ffunction-sections -fno-jump-tables -ffp-contract=off],
       "-I#{runtime}", "-I#{runtime}/regexp", "-I#{runtime}/win32",
       *%w[-D_FILE_OFFSET_BITS=64 -DWIN32_LEAN_AND_MEAN -D_WIN32_WINNT=0x0A00 -DWINVER=0x0A00 -mcmodel=small
           -D_UCRT -D__MSVCRT_VERSION__=0xE00 -DSP_INT_OVERFLOW_MODE_RAISE],
       "#{out}/serve_gen.c", "#{runtime}/libspinel_rt_nogc.a", "-static", "-L#{runtime}/win32",
       *%w[-lm -lole32 -loleaut32 -lcrypt32 -luser32 -lws2_32 -lbcrypt -lwinpthread -lucrt -ladvapi32
           -Wl,--stack,8388608 -Wl,--gc-sections -mwindows -s],
       "-o", "#{out}/werb-serve.exe"
    puts "#{out}/werb-serve.exe: #{File.size("#{out}/werb-serve.exe")} bytes"
  end
end

# Runs a shell and answers whether it reported showing a page. With no
# address the program is a packaged app and shows the one in its settings.
def shows_page?(program, *address)
  require "open3"
  env = { "WERB_DEBUG" => "1", "WERB_QUIT_AFTER" => "25" }
  if WINDOWS
    # A window program on Windows has no console; its trace is collected in a file.
    system(env, [program, program], *address, err: "smoke.log")
    output = File.read("smoke.log")
  else
    output, = Open3.capture2e(env, [program, program], *address)
  end
  puts output
  output.include?("first page shown")
end

desc "Open a page with a shell and check that it appears: rake smoke[path/to/werb]"
task :smoke, [:shell] do |_, args|
  shell = args[:shell] || (WINDOWS ? "build/werb.exe" : "build/werb")
  abort "The shell did not show a page." unless shows_page?(shell, "https://example.com")
end

desc "Package a sample app for this system, install it as a user would, and run it"
task :packages do
  require "tmpdir"
  werb = File.expand_path("exe/werb")
  Dir.mktmpdir do |dir|
    FileUtils.mkdir_p(%W[#{dir}/bin #{dir}/config])
    File.write("#{dir}/bin/rails", "")
    File.write("#{dir}/config/werb.rb", <<~RUBY)
      Werb.configure do |app|
        app.name = "Werb Sample"
        app.url = "https://example.com"
        app.publisher = "Werb"
        app.email = "sample@example.com"
        app.description = "A sample app packaged by werb"
      end
    RUBY
    Dir.chdir(dir) do
      sh RbConfig.ruby, werb, "dist"
      case RbConfig::CONFIG["host_os"]
      when /darwin/
        image = Dir["dist/*.dmg"].first or abort "No .dmg was made."
        sh "hdiutil", "attach", "-nobrowse", "-readonly", "-mountpoint", "#{dir}/volume", image
        begin
          abort "No Applications shortcut in the disk image." unless File.symlink?("volume/Applications")
          abort "The app in the disk image did not show a page." unless shows_page?("volume/Werb Sample.app/Contents/MacOS/WerbSample")
        ensure
          sh "hdiutil", "detach", "#{dir}/volume"
        end
      when /linux/
        package = Dir["dist/*.deb"].first or abort "No .deb was made."
        sh "sudo", "apt-get", "install", "-y", "./#{package}"
        abort "No menu entry was installed." unless File.exist?("/usr/share/applications/werb-sample.desktop")
        abort "The installed app did not show a page." unless shows_page?("/opt/werb-sample/werb-sample")
        sh "sudo", "apt-get", "remove", "-y", "werb-sample"
        abort "Removing the package left the app behind." if File.exist?("/opt/werb-sample/werb-sample")
      when /mingw|mswin/
        setup = Dir["dist/*-setup.exe"].first or abort "No setup program was made."
        home = "#{ENV["LOCALAPPDATA"]}/Programs/Werb Sample".tr("\\", "/")
        app = "#{home}/Werb Sample.exe"
        shortcut = "#{ENV["APPDATA"]}/Microsoft/Windows/Start Menu/Programs/Werb Sample.lnk".tr("\\", "/")
        key = 'HKCU\Software\Microsoft\Windows\CurrentVersion\Uninstall\Werb Sample'
        system([setup.tr("/", "\\")] * 2, "--silent")
        puts Dir.children(home).sort.inspect if File.directory?(home)
        abort "Setup did not install the app." unless File.exist?(app) && File.exist?("#{home}/WebView2Loader.dll") && File.exist?("#{home}/desktop.conf")
        abort "Setup did not add a Start Menu shortcut." unless File.exist?(shortcut)
        abort "Setup did not register the app." unless system("reg", "query", key, "/v", "UninstallString")
        abort "The installed app did not show a page." unless shows_page?(app.tr("/", "\\"))
        system(app.tr("/", "\\"), "--uninstall", "--silent")
        sleep 8
        abort "Uninstalling left the app behind." if File.exist?(app) || File.directory?(home)
        abort "Uninstalling left the shortcut behind." if File.exist?(shortcut)
        abort "Uninstalling left the registration behind." if system("reg", "query", key, out: File::NULL, err: File::NULL)
      end
    end
  end
  puts "Packages: OK"
end

# ── Mobile shells ──
#
# The same Ruby (shell/mobile.rb), compiled by Spinel to C on this machine and
# then to a program for the phone by that system's own compiler: Xcode's for
# iOS, the Android NDK's for Android. Spinel's runtime library is built for
# the phone the same way, from Spinel's own sources, into build/.
SPINEL_HOME = File.dirname(File.realpath(SPINEL)).then { File.directory?("#{_1}/lib") ? _1 : File.dirname(_1) } rescue nil
# Compiled for size, as one whole (-flto): the phone's compiler then drops and
# folds what the shell never uses, across Spinel's runtime and the shell alike.
SMALL = %w[-Oz -flto -fno-unwind-tables -fno-asynchronous-unwind-tables -fmerge-all-constants].freeze
# (No sp_bigint: the shell is compiled with --no-bigint, so Spinel's few-byte
# stand-in, lib/nobigint/sp_bigint_none.c, takes the place of big numbers.)
RUNTIME_MEMBERS = %w[sp_crypto sp_pack sp_time sp_core sp_net sp_system sp_gc sp_slab sp_alloc sp_dtoa sp_marshal
                     sp_format sp_format_nf sp_string sp_inspect sp_poly_cold sp_array sp_str sp_str_cold sp_str_crypt sp_hash
                     sp_proc sp_exc sp_re sp_random sp_fiber sp_sched sp_io sp_iobuffer sp_cold sp_enum_str sp_process
                     sp_process_status sp_rtclass sp_dsend sp_gc_none].freeze
RUNTIME_REGEXP = %w[re_compile re_exec re_utf8 unicase re_spinel].freeze

# Spinel's runtime for another system: build/<name>/libspinel_rt_nogc.a.
def spinel_runtime(name, compiler, archiver: "ar", flags: [])
  abort "Point SPINEL at the spinel command of a Spinel checkout." unless SPINEL_HOME
  lib, out = "#{SPINEL_HOME}/lib", "build/#{name}/runtime"
  archive = "build/#{name}/libspinel_rt_nogc.a"
  return archive if File.exist?(archive)

  FileUtils.mkdir_p(out)
  common = %w[-c -Wno-all] + SMALL + %w[ -ffunction-sections -fdata-sections -ffp-contract=off -DSP_GC_NONE] + flags + ["-I#{lib}", "-I#{lib}/regexp", "-I#{lib}/regexp/shim"]
  sources = ["#{lib}/nobigint/sp_bigint_none.c"] + RUNTIME_REGEXP.map { "#{lib}/regexp/#{_1}.c" } + RUNTIME_MEMBERS.map { "#{lib}/#{_1}.c" }
  sources.each_slice(8) do |group|
    group.map { |source| Thread.new { sh(*compiler, *common, source, "-o", "#{out}/#{File.basename(source, ".c")}.o", verbose: false) } }.each(&:join)
  end
  sh(archiver, "rcs", archive, *sources.map { "#{out}/#{File.basename(_1, ".c")}.o" }, verbose: false)
  archive
end

# shell/mobile.rb → C (by Spinel) → a program for `name` (by `compiler`).
def mobile_shell(name, compiler, output, flags: [], link: [])
  runtime = spinel_runtime(name, compiler, flags: flags)
  generated = "build/#{name}/mobile_gen.c"
  sh SPINEL, "shell/mobile.rb", "-O", "z", "--gc=none", "--no-bigint", "--cc=#{compiler.join(" ")}", "-c", "--force", "-o", generated
  FileUtils.mkdir_p(File.dirname(output))
  sh(*compiler, *SMALL, *%w[-Wno-all -ffunction-sections -fdata-sections -ffp-contract=off -DSP_INT_OVERFLOW_MODE_RAISE], *flags,
     "-I#{SPINEL_HOME}/lib", "-I#{SPINEL_HOME}/lib/regexp", generated, runtime, *link, "-lm", "-o", output)
  puts "#{output}: #{File.size(output)} bytes"
end

IOS_MINIMUM = "15.0"
IOS_LINK = %w[-framework UIKit -framework WebKit -framework Foundation -lobjc -Wl,-dead_strip].freeze

namespace :shell do
  desc "Build the iOS shells: iPhone (arm64) and the Simulator on Apple Silicon (needs Xcode)"
  task :ios do
    { "ios-arm64" => ["iphoneos", "arm64-apple-ios#{IOS_MINIMUM}"],
      "ios-simulator-arm64" => ["iphonesimulator", "arm64-apple-ios#{IOS_MINIMUM}-simulator"] }.each do |name, (sdk, target)|
      compiler = ["xcrun", "--sdk", sdk, "clang", "-target", target]
      mobile_shell(name, compiler, "shells/#{name}/werb", link: IOS_LINK)
      sh "xcrun", "--sdk", sdk, "strip", "-x", "shells/#{name}/werb"
      puts "shells/#{name}/werb: #{File.size("shells/#{name}/werb")} bytes"
    end
  end
end

# Android: the NDK's compiler, found in the Android SDK (ANDROID_NDK, else the newest under ANDROID_HOME/ndk).
def android_ndk
  home = ENV["ANDROID_NDK"] || Dir[File.join(ENV["ANDROID_HOME"] || File.expand_path("~/Library/Android/sdk"), "ndk", "*")].max_by { Gem::Version.new(File.basename(_1)) }
  tools = home && Dir[File.join(home, "toolchains/llvm/prebuilt/*/bin")].first
  tools or abort "The Android NDK was not found. Set ANDROID_NDK to its folder."
end

ANDROID_MINIMUM = 24 # Android 7

namespace :shell do
  desc "Build the Android shells: libwerb.so for arm64 (phones) and x86_64 (emulators on Intel and AMD); needs the Android NDK"
  task :android do
    tools = android_ndk
    { "android-arm64" => "aarch64", "android-x86_64" => "x86_64" }.each do |name, processor|
      compiler = ["#{tools}/#{processor}-linux-android#{ANDROID_MINIMUM}-clang"]
      # (The definition lets the runtime name functions newer than Android 7, such as
      # the ones behind Exception#backtrace; the shell does not call them.)
      runtime = spinel_runtime(name, compiler, archiver: "#{tools}/llvm-ar", flags: %w[-fPIC -D__ANDROID_UNAVAILABLE_SYMBOLS_ARE_WEAK__])
      generated = "build/#{name}/mobile_gen.c"
      # A library, not a program: Android loads it and calls Shell.created, after
      # which werb_boot runs what a program would have run at its start.
      sh SPINEL, "shell/mobile.rb", "-O", "z", "--gc=none", "--no-bigint", "--cc=#{compiler.join(" ")}", "-c", "--force",
         "--ext-init", "werb_boot", "--ext-entry", "Shell.created", "-o", generated
      output = "shells/#{name}/werb"
      FileUtils.mkdir_p(File.dirname(output))
      sh(*compiler, *SMALL, *%w[-Wno-all -fPIC -D__ANDROID_UNAVAILABLE_SYMBOLS_ARE_WEAK__ -ffunction-sections -fdata-sections -ffp-contract=off -DSP_INT_OVERFLOW_MODE_RAISE],
         "-I#{SPINEL_HOME}/lib", "-I#{SPINEL_HOME}/lib/regexp", generated, runtime,
         *%w[-shared -Wl,-soname,libwerb.so -Wl,--exclude-libs,ALL -Wl,--gc-sections -Wl,--icf=all -Wl,-z,max-page-size=16384 -landroid -llog -lm],
         "-o", output)
      sh "#{tools}/llvm-strip", "--strip-unneeded", output
      puts "#{output}: #{File.size(output)} bytes"
    end
  end
end

# A sample app for the phone smoke tests: example.com under the name Werb Sample.
def in_mobile_sample
  require "tmpdir"
  Dir.mktmpdir do |dir|
    File.write("#{dir}/werb.rb", <<~RUBY)
      Werb.configure do |app|
        app.name = "Werb Sample"
        app.url = "https://example.com"
        app.identifier = "dev.werb.sample"
      end
    RUBY
    Dir.chdir(dir) { yield }
  end
end

# Waits up to a minute for the shell's trace to say that the page is up.
def page_shown?
  60.times do
    return true if yield.include?("first page shown")

    sleep 1
  end
  false
end

namespace :smoke do
  desc "Run a sample app in the iOS Simulator and check that its page appears: rake smoke:ios[simulator]"
  task :ios, [:device] do |_, args|
    werb = File.expand_path("exe/werb")
    in_mobile_sample do
      command = [RbConfig.ruby, werb, "preview", "ios", "--no-window", *(args[:device] ? ["--device", args[:device]] : [])]
      runner = Process.spawn({ "WERB_DEBUG" => "1" }, *command, out: "trace.log", err: [:child, :out])
      shown = page_shown? { File.read("trace.log") }
      puts File.read("trace.log")
      system("xcrun", "simctl", "terminate", args[:device] || "booted", "dev.werb.sample")
      Process.wait(runner)
      abort "The iOS app did not show a page." unless shown
    end
  end

  desc "Run a sample app on the connected Android emulator or phone and check that its page appears: rake smoke:android[serial]"
  task :android, [:device] do |_, args|
    werb = File.expand_path("exe/werb")
    adb = ["adb", *(args[:device] ? ["-s", args[:device]] : [])]
    in_mobile_sample do
      system(*adb, "logcat", "-c")
      sh({ "WERB_DEBUG" => "1" }, RbConfig.ruby, werb, "preview", "android", "--no-wait", *(args[:device] ? ["--device", args[:device]] : []))
      shown = page_shown? { IO.popen([*adb, "logcat", "-d", "-s", "werb"], &:read) }
      puts IO.popen([*adb, "logcat", "-d", "-s", "werb"], &:read)
      system(*adb, "shell", "am", "force-stop", "dev.werb.sample")
      abort "The Android app did not show a page." unless shown
    end
  end
end

# One sample project for the phone package checks: a werb.rb with an icon,
# a version and a build number, signed with a throwaway key made here
# (in the temporary folder, gone with it).
def in_release_sample
  require "tmpdir"
  require "openssl"
  $LOAD_PATH.unshift(File.expand_path("lib")) unless $LOAD_PATH.include?(File.expand_path("lib"))
  require "werb"
  require "werb/image"
  Dir.mktmpdir do |dir|
    File.binwrite("#{dir}/icon.png", Werb::Image.solid(512, 512, "#cc2233").to_png)
    key = OpenSSL::PKey::RSA.new(2048)
    certificate = OpenSSL::X509::Certificate.new
    certificate.version, certificate.serial = 2, 1
    certificate.subject = certificate.issuer = OpenSSL::X509::Name.parse("/CN=werb package check")
    certificate.public_key, certificate.not_before, certificate.not_after = key.public_key, Time.now - 60, Time.now + 86_400
    certificate.sign(key, OpenSSL::Digest.new("SHA256"))
    File.binwrite("#{dir}/throwaway.p12", OpenSSL::PKCS12.create("throwaway", "release", key, certificate).to_der)
    File.write("#{dir}/werb.rb", <<~RUBY)
      Werb.configure do |app|
        app.name = "Werb Sample"
        app.url = "https://example.com"
        app.identifier = "dev.werb.sample"
        app.version = "1.2.3"
        app.icon "icon.png", background: "#0b1020"
        app.splash background: "#0b1020", color: "#ffffff"
        app.mobile build: 45
        app.android keystore: "throwaway.p12", password: "throwaway", processors: %w[arm64 x86_64] # x86_64 too: GitHub's emulator
        app.ios identity: "-" # ad hoc: proves the signing step; a real identity signs for iPhones
      end
    RUBY
    Dir.chdir(dir) { yield dir }
  end
end

namespace :packages do
  desc "From one werb.rb: build and package for Android, install the release .apk on the emulator or phone, and check its page: rake packages:android[serial]"
  task :android, [:serial] do |_, args|
    require "tmpdir"
    werb = [RbConfig.ruby, File.expand_path("exe/werb")]
    home = { "WERB_HOME" => File.join(ENV["RUNNER_TEMP"] || Dir.tmpdir, "werb-package-check"), "WERB_DEBUG" => "1" }
    adb = ["adb", *(args[:serial] ? ["-s", args[:serial]] : [])]
    in_release_sample do
      sh home, *werb, "build", "android" # the development build
      sh home, *werb, "dist", "android"  # the release
      apk = "dist/Werb Sample-1.2.3-android.apk"
      abort "No release .apk was made." unless File.exist?(apk)
      system(*adb, "uninstall", "dev.werb.sample", out: File::NULL, err: File::NULL)
      sh(*adb, "install", apk)
      package = IO.popen([*adb, "shell", "dumpsys", "package", "dev.werb.sample"], &:read)
      abort "The installed app is not version 1.2.3, build 45." unless package.include?("versionName=1.2.3") && package.include?("versionCode=45")
      abort "The release can be debugged." if package[/pkgFlags=\[[^\]]*\]/].to_s.include?("DEBUGGABLE")
      system(*adb, "shell", "setprop", "debug.werb", "1")
      system(*adb, "logcat", "-c")
      sh(*adb, "shell", "am", "start", "-n", "dev.werb.sample/werb.Screen")
      shown = page_shown? { IO.popen([*adb, "logcat", "-d", "-s", "werb"], &:read) }
      puts IO.popen([*adb, "logcat", "-d", "-s", "werb"], &:read)
      FileUtils.mkdir_p(home["WERB_HOME"])
      File.binwrite(File.join(home["WERB_HOME"], "android-release.png"), IO.popen([*adb, "exec-out", "screencap", "-p"], &:read))
      puts IO.popen([*adb, "logcat", "-d", "-t", "300"], &:read).lines.grep(/dev\.werb\.sample|AndroidRuntime|Fatal signal|DEBUG/).last(40) unless shown
      system(*adb, "shell", "am", "force-stop", "dev.werb.sample")
      abort "The Android release did not show a page." unless shown
      puts "Android: dist/#{File.basename(apk)} installed, version 1.2.3 (45), not debuggable, page shown."
    end
  end

  desc "From one werb.rb: build and package for iOS, check the .ipa, install the release in the Simulator and check its page: rake packages:ios[simulator]"
  task :ios, [:simulator] do |_, args|
    require "tmpdir"
    werb = [RbConfig.ruby, File.expand_path("exe/werb")]
    home = { "WERB_HOME" => File.join(ENV["RUNNER_TEMP"] || Dir.tmpdir, "werb-package-check"), "WERB_DEBUG" => "1" }
    in_release_sample do
      require "werb/ios"
      sh home, *werb, "build", "ios", "ios-simulator" # the development builds
      sh home, *werb, "dist", "ios"                   # the release for iPhones
      sh home, *werb, "dist", "ios-simulator"         # the release for the Simulator

      # For iPhones: the .ipa's layout and its signature (ad hoc here).
      ipa = "dist/Werb Sample-1.2.3-ios.ipa"
      abort "No .ipa was made." unless File.exist?(ipa)
      sh "ditto", "-x", "-k", ipa, "ipa"
      app = "ipa/Payload/Werb Sample.app"
      abort "The .ipa does not hold Payload/Werb Sample.app." unless File.exist?("#{app}/Info.plist") && File.exist?("#{app}/WerbSample")
      sh "codesign", "--verify", "--strict", app
      info = IO.popen(["plutil", "-convert", "json", "-o", "-", "#{app}/Info.plist"], &:read)
      abort "The .ipa is not version 1.2.3, build 45, for iPhones." unless info.include?('"CFBundleShortVersionString":"1.2.3"') && info.include?('"CFBundleVersion":"45"') && info.include?("iPhoneOS")
      abort "The release allows plain http to this computer." if info.include?("NSAllowsLocalNetworking")
      abort "The .ipa has no icons or launch image." unless File.exist?("#{app}/AppIcon60x60@3x.png") && File.exist?("#{app}/WerbLaunch@2x.png")
      puts "iOS: #{ipa} holds a signed (ad hoc) app, version 1.2.3 (45), with icons and launch image. A real iPhone needs your identity and profile."

      # The Simulator: the release from dist/, unzipped, installed and started.
      sh "ditto", "-x", "-k", "dist/Werb Sample-1.2.3-ios-simulator.zip", "simulator"
      device = Werb::Simulator.pick(args[:simulator])
      Werb::Simulator.boot(device)
      device = device["udid"]
      system("xcrun", "simctl", "uninstall", device, "dev.werb.sample", out: File::NULL, err: File::NULL)
      sh "xcrun", "simctl", "install", device, "simulator/Werb Sample.app"
      # A simulator that has only just started sometimes swallows the first
      # launch (the app never runs, and nothing is printed): the launch is
      # tried a second time before the check gives up, and everything the
      # launch printed is shown, so that a failure says what happened.
      runner, shown = nil, false
      2.times do |attempt|
        runner = Process.spawn({ "SIMCTL_CHILD_WERB_DEBUG" => "1" }, "xcrun", "simctl", "launch", "--console-pty", "--terminate-running-process", device, "dev.werb.sample", out: "trace.log", err: [:child, :out])
        shown = page_shown? { File.read("trace.log") }
        puts File.read("trace.log")
        break if shown

        puts "No page after a minute (launch #{attempt + 1} of 2)."
        system("xcrun", "simctl", "terminate", device, "dev.werb.sample", out: File::NULL, err: File::NULL)
        Process.wait(runner)
      end
      FileUtils.mkdir_p(home["WERB_HOME"])
      system("xcrun", "simctl", "io", device, "screenshot", File.join(home["WERB_HOME"], "ios-release.png"), out: File::NULL, err: File::NULL)
      system("xcrun", "simctl", "terminate", device, "dev.werb.sample")
      Process.wait(runner)
      abort "The iOS release did not show a page in the Simulator." unless shown
      puts "iOS Simulator: dist/Werb Sample-1.2.3-ios-simulator.zip installed, page shown."
    end
  end

  desc "Both of the above: rake packages:mobile[simulator,serial]"
  task :mobile, [:simulator, :serial] do |_, args|
    Rake::Task["packages:android"].invoke(args[:serial])
    Rake::Task["packages:ios"].invoke(args[:simulator])
    puts "Packages (mobile): OK"
  end
end

desc "Package the bundled sample app (its server, Ruby and gems inside) for this system, as versions 1.0.0 and 1.1.0, into bundled-dist/"
task "bundled:packages" do
  require "tmpdir"
  require_relative "test/bundled_sample"
  werb = File.expand_path("exe/werb")
  dist = File.expand_path("bundled-dist")
  Dir.mktmpdir do |dir|
    BundledSample.write(dir)
    Dir.chdir(dir) do
      # The lock file a developer would have; nothing is installed on this computer.
      unbundled = defined?(Bundler) ? Bundler.unbundled_env : ENV.to_h
      system(unbundled, "bundle lock", unsetenv_others: true) or abort "bundle lock failed"
      %w[1.0.0 1.1.0].each { |version| sh({ "NOTES_VERSION" => version }, RbConfig.ruby, werb, "dist", "--dist", dist) }
    end
  end
  Dir[File.join(dist, "*")].sort.each { |package| puts format("%-60s %.1f MB", File.basename(package), File.size(package) / 1_048_576.0) }
end

desc "Package the Node sample app (Node inside) for this system, as versions 1.0.0 and 1.1.0, into bundled-dist/"
task "bundled:node" do
  require "tmpdir"
  require_relative "test/bundled_sample"
  werb = File.expand_path("exe/werb")
  dist = File.expand_path("bundled-dist")
  Dir.mktmpdir do |dir|
    BundledSample.write(dir, BundledSample::NODE)
    Dir.chdir(dir) { %w[1.0.0 1.1.0].each { |version| sh({ "NOTES_VERSION" => version }, RbConfig.ruby, werb, "dist", "--dist", dist) } }
  end
  Dir[File.join(dist, "*")].sort.each { |package| puts format("%-60s %.1f MB", File.basename(package), File.size(package) / 1_048_576.0) }
end

desc "Install the packages in bundled-dist/ as a user would and use the app: data must persist, nothing may be left running"
task "bundled:journey" do
  sh RbConfig.ruby, "test/bundled_journey.rb", "bundled-dist"
end
