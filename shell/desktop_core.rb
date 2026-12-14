# What the shell does on every system: show a splash, wait for the server,
# show the app, and stop the server when the shell ends. The window itself
# comes from desktop_macos.rb, desktop_linux.rb or desktop_windows.rb, which
# must define:
#
#   Desktop.open(title, width, height, min_width, min_height, icon_path, splash_html)
#   Desktop.load_url(url)        Desktop.load_html(html)
#   Desktop.start_polling        calls check_server every 20 ms until it is true
#   Desktop.port_open?(port)     Desktop.free_port
#   Desktop.file_base64(path)    Desktop.run
#   LibC.kill(pid, signal)       LibC.waitpid(pid, status, options)
#
# and must call page_loaded(url) whenever a page has finished loading.

$started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
$debug = !ENV["WERB_DEBUG"].nil?
$auto_answer = !ENV["WERB_AUTO_ANSWER"].nil? # test hook: answer page dialogs "OK" without showing them
$app_name = "Rails"
$app_url = ""
$failure_page = ""
$splash_shown = false
$server_ready = false
$requested = false
$first_page = false
$server_port = 0
$server_pid = 0
$server_pid_file = ""
$server_log = ""
$server_log_tail = false # a bundled app's log is long: show where it ends
$polls = 0

def note(text)
  STDERR.puts "[shell] #{text} at #{((Process.clock_gettime(Process::CLOCK_MONOTONIC) - $started) * 1000).to_i} ms" if $debug
end

# The app is requested once the splash is on screen and the server answers.
def request_app_if_ready
  return if !$splash_shown || !$server_ready || $requested || $app_url.empty?

  $requested = true
  note "app requested"
  Desktop.load_url($app_url)
end

def page_loaded(url)
  if !$splash_shown
    $splash_shown = true
    note "splash shown"
    request_app_if_ready
  elsif !$first_page && url.start_with?("http")
    $first_page = true
    note "first page shown"
  end
end

# One look at whether the Rails server is listening yet. True when there is
# nothing more to wait for: it answers, or it has died.
def check_server
  $polls += 1
  if Desktop.port_open?($server_port)
    note "server ready"
    $server_ready = true
    request_app_if_ready
    true
  elsif $polls > 6000 || $server_pid <= 0 || ($polls % 5 == 0 && LibC.waitpid($server_pid, nil, 1) == $server_pid)
    # The launcher has exited (1 = "don't wait": only ask). Show what it printed.
    $server_pid = 0
    note "server stopped before listening"
    output = ""
    if File.exist?($server_log)
      lines = File.read($server_log).lines
      output = ($server_log_tail ? lines.last(24) : lines.first(14)).join
    end
    Desktop.load_html($failure_page + "<pre style=\"white-space:pre-wrap;background:#f4f4f5;color:#111;padding:16px;border-radius:8px\">#{escape(output)}</pre>")
    true
  else
    false
  end
end

# The Rails server must not outlive the shell, however the shell ends.
def stop_server
  LibC.kill($server_pid, 15) if $server_pid > 0
  if !$server_pid_file.empty? && File.exist?($server_pid_file)
    # bin/rails may have handed over to another process, which wrote its pid here.
    other = File.read($server_pid_file).to_i
    LibC.kill(other, 15) if other > 0 && other != $server_pid
  end
end

module Desktop
  # Hosted app: the address is ready to load as soon as the splash is up.
  def self.show(url)
    $app_url = url
    $server_ready = true
    request_app_if_ready
  end

  # Embedded app: load the address once something listens on the local port.
  # If the launcher dies first, show failure_html instead.
  def self.show_when_listening(url, port, launcher_pid, failure_html, log)
    $app_url = url
    $server_log = log
    $server_port = port
    $server_pid = launcher_pid
    $failure_page = failure_html
    start_polling
  end

  def self.stop_with_shell(launcher_pid, pid_file)
    $server_pid = launcher_pid
    $server_pid_file = pid_file
  end
end
