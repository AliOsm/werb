require_relative "runtimes"

module Werb
  # What bundling one app comes to: a description of its language (one of
  # RUNTIMES, or the developer's own from werb.rb), with the rules that this
  # project's files call for and this system's settings applied. Working it
  # out reads files only; nothing is run.
  class Plan
    # What app.bundle takes besides the words of a description.
    OPTIONS = %w[ignore without].freeze
    WORDS = %w[name match interpreters program tools probe runtime include exclude carry copy write path cache install install_env
               install_unset prune env unset folders aliases server setup without locate checks notes ignore rules platforms].freeze
    LISTS = %w[match interpreters program include exclude path cache install install_unset prune unset folders without checks notes ignore rules].freeze
    TABLES = %w[tools probe carry copy write install_env env aliases locate platforms].freeze

    attr_reader :root, :kind, :found

    # root: the app's folder. options: what app.bundle was given. server:
    # app.server, whose first word is the best evidence of what runs the app.
    def initialize(root, options = {}, server: nil, platform: Werb.platform, runtimes: RUNTIMES)
      @root, @platform, @found = root, platform, nil
      given = options.reject { |key, _| OPTIONS.include?(key) }
      if given.key?("runtime")
        # The developer describes the runtime: nothing werb knows is added.
        @kind, description = "custom", {}
      else
        @kind = by_command(server, runtimes) || by_files(runtimes)
        description = @kind ? runtimes.fetch(@kind) : {}
      end
      @settings = apply(description)
      @settings = apply(Plan.merge(@settings, given), from: given)
      @settings["without"] = Array(options["without"]).map(&:to_s) if options["without"]
      (@settings["locate"] || {}).each { |name, pattern| located[name] = locate(pattern) }
    end

    def [](word) = @settings[word]
    def name = @settings["name"]
    # The framework the rules recognised ("Rails"), if any.
    def framework = (@names || []).last
    def list(word) = Array(@settings[word])
    def table(word) = @settings[word] || {}
    def known? = !@kind.nil?

    # Names for parts of the project (`locate`), for %{name}.
    def located = (@located ||= {})

    # One description laid over another: tables are joined (nil takes an
    # entry out), lists are added to, anything else is replaced.
    def self.merge(base, over)
      over.each_with_object(base.dup) do |(key, value), merged|
        merged[key] = if value.is_a?(Hash) && merged[key].is_a?(Hash) then merged[key].merge(value).compact
                      elsif value.is_a?(Array) && merged[key].is_a?(Array) then (merged[key] + value).uniq
                      else value
                      end
      end
    end

    # Whether the project has these files and lines:
    #   "files" => ["bin/rails"]                         all are there
    #   "contains" => { "Gemfile.lock" => "^    puma " }  each file is there and matches
    #   "lacks" => { "Gemfile.lock" => "^    rackup " }   no file matches (a missing file lacks everything)
    def holds?(condition)
      return true if condition.nil?

      Array(condition["files"]).all? { File.exist?(File.join(@root, _1)) } &&
        (condition["contains"] || {}).all? { |file, pattern| read(file)&.match?(Regexp.new(pattern)) } &&
        (condition["lacks"] || {}).none? { |file, pattern| read(file)&.match?(Regexp.new(pattern)) }
    end

    def read(file)
      path = File.join(@root, file)
      File.binread(path) if File.file?(path)
    end

    # The first * of the pattern, in the first file of the project that fits it ("*/wsgi.py" → "mysite").
    def locate(pattern)
      found = Dir.glob(pattern, base: @root).min_by { [_1.count("/"), _1] }
      found && found[Regexp.new("\\A" + Regexp.escape(pattern).sub("\\*", "(.*?)").gsub("\\*", ".*") + "\\z"), 1]
    end

    # The interpreter a script names on its first line, as [name, path]: "#!/usr/bin/env python3" → ["python3", nil].
    def self.shebang(file)
      line = File.open(file, "rb") { _1.gets.to_s }
      return unless line.start_with?("#!")

      words = line[2..].strip.split
      words.shift if words.size > 1 && File.basename(words[0]) == "env"
      words[0] && [File.basename(words[0]), (words[0] if words[0].start_with?("/") && File.basename(words[0]) != "env")]
    rescue SystemCallError
      nil
    end

    def self.which(name)
      return name if name.include?("/") && File.file?(name)

      ENV.fetch("PATH", "").split(File::PATH_SEPARATOR).flat_map { |folder| [File.join(folder, name), File.join(folder, "#{name}.exe")] }
         .find { File.file?(_1) && File.executable?(_1) }
    end

    private

    # The rules that hold and this system's settings, laid over a description.
    def apply(description, from: description)
      settings = description
      systems = [@platform.split("-").first, ("unix" unless @platform.start_with?("windows"))].compact
      (from["platforms"] || {}).each { |system, over| settings = Plan.merge(settings, over) if systems.include?(system) }
      Array(from["rules"]).each do |rule|
        next unless holds?(rule["if"])

        (@names ||= []) << rule["name"] if rule["name"]
        settings = Plan.merge(settings, rule.reject { |key, _| %w[if name].include?(key) })
      end
      settings
    end

    # What runs the app, from the command that starts it: its first word is a
    # file of the project or a program on PATH, and a script's first line
    # names its interpreter, until a name is one a description knows.
    def by_command(server, runtimes)
      word = server.to_s.split.first or return
      path = nil
      4.times do
        kind = runtimes.find { |_, description| Array(description["interpreters"]).any? { File.fnmatch?(_1, File.basename(word, ".exe")) } }&.first
        if kind
          @found = path || Plan.which(word)
          return kind
        end
        file = [File.join(@root, word), path, Plan.which(word)].compact.find { File.file?(_1) } or return
        word, path = Plan.shebang(file)
        return unless word
      end
      nil
    end

    def by_files(runtimes)
      runtimes.find { |_, description| Array(description["match"]).any? { File.exist?(File.join(@root, _1)) } }&.first
    end
  end
end
