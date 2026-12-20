# frozen_string_literal: true

require_relative "clipboard"
require_relative "secrets"

module Wrangle
  # The copy_secret op for a session server (Safari or desktop): the value behind a placeholder goes
  # to the clipboard and the reply says only which one it was. The server provides `vault`.
  module SecretCopy
    private

    def copy_secret(request)
      handle = request["handle"].to_s
      receipt = vault.receipt(handle)
      raise ArgumentError, "No secret #{handle.inspect} in this session; observe or read it first" unless receipt

      clear_after = Integer(request.fetch("clear_after", Clipboard::CLEAR_AFTER))
      Clipboard.copy(vault.value(handle), clear_after:)
      receipt.merge("copied" => true, "clears_after" => clear_after)
    end
  end
end
