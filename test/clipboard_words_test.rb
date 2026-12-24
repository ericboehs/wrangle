# frozen_string_literal: true

require_relative "test_helper"
require "wrangle/clipboard_words"

class ClipboardWordsTest < Minitest::Test
  def asked?(verb, spoken) = Wrangle::ClipboardWords.asked?(verb, spoken)

  def test_a_plain_command_needs_no_question
    ["paste", "paste it", "paste it here", "ok, paste that", "can you paste it into notes", "click the paste button",
     "copy the address and paste it into the notes field", "copy the address into the notes field",
     "launch textedit and paste it", "get the title and paste it into notes",
     "select the word budget and then paste"].each do |said|
      assert asked?(:paste, said), said
    end
    ["copy that", "go copy the title", "find the address and copy it", "read the title and copy it",
     "paste the address from the top into notes"].each { assert asked?(:copy, _1), _1 }
    assert asked?(:copy, "select all then copy")
    assert asked?(:cut, "select the second line and cut")
    ["cut the second paragraph", "move the last paragraph to the top"].each { assert asked?(:cut, _1), _1 }
  end

  def test_a_copy_to_somewhere_is_not_a_paste
    ["copy the link to this page", "copy the text next to the logo", "copy the directions to the airport",
     "paste it\njust copy it", "paste it\nskip the paste", "copy the title, paste later"].each do |said|
      refute asked?(:paste, said), said
    end
    ["copy the address to the notes field", "copy the title into notes"].each { assert asked?(:paste, _1), _1 }
  end

  def test_anything_with_a_no_is_asked_about
    ["paste it, actually don't paste it", "i don't want you to paste it", "do not, under any circumstances, paste",
     "no, don't, paste it", "paste it\nno, leave it alone", "paste it\nno, i changed my mind",
     "paste it\nno, just copy it", "paste it\nhold on", "paste it\nstop",
     "instead of pasting it, type it"].each { refute asked?(:paste, _1), _1 }
  end

  def test_words_that_only_happen_to_be_there_are_asked_about
    ["move the window to the left", "move the text window to the left", "move this text file to the trash",
     "move the link to the bookmarks folder", "find the cut list", "read what it says next to paste here",
     "it says, paste here", 'type "paste it"', "make a copy of the file", "read the copy and paste section",
     "open the page about copy and paste", "how do i copy and paste in this app",
     "search for paper and cut flowers"].each do |said|
      %i[cut paste].each { |verb| refute asked?(verb, said), "#{verb}: #{said}" }
    end
  end
end
