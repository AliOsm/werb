# The desktop shell, in Ruby. Compiled ahead of time to a native program by
# Spinel. The window and web view come from desktop_macos.rb, desktop_linux.rb
# or desktop_windows.rb, which are Ruby too.
#
#   shell https://app.example.com    hosted: show an app that runs on a server
#   shell path/to/app [start-path]   embedded: run the Rails app on this computer
#   shell                            packaged: read desktop.conf beside the program
#
# A packaged app is hosted (desktop.conf names an address) or bundled
# (`bundle=on`: the web app and what runs it sit beside the program, and the
# shell has werb-serve start that server on this computer).
#
# Settings arrive as `key=value` lines (desktop.conf), written by the gem from
# the developer's config/werb.rb:
#
#   name=Alkimist
#   url=https://app.example.com
#   icon=icon.png
#   window.width=1200
#   splash.background=#0b1020

if RUBY_PLATFORM.include?("darwin")
  require_relative "desktop_macos"
elsif RUBY_PLATFORM.include?("mingw")
  require_relative "desktop_windows"
  require_relative "setup_windows"
else
  require_relative "desktop_linux"
end
require_relative "desktop_core"
require_relative "identity"

# Where a bundled app keeps what it writes: the app's own folder is read-only.
def data_folder(identifier)
  return "#{(ENV["LOCALAPPDATA"] || ".").tr("\\", "/")}/#{identifier}" if RUBY_PLATFORM.include?("mingw")

  home = ENV["HOME"] || "."
  return "#{home}/Library/Application Support/#{identifier}" if RUBY_PLATFORM.include?("darwin")

  base = ENV["XDG_DATA_HOME"] || ""
  base = "#{home}/.local/share" if base.empty?
  "#{base}/#{identifier}"
end

def open_window(identity)
  Desktop.open(identity.name, identity.width, identity.height, identity.min_width, identity.min_height,
               identity.icon_path, identity.splash_page)
end

target = ARGV[0]
resources = File.expand_path("../Resources", File.dirname($0))
resources = File.dirname(File.expand_path($0)) unless File.exist?(File.join(resources, "desktop.conf"))
bundled = File.join(resources, "desktop.conf")
handoff = ENV["WERB_CONFIG"]

if RUBY_PLATFORM.include?("mingw")
  if target == "--uninstall"
    Setup.uninstall(Identity.new(resources, bundled, "App").name, ARGV[1] == "--silent")
    exit 0
  elsif !File.exist?(bundled) && (target.nil? || target == "--silent") && Setup.packed?
    Setup.install(target == "--silent")
    exit 0
  end
end

# What the window shows: an address (a hosted app), or a server started on
# this computer (a bundled app's own, or the Rails app in a folder).
address = ""
failure = ""
log = ""
pid_file = ""
port = 0
server = 0
if target.nil? && File.exist?(bundled)
  identity = Identity.new(resources, bundled, "Rails")
  if identity.setting("bundle", "") == "on"
    # Bundled app: the web app and what runs it sit beside this program.
    # werb-serve (serve.rb) starts that server on a free local port, keeps
    # its log in the user's data folder, and stops it when this program ends.
    data = data_folder(identity.setting("identifier", ""))
    port = Desktop.free_port
    log = "#{data}/server.log"
    keeper = RUBY_PLATFORM.include?("mingw") ? "#{resources}/werb-serve.exe" : "#{resources}/werb-serve"
    if File.exist?(keeper)
      server = Process.spawn(keeper, resources, data, port.to_s, Process.pid.to_s, out: File::NULL, err: File::NULL)
    end
    $server_log_tail = true
    address = "http://127.0.0.1:#{port}/"
    failure = identity.failure_page + "<p>The full log is at <code>#{escape(log)}</code></p>"
  else
    address = identity.url
  end
elsif target && (target.start_with?("https://") || target.start_with?("http://"))
  host = target.split("/")[2] || "Rails"
  identity = Identity.new(".", handoff || "config/desktop.conf", host)
  address = target
else
  dir = target || "."
  unless File.exist?(File.join(dir, "bin/rails"))
    STDERR.puts "usage: shell <path-to-rails-app> [start-path]\n       shell <https://your-app.example.com>\n\n#{dir} does not look like a Rails app (no bin/rails)."
    exit 2
  end
  start = ARGV[1] || "/"
  port = Desktop.free_port
  temporary = RUBY_PLATFORM.include?("mingw") ? (ENV["TEMP"] || ".") : "/tmp"
  pid_file = "#{temporary}/werb-#{port}.pid"
  log = "#{temporary}/werb-#{port}.log"
  # Rails starts first and boots while the window comes up.
  if RUBY_PLATFORM.include?("mingw")
    # Windows cannot run bin/rails by itself; rubyw is Ruby without a console window.
    begin
      server = Process.spawn("rubyw", "bin/rails", "server", "-b", "127.0.0.1", "-p", port.to_s, "-P", pid_file, chdir: dir, out: File::NULL, err: log)
    rescue StandardError
      Desktop.alert("Rails", "Ruby was not found on this computer, so the app cannot start. Install Ruby and try again.")
      exit 1
    end
  else
    server = Process.spawn("bin/rails", "server", "-b", "127.0.0.1", "-p", port.to_s, "-P", pid_file, chdir: dir, out: File::NULL, err: log)
  end
  identity = Identity.new(dir, handoff || File.join(dir, "config/desktop.conf"), titleize(File.basename(File.expand_path(dir))))
  address = "http://localhost:#{port}#{start}"
  failure = identity.failure_page
end

open_window(identity)
if port == 0
  Desktop.show(address)
else
  Desktop.stop_with_shell(server, pid_file)
  Desktop.show_when_listening(address, port, server, failure, log)
end
Desktop.run
