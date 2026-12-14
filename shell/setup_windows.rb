# The Windows installer, in Ruby. A setup program is this same shell with the
# app's files appended to it and, as its last 4096 bytes, a list of them:
#
#   WERB-SETUP 1
#   name=Blue Whale
#   version=1.0.0
#   publisher=Blue Whale Ltd
#   file=Blue Whale.exe|0|438784        name | where it starts | how long it is
#   file=WebView2Loader.dll|438784|195424
#   folder=app.zip|634208|9012345      a whole folder (a bundled app's), zipped
#
# Run, it copies the files to the user's own Programs folder (no administrator
# rights needed), adds Start Menu and Desktop shortcuts, registers the app in
# "Installed apps", and starts it. `App.exe --uninstall` takes it all away again.

module WinSetup
  ffi_lib "advapi32"

  ffi_func :GetModuleFileNameW, [:ptr, :ptr, :uint32], :uint32
  ffi_func :CreateDirectoryW, [:ptr, :ptr], :bool
  ffi_func :DeleteFileW, [:ptr], :bool
  ffi_func :fwrite, [:ptr, :size_t, :size_t, :ptr], :size_t
  ffi_func :lstrlenW, [:ptr], :int
  ffi_func :RegOpenCurrentUser, [:uint32, :ptr], :int
  ffi_func :RegSetKeyValueW, [:ptr, :ptr, :ptr, :uint32, :ptr, :uint32], :int
  ffi_func :RegDeleteTreeW, [:ptr, :ptr], :int
  ffi_func :CoCreateInstance, [:ptr, :ptr, :uint32, :ptr, :ptr], :int
  ffi_func :CreateProcessW, [:ptr, :ptr, :ptr, :ptr, :int, :uint32, :ptr, :ptr, :ptr, :ptr], :bool
  ffi_func :WaitForSingleObject, [:ptr, :uint32], :uint32

  ffi_write_u32 :set_a, 0
  ffi_write_u32 :set_b, 4
  ffi_write_u32 :set_c, 8
  ffi_write_u32 :set_d, 12

  # Positions in the shortcut object's tables.
  ffi_const :QUERY, 0
  ffi_const :SET_FOLDER, 9
  ffi_const :SET_ICON, 17
  ffi_const :SET_TARGET, 20
  ffi_const :SAVE, 6
end

UNINSTALL_KEY = "Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\"

# One of Windows' own interface ids: {xxxxxxxx-0000-0000-C000-000000000046}.
def system_id(first)
  id = Win.malloc(16)
  WinSetup.set_a(id, first)
  WinSetup.set_b(id, 0)
  WinSetup.set_c(id, 0xc0)
  WinSetup.set_d(id, 0x4600_0000)
  id
end

def own_program
  buffer = Win.malloc(65_536)
  WinSetup.GetModuleFileNameW(nil, buffer, 32_767)
  ruby_string(buffer)
end

def folder_of(path)
  at = path.rindex("\\")
  at ? path[0, at] : "."
end

# The list at the end of a setup program, or "" when this is not one.
def setup_list(program)
  file = Win._wfopen(wide(program), wide("rb"))
  return "" if file == nil

  buffer = Win.malloc(4097)
  Win.memset(buffer, 0, 4097)
  Win.fseek(file, -4096, 2)
  Win.fread(buffer, 1, 4096, file)
  Win.fclose(file)
  text = WinText.strcat(buffer, "") || ""
  text.start_with?("WERB-SETUP 1\n") ? text : ""
end

def copy_out(source, start, size, destination)
  out = Win._wfopen(wide(destination), wide("wb"))
  return false if out == nil

  Win.fseek(source, start, 0)
  buffer = Win.malloc(65_536)
  left = size
  while left > 0
    got = Win.fread(buffer, 1, left < 65_536 ? left : 65_536, source)
    break if got == 0

    WinSetup.fwrite(buffer, 1, got, out)
    left -= got
  end
  Win.fclose(out)
  Win.free(buffer)
  left == 0
end

def make_shortcut(shortcut, target, folder, icon)
  out = Win.Out_new
  # the shortcut maker {00021401-…}, asked for as a shortcut {000214F9-…}
  return false if WinSetup.CoCreateInstance(system_id(0x0002_1401), nil, 1, system_id(0x0002_14f9), out) != 0

  link = Win.Out_get_value(out)
  com_call(link, WinSetup::SET_TARGET, wide(target), nil, nil)
  com_call(link, WinSetup::SET_FOLDER, wide(folder), nil, nil)
  com_call(link, WinSetup::SET_ICON, wide(icon), nil, nil)
  file = Win.Out_new
  # the same object, asked for as something that can be saved {0000010b-…}
  return false if com_call(link, WinSetup::QUERY, system_id(0x0000_010b), file, nil) != 0

  com_call(Win.Out_get_value(file), WinSetup::SAVE, wide(shortcut), nil, nil) == 0
end

def current_user_registry
  out = Win.Out_new
  WinSetup.RegOpenCurrentUser(0xf003f, out) # full access to the user's own settings
  Win.Out_get_value(out)
end

def register_text(registry, key, name, value)
  text = wide(value)
  WinSetup.RegSetKeyValueW(registry, wide(key), wide(name), 1, text, WinSetup.lstrlenW(text) * 2 + 2)
end

def start_program(command, hidden)
  start = Win.malloc(104)
  Win.memset(start, 0, 104)
  WinSetup.set_a(start, 104)
  started = Win.malloc(24)
  Win.memset(started, 0, 24)
  # 0x08000000 = no console window
  WinSetup.CreateProcessW(nil, wide(command), nil, nil, 0, hidden ? 0x0800_0000 : 0, nil, nil, start, started)
  Win.pointer_at(started) # the new process, or nothing if it did not start
end

# Unpacks a zipped folder into `home`, in place of the one an earlier version
# left there, with the tar that is part of Windows 10 and 11.
def unpack_folder(home, zip)
  folder = zip[0, zip.size - 4]
  command = "cmd.exe /c (if exist \"#{home}\\#{folder}\" rmdir /s /q \"#{home}\\#{folder}\")" \
            " & \"%SystemRoot%\\System32\\tar.exe\" -xf \"#{home}\\#{zip}\" -C \"#{home}\" & del /q \"#{home}\\#{zip}\""
  process = start_program(command, true)
  WinSetup.WaitForSingleObject(process, 0xffff_ffff) if process != nil
  File.exist?("#{home}\\#{folder}")
end

def shortcuts_for(name)
  ["#{ENV["APPDATA"] || "."}\\Microsoft\\Windows\\Start Menu\\Programs\\#{name}.lnk",
   "#{ENV["USERPROFILE"] || "."}\\Desktop\\#{name}.lnk"]
end

def ask(title, question) = Win.MessageBoxW(nil, wide(question), wide(title), 0x24) == 6

module Setup
  def self.packed? = !setup_list(own_program).empty?

  def self.install(silent)
    program = own_program
    details = {}
    files = []
    setup_list(program).each_line do |line|
      at = line.index("=")
      next unless at

      if line.start_with?("file=") || line.start_with?("folder=")
        files.push(line[(at + 1)..].chomp)
      else
        details[line[0, at]] = line[(at + 1)..].chomp
      end
    end
    name = details["name"] || "App"
    version = details["version"] || "1.0.0"
    return unless silent || ask("#{name} Setup", "Install #{name} #{version} on this computer?")

    Win.CoInitializeEx(nil, 2)
    programs = "#{ENV["LOCALAPPDATA"] || "."}\\Programs"
    home = "#{programs}\\#{name}"
    WinSetup.CreateDirectoryW(wide(programs), nil)
    WinSetup.CreateDirectoryW(wide(home), nil)

    source = Win._wfopen(wide(program), wide("rb"))
    installed = ""
    icon = ""
    files.each do |entry|
      parts = entry.split("|")
      unless copy_out(source, parts[1].to_i, parts[2].to_i, "#{home}\\#{parts[0]}")
        Win.fclose(source)
        Desktop.alert("#{name} Setup", "#{parts[0]} could not be written. If #{name} is open, close it and run Setup again.") unless silent
        exit 1
      end
      if parts[0].end_with?(".zip")
        unless unpack_folder(home, parts[0])
          Win.fclose(source)
          Desktop.alert("#{name} Setup", "#{parts[0]} could not be unpacked. If #{name} is open, close it and run Setup again.") unless silent
          exit 1
        end
        # A line ending in "/" is a folder, removed whole when uninstalling.
        installed += "#{parts[0][0, parts[0].size - 4]}/\n"
      else
        installed += "#{parts[0]}\n"
      end
      icon = "#{home}\\#{parts[0]}" if parts[0].end_with?(".ico")
    end
    Win.fclose(source)
    # What was installed, so that uninstalling removes exactly that.
    File.write("#{home}\\installed.txt", installed)

    app = "#{home}\\#{files[0].split("|")[0]}"
    icon = app if icon.empty?
    shortcuts_for(name).each { |shortcut| make_shortcut(shortcut, app, home, icon) }

    registry = current_user_registry
    key = UNINSTALL_KEY + name
    register_text(registry, key, "DisplayName", name)
    register_text(registry, key, "DisplayVersion", version)
    register_text(registry, key, "Publisher", details["publisher"] || name)
    register_text(registry, key, "DisplayIcon", icon)
    register_text(registry, key, "InstallLocation", home)
    register_text(registry, key, "UninstallString", "\"#{app}\" --uninstall")
    register_text(registry, key, "QuietUninstallString", "\"#{app}\" --uninstall --silent")

    start_program("\"#{app}\"", false) unless silent
  end

  def self.uninstall(name, silent)
    home = folder_of(own_program)
    list = "#{home}\\installed.txt"
    unless File.exist?(list)
      Desktop.alert(name, "#{name} was not installed by its Setup, so there is nothing to uninstall. Delete its folder instead.") unless silent
      return
    end
    return unless silent || ask(name, "Remove #{name} from this computer?")

    shortcuts_for(name).each { |shortcut| WinSetup.DeleteFileW(wide(shortcut)) }
    WinSetup.RegDeleteTreeW(current_user_registry, wide(UNINSTALL_KEY + name))
    # A running program cannot delete itself, so a helper does it a moment later.
    command = "cmd.exe /c ping -n 3 127.0.0.1 >nul"
    File.read(list).each_line do |file|
      name = file.chomp
      command += name.end_with?("/") ? " & rmdir /s /q \"#{home}\\#{name[0, name.size - 1]}\"" : " & del /q \"#{home}\\#{name}\""
    end
    command += " & del /q \"#{list}\" & rmdir \"#{home}\""
    start_program(command, true)
  end
end
