require "zlib"
require "stringio"
require "rubygems/package"

module Werb
  # Archives and icon files written in plain Ruby, so that an app for any
  # system can be packaged on any other with nothing installed but Ruby.
  module Archive
    module_function

    # Packages built twice from the same files come out identical: every
    # timestamp inside them is this one (SOURCE_DATE_EPOCH, as other tools use).
    def stamp = Time.at(Integer(ENV["SOURCE_DATE_EPOCH"] || 315_619_200)).utc

    def files_in(folder)
      Dir.glob(File.join(folder, "**", "*"), File::FNM_DOTMATCH).select { File.file?(_1) }.sort
    end

    # A .zip of `folder` (kept as the top-level entry), with Unix permissions.
    def zip(folder, destination)
      base = File.dirname(folder) + "/"
      now = stamp
      time = (now.hour << 11) | (now.min << 5) | (now.sec / 2)
      date = ((now.year - 1980) << 9) | (now.month << 5) | now.day
      central = "".b
      offset = 0
      File.open(destination, "wb") do |out|
        entries = files_in(folder)
        raise Error, "#{File.basename(folder)} holds #{entries.size} files, more than a .zip made by werb can (65,535)." if entries.size > 65_535

        entries.each do |path|
          name = path.delete_prefix(base).b
          data = File.binread(path)
          deflate = Zlib::Deflate.new(Zlib::BEST_COMPRESSION, -Zlib::MAX_WBITS)
          packed = deflate.deflate(data, Zlib::FINISH)
          deflate.close
          sizes = [Zlib.crc32(data), packed.bytesize, data.bytesize, name.bytesize]
          local = [0x04034b50, 20, 0x0800, 8, time, date, *sizes, 0].pack("VvvvvvVVVvv")
          out.write(local, name, packed)
          unix_mode = (0o100000 | (File.stat(path).mode & 0o777)) << 16
          central << [0x02014b50, 0x031e, 20, 0x0800, 8, time, date, *sizes, 0, 0, 0, 0, unix_mode, offset].pack("VvvvvvvVVVvvvvvVV") << name
          offset += local.bytesize + name.bytesize + packed.bytesize
        end
        out.write(central, [0x06054b50, 0, 0, entries.size, entries.size, central.bytesize, offset, 0].pack("VvvvvVVv"))
      end
      destination
    end

    # A .tar.gz of `folder` (kept as the top-level entry), with Unix permissions.
    def tar_gz(folder, destination)
      base = File.dirname(folder) + "/"
      Zlib::GzipWriter.open(destination, Zlib::BEST_COMPRESSION) do |gzip|
        gzip.mtime = stamp
        Gem::Package::TarWriter.new(gzip) do |tar|
          files_in(folder).each do |path|
            data = File.binread(path)
            tar.add_file_simple(path.delete_prefix(base), File.stat(path).mode & 0o777, data.bytesize) { _1.write(data) }
          end
        end
      end
      destination
    end

    # A .tar.gz from a list of [path inside the archive, mode, contents];
    # contents nil makes a folder. Used for the two halves of a .deb.
    def tar_gz_entries(entries)
      out = StringIO.new("".b)
      gzip = Zlib::GzipWriter.new(out, Zlib::BEST_COMPRESSION)
      gzip.mtime = stamp
      Gem::Package::TarWriter.new(gzip) do |tar|
        entries.each do |name, mode, data|
          data ? tar.add_file_simple(name, mode, data.bytesize) { _1.write(data) } : tar.mkdir(name, mode)
        end
      end
      gzip.finish
      out.string
    end

    # A Debian package: an `ar` archive of a version marker, the control
    # files and the files to install (each [absolute path, mode, contents]).
    def deb(destination, control:, files:)
      folders = files.flat_map { |path, _, _| parents(path) }.uniq.sort
      data = tar_gz_entries(folders.map { [".#{_1}/", 0o755, nil] } + files.map { |path, mode, body| [".#{path}", mode, body] })
      control_tar = tar_gz_entries([["./control", 0o644, control]])
      File.open(destination, "wb") do |out|
        out.write("!<arch>\n")
        [["debian-binary", "2.0\n"], ["control.tar.gz", control_tar], ["data.tar.gz", data]].each do |name, body|
          out.write(format("%-16s%-12d%-6d%-6d%-8s%-10d`\n", name, stamp.to_i, 0, 0, "100644", body.bytesize), body)
          out.write("\n") if body.bytesize.odd?
        end
      end
      destination
    end

    # "/opt/app/bin" → ["/opt", "/opt/app"]
    def parents(path)
      parts = path.split("/").reject(&:empty?)[0...-1]
      parts.each_index.map { |i| "/" + parts[0..i].join("/") }
    end

    # A PNG written from scratch: the icon a new app starts with: a rounded
    # square in Ruby red with a lighter window shape on it.
    def sample_icon(size = 256)
      rows = Array.new(size) do |y|
        row = "\0".b
        size.times do |x|
          dx, dy = [28 - x, 0, x - (size - 29)].max, [28 - y, 0, y - (size - 29)].max
          inside = dx * dx + dy * dy <= 28 * 28
          window = x.between?(56, 199) && y.between?(72, 183)
          bar = window && y < 96
          shade = 200 - y * 60 / size
          row << (if !inside then [0, 0, 0, 0]
                  elsif bar then [255, 255, 255, 255]
                  elsif window then [255, 236, 236, 255]
                  else [shade, 30, 45, 255]
                  end).pack("C4")
        end
        row
      end
      chunk = ->(type, data) { [data.bytesize].pack("N") + type + data + [Zlib.crc32(type + data)].pack("N") }
      "\x89PNG\r\n\x1a\n".b + chunk.call("IHDR".b, [size, size, 8, 6, 0, 0, 0].pack("NNC5")) +
        chunk.call("IDAT".b, Zlib::Deflate.deflate(rows.join, Zlib::BEST_COMPRESSION)) + chunk.call("IEND".b, "".b)
    end

    # Width and height of a PNG, read from its header.
    def png_size(png)
      png.byteslice(0, 8) == "\x89PNG\r\n\x1a\n".b ? png.byteslice(16, 8).unpack("NN") : nil
    end

    # A Windows .ico holding the PNG as it is (Windows Vista and later read these).
    def ico(png)
      width, height = png_size(png)
      return nil unless width && width <= 256 && height <= 256

      [0, 1, 1].pack("vvv") + [width % 256, height % 256, 0, 0, 1, 32, png.bytesize, 22].pack("CCCCvvVV") + png
    end

    ICNS_TYPES = { 16 => "icp4", 32 => "icp5", 64 => "icp6", 128 => "ic07", 256 => "ic08", 512 => "ic09", 1024 => "ic10" }.freeze

    # A macOS .icns holding the PNG as it is. Works without macOS tools, but
    # only when the image is square and one of the standard sizes.
    def icns(png)
      width, height = png_size(png)
      type = ICNS_TYPES[width] if width == height
      return nil unless type

      entry = type.b + [png.bytesize + 8].pack("N") + png
      "icns".b + [entry.bytesize + 8].pack("N") + entry
    end
  end
end
