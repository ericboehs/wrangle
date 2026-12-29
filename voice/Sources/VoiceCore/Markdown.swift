import Foundation

/// Only the text and these styles cross into the panel. In particular, no URL, attachment or HTML attribute can.
public struct Markdown: Equatable, Sendable {
    public struct Run: Equatable, Sendable {
        public let text: String
        public let style: InlinePresentationIntent
        public let marker: Bool

        init(_ text: String, _ style: InlinePresentationIntent = [], marker: Bool = false) {
            self.text = text; self.style = style; self.marker = marker
        }
    }

    public private(set) var runs = [Run]()
    public var text: String { runs.map(\.text).joined() }

    // Treat only familiar language tags as metadata. A stray word can be part of the answer.
    private static let languages: Set<String> = [
        "bash", "c", "c#", "c++", "cpp", "cs", "css", "diff", "go", "html", "java", "javascript", "js", "json",
        "jsx", "kotlin", "lua", "markdown", "md", "php", "plain", "plaintext", "py", "python", "r", "rb", "ruby",
        "rust", "sh", "shell", "sql", "swift", "text", "toml", "ts", "tsx", "typescript", "xml", "yaml", "yml", "zsh"
    ]

    public init(_ source: String, quoted: Bool = false) {
        // Named replies arrive with a quote on every line. Keep it outside the Markdown syntax.
        let lines = source.components(separatedBy: "\n").map { line in
            quoted && line.hasPrefix("› ") ? String(line.dropFirst(2)) : line
        }
        var i = 0
        while i < lines.count {
            if i > 0 { runs.append(Run("\n")) }
            if quoted { runs.append(Run("› ")) }
            let line = lines[i]
            i += 1
            if let opening = line.wholeMatch(of: #/ *(`{3,}|~{3,})([^`~]*)/#) {
                let (_, fence, rest) = opening.output
                let separator = quoted ? "\n› " : "\n"
                guard let end = lines[i...].firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == fence }), end > i else {
                    runs.append(Run(lines[(i - 1)...].joined(separator: separator)))
                    break
                }
                let info = rest.trimmingCharacters(in: .whitespaces)
                if !info.isEmpty, !Self.languages.contains(info.lowercased()) { runs.append(Run(info + separator, .code)) }
                runs.append(Run(lines[i..<end].joined(separator: separator), .code))
                i = end + 1
            } else if let heading = line.wholeMatch(of: #/ *#{1,6} +(.+)/#) {
                inline(String(heading.output.1), style: .stronglyEmphasized)
            } else if let item = line.wholeMatch(of: /( *)([-+*]|\d+[.)]) +(.+)/) {
                let (_, indent, mark, body) = item.output
                runs.append(Run(indent + (mark.count == 1 ? "• " : "\(mark) "), marker: true))
                inline(String(body))
            } else {
                // Emphasis can span soft line breaks. Parse the whole paragraph before the line limit.
                let start = i - 1
                while !quoted, i < lines.count, !lines[i].isEmpty,
                      !lines[i].contains(#/^ *(?:`{3,}|~{3,}|#{1,6} |[-+*] |\d+[.)] )/#) { i += 1 }
                inline(lines[start..<i].joined(separator: "\n"))
            }
        }
        if text.allSatisfy(\.isWhitespace) { runs = [Run(source)] }
    }

    init(literal: String) { runs = [Run(literal)] }

    mutating func appendNote(_ note: String) {
        if !note.isEmpty { runs.append(Run((text.isEmpty ? "" : "\n") + note)) }
    }

    /// Cut the visible words, not their source: closing delimiters may be far beyond the cut.
    mutating func limit() {
        let full = text, short = brief(full, lines: Said.lines, characters: Said.characters)
        guard short != full else { return }
        var left = short.utf16.count - 2
        var kept = [Run]()
        for run in runs {
            if left < run.text.utf16.count {
                kept.append(Run(String(decoding: run.text.utf16.prefix(left), as: UTF16.self), run.style))
                break
            }
            kept.append(run)
            left -= run.text.utf16.count
        }
        runs = kept + [Run(" …")]
    }

    private mutating func inline(_ line: String, style: InlinePresentationIntent = []) {
        // Block parsing would collapse line breaks, swallow HTML and reinterpret ordinary punctuation.
        guard !line.contains("[]("),
              let parsed = try? AttributedString(markdown: line, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)),
              !parsed.characters.isEmpty else { runs.append(Run(line, style)); return }
        // Entity decoding must not bring back hidden or direction-changing characters.
        if line.contains("&") {
            let visible = String(parsed.characters)
            if Agents.visible(visible) != visible.trimmingCharacters(in: .whitespacesAndNewlines) {
                runs.append(Run(line, style)); return
            }
        }
        for (link, image, range) in parsed.runs[\.link, \.imageURL] {
            for run in parsed[range].runs {
                runs.append(Run(String(parsed[run.range].characters), style.union(run.inlinePresentationIntent ?? [])))
            }
            guard let host = (image ?? link)?.host(), !host.isEmpty else { continue }
            let words = String(parsed[range].characters).trimmingCharacters(in: .whitespaces)
            let shown = URL(string: words)?.host() ?? words
            if shown.caseInsensitiveCompare(host) != .orderedSame {
                runs.append(Run(" [\(host)]", style))
            }
        }
    }
}
