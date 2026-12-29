# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"

module Wrangle
  # What Wrangle Voice may run, written into its Info.plist before it is signed, so that no argument, variable or
  # later change of a file can name anything else (Seal.swift checks it): this Ruby with its own library, this gem,
  # and the Mac tools built from it, each by its digest. A change of any of them makes `wrangle voice` build again.
  module VoiceSealing
    GEM = File.expand_path("../..", __dir__)
    TOOLS = %w[overlay outside].freeze
    # Ruby as the app starts it: no gems, which would be loaded in place of Ruby's own library.
    RUBYOPT = "--disable-gems"
    SYSTEM_PATH = "/usr/bin:/bin:/usr/sbin:/sbin"

    # `path`: the PATH of the last build, kept while it still does, because it differs between folders and shells.
    def seal(path = nil)
      tools = voice_tools
      files = [*%w[lib exe agent].map { File.join(GEM, _1) }, *ruby_files, *tools.values]
      { ruby: RbConfig.ruby, wrangle: VoiceCommand::EXE, home: File.dirname(SwiftTool.cache_dir),
        pi: AgentCommand.binary, relay:, path: still_good(path), tools:,
        destinations: { sites: AgentGuard::SITES, blocked: AgentGuard::BLOCKED, families: AgentGuard::BLOCKED_FAMILIES,
                        browsers: AgentGuard::BROWSERS },
        files: files.uniq.to_h { [_1, Sealed.digest(_1)] } }
    end

    # What is about to be sealed and was not so in the app built last, for a person to look at: whatever stands in
    # these files, also a compiled tool put in the cache by someone else, is about to get the app's permissions. nil
    # when there is no such list. Whoever can plant a tool can also write that list or delete it: a hint, not a check.
    def changes(app, seal)
      before = sealed_files(app) or return
      seal[:files].filter_map do |path, digest|
        next if before[path] == digest
        # A tool's name has the digest of its source in it.
        next "#{path} (a compiled tool, though its source is the same)" if before[path] && seal[:tools]&.value?(path)

        path
      end
    end

    def sealed_files(app)
      seal = File.read(File.join(app, "Contents/Info.plist"))[%r{<key>WrangleSeal</key><string>(.*?)</string>}m, 1]
      JSON.parse(seal.gsub(/&(?:lt|gt|amp);/, "&lt;" => "<", "&gt;" => ">", "&amp;" => "&"))["files"] if seal
    rescue Errno::ENOENT, JSON::ParserError
      nil
    end

    # Built now: the app compiles nothing.
    def voice_tools
      scripts = TOOLS.to_h do |name|
        binary, *rest = SwiftTool.command(File.join(GEM, "lib/wrangle/macos/#{name}.swift"))
        raise DriverError, "#{name}.swift could not be compiled" if rest.any?

        [name, binary]
      end
      scripts.merge("wrangle-vnc" => VncTool.binary)
    end

    def relay = AgentLink.locate.to_s

    # pi and the relay are usually Node scripts, so a PATH that has lost node no longer does.
    def still_good(path, now: ENV.fetch("PATH", ""))
      path && (node?(path) || !node?(now)) ? path : now
    end

    def node?(path) = path.split(File::PATH_SEPARATOR).any? { File.executable?(File.join(_1, "node")) }

    # The interpreter, every folder it loads from without gems, and the libraries those link that macOS does not
    # protect itself, such as Homebrew's OpenSSL.
    def ruby_files
      out, status = Open3.capture2({ "RUBYOPT" => RUBYOPT, "PATH" => SYSTEM_PATH }, RbConfig.ruby, "-e",
                                   "puts $LOAD_PATH", unsetenv_others: true)
      raise DriverError, "#{RbConfig.ruby} does not start" unless status.success?

      folders = out.lines(chomp: true)
      folders = folders.reject { |dir| folders.any? { |other| dir.start_with?("#{other}/") } }
      [RbConfig.ruby, *folders, *libraries([RbConfig.ruby, *folders.flat_map { Dir["#{_1}/**/*.bundle"] }])]
    end

    def libraries(files)
      found = []
      until files.empty?
        files = (linked(files) - found).uniq
        found.concat(files)
      end
      found
    end

    def linked(files)
      out, status = Open3.capture2("/usr/bin/otool", "-L", *files)
      raise DriverError, "otool cannot read what Ruby links" unless status.success?

      from = nil
      out.each_line(chomp: true).filter_map do |line|
        next (from = line.delete_suffix(":")) && nil unless line.start_with?("\t")

        library(line.strip.sub(/ \(compatibility version.*/, ""), from)
      end
    end

    # nil for macOS's own, and for the name a library gives itself.
    def library(name, from)
      return if name.start_with?("/usr/lib/", "/System/")

      path = name.sub("@executable_path", File.dirname(RbConfig.ruby)).sub("@loader_path", File.dirname(from))
                 .sub("@rpath", RbConfig::CONFIG["libdir"])
      return File.expand_path(path) if File.file?(path)

      warn "cannot find #{name}, which #{from} links, so Wrangle Voice does not check it" unless
        File.basename(name) == File.basename(from)
    end
  end
end
