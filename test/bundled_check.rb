# Checks an installed bundled app the way its user would meet it, on a
# computer that has none of the developer's tools. It needs only Ruby's own
# library, any Ruby from 2.7 on, and is not given to the app: the app is
# started with an almost empty environment.
#
#   ruby test/bundled_check.rb PROGRAM IDENTIFIER [options]
#
#   PROGRAM      the installed app's program (…/Contents/MacOS/Name, /opt/name/name, …\Name.exe)
#   IDENTIFIER   app.identifier, which names its data folder
#   --fresh             start from no data folder, as on a first installation
#   --form PATH         the page holding the form that adds a record (default /)
#   --field NAME        the form's text field (default title)
#   --list PATH         a page listing the records (default /notes.txt)
#   --note TEXT         the record to add in the first run (default: none is added)
#   --expect TEXT       a record that must already be there (may repeat)
#   --setups A,B        versions the setup command must have recorded in setups.txt
#   --seconds N         how long the app stays open before it quits by itself (default 20)
#   --kill              end the app by killing it outright rather than letting it quit
#
# It starts the app, waits for its page in the window, adds and reads records
# through the app's own pages, lets the app quit, and checks that nothing of
# it is left running.
require "net/http"
require "fileutils"
require "rbconfig"
require "uri"

program, identifier = ARGV.shift(2)
abort "usage: ruby test/bundled_check.rb PROGRAM IDENTIFIER [options]" unless program && identifier
options = { form: "/", field: "title", list: "/notes.txt", expect: [], seconds: 20 }
until ARGV.empty?
  case (flag = ARGV.shift)
  when "--fresh" then options[:fresh] = true
  when "--kill" then options[:kill] = true
  when "--expect" then options[:expect] << ARGV.shift
  when "--setups" then options[:setups] = ARGV.shift.split(",")
  when "--seconds" then options[:seconds] = ARGV.shift.to_i
  when "--form", "--field", "--list", "--note" then options[flag.delete_prefix("--").to_sym] = ARGV.shift
  else abort "unknown option #{flag}"
  end
end

WINDOWS = RbConfig::CONFIG["host_os"].match?(/mswin|mingw/)
MAC = RbConfig::CONFIG["host_os"].include?("darwin")
program = File.expand_path(program)
root = File.dirname(program)
root = File.expand_path("../Resources", root) if MAC && File.basename(root) == "MacOS"
data = if WINDOWS then File.join(ENV.fetch("LOCALAPPDATA").tr("\\", "/"), identifier)
       elsif MAC then File.join(Dir.home, "Library/Application Support", identifier)
       else File.join(ENV["XDG_DATA_HOME"].to_s.empty? ? File.join(Dir.home, ".local/share") : ENV["XDG_DATA_HOME"], identifier)
       end
log = File.join(data, "server.log")

# A file's text, or "" while it cannot be read (not there yet, or being written).
def text(path)
  File.read(path)
rescue SystemCallError
  ""
end

def check(what, passed, detail = nil)
  puts "#{passed ? "ok  " : "FAIL"}  #{what}#{"  (#{detail})" if detail}"
  return if passed

  $failed = true
  raise "check failed: #{what}"
end

def wait_for(seconds)
  deadline = Time.now + seconds
  until (value = yield)
    return nil if Time.now > deadline

    sleep 0.2
  end
  value
end

def alive?(pid)
  Process.kill(0, pid)
  true
rescue Errno::EPERM
  true
rescue SystemCallError
  false
end

def listening?(port)
  TCPSocket.open("127.0.0.1", port).close
  true
rescue SystemCallError
  false
end

if options[:fresh]
  FileUtils.rm_rf(data)
  puts "starting from no data folder: #{data}"
end

# What a program finds when started from the Dock or the applications menu,
# and nothing of this terminal: no Ruby, no Bundler, no developer's PATH.
environment = if WINDOWS
                ENV.to_h.reject { |key, _| key.match?(/\A(RUBY|GEM_|BUNDLE)/i) }.merge("PATH" => "#{ENV["SystemRoot"]}\\System32;#{ENV["SystemRoot"]}")
              else
                { "HOME" => Dir.home, "PATH" => "/usr/bin:/bin" }.merge(ENV.to_h.slice("DISPLAY", "XAUTHORITY", "XDG_RUNTIME_DIR", "XDG_DATA_HOME", "WAYLAND_DISPLAY"))
              end
environment = environment.merge("WERB_DEBUG" => "1", "WERB_QUIT_AFTER" => (options[:kill] ? 600 : options[:seconds]).to_s)
trace = File.join(Dir.pwd, "bundled-check-shell.log")
File.write(trace, "")
earlier = text(log) # the log of the run before this one
shell = Process.spawn(environment, [program, program], unsetenv_others: true, err: trace, out: File::NULL)
server = keeper = port = nil
begin
  line = wait_for(60) { text(log) != earlier && text(log)[/^werb: .* on port \d+.*$/] }
  check "the app started its own server", line, line || (File.exist?(log) ? text(log) : "no log at #{log}")
  port = line[/on port (\d+)/, 1].to_i
  http = lambda do |request|
    Net::HTTP.start("127.0.0.1", port, open_timeout: 5, read_timeout: 30) { |connection| connection.request(request) }
  end
  up = wait_for(110) do
    break false unless alive?(shell)

    begin
      http.call(Net::HTTP::Get.new(options[:list])).code == "200"
    rescue SystemCallError, Net::ReadTimeout, Net::OpenTimeout, EOFError
      false
    end
  end
  check "the server answers on 127.0.0.1:#{port}", up, up ? nil : text(log).lines.last(30).join
  shown = wait_for(60) { text(trace).include?("first page shown") }
  check "the page appeared in the window", shown, text(trace).lines.last(6).join.strip

  unless WINDOWS
    # The app's program starts werb-serve, which starts the server: a program inside the app.
    children = lambda { |parent| `ps -axo pid=,ppid=`.lines.map { |entry| entry.split.map(&:to_i) }.select { |_, of| of == parent }.map(&:first) }
    keeper = children.call(shell).first
    server = wait_for(10) { children.call(keeper.to_i).first }
    executable = if File.exist?("/proc/#{server.to_i}/exe") then File.readlink("/proc/#{server.to_i}/exe")
                 else `lsof -a -p #{server.to_i} -d txt -Fn 2>/dev/null`.lines.find { |entry| entry.start_with?("n") }.to_s[1..].to_s.strip
                 end
    check "the server runs on the interpreter inside the app", executable.start_with?(File.join(root, "runtime/")), executable
    loaded = if File.exist?("/proc/#{server.to_i}/maps") then File.readlines("/proc/#{server.to_i}/maps").map { |entry| entry.split(" ", 6)[5].to_s.strip }
             else `lsof -a -p #{server.to_i} -d txt -Fn 2>/dev/null`.lines.select { |entry| entry.start_with?("n") }.map { |entry| entry[1..].strip }
             end
    loaded = loaded.select { |path| path.start_with?("/") }.uniq
    foreign = loaded.reject { |path| !path.start_with?("#{root}/") && path.match?(%r{/(ruby|gems)/}) ? false : path.start_with?("#{root}/", "/usr/lib/", "/usr/share/", "/System/", "/lib/", "/lib64/", "/private/var/db/", "/Library/Preferences/", "/dev/", "/memfd:", "#{data}/") }
    check "everything it has loaded (#{loaded.size} files) is inside the app or part of the system", !loaded.empty? && foreign.empty?, foreign.first(5).join(" ")
  end

  # Only this computer may reach the server: every address it listens on must be 127.0.0.1.
  listeners = if File.exist?("/proc/net/tcp")
                %w[/proc/net/tcp /proc/net/tcp6].select { |table| File.exist?(table) }.flat_map do |table|
                  File.readlines(table).drop(1).map(&:split).select { |row| row[3] == "0A" && row[1].split(":").last.to_i(16) == port }.map { |row| row[1].split(":").first }
                end.map { |address| address == "0100007F" ? "127.0.0.1" : address }
              elsif WINDOWS
                `netstat -an -p TCP`.lines.map(&:split).select { |row| row.last == "LISTENING" && row[1].to_s.end_with?(":#{port}") }.map { |row| row[1].sub(/:\d+\z/, "") }
              else
                `lsof -nP -iTCP:#{port} -sTCP:LISTEN 2>/dev/null`.lines.drop(1).map { |entry| entry.split[8].to_s.sub(/:\d+\z/, "") }
              end
  check "it listens on 127.0.0.1 only", !listeners.empty? && listeners.uniq == ["127.0.0.1"], listeners.uniq.join(" ")

  list = -> { http.call(Net::HTTP::Get.new(options[:list])).body }
  before = list.call
  options[:expect].each { |text| check "the record #{text.inspect} from an earlier run is still there", before.include?(text) }
  if options[:note]
    page = http.call(Net::HTTP::Get.new(options[:form]))
    form = page.body[/<form[^>]*>.*?<\/form>/m].to_s
    action = form[/<form[^>]*action="([^"]+)"/, 1] || options[:form]
    fields = { options[:field] => options[:note] }
    # what the form carries unseen (a token against forged requests, in any framework's name for it)
    form.scan(/<input[^>]*type="hidden"[^>]*>/).each do |input|
      name, value = input[/name="([^"]+)"/, 1], input[/value="([^"]*)"/, 1]
      fields[name] = value.gsub("&amp;", "&").gsub("&#43;", "+").gsub("&#x2F;", "/").gsub("&#x3D;", "=") if name && value
    end
    post = Net::HTTP::Post.new(action)
    post.set_form_data(fields)
    cookies = page.get_fields("set-cookie").to_a.map { |cookie| cookie.split(";").first }
    post["Cookie"] = cookies.join("; ") unless cookies.empty?
    post["Origin"] = "http://127.0.0.1:#{port}"
    answer = http.call(post)
    check "a record was added through the app's form", %w[200 201 302 303].include?(answer.code), "#{answer.code} #{answer.body.to_s[0, 300]}"
    check "the record #{options[:note].inspect} is listed", list.call.include?(options[:note])
  end
  puts list.call.lines.map { |entry| "      #{entry}" }.join
  # The sample app reports the Ruby files it has loaded from anywhere but the app itself.
  outside = list.call[/^loaded_from_outside_the_app=(.*)$/, 1]
  check "every source file the server has loaded is inside the app", outside.to_i == 0, outside if outside
  if options[:setups]
    recorded = File.exist?(File.join(data, "setups.txt")) ? File.read(File.join(data, "setups.txt")).lines.map { |entry| entry.split.first } : []
    check "the setup command ran for #{options[:setups].join(", ")} and only then", recorded == options[:setups], recorded.join(",")
  end
  check "the secret is the user's own (made once, readable by no one else)", WINDOWS || (File.exist?(File.join(data, "secret")) && File.stat(File.join(data, "secret")).mode & 0o077 == 0)
  check "the installed version is recorded in the data folder", File.exist?(File.join(data, "version")), File.join(data, "version")

  if options[:kill]
    Process.kill("KILL", shell)
    puts "      killed the app outright"
  end
  gone = wait_for(options[:kill] ? 20 : options[:seconds] + 30) { Process.wait(shell, Process::WNOHANG) }
  check "the app #{options[:kill] ? "is gone" : "quit by itself"}", gone
  shell = nil
  check "nothing listens on the server's port any more", wait_for(20) { !listening?(port) }
  check "the server process is gone", wait_for(20) { !alive?(server) }, "pid #{server}" if server
  check "the program that keeps the server is gone", wait_for(20) { !alive?(keeper) }, "pid #{keeper}" if keeper
  puts "Bundled app: OK"
rescue RuntimeError => e
  warn e.message
  puts "---- the app's trace ----", text(trace)
  puts "---- #{log} ----", text(log).lines.last(60).join
  exit 1
ensure
  # Only what this check started is ever stopped.
  Process.kill("KILL", shell) rescue nil if shell
  Process.kill("KILL", server) rescue nil if server && $failed
  Process.kill("KILL", keeper) rescue nil if keeper && $failed
end
