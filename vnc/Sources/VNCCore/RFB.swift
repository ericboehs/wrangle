// Vendored from botsun ios/Packages/BotsunVNC @ 316b457e; local changes are marked "wrangle:".
import Foundation

/// RFB 3.8's constants, its pixel format and its message encoders
/// (docs/plans/sandbox-workers.md Part 3 Phase 3). Offsets and shifts are the wire's, not the
/// phone's: the client asks for one pixel format (32 bpp BGRA) and converts nothing.
public enum RFB {
    public static let version = "RFB 003.008\n"
    /// Security types (RFC 6143 §7.1.2). None is what a worker's desk offers; Apple DH (30) is the
    /// host Mac's Screen Sharing, and only ever chosen when the caller brought a macOS login
    /// (`RFBClient.Credentials`, docs/plans/mac-screen.md). VncAuth is named so the refusal can say
    /// what the desktop wanted; it is never chosen.
    public static let securityNone: UInt8 = 1
    public static let securityVncAuth: UInt8 = 2
    public static let securityAppleDH: UInt8 = 30

    /// Client-to-server message types (§7.5).
    public enum ClientMessage: UInt8 {
        case setPixelFormat = 0
        case setEncodings = 2
        case framebufferUpdateRequest = 3
        case keyEvent = 4
        case pointerEvent = 5
        case clientCutText = 6
    }

    /// Server-to-client message types (§7.6).
    public enum ServerMessage: UInt8 {
        case framebufferUpdate = 0
        case setColourMapEntries = 1
        case bell = 2
        case serverCutText = 3
    }

    /// The encodings this client asks for, in the order it sends them. ZRLE first (it is what makes
    /// a 1440×900 desktop a fraction of Raw's bytes), then the two that need no decompressor, then
    /// the pseudo-encodings: the cursor is its own bitmap and never touches the framebuffer, and a
    /// `DesktopSize` rect re-sizes the screen instead of drawing into it.
    public enum Encoding: Int32, Sendable {
        case raw = 0
        case copyRect = 1
        case zrle = 16
        case desktopSize = -223
        case cursor = -239
        /// Apple's DisplayInfo2: where each of the Mac's displays lies in the framebuffer, in its
        /// pixels (`DisplayCrop.parseDisplayInfo2`). Asked of a Mac only.
        case appleDisplayInfo2 = 1105
        /// Extended Clipboard (TigerVNC/RealVNC): UTF-8 clipboard data in negative-length cut text.
        case extendedClipboard = -1063131698
    }

    /// The `SetEncodings` order: ZRLE 16, CopyRect 1, Raw 0, Cursor -239, DesktopSize -223.
    public static let encodings: [Encoding] = [.zrle, .copyRect, .raw, .cursor, .desktopSize]

    /// 32 bpp, depth 24, little-endian, true colour, shifts 16/8/0 — the shape Xvnc prefers, so no
    /// rect needs converting.
    public static let pixelFormat = Data([
        32, 24, 0, 1,
        0, 255, 0, 255, 0, 255,
        16, 8, 0,
        0, 0, 0
    ])

    public static let bytesPerPixel = 4
    public static let maxWidth = 4096
    public static let maxHeight = 4096
    /// The host Mac's screen only (`RFBClient.Limits.mac`): screensharingd sends one framebuffer
    /// for every display at once, and two Retina screens side by side are wider than 4096. A desk
    /// keeps the 4096 cap; the read cap (`maxRead`) is the same for both, so a big Raw rect is read
    /// in row bands rather than in one allocation the Mac chose.
    public static let macMaxWidth = 16384
    public static let macMaxHeight = 16384
    /// ...and no more than this many pixels in all: three 5K displays (a 9168×4269 desktop is
    /// 39.1M), with the device's own memory lowering the cap at connect.
    public static let macMaxArea = 3 * 5120 * 2880
    public static let macPeakBytesPerPixel = 8
    public static let macMemoryReserve = 128 * 1024 * 1024
    public static let macMemoryHeadroom = 2
    public static func macArea(availableMemory: Int?) -> Int {
        guard let availableMemory else { return macMaxArea }
        let usable = max(0, availableMemory - macMemoryReserve)
        return min(macMaxArea, usable / (macPeakBytesPerPixel * macMemoryHeadroom))
    }

    /// The most bytes one read may ask for. Every rect is checked against the framebuffer before
    /// its pixels are read (see `RFBClient.readFramebufferUpdate`), so the largest honest read is a
    /// whole maxWidth×maxHeight Raw frame; anything above it is a display asking the phone to
    /// allocate what it will never send (review round 1, P2 1).
    public static let maxRead = maxWidth * maxHeight * bytesPerPixel

    /// The most compressed bytes one ZRLE rect may carry. A full 4096×4096 screen is 64 MiB of Raw
    /// pixels, so no honest rect's zlib data comes near this, and a length over it is refused before
    /// a byte of it is read.
    public static let maxZRLE = 64 * 1024 * 1024

    /// A `Cursor` rect's largest side. X cursors are at most 256×256 (a hostile one asking for
    /// 65535×65535 would be 17 GB of bitmap).
    public static let maxCursorSize = 256

    /// ServerInit's desktop name and ServerCutText's text are length-prefixed, so a length the
    /// client won't read in full leaves the rest in the stream: refused, never truncated (review
    /// round 1, P3 4). Both caps are far above what Xvnc or a real cut text sends.
    public static let maxName = 4096
    public static let maxCutText = 8192
    /// Extended Clipboard payloads carry UTF-8 text; the same cap as a cut text, plus flags.
    public static let maxExtendedCutText = maxCutText + 64
}
