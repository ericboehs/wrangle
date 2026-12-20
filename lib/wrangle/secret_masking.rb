# frozen_string_literal: true

require_relative "annotator"
require_relative "secrets"
require_relative "text_recognizer"

module Wrangle
  # Blacks out secrets in a screenshot by reading its pixels: any recognised line that holds a known
  # secret (from the vault) or looks like one itself. It catches what the page or accessibility tree
  # never reported (text an app draws itself, a web view, an image of a key), and backs up the DOM
  # masking on Safari. OCR misreads characters, so a known secret also matches when any 10-character
  # slice of it appears in the line. The server provides `vault`.
  module SecretMasking
    SLICE = 10

    private

    # Masks the PNG in place; returns how many areas were covered. Without text recognition (no
    # Vision on this machine) it masks nothing and says so with 0, rather than failing the picture.
    def mask_by_ocr(path)
      lines = TextRecognizer.lines(path)
      masks = lines.filter_map { |line| ocr_mask(line, vault.values) }
      masks.empty? ? 0 : Annotator.annotate(path, path, masks, size: Annotator.png_size(path))
    rescue BridgeError
      0
    end

    def ocr_mask(line, known)
      text = line["text"].to_s
      handle = known.index { |value| ocr_holds?(text, value) }
      return nil unless handle || Secrets.find(text).any?

      box = line["box"]
      { "ref" => handle ? handle + 1 : 0, "mask" => true, "x" => box["x"], "y" => box["y"], "w" => box["w"],
        "h" => box["h"] }
    end

    def ocr_holds?(text, value)
      squeezed = text.delete(" ")
      return squeezed.include?(value) if value.length < SLICE * 2

      (0..(value.length - SLICE)).step(SLICE / 2).any? { |at| squeezed.include?(value[at, SLICE]) }
    end
  end
end
