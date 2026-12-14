# The server's keeper in a bundled app, in Ruby, compiled by Spinel to a small
# program of its own (werb-serve) that sits beside the runtime. It knows no
# language and no framework: everything it does is written in desktop.conf by
# the gem when the app is built.
#
#   werb-serve ROOT DATA PORT SHELL
#
#   ROOT    the folder holding desktop.conf, app/ and the app's interpreter
#   DATA    the user's own folder for this app: database, log, secret
#   PORT    the free local port the window will ask for
#   SHELL   the process showing the window, which the server must not outlive
#
# It makes the folders the app writes to, makes a secret once, sets the
# environment, runs the setup command when the installed version has changed,
# starts the server, and stays to stop it: when asked to, and when the window's
# process is gone however it ended. What it has to say, and what the server
# prints, goes to server.log in DATA, begun anew at each start.
#
# The settings it reads (desktop.conf, `key=value`):
#
#   server=…  setup=…  version=…      commands, and the version that decides whether setup runs
#   path=runtime/bin|app/bin           folders inside ROOT searched for programs, first to last
#   folders=tmp|tmp/pids               folders made inside DATA
#   unset=RUBYOPT|PYTHONPATH           variables a developer's terminal may have set
#   env.NAME=value                     variables for the server
#
# In commands and values, %{root} %{app} %{data} %{port} %{version} stand for
# what they say, %{data_url} for DATA as an address writes it (a space is %20),
# %{secret} for 128 random hex digits made on the first start and kept, and
# %{key} for the first 32 of them.

if RUBY_PLATFORM.include?("mingw")
  require_relative "serve_windows"
end

$windows = RUBY_PLATFORM.include?("mingw")
$stop = false
$root = ARGV[0] || "."
$data = ARGV[1] || "."
$port = ARGV[2] || "0"
$shell = (ARGV[3] || "0").to_i
$app = "#{$root}/app"
$secret = ""
$version = ""
$path = [$app]

$log = "#{$data}/server.log"

# One line in the log, which the server's own output follows.
def say(text)
  File.open($log, "a") { |log| log.puts "werb: #{text}" }
end

def read_settings(path)
  settings = {}
  return settings unless File.exist?(path)

  File.read(path).each_line do |line|
    at = line.index("=")
    settings[line[0, at]] = line[(at + 1)..].chomp if at && !line.start_with?("#")
  end
  settings
end

def make_folder(path)
  built = ""
  first = true
  path.split("/").each do |part|
    if first
      built = part
      first = false
    else
      built = "#{built}/#{part}"
      Dir.mkdir(built) unless File.exist?(built)
    end
  end
end

def fill(text)
  text.gsub("%{root}", $root).gsub("%{app}", $app).gsub("%{data_url}", $data.gsub(" ", "%20")).gsub("%{data}", $data)
      .gsub("%{port}", $port).gsub("%{version}", $version).gsub("%{secret}", $secret).gsub("%{key}", $secret[0, 32] || "")
end

# The words of a command line; "double" and 'single' quotes keep a space inside a word.
def words(line)
  list = []
  word = ""
  quote = ""
  started = false
  line.each_char do |character|
    if quote != ""
      if character == quote
        quote = ""
      else
        word += character
      end
    elsif character == "\"" || character == "'"
      quote = character
      started = true
    elsif character == " "
      list.push(word) if started
      word = ""
      started = false
    else
      word += character
      started = true
    end
  end
  list.push(word) if started
  list
end

# Where a program is inside the app: a file of the app itself ("bin/rails",
# "artisan"), or a name found in the folders of `path`. "" when it is not there.
def find_program(name)
  $path.each do |folder|
    candidate = "#{folder}/#{name}"
    if $windows
      # A program without a console window is preferred where one travels along (rubyw, pythonw).
      return "#{candidate}w.exe" if File.file?("#{candidate}w.exe")
      return "#{candidate}.exe" if File.file?("#{candidate}.exe")
    end
    return candidate if File.file?(candidate)
  end
  ""
end

# The interpreter a script names on its first line ("#!/usr/bin/env python3",
# "#!/opt/homebrew/bin/ruby"), by name only: where it was on the developer's
# computer does not matter, the one inside the app is used.
def interpreter_of(file)
  line = File.open(file) { |script| script.gets } || ""
  return "" unless line.start_with?("#!")

  parts = line[2..].strip.split(" ")
  parts.shift if parts.size > 1 && (parts[0] || "").end_with?("/env")
  first = parts[0] || ""
  slash = first.rindex("/")
  slash ? first[(slash + 1)..] : first
end

# The command as it is started: the program found inside the app, and before
# it the interpreter of a script, found inside the app too. A word that is not
# in the app is left for the system to find.
def command(line)
  list = words(fill(line))
  return list if list.empty?

  program = find_program(list[0])
  return list if program.empty?

  list[0] = program
  name = interpreter_of(program)
  unless name.empty?
    interpreter = find_program(name)
    list.unshift(interpreter) unless interpreter.empty?
  end
  list
end

unless RUBY_PLATFORM.include?("mingw")
  def random_hex
    File.open("/dev/urandom", "rb") { |source| source.read(64) }.unpack1("H*")
  end

  def keep_with_this_process
  end
end

def gone?(pid)
  Process.kill(0, pid)
  false
rescue StandardError
  true
end

settings = read_settings("#{$root}/desktop.conf")
$version = settings["version"] || ""
make_folder($data)
File.write($log, "")
(settings["folders"] || "").split("|").each { |folder| make_folder("#{$data}/#{folder}") }
say "#{settings["name"] || "app"} #{$version} on port #{$port}, data in #{$data}"

secret_file = "#{$data}/secret"
unless File.exist?(secret_file)
  File.write(secret_file, random_hex)
  File.chmod(0o600, secret_file)
end
$secret = File.read(secret_file).strip

separator = $windows ? ";" : ":"
folders = (settings["path"] || "").split("|").map { |folder| "#{$root}/#{folder}" }
$path = [$app] + folders
(settings["unset"] || "").split("|").each { |name| ENV.delete(name) }
ENV["PATH"] = (folders + [ENV["PATH"] || ""]).join(separator)
ENV["PORT"] = $port
ENV["WERB_ROOT"] = $root
ENV["WERB_DATA"] = $data
ENV["WERB_PORT"] = $port
ENV["WERB_VERSION"] = $version
ENV["WERB_SECRET"] = $secret
settings.each do |key, value|
  ENV[key[4..]] = fill(value) if key.start_with?("env.")
end

keep_with_this_process if $windows

stamp = "#{$data}/version"
previous = File.exist?(stamp) ? File.read(stamp).strip : ""
if previous != $version
  setup = settings["setup"] || ""
  unless setup.empty?
    say "setting up #{$version}#{previous.empty? ? "" : " (was #{previous})"}: #{setup}"
    ENV["WERB_PREVIOUS_VERSION"] = previous
    Process.wait(Process.spawn(*command(setup), chdir: $app, out: [$log, "a"], err: [:child, :out]))
    unless $?.success?
      say "the setup command failed, so the app was not started: #{setup}"
      exit 1
    end
    ENV.delete("WERB_PREVIOUS_VERSION")
  end
  File.write(stamp, $version)
end

server_command = command(settings["server"] || "")
say "starting #{server_command.join(" ")}"
trap("TERM") { $stop = true }
trap("INT") { $stop = true }
server = if $windows
           Process.spawn(*server_command, chdir: $app, out: [$log, "a"], err: [:child, :out])
         else
           Process.spawn(*server_command, chdir: $app, pgroup: true, out: [$log, "a"], err: [:child, :out])
         end

# Stay until the server ends by itself, or must be ended.
ended = false
until ended || $stop
  sleep 0.25
  ended = !Process.wait(server, Process::WNOHANG).nil?
  $stop = true if !ended && $shell > 0 && gone?($shell)
end
exit($?.exitstatus || 1) if ended

# The server and whatever it started: asked to stop, then made to.
target = $windows ? server : -server
begin
  Process.kill("TERM", target)
rescue StandardError
  ended = true
end
waited = 0
until ended || waited > 40
  sleep 0.1
  waited += 1
  ended = !Process.wait(server, Process::WNOHANG).nil?
end
begin
  Process.kill("KILL", target)
rescue StandardError
  ended = true
end
exit 0
