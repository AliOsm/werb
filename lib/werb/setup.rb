require "tmpdir"
require_relative "archive"

module Werb
  # Writes a Windows setup program: the shell with the app's files appended
  # and, as its last 4096 bytes, a list of them. Run on Windows, the shell
  # finds the list and installs the files (shell/setup_windows.rb).
  module Setup
    LIST_SIZE = 4096

    def self.write(folder, destination, config)
      program = "#{config.name}.exe"
      # The program goes first: it starts at 0, so the setup program doubles as it.
      names = [program] + (Dir.children(folder).sort - [program])
      list = +"WERB-SETUP 1\nname=#{config.name}\nversion=#{config.version}\npublisher=#{config.publisher}\n"
      File.open(destination, "wb") do |out|
        names.each do |name|
          path = File.join(folder, name)
          if File.directory?(path)
            # A folder (a bundled app's app/ and ruby/) travels zipped; Setup unpacks it.
            data = Dir.mktmpdir { |dir| File.binread(Archive.zip(path, File.join(dir, "#{name}.zip"))) }
            list << "folder=#{name}.zip|#{out.pos}|#{data.bytesize}\n"
          else
            data = File.binread(path)
            list << "file=#{name}|#{out.pos}|#{data.bytesize}\n"
          end
          out.write(data)
        end
        raise Error, "Too many files for the setup program's list." if list.bytesize >= LIST_SIZE

        out.write(list.b.ljust(LIST_SIZE, "\0"))
      end
      destination
    end
  end
end
