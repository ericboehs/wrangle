# frozen_string_literal: true

require "digest"
require "json"

require_relative "errors"

module Wrangle
  # Everything Wrangle Voice starts has the app's permissions (Accessibility, Screen Recording), so the app runs only
  # the files it was built for. It tells its own commands which those are in WRANGLE_SEAL (voice/.../Seal.swift), and
  # they keep to them: no other Mac tool, nothing compiled on the way, and nothing once a file has changed. pi and the
  # agents' relay, which are not Wrangle's, run without the permissions. From a terminal none of this applies: there
  # everything runs with that terminal's own permissions.
  module Sealed
    CHANGED = "Wrangle has changed since Wrangle Voice was built. Quit it and run `wrangle voice` again."
    DEEPEST = 40

    module_function

    def on? = !ENV["WRANGLE_SEAL"].to_s.empty?
    def seal = JSON.parse(ENV.fetch("WRANGLE_SEAL"))

    # The Mac tool of that name, checked just before it runs; nil outside the app.
    def tool(name)
      return unless on?

      path = seal.dig("tools", name)
      raise DriverError, CHANGED unless path && digest(path) == seal.dig("files", path)

      path
    end

    # The first call remembers how the files are, just after the app has checked them; every later one raises when one
    # is no longer so. A stamp also changes for a hidden file beside it, or an edit taken back: then the contents
    # decide, and the new stamp is kept if they are the same.
    def unchanged!
      return unless on?

      first = @stamps.nil?
      @stamps ||= {}
      seal.fetch("files").each do |path, sealed|
        now = stamp(path)
        next if !first && @stamps[path] == now

        found, now = read(path) unless first
        raise DriverError, CHANGED unless first || found == sealed

        @stamps[path] = now
      end
    end

    # Environment, command and options for a program that must not have the app's permissions: macOS asks and answers
    # for it by itself (macos/outside.swift), and it gets the user's environment, not the app's own.
    def outside(*command, env: {})
      return [env, command, {}] unless on?
      raise Errno::ENOENT, command.first unless File.executable?(command.first)

      [JSON.parse(ENV.fetch("WRANGLE_OUTSIDE")).merge(env), [tool("outside"), *command], { unsetenv_others: true }]
    end

    # SHA-256 of a file; of a folder, that of its names and their digests. Seal.swift computes the same, and
    # test/fixtures/sealed holds both to it. Links are followed; names with a dot in front are never loaded.
    def digest(path) = read(path).first

    # The digest, and the stamp of the very files it was made from: with a folder swapped in between and back, the stamp
    # of the one could otherwise be kept for the contents of the other.
    def read(path, depth = 0)
      info = File.stat(path)
      return read_file(path) if info.file?
      return ["other", own(info)] unless info.directory? && depth < DEEPEST

      inside = names(path).map { [_1, *read(File.join(path, _1), depth + 1)] }
      [Digest::SHA256.hexdigest(inside.map { |name, digest, _| "#{name}\0#{digest}\n" }.join),
       own(info) + inside.map { |name, _, stamp| [name, stamp] }]
    rescue Errno::ENOENT
      ["absent", nil]
    end

    def read_file(path)
      # Never waits, should it be a pipe by now.
      File.open(path, File::RDONLY | File::NONBLOCK) do |file|
        # Before the contents, so that a write during them shows next time.
        info = file.stat
        return ["other", own(info)] unless info.file?

        hash = Digest::SHA256.new
        while (piece = file.read(1 << 20))
          hash << piece
        end
        [hash.hexdigest, own(info)]
      end
    end

    # Cheap to compare. A file's change time cannot be set back, so any write shows.
    def stamp(path, depth = 0)
      info = File.stat(path)
      return own(info) unless info.directory? && depth < DEEPEST

      own(info) + names(path).map { [_1, stamp(File.join(path, _1), depth + 1)] }
    rescue Errno::ENOENT
      nil
    end

    def own(info) = [info.dev, info.ino, info.size, info.ctime.to_r]
    def names(path) = Dir.children(path).reject { _1.start_with?(".") }.sort_by(&:b)
  end
end
