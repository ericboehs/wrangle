import Foundation

/// A usage or argument error: the CLI exits 2 and prints the message.
public struct VNCUsageError: Error, Equatable, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

public enum VNCButton: String, CaseIterable, Sendable {
    case left, middle, right

    public var mask: UInt8 {
        switch self {
        case .left: return 1
        case .middle: return 2
        case .right: return 4
        }
    }
}

public struct VNCRegion: Equatable, Sendable {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public init?(parsing text: String) {
        let parts = text.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 4,
            let x = Int(parts[0]), let y = Int(parts[1]),
            let width = Int(parts[2]), let height = Int(parts[3])
        else { return nil }
        self.init(x: x, y: y, width: width, height: height)
    }

    public func rect(width frameWidth: Int, height frameHeight: Int) -> Framebuffer.Rect? {
        guard self.width > 0, self.height > 0, x >= 0, y >= 0,
            x + width <= frameWidth, y + height <= frameHeight
        else { return nil }
        return Framebuffer.Rect(x: x, y: y, width: width, height: height)
    }
}

public struct VNCEndpoint: Equatable, Sendable {
    public var host: String
    public var port: UInt16

    public init?(parsing text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colon = trimmed.lastIndex(of: ":") else { return nil }
        var host = String(trimmed[..<colon])
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        guard !host.isEmpty, let port = UInt16(trimmed[trimmed.index(after: colon)...]), port > 0 else {
            return nil
        }
        self.host = host
        self.port = port
    }
}

public enum VNCInput {
    public static func pointInBounds(x: Int, y: Int, width: Int, height: Int) -> Bool {
        width > 0 && height > 0 && x >= 0 && y >= 0 && x < width && y < height
    }

    public static func regionInBounds(_ region: VNCRegion, width: Int, height: Int) -> Bool {
        region.rect(width: width, height: height) != nil
    }

    /// The wheel as pointer-event masks, one bit per button: button 4 is up (8), 5 down (16), 6 left (32) and
    /// 7 right (64). The bare numbers would press left and right instead. Positive dy is down, positive dx is
    /// right. One entry per notch, in the order the caller asked.
    public static func scrollButtons(dy: Int, dx: Int) -> [UInt8] {
        var buttons: [UInt8] = []
        if dy > 0 { buttons.append(contentsOf: Array(repeating: 16, count: dy)) }
        if dy < 0 { buttons.append(contentsOf: Array(repeating: 8, count: -dy)) }
        if dx > 0 { buttons.append(contentsOf: Array(repeating: 64, count: dx)) }
        if dx < 0 { buttons.append(contentsOf: Array(repeating: 32, count: -dx)) }
        return buttons
    }

    public static func button(named name: String) throws -> UInt8 {
        guard let button = VNCButton(rawValue: name.lowercased()) else {
            throw VNCUsageError("unknown button \(name.inspectable); choose left, middle, or right")
        }
        return button.mask
    }

    private static let modifiers: [String: UInt32] = [
        "ctrl": Keysyms.control, "control": Keysyms.control,
        "shift": Keysyms.shift,
        "alt": Keysyms.alt, "option": Keysyms.alt, "opt": Keysyms.alt,
        "super": Keysyms.meta, "cmd": Keysyms.meta, "command": Keysyms.meta,
        "meta": Keysyms.meta, "win": Keysyms.meta, "windows": Keysyms.meta
    ]

    private static let namedKeys: [String: UInt32] = [
        "return": Keysyms.return, "enter": Keysyms.return,
        "tab": Keysyms.tab,
        "escape": Keysyms.escape, "esc": Keysyms.escape,
        "space": 0x20,
        "backspace": Keysyms.backspace, "back_space": Keysyms.backspace,
        "delete": Keysyms.delete, "del": Keysyms.delete,
        "insert": Keysyms.insert, "ins": Keysyms.insert,
        "home": Keysyms.home, "end": Keysyms.end,
        "pageup": Keysyms.pageUp, "pgup": Keysyms.pageUp, "page_up": Keysyms.pageUp,
        "pagedown": Keysyms.pageDown, "pgdn": Keysyms.pageDown, "page_down": Keysyms.pageDown,
        "left": Keysyms.left, "right": Keysyms.right, "up": Keysyms.up, "down": Keysyms.down,
        "capslock": Keysyms.capsLock, "caps_lock": Keysyms.capsLock,
        "plus": 0x2B, "minus": 0x2D, "comma": 0x2C, "period": 0x2E, "slash": 0x2F,
        "backslash": 0x5C, "semicolon": 0x3B, "apostrophe": 0x27, "grave": 0x60,
        "leftbracket": 0x5B, "bracketleft": 0x5B, "rightbracket": 0x5D, "bracketright": 0x5D
    ]

    public static func key(named name: String) -> UInt32? {
        let lowered = name.lowercased()
        if let modifier = modifiers[lowered] { return modifier }
        if let named = namedKeys[lowered] { return named }
        if lowered.hasPrefix("f"), let number = Int(lowered.dropFirst()), (1...12).contains(number) {
            return Keysyms.f1 + UInt32(number - 1)
        }
        if name.count == 1 {
            return Keysyms.forCharacter(name.first!)
        }
        return nil
    }

    /// `super+return`, `ctrl+shift+t`, `alt+f4`, `Escape`, `F5`: the keysyms to press in order
    /// (modifiers first, the key last). Releasing uses the reverse order.
    public static func parseKeyCombo(_ combo: String) throws -> [UInt32] {
        let parts = combo.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty else { throw VNCUsageError("empty key combo") }
        var keysyms: [UInt32] = []
        for (index, part) in parts.enumerated() {
            guard !part.isEmpty else { throw VNCUsageError("bad key combo \(combo.inspectable)") }
            guard let keysym = key(named: part) else {
                throw VNCUsageError("unknown key \(part.inspectable) in combo \(combo.inspectable)")
            }
            let isLast = index == parts.count - 1
            if !isLast {
                guard modifiers[part.lowercased()] != nil else {
                    throw VNCUsageError("\(part.inspectable) is not a modifier in combo \(combo.inspectable)")
                }
            } else if parts.count > 1, modifiers[part.lowercased()] != nil {
                throw VNCUsageError("combo \(combo.inspectable) needs a key after its modifiers")
            }
            keysyms.append(keysym)
        }
        return keysyms
    }

    /// The pause between paced key events. QEMU drops events sent back to back.
    public static let keyGapNanoseconds: UInt64 = 8_000_000

    /// Whether a US keyboard needs Shift for this keysym: a capital or a shifted symbol.
    public static func needsShift(_ keysym: UInt32) -> Bool {
        guard let scalar = Unicode.Scalar(keysym), keysym < 0x7F else { return false }
        return ("A"..."Z").contains(scalar) || "~!@#$%^&*()_+{}|:\"<>?".unicodeScalars.contains(scalar)
    }

    /// One run of `type`: keysyms to press, or text to set on the guest clipboard and paste.
    public enum TypeRun: Equatable, Sendable {
        case keys([UInt32])
        case paste(String)
    }

    /// Splits `type` text into runs. Printable ASCII and Latin-1 (plus newline and a literal `\n`)
    /// are typed as key events, as before; everything else (emoji, symbols outside Latin-1, a
    /// composed grapheme) goes to the clipboard in one run. `paste` forces the whole text to be
    /// pasted. `asciiOnly` pastes Latin-1 too: a server that turns keysyms into physical keys (QEMU)
    /// has no key for an accented letter. An unsupported control character is still a usage error.
    public static func splitTypeText(
        _ text: String, paste: Bool = false, asciiOnly: Bool = false, typedTab: Bool = false
    ) throws -> [TypeRun] {
        if paste { return text.isEmpty ? [] : [.paste(text)] }
        var runs: [TypeRun] = []
        var keys: [UInt32] = []
        var pasted = ""
        func flushKeys() {
            if !keys.isEmpty {
                runs.append(.keys(keys))
                keys.removeAll()
            }
        }
        func flushPaste() {
            if !pasted.isEmpty {
                runs.append(.paste(pasted))
                pasted.removeAll()
            }
        }
        let characters = Array(text)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "\\", index + 1 < characters.count, characters[index + 1] == "n" {
                flushPaste()
                keys.append(Keysyms.return)
                index += 2
                continue
            }
            // Only the guarded Mac agent asks before a Tab and rechecks focus afterwards.
            if character == "\n" || character == "\r" || (typedTab && character == "\t") {
                flushPaste()
                keys.append(character == "\t" ? Keysyms.tab : Keysyms.return)
                index += 1
                continue
            }
            let scalars = character.unicodeScalars
            if scalars.count == 1, let scalar = scalars.first, isTypable(scalar),
                !asciiOnly || scalar.value < 0x7F
            {
                flushPaste()
                keys.append(Keysyms.forScalar(scalar)!)
                index += 1
                continue
            }
            if scalars.contains(where: isControl) {
                throw VNCUsageError("text contains an unsupported control character")
            }
            flushKeys()
            pasted.append(character)
            index += 1
        }
        flushKeys()
        flushPaste()
        return runs
    }

    /// A scalar `type` sends as a keysym: the printable range up to Latin-1 (what has always
    /// worked on both Xvnc and a Mac's Screen Sharing).
    static func isTypable(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value >= 0x20 && scalar.value <= 0xFF && scalar.value != 0x7F
    }

    static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        (scalar.value < 0x20 && scalar.value != 0x0A && scalar.value != 0x0D) || scalar.value == 0x7F
    }

    /// Printable text as keysyms. A literal `\n` (backslash then n) or a real newline presses
    /// Return.
    public static func parseTextKeysyms(_ text: String) throws -> [UInt32] {
        var keysyms: [UInt32] = []
        let characters = Array(text)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "\\", index + 1 < characters.count, characters[index + 1] == "n" {
                keysyms.append(Keysyms.return)
                index += 2
                continue
            }
            if character == "\n" || character == "\r" {
                keysyms.append(Keysyms.return)
                index += 1
                continue
            }
            let scalars = Keysyms.forText(String(character))
            guard !scalars.isEmpty else {
                throw VNCUsageError("text contains an unsupported control character")
            }
            keysyms.append(contentsOf: scalars)
            index += 1
        }
        return keysyms
    }

    public static func parseInt(_ text: String, name: String) throws -> Int {
        guard let value = Int(text) else {
            throw VNCUsageError("\(name) must be an integer, got \(text.inspectable)")
        }
        return value
    }
}

/// Parses a subcommand's arguments into positionals and `--flag value` / boolean options.
public enum VNCCommandParser {
    public static func splitOption(_ option: String) -> (String, String?) {
        if let equals = option.firstIndex(of: "=") {
            return (String(option[..<equals]), String(option[option.index(after: equals)...]))
        }
        return (option, nil)
    }

    public static func parse(
        _ args: [String], valueFlags: Set<String>, boolFlags: Set<String> = [], command: String
    ) throws -> (positionals: [String], options: [String: String]) {
        var positionals: [String] = []
        var options: [String: String] = [:]
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg.hasPrefix("--") {
                let (name, inlineValue) = splitOption(arg)
                if boolFlags.contains(name) {
                    guard inlineValue == nil else {
                        throw VNCUsageError("\(name) takes no value for \(command)")
                    }
                    options[name] = "true"
                    index += 1
                    continue
                }
                guard valueFlags.contains(name) else {
                    throw VNCUsageError("unknown option \(arg) for \(command)")
                }
                if let inlineValue {
                    options[name] = inlineValue
                } else {
                    guard index + 1 < args.count else { throw VNCUsageError("\(name) needs a value") }
                    index += 1
                    options[name] = args[index]
                }
            } else {
                positionals.append(arg)
            }
            index += 1
        }
        return (positionals, options)
    }
}

extension String {
    var inspectable: String { "\"\(self)\"" }
}
