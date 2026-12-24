# frozen_string_literal: true

require_relative "test_helper"
require "wrangle/clipboard_words"

class ClipboardWordsTest < Minitest::Test
  def asked?(verb, spoken) = Wrangle::ClipboardWords.asked?(verb, spoken)

  def test_a_command_unlocks
    ["paste", "paste it", "paste it here", "ok, paste that", "can you paste it into notes", "click the paste button",
     "copy the address and paste it into the notes field", "copy the address into the notes field",
     "no, paste it instead", "paste it, don't send it", "select the word budget and then paste"].each do |said|
      assert asked?(:paste, said), said
    end
    assert asked?(:copy, "copy that")
    assert asked?(:copy, "paste the address from the top into notes")
    assert asked?(:cut, "cut the second paragraph")
  end

  def test_a_refusal_takes_it_back
    ["paste it, actually don't paste it", "I don't want you to paste it", "don't you dare paste it", "can't paste",
     "paste it\nno don't do that", "paste it\nnever mind", "paste it\nstop", "don't copy and paste it",
     "instead of pasting it, type it"].each do |said|
      refute asked?(:paste, said), said
    end
    refute asked?(:paste, "copy it but don't paste it")
    assert asked?(:copy, "copy it but don't paste it")
  end

  def test_unrelated_words_never_unlock
    ["move the window to the left", "find the cut list", "read what it says next to paste here",
     "it says, paste here", 'type "paste it"', "make a copy of the file"].each do |said|
      %i[copy cut paste].each { |verb| refute asked?(verb, said), "#{verb}: #{said}" }
    end
  end
end
