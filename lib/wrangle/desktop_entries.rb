# frozen_string_literal: true

module Wrangle
  # The apps a Linux desktop can start, from their .desktop files.
  class DesktopEntries
    Entry = Struct.new(:id, :name, :window_class)

    def self.folders(env = ENV)
      home = env["XDG_DATA_HOME"].to_s.empty? ? File.join(Dir.home, ".local/share") : env["XDG_DATA_HOME"]
      system = env["XDG_DATA_DIRS"].to_s.empty? ? "/usr/local/share:/usr/share" : env["XDG_DATA_DIRS"]
      [home, *system.split(":")].map { File.join(_1, "applications") }
    end

    def initialize(folders = self.class.folders)
      @folders = folders
    end

    # The one app of that name, or else of that id. Never a similar one.
    def find(name)
      wanted = name.downcase
      entries.find { _1.name.downcase == wanted } ||
        entries.find { _1.id.downcase == wanted || _1.id.downcase.end_with?(".#{wanted}") }
    end

    private

    # An earlier folder overrides a later one, also to hide an app.
    def entries
      @entries ||= @folders.flat_map { Dir[File.join(_1, "*.desktop")] }.uniq { File.basename(_1) }
                           .filter_map { read(_1) }
    end

    def read(path)
      lines = File.read(path, encoding: "UTF-8").scrub.lines.map(&:strip)
      main = lines.drop_while { _1 != "[Desktop Entry]" }.drop(1).take_while { !_1.start_with?("[") }
      values = main.filter_map { |line| line.split("=", 2) if line.match?(/\A[A-Za-z]+\s*=/) }
                   .to_h { |key, value| [key.strip, value.strip] }
      return if values["NoDisplay"] == "true" || values["Hidden"] == "true" || values["Name"].to_s.empty?

      Entry.new(File.basename(path, ".desktop"), values["Name"], values["StartupWMClass"])
    rescue SystemCallError
      nil
    end
  end
end
