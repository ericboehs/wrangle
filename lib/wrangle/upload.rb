# frozen_string_literal: true

module Wrangle
  # Validation and file facts for uploads. A file is read from the local disk and sent to a website,
  # so the path is always explicit and the risky places and key types are refused by name.
  module Upload
    CHUNK_BYTES = 1024 * 1024 # 1 MiB keeps base64 lines well under the bridge limit.
    MAX_BYTES = 128 * 1024 * 1024

    MIME_TYPES = {
      ".mp4" => "video/mp4", ".mov" => "video/quicktime", ".m4v" => "video/x-m4v", ".webm" => "video/webm",
      ".avi" => "video/x-msvideo", ".mkv" => "video/x-matroska", ".png" => "image/png", ".jpg" => "image/jpeg",
      ".jpeg" => "image/jpeg", ".gif" => "image/gif", ".webp" => "image/webp", ".heic" => "image/heic",
      ".svg" => "image/svg+xml", ".pdf" => "application/pdf", ".txt" => "text/plain", ".csv" => "text/csv",
      ".json" => "application/json", ".zip" => "application/zip", ".gz" => "application/gzip",
      ".tar" => "application/x-tar", ".mp3" => "audio/mpeg", ".wav" => "audio/wav", ".m4a" => "audio/mp4",
      ".ogg" => "audio/ogg", ".doc" => "application/msword", ".xls" => "application/vnd.ms-excel",
      ".docx" => "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
      ".xlsx" => "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
      ".ppt" => "application/vnd.ms-powerpoint", ".html" => "text/html", ".css" => "text/css",
      ".pptx" => "application/vnd.openxmlformats-officedocument.presentationml.presentation",
      ".js" => "text/javascript", ".xml" => "application/xml"
    }.freeze

    CREDENTIAL_EXTENSIONS = %w[.pem .key .p8 .p12 .pfx .cer .crt .der .p7b .keychain .keychain-db
                               .kdb .kdbx .ppk .jks .keystore .gpg .asc .ovpn .mobileprovision
                               .provisionprofile].freeze
    CREDENTIAL_NAMES = %w[id_rsa id_dsa id_ecdsa id_ed25519].freeze

    module_function

    def prepare(observed, files, home: Dir.home)
      paths = files.is_a?(Array) ? files.compact : []
      raise ArgumentError, "An upload action needs at least one --file PATH" if paths.empty?
      raise ArgumentError, "This file input accepts only one file; pass one --file PATH" if
        paths.length > 1 && observed["multiple"] != true

      prepared = paths.map { |path| file_facts(path, observed["accept"], home:) }
      total = prepared.sum { |file| file[:size] }
      return prepared if total <= MAX_BYTES

      raise ArgumentError, "Files are too large to upload (#{total} bytes; the limit is " \
                           "#{MAX_BYTES / (1024 * 1024)} MiB)"
    end

    def file_facts(path, accept, home: Dir.home)
      raise ArgumentError, "Upload needs a file path" unless path.is_a?(String) && !path.empty?

      real = real_path(path)
      stat = File.stat(real)
      raise ArgumentError, "Cannot upload #{path}: not a regular file" unless stat.file?
      raise ArgumentError, "Cannot upload #{path}: file is not readable" unless File.readable?(real)
      raise ArgumentError, "Cannot upload #{path}: file is empty" unless stat.size.positive?

      check_hidden!(real, path)
      check_library!(real, path, home)
      check_credential!(real, path)
      name = File.basename(real)
      mime = MIME_TYPES.fetch(File.extname(name).downcase, "application/octet-stream")
      check_accept!(name, mime, accept, path)
      { path: real, name: name, size: stat.size, mime: mime }
    rescue SystemCallError => e
      raise ArgumentError, "Cannot upload #{path}: #{e.message}"
    end

    def real_path(path)
      File.realpath(File.expand_path(path))
    rescue Errno::ENOENT, Errno::ENOTDIR
      raise ArgumentError, "Cannot upload #{path}: file does not exist"
    rescue Errno::EACCES
      raise ArgumentError, "Cannot upload #{path}: file is not accessible"
    rescue Errno::ELOOP
      raise ArgumentError, "Cannot upload #{path}: too many symbolic links"
    end

    def check_hidden!(real, path)
      hidden = real.split(File::SEPARATOR).drop(1).find { |part| part.start_with?(".") }
      raise ArgumentError, "Refusing to upload #{path}: hidden file or directory (#{hidden})" if hidden
    end

    def check_library!(real, path, home)
      root = begin
        File.realpath(home)
      rescue SystemCallError
        File.expand_path(home)
      end
      library = File.join(root, "Library")
      return unless real == library || real.start_with?("#{library}#{File::SEPARATOR}")

      mobile = File.join(library, "Mobile Documents")
      return if real == mobile || real.start_with?("#{mobile}#{File::SEPARATOR}")

      raise ArgumentError, "Refusing to upload #{path}: files under ~/Library are not allowed " \
                           "(except ~/Library/Mobile Documents)"
    end

    def check_credential!(real, path)
      name = File.basename(real)
      extension = File.extname(name).downcase
      raise ArgumentError, "Refusing #{path}: #{extension} may hold keys or credentials" if
        CREDENTIAL_EXTENSIONS.include?(extension)
      return unless CREDENTIAL_NAMES.include?(name.downcase)

      raise ArgumentError, "Refusing to upload #{path}: #{name} looks like a key or credential file"
    end

    def check_accept!(name, mime, accept, path)
      tokens = accept.to_s.split(",").map { |token| token.strip.downcase }.reject(&:empty?)
      return if tokens.empty?

      extension = File.extname(name).downcase
      matched = tokens.any? do |token|
        if token.start_with?(".")
          extension == token || name.downcase.end_with?(token)
        elsif token.end_with?("/*")
          mime.downcase.start_with?(token.delete_suffix("*"))
        else
          mime.downcase == token
        end
      end
      return if matched

      raise ArgumentError, "Refusing to upload #{path}: this input accepts only #{accept}, " \
                           "not #{name} (#{mime})"
    end
  end
end
