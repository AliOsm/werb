# What a user does with a bundled app, from the packages in a folder (made by
# `rake bundled:packages`): install version 1.0.0, use it, quit, open it
# again, have it killed, install 1.1.0 over it, and find the data still there.
# Each step is checked by bundled_check.rb. Needs only Ruby's own library.
#
#   ruby test/bundled_journey.rb bundled-dist
require "fileutils"
require "rbconfig"
require_relative "bundled_sample"

dist = File.expand_path(ARGV[0] || "bundled-dist")
# The sample in that folder: the Ruby one, or with a second argument "node" the Node one.
name, identifier = ARGV[1] == "node" ? ["Werb Notes Node", "com.example.werb.notesnode"] : [BundledSample::NAME, BundledSample::IDENTIFIER]
slug = name.downcase.tr(" ", "-")
system_name = case RbConfig::CONFIG["host_os"]
              when /darwin/ then :macos
              when /mswin|mingw/ then :windows
              else :linux
              end

def run(*command)
  puts "$ #{command.join(" ")}"
  system(*command) or abort "failed: #{command.join(" ")}"
end

# Installs one version the way a user would and answers the program to start.
install = lambda do |version|
  case system_name
  when :macos
    image = Dir[File.join(dist, "#{name}-#{version}-macos-*.dmg")].first or abort "no .dmg for #{version} in #{dist}"
    applications = File.join(Dir.home, "werb-bundled-check", "Applications") # not the real one
    volume = File.join(Dir.home, "werb-bundled-check", "volume")
    FileUtils.mkdir_p(applications)
    run "hdiutil", "attach", "-nobrowse", "-readonly", "-quiet", "-mountpoint", volume, image
    begin
      app = File.join(applications, "#{name}.app")
      FileUtils.rm_rf(app)
      run "ditto", File.join(volume, "#{name}.app"), app
    ensure
      run "hdiutil", "detach", "-quiet", volume
    end
    run "codesign", "--verify", "--deep", "--strict", app
    File.join(app, "Contents/MacOS", name.delete(" "))
  when :linux
    package = Dir[File.join(dist, "#{slug}_#{version}_*.deb")].first or abort "no .deb for #{version} in #{dist}"
    run "sudo", "apt-get", "install", "-y", package
    "/opt/#{slug}/#{slug}"
  when :windows
    setup = Dir[File.join(dist, "#{name}-#{version}-windows-*-setup.exe")].first or abort "no setup program for #{version} in #{dist}"
    run setup.tr("/", "\\"), "--silent"
    File.join(ENV.fetch("LOCALAPPDATA").tr("\\", "/"), "Programs", name, "#{name}.exe")
  end
end

check = lambda do |program, *options|
  run RbConfig.ruby, File.join(__dir__, "bundled_check.rb"), program, identifier, *options
end

puts "== Install 1.0.0 and use it for the first time"
program = install.call("1.0.0")
check.call(program, "--fresh", "--note", "written by 1.0.0", "--setups", "1.0.0")
puts "== Open it again, then kill it outright"
check.call(program, "--expect", "written by 1.0.0", "--setups", "1.0.0", "--kill")
puts "== Install 1.1.0 over it"
program = install.call("1.1.0")
check.call(program, "--expect", "written by 1.0.0", "--note", "written by 1.1.0", "--setups", "1.0.0,1.1.0")
puts "Bundled app journey: OK"
