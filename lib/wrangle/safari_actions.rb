# frozen_string_literal: true

require "securerandom"

require_relative "upload"

module Wrangle
  # Executes one observed action and turns the page's reply into the result a caller sees. An upload
  # sends the file's contents through the bridge in base64 chunks, never its path, so it works the
  # same when the browser runs on another machine.
  module SafariActions
    private

    def execute_action(observed, kind, prepared, text, select_range, direction, amount)
      return upload_action(observed, prepared) if kind == "upload"

      dispatch_action(observed, text, select_range, direction, amount)
    end

    def finish_act(observed, kind, result, select_range)
      case result["status"]
      when "executed"
        # A click can navigate. Let exactly the next observation re-pin the document.
        @expect_navigation = select_range.nil? && !Safari::STAYS.include?(kind)
        details = select_range ? result.slice("selected_length", "selected_text") : {}
        details = details.merge(result.slice("upload")) if result["upload"]
        details.merge("executed" => observed["id"], "selected_range" => select_range).compact
      when "blocked"
        # Four different situations reach here, and a caller who cannot tell them apart cannot fix
        # any of them: gone, read-only, scrolled away, or sitting under something else.
        raise StalePage, "#{Safari::BLOCKED.fetch(result["reason"], "Target is not actionable")}. Observe again."
      when "epoch_lost"
        # The epoch is checked before anything is dispatched, so nothing was mutated.
        raise StalePage, "The document changed before execution. Observe again."
      else
        poison(DeliveryUnknown.new("Safari reported #{result["status"].inspect} for a dispatched action"))
      end
    end

    def upload_action(observed, prepared)
      @bridge.refuse_uploads if @bridge.respond_to?(:refuse_uploads)
      transfer_upload(observed, prepared)
    end

    def transfer_upload(observed, prepared)
      upload_id = SecureRandom.hex(8)
      begin_result = page_request(
        { "op" => "upload_begin", "node" => observed["node"], "upload_id" => upload_id,
          "files" => prepared.map { |file| file.slice(:name, :mime, :size) } }
      )
      return begin_result unless begin_result["status"] == "ok"

      finished = false
      begin
        prepared.each_with_index do |file, index|
          sent = upload_file_chunks(upload_id, file, index)
          raise ArgumentError, "File changed while uploading: #{file[:name]}" unless sent == file[:size]
        end
        result = page_request({ "op" => "upload_finish", "upload_id" => upload_id })
        finished = result["status"] == "executed"
        result
      ensure
        abort_upload(upload_id) unless finished
      end
    end

    def upload_file_chunks(upload_id, file, index)
      sent = 0
      File.open(file[:path], "rb") do |io|
        while (chunk = io.read(Upload::CHUNK_BYTES))
          sent += chunk.bytesize
          raise ArgumentError, "File changed while uploading: #{file[:name]}" if sent > file[:size]

          reply = page_request({ "op" => "upload_chunk", "upload_id" => upload_id, "file" => index,
                                 "data" => [chunk].pack("m0") })
          raise BridgeError, "The page stopped accepting upload chunks (#{reply["status"]})" unless
            reply["status"] == "ok"
        end
      end
      sent
    end

    def abort_upload(upload_id)
      page_request({ "op" => "upload_abort", "upload_id" => upload_id })
    rescue StandardError
      nil
    end
  end
end
