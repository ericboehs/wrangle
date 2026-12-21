// Vendored from botsun ios/Packages/BotsunVNC @ 316b457e; local changes are marked "wrangle:".
import Foundation

// The X keysyms the phone's keyboard sends (RFB §7.5.4: a KeyEvent carries a keysym, not a code).
// A hardware keyboard's usages and the iOS keyboard both come through here, so one table is the
// whole keyboard story. `KeyEvent` always pairs a down with an up; the view layer decides when.
public enum Keysyms {
    public static let backspace: UInt32 = 0xFF08
    public static let tab: UInt32 = 0xFF09
    public static let `return`: UInt32 = 0xFF0D
    public static let escape: UInt32 = 0xFF1B
    public static let insert: UInt32 = 0xFF63
    public static let delete: UInt32 = 0xFFFF
    public static let home: UInt32 = 0xFF50
    public static let left: UInt32 = 0xFF51
    public static let up: UInt32 = 0xFF52
    public static let right: UInt32 = 0xFF53
    public static let down: UInt32 = 0xFF54
    public static let pageUp: UInt32 = 0xFF55
    public static let pageDown: UInt32 = 0xFF56
    public static let end: UInt32 = 0xFF57
    public static let capsLock: UInt32 = 0xFFE5
    public static let shift: UInt32 = 0xFFE1
    public static let control: UInt32 = 0xFFE3
    public static let alt: UInt32 = 0xFFE9
    /// Super (⌘). Named `meta` on the wire and in X; the key row's ⌘ button sends this.
    public static let meta: UInt32 = 0xFFEB
    /// The function keys are consecutive (X11's keysymdef.h), F1 at 0xFFBE.
    public static let f1: UInt32 = 0xFFBE
    public static let f12: UInt32 = 0xFFC9

    /// X's keysym for a character outside Latin-1: 0x01000000 plus the Unicode codepoint (the
    /// convention x11proto's keysymdef.h documents, and what Xvnc maps back to the character).
    public static func unicode(_ codepoint: UInt32) -> UInt32 { 0x0100_0000 + codepoint }

    /// Latin-1's printable range is the keysym itself (0x20–0x7e and 0xa0–0xff); everything else
    /// has no keysym here, and the composer sends what it can only for these.
    public static func forAscii(_ byte: UInt8) -> UInt32? {
        (0x20...0x7e).contains(byte) ? UInt32(byte) : nil
    }

    /// A character typed on the phone's keyboard, through its Latin-1 value — or, outside Latin-1,
    /// X's Unicode keysym (an emoji's codepoint, an accented letter's composed scalar). nil for a
    /// control character (a Return, a Tab and a BackSpace have their own keysyms) and for a
    /// character made of several scalars, which `forText` sends one scalar at a time.
    public static func forCharacter(_ character: Character) -> UInt32? {
        guard character.unicodeScalars.count == 1, let value = character.unicodeScalars.first
        else { return nil }
        return forScalar(value)
    }

    /// A string as the keysym events it types (shift is not implied: an upper-case letter's keysym
    /// is its ASCII value, which is what Xvnc maps). A composed character is sent as each of its
    /// scalars in turn, so a character's base and its combining mark both reach the desktop's own
    /// input method.
    public static func forText(_ text: String) -> [UInt32] {
        text.unicodeScalars.compactMap(forScalar)
    }

    /// One scalar's keysym: Latin-1's printable range as itself, nothing for a control scalar, and
    /// X's Unicode keysym for anything above it.
    static func forScalar(_ scalar: Unicode.Scalar) -> UInt32? {
        let value = scalar.value
        if value >= 0x20, value <= 0xFF, value != 0x7F { return value }
        guard value >= 0x100 else { return nil }
        return unicode(value)
    }
}
