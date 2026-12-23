# frozen_string_literal: true

module Wrangle
  # Turns an app's elements, as `wrangle atspi` read them, into the lines a reader needs: one per
  # control, and one per piece of text that no control or line above already says.
  class AtspiListing
    # Roles worth printing for their words alone. Containers have names too, but only repeat these.
    WORDS = ["label", "static", "heading", "paragraph", "alert", "notification", "status bar", "list item",
             "page tab", "link", "table cell"].freeze
    # Listed even when their toolkit gives them no action (GTK4 check boxes, Chromium's text fields),
    # so a control that needs a real click or real keys is not mistaken for a missing one.
    CONTROLS = ["button", "push button", "toggle button", "check box", "radio button", "switch", "combo box",
                "entry", "text", "spin button", "slider"].freeze

    # `rows` folds a spreadsheet's cells into one line per row; a search wants each cell by itself.
    def initialize(nodes, rows: true)
      @parents = nodes.to_h { [_1["path"], _1] }
      @nodes = rows ? fold_rows(nodes) : nodes
    end

    def lines
      @above = []
      @last = nil
      @menus = {}
      shown, closed = @nodes.map { |node| [closed?(node), describe(node)] }
                            .select(&:last).partition { |closed, _| !closed }
      (shown + closed).map(&:last)
    end

    private

    # What is on screen comes first: closed menus hold far more, and a search finds both.
    def closed?(node) = node["showing"] == false

    def describe(node) = node["note"] || node["cells"] ? row_line(node) : line(node)

    # A screenful of cells must not push the controls off the list, and most cells are empty.
    def fold_rows(nodes)
      empty = 0
      rows = nodes.chunk_while { |one, other| cell?(one) && cell?(other) && one["box"]&.at(1) == other["box"]&.at(1) }
      kept = rows.flat_map do |row|
        next row unless cell?(row.first)

        full = row.select { _1["text"] }
        empty += row.length - full.length
        full.empty? ? [] : [{ "cells" => full }]
      end
      kept << { "note" => "(#{empty} empty cells not listed; --match '\"D2\"' finds one)" } if empty.positive?
      kept
    end

    def cell?(node) = node["role"] == "table cell"

    def row_line(node)
      return "      #{node["note"]}" if node["note"]

      cells = node["cells"].map { |cell| [cell["name"], cell["text"].inspect, point(cell)].compact.join(" ") }
      "      row  #{cells.join(" | ")}"
    end

    def line(node)
      @above.pop while @above.any? && @above.last["depth"] >= node["depth"]
      words = node["text"] || node["name"]
      repeated = words == @last || @above.any? { |parent| parent["name"].include?(words) }
      @above << node if node["ref"]
      return unless control?(node) || (!repeated && wordy?(node))

      title = title(node)
      return if repeated_menu?(node, title)

      @last = words
      [node["ref"].to_s.rjust(4), node["role"], (title.inspect unless title.empty?), *facts(node)].compact.join("  ")
    end

    def facts(node)
      [("(#{node["hint"]})" unless node["hint"].to_s.empty?),
       ("= #{node["text"].inspect}" if node["text"]),
       ("[#{node["states"].join(", ")}]" if node["states"].any?),
       *abilities(node)]
    end

    def abilities(node)
      return ["(protected: not read)"] if node["protected"]

      [("(#{node["ops"].join(", ")})" if node["ops"].any?),
       ("(no AT-SPI action; use VNC)" if inert?(node)),
       (point(node) unless node["ops"].include?("press"))]
    end

    def point(node) = node["screen"] && "at #{node["screen"].join(",")}"

    def control?(node)
      node["ref"] || node["protected"] ||
        (CONTROLS.include?(node["role"]) && !node["name"].empty? && !wrapper?(node))
    end

    def wordy?(node) = node["text"] || (WORDS.include?(node["role"]) && !node["name"].empty?)

    def inert?(node)
      CONTROLS.include?(node["role"]) && node["ops"].empty? && !node["states"].intersect?(%w[disabled hidden])
    end

    # GTK 4 puts a menu button's toggle button, which can be pressed, in a button of the same name, which cannot.
    def wrapper?(node)
      @pressable ||= @parents.values.select { _1["ref"] && _1["ops"].include?("press") }
                             .to_h { [[_1["parent"], _1["name"]], true] }
      inert?(node) && @pressable.key?([node["path"], node["name"]])
    end

    # "Format > Text > Strikethrough": a closed menu's item means little without the menus around it.
    def title(node)
      names = [node["name"]]
      parent = @parents[node["parent"]]
      while node["role"].include?("menu") && parent&.fetch("role")&.include?("menu")
        names.unshift(parent["name"]) if parent["role"] == "menu"
        parent = @parents[parent["parent"]]
      end
      names.reject(&:empty?).join(" > ")
    end

    # Context menus repeat much of the menu bar.
    def repeated_menu?(node, title)
      return false unless node["role"].include?("menu") && title.include?(" > ")

      key = [node["role"], title]
      @menus.key?(key) || !(@menus[key] = true)
    end
  end
end
