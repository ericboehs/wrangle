// Vendored from botsun ios/Packages/BotsunVNC @ 316b457e; local changes are marked "wrangle:".
import Foundation
#if os(iOS)
    import Darwin
#endif

/// One message the server sent, as far as the client decodes it in this phase.
public enum RFBMessage: Sendable, Equatable {
    /// A framebuffer update landed; the framebuffer holds it and `rects` is what changed.
    case framebufferUpdate([Framebuffer.Rect])
    case bell
    case serverCutText(String)
    /// Extended Clipboard caps: the actions and formats the server supports (TigerVNC/RealVNC).
    case clipboardCaps(UInt32, UInt32)
    /// A colour map: harmless, and ignored (the client asked for true colour, so Xvnc sends none).
    case colourMap
    /// Apple's MiscStatus: a command number (2, the pasteboard changed, is answered here with a
    /// fetch; 4 is the Mac's two-second heartbeat).
    case status(UInt16)
}

/// An RFB 3.8 client, the phone's half of the viewer (docs/plans/sandbox-workers.md Part 3 Phase 3).
///
/// The rules that matter, and why:
///
/// * **None, or Apple DH with a login the caller brought.** A worker display is
///   `-SecurityTypes None` behind the signed, single-use ticket (Part 3 Phase 1 made the tunnel the
///   only way in), so a desk client (no `Credentials`) fails closed on anything else and names what
///   was offered. The host Mac's Screen Sharing offers no None: with `Credentials` the client picks
///   Apple DH (type 30, `AppleDH`), and only that (docs/plans/mac-screen.md). The VNC password
///   (type 2) is never chosen.
/// * **One request outstanding.** A `FramebufferUpdateRequest` narrows a pending one instead of
///   queueing another, so a finger that drags across a slow link cannot pile up work: the server is
///   always answering the newest interest, and the phone renders whatever arrives.
/// * **Raw, CopyRect and ZRLE** (ZRLE through one zlib stream per connection, `ZRLEStream`). An
///   encoding the client did not ask for is a desync, not something to guess at.
/// * **The cursor is not the framebuffer.** A `Cursor` rect lands in `cursor` (a small BGRA bitmap
///   and its hotspot) and a `DesktopSize` rect re-sizes the screen and re-requests it whole; neither
///   draws a pixel where it says it is.
public final class RFBClient: @unchecked Sendable {
    private let transport: Transport
    private let lock = NSLock()
    private var reader: ByteReader
    /// ZRLE's one zlib stream, alive for the connection: RFC 6143 §7.7.6 does not reset it between
    /// rects, so a decoder that started a new one per rect would decode one rect and then fail.
    private let zrle = ZRLEStream()
    /// The screen, as drawn. The view layer reads it under `withFramebuffer`.
    private var screen = Framebuffer()
    /// The desktop's pointer, or nil until it sends one. Never part of `screen`.
    private var pointerCursor: Framebuffer.Cursor?
    /// The Mac's own word on where its displays lie in the framebuffer (DisplayInfo2), empty until
    /// it sends one.
    private var macDisplays: [DisplayCrop.Display] = []
    /// The one request in flight: the area it covers, nil when nothing is outstanding.
    private var pending: Framebuffer.Rect?
    /// Interest that arrived while a request was outstanding. It is answered by the next request
    /// after that one lands, as one union: never a second request queued behind the first.
    private var wanted: Framebuffer.Rect?
    private var closed = false
    /// ServerInit has arrived. Until then a tap's pointer event or a key would land inside the
    /// login's bytes, corrupt it and count against the Mac's lockout (review 2026-11-23, P2 6), so
    /// input is dropped.
    private var ready = false
    private var isReady: Bool { lock.withLock { (ready || !gatesInput) && !closed } }
    /// Only a client that logs in (the Mac's Apple DH) has login bytes to protect; a desk's None
    /// handshake has none, and its input was never held back.
    private let gatesInput: Bool

    /// What the server has sent, counted: the host Mac's viewer shows it while its picture
    /// problems (black areas, flicker) are being found on a real Mac.
    public struct Stats: Sendable, Equatable {
        public var updates = 0
        public var raw = 0
        public var copyRect = 0
        public var zrle = 0
        public var cursor = 0
        public var resizes = 0
        /// Rects whose pixels were all black, and their area in pixels.
        public var blackRects = 0
        public var blackArea = 0
        /// Rects at least 95% black (a window on a dark desktop is not, a blanked display is).
        public var darkRects = 0
        /// Dark rects not drawn because they echoed the picture just drawn there (`isBlankEcho`).
        public var skippedEchoes = 0
        public var lastRect = ""
    }

    private var counted = Stats()
    /// The most screens' worth of rects one update may cover (see `readFramebufferUpdate`).
    static let maxUpdateScreens = 4
    /// The last drawn ZRLE rect and whether it was dark, for `isBlankEcho`.
    private var lastPainted: (area: Framebuffer.Rect, dark: Bool)?

    /// A large rect at least 95% black that lands on exactly the rect drawn just before it, which
    /// was not dark: the Mac's blank echo of a whole display, never drawn. A display that really
    /// goes black is drawn anyway the next time (its second dark rect follows a dark one), and a
    /// small rect (a window, a menu) is always drawn.
    static func isBlankEcho(_ area: Framebuffer.Rect, dark: Bool, after last: (area: Framebuffer.Rect, dark: Bool)?) -> Bool {
        guard dark, let last, !last.dark, last.area == area else { return false }
        return area.width * area.height >= 1_000_000
    }
    public var stats: Stats { lock.withLock { counted } }

    /// A macOS user name and password for Apple DH. Never stored here past the handshake's use, and
    /// never sent anywhere but inside type 30's AES block.
    public struct Credentials: Sendable {
        public var username: String
        public var password: String

        public init(username: String, password: String) {
            self.username = username
            self.password = password
        }
    }

    /// The largest screen this client accepts, and whether None may be chosen. A desk keeps 4096;
    /// the host Mac's combined framebuffer gets `RFB.macMaxWidth`/`macMaxHeight` and
    /// `RFB.macArea(availableMemory:)` at connect. The Mac never takes None (nightly 2026-11-23,
    /// P1). The Mac VM's console (`macVM`) takes only None, offered alone: the server did its VNC
    /// login (ADR-0013).
    public struct Limits: Sendable, Equatable {
        public var maxWidth: Int
        public var maxHeight: Int
        public var maxArea: Int
        public var allowsNone: Bool
        public var noneOnly: Bool
        public var usesDeviceMemory: Bool

        public init(
            maxWidth: Int, maxHeight: Int, maxArea: Int? = nil, allowsNone: Bool = true, noneOnly: Bool = false,
            usesDeviceMemory: Bool = false
        ) {
            self.maxWidth = maxWidth
            self.maxHeight = maxHeight
            self.maxArea = maxArea ?? maxWidth * maxHeight
            self.allowsNone = allowsNone
            self.noneOnly = noneOnly
            self.usesDeviceMemory = usesDeviceMemory
        }

        public static let desk = Limits(maxWidth: RFB.maxWidth, maxHeight: RFB.maxHeight)
        public static let mac = Limits(
            maxWidth: RFB.macMaxWidth, maxHeight: RFB.macMaxHeight, maxArea: RFB.macMaxArea, allowsNone: false,
            usesDeviceMemory: true)
        public static let macVM = Limits(
            maxWidth: RFB.macMaxWidth, maxHeight: RFB.macMaxHeight, maxArea: RFB.macMaxArea, allowsNone: true, noneOnly: true,
            usesDeviceMemory: true)

        public func capped(availableMemory: Int?) -> Limits {
            guard usesDeviceMemory else { return self }
            var copy = self
            copy.maxArea = min(maxArea, RFB.macArea(availableMemory: availableMemory))
            return copy
        }

        /// A width and height this client takes.
        public func fits(width: Int, height: Int) -> Bool {
            width > 0 && height > 0 && width <= maxWidth && height <= maxHeight && width * height <= maxArea
        }
    }

    private var credentials: Credentials?
    // wrangle: VNC password authentication (type 2), cleared once the handshake uses it.
    private var vncPassword: String?
    /// Apple's own messages (the pasteboard): only after an Apple DH login, and only while the
    /// caller leaves this on. Set before `connect`.
    public var applePasteboard = true
    /// Ask for the Extended Clipboard pseudo-encoding (UTF-8 clipboard, TigerVNC/RealVNC). Set
    /// before `connect`; a server that does not support it never sends its caps.
    public var extendedClipboard = false
    private var clipboardActions: UInt32 = 0
    private var clipboardFormats: UInt32 = 0
    /// The server's Extended Clipboard caps once it has sent them: action bits and format bits.
    public var clipboardServerActions: UInt32 { lock.withLock { clipboardActions } }
    public var clipboardServerFormats: UInt32 { lock.withLock { clipboardFormats } }
    public private(set) var apple = false
    private var fetches: UInt32 = 0
    public let limits: Limits

    public static func deviceAvailableMemory() -> Int? {
        #if os(iOS) && !targetEnvironment(macCatalyst) && !targetEnvironment(simulator)
            return Int(os_proc_available_memory())
        #else
            return nil
        #endif
    }

    public init(
        transport: Transport, credentials: Credentials? = nil, limits: Limits = .desk,
        availableMemory: Int? = RFBClient.deviceAvailableMemory(), vncPassword: String? = nil // wrangle: type 2
    ) {
        self.transport = transport
        self.credentials = credentials
        self.vncPassword = vncPassword // wrangle: type 2
        self.limits = limits.capped(availableMemory: availableMemory)
        gatesInput = credentials != nil || vncPassword != nil // wrangle: type 2
        reader = ByteReader(transport)
    }

    /// The security type to answer with, or nil to refuse: None (1) whenever it is offered and
    /// allowed, so a desk's handshake is unchanged; else Apple DH (30) when it is offered and the
    /// caller brought a login. Never the VNC password (2), whatever else is offered. The Mac's
    /// screen passes `allowsNone: false`: a listener on 5900 that offers None is not
    /// screensharingd, and it could draw a fake screen to type into.
    public static func chooseSecurity(
        _ offered: [UInt8], hasCredentials: Bool, allowsNone: Bool = true, noneOnly: Bool = false,
        hasVncPassword: Bool = false // wrangle: type 2
    ) -> UInt8? {
        if noneOnly {
            return allowsNone && !hasCredentials && !hasVncPassword && offered == [RFB.securityNone]
                ? RFB.securityNone : nil
        }
        if allowsNone, offered.contains(RFB.securityNone) { return RFB.securityNone }
        if hasCredentials, offered.contains(RFB.securityAppleDH) { return RFB.securityAppleDH }
        // wrangle: type 2 is chosen only when the caller brought a VNC password.
        if hasVncPassword, offered.contains(RFB.securityVncAuth) { return RFB.securityVncAuth }
        return nil
    }

    /// What ServerInit said.
    public private(set) var server: ServerInit?

    public struct ServerInit: Sendable, Equatable {
        public var width: Int
        public var height: Int
        public var name: String
    }

    // MARK: - the handshake

    /// Greeting → security → ClientInit → ServerInit → SetPixelFormat → SetEncodings → a first full
    /// update request. Returns what the desktop says it is. Throws (and closes) on anything else.
    @discardableResult
    public func connect() async throws -> ServerInit {
        do {
            try await handshake()
        } catch {
            close()
            throw error
        }
        let serverInfo = try await readServerInit()
        server = serverInfo
        lock.withLock { ready = true }
        lock.withLock {
            screen.resize(width: serverInfo.width, height: serverInfo.height)
        }
        try setPixelFormat()
        // A Mac is also asked where its displays lie: the host's NSScreen guess put a display in
        // the wrong place when the two have different heights (Eric, build 1415).
        var encodings = RFB.encodings
        if extendedClipboard { encodings.append(.extendedClipboard) }
        if apple { encodings.append(.appleDisplayInfo2) }
        try setEncodings(encodings)
        try requestFullUpdate()
        if apple, applePasteboard {
            // The Mac's clipboard, the way Apple's viewer gets it (`ApplePasteboard`).
            try send(ApplePasteboard.prelude())
        }
        return serverInfo
    }

    private func handshake() async throws {
        let greeting = try await reader.readString(count: 12)
        guard greeting.hasPrefix("RFB "), greeting.hasSuffix("\n") else {
            throw RFBError.version(greeting.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let version = String(greeting.dropFirst(4).dropLast())
        // 3.8 and nothing else: 3.3's None-as-type-1 is a different handshake (RFC 6143 §7.1.2).
        guard version == "003.008" || version == "003.889" else { throw RFBError.version(version) }
        // ProtocolVersion is answered before anything else (§7.1.1): without it the server waits,
        // times out, and counts a security failure, and five of those blacklist the host.
        try send(Data(RFB.version.utf8))

        let count = Int(try await reader.readUInt8())
        guard count > 0 else {
            // A zero means the server is refusing outright and will send a reason; read it so the
            // log says why, then refuse.
            let length = Int(try await reader.readUInt32())
            let reason = (try? await reader.readString(count: min(length, 512))) ?? ""
            throw RFBError.protocolError(reason.isEmpty ? "the desktop refused the connection" : reason)
        }
        let offered = try await reader.read(count)
        let types = [UInt8](offered)
        guard
            let chosen = Self.chooseSecurity(
                types, hasCredentials: credentials != nil, allowsNone: limits.allowsNone, noneOnly: limits.noneOnly,
                hasVncPassword: vncPassword != nil) // wrangle: type 2
        else {
            throw RFBError.security(types)
        }
        try send(Data([chosen]))
        if chosen == RFB.securityAppleDH {
            try await appleLogin()
            apple = true
        } else if chosen == RFB.securityVncAuth {
            // wrangle: type 2 challenge-response.
            try await vncLogin()
        }

        // RFB 3.8 sends SecurityResult even for None; a nonzero one is a refusal.
        let result = try await reader.readUInt32()
        guard result == 0 else {
            guard chosen == RFB.securityAppleDH || chosen == RFB.securityVncAuth else { // wrangle: type 2
                throw RFBError.securityResult(result)
            }
            // 3.8 follows a failed result with a reason: the Mac's words for a wrong password or
            // its lockout, which the sheet shows.
            let length = Int((try? await reader.readUInt32()) ?? 0)
            let reason = length > 0 ? ((try? await reader.readString(count: min(length, 512))) ?? "") : ""
            // wrangle: type 2 has its own one-line refusal.
            if chosen == RFB.securityVncAuth { throw RFBError.vncAuthFailed(reason) }
            throw RFBError.authFailed(reason)
        }

        // ClientInit: shared = 1. One viewer per display is the host's rule (a newer ticket
        // replaces an older socket), and sharing is what lets a Chromium restart survive a
        // reconnect with the same profile.
        try send(Data([1]))
    }

    /// Apple DH (type 30): read the Mac's group and public key, answer with the encrypted login and
    /// the phone's public key. The key length is checked before the prime is read, so a server
    /// cannot make the phone read or exponentiate a size it chose.
    private func appleLogin() async throws {
        guard let login = credentials else { throw RFBError.security([RFB.securityAppleDH]) }
        // Used once: the login does not outlive the handshake in this object.
        credentials = nil
        let generator = try await reader.readUInt16()
        let length = Int(try await reader.readUInt16())
        guard AppleDH.keyLengths.contains(length) else {
            throw RFBError.protocolError("a \(length)-byte Apple DH key")
        }
        let prime = [UInt8](try await reader.read(length))
        let serverKey = [UInt8](try await reader.read(length))
        let challenge = AppleDH.Challenge(generator: generator, prime: prime, serverKey: serverKey)
        // Two 4096-bit exponentiations: off whatever actor called connect.
        let reply = try await Task.detached(priority: .userInitiated) { () throws -> Data in
            do {
                return try AppleDH.response(to: challenge, username: login.username, password: login.password)
            } catch AppleDH.Failure.credentialTooLong {
                throw RFBError.credentialTooLong
            } catch let failure as AppleDH.Failure {
                throw RFBError.protocolError("an Apple DH group Botsun won't use (\(failure))")
            }
        }.value
        try send(reply)
    }

    // wrangle: VNC password authentication (type 2): DES over the 16-byte challenge.
    private func vncLogin() async throws {
        guard let password = vncPassword else { throw RFBError.security([RFB.securityVncAuth]) }
        vncPassword = nil
        let challenge = try await reader.read(16)
        try send(try VncAuth.response(password: password, challenge: challenge))
    }

    private func readServerInit() async throws -> ServerInit {
        let width = Int(try await reader.readUInt16())
        let height = Int(try await reader.readUInt16())
        _ = try await reader.read(16) // the server's pixel format: ours is sent right after
        let nameLength = Int(try await reader.readUInt32())
        guard limits.fits(width: width, height: height) else {
            throw RFBError.desktopTooBig(width: width, height: height, mac: limits.usesDeviceMemory)
        }
        return ServerInit(width: width, height: height, name: try await readText(nameLength, cap: RFB.maxName, what: "desktop name"))
    }

    /// A length-prefixed string, read whole or refused: a name (or a cut text) cut short would
    /// leave the rest of it in the stream and desync every message after it (review round 1,
    /// P3 4), so a length over the cap is an error, not a truncation.
    private func readText(_ length: Int, cap: Int, what: String) async throws -> String {
        guard length >= 0, length <= cap else {
            throw RFBError.protocolError("a \(length)-byte \(what) (Botsun reads at most \(cap))")
        }
        return try await reader.readString(count: length)
    }

    // MARK: - what the client sends

    public func setPixelFormat() throws {
        try send(Data([RFB.ClientMessage.setPixelFormat.rawValue, 0, 0, 0]) + RFB.pixelFormat)
    }

    public func setEncodings(_ encodings: [RFB.Encoding]) throws {
        var message = Data([RFB.ClientMessage.setEncodings.rawValue, 0])
        message.appendBigEndian(UInt16(encodings.count))
        for encoding in encodings {
            message.appendBigEndian(UInt32(bitPattern: encoding.rawValue))
        }
        try send(message)
    }

    /// A full, non-incremental request for the whole screen. Sent on (re)connect, on a resize and
    /// on Refresh. Replaces any outstanding narrow request: a full frame is the newest interest.
    public func requestFullUpdate() throws {
        let area = lock.withLock { Framebuffer.Rect(x: 0, y: 0, width: screen.width, height: screen.height) }
        try sendRequest(incremental: false, area: area)
        lock.withLock {
            pending = area
            wanted = nil
        }
    }

    /// An incremental request. With one already outstanding this is remembered, not sent: the
    /// union of what the phone is interested in goes out as the next single request (see
    /// `settleUpdate`), so a drag cannot pile requests up behind a slow link.
    public func requestUpdate(x: Int, y: Int, width: Int, height: Int) throws {
        let size = lock.withLock { (screen.width, screen.height) }
        let asked =
            Framebuffer.Rect(x: x, y: y, width: width, height: height)
            .clipped(width: size.0, height: size.1) ?? Framebuffer.Rect(x: 0, y: 0, width: size.0, height: size.1)
        let send: Framebuffer.Rect? = lock.withLock {
            guard pending == nil else {
                wanted = Self.union(wanted ?? asked, asked)
                return nil
            }
            pending = asked
            return asked
        }
        if let send {
            try sendRequest(incremental: true, area: send)
        }
    }

    private static func union(_ a: Framebuffer.Rect, _ b: Framebuffer.Rect) -> Framebuffer.Rect {
        let x = min(a.x, b.x), y = min(a.y, b.y)
        return Framebuffer.Rect(
            x: x, y: y,
            width: max(a.x + a.width, b.x + b.width) - x,
            height: max(a.y + a.height, b.y + b.height) - y)
    }

    /// An update landed: the request that asked for it is answered, so the phone asks again — for
    /// whatever arrived meanwhile, or for the whole screen when nothing did, so the desktop keeps
    /// flowing while it is open.
    private func settleUpdate() throws {
        let area = lock.withLock { () -> Framebuffer.Rect in
            let next = wanted ?? Framebuffer.Rect(x: 0, y: 0, width: screen.width, height: screen.height)
            wanted = nil
            pending = next
            return next
        }
        try sendRequest(incremental: true, area: area)
    }

    private func sendRequest(incremental: Bool, area: Framebuffer.Rect) throws {
        var message = Data([RFB.ClientMessage.framebufferUpdateRequest.rawValue, incremental ? 1 : 0])
        message.appendBigEndian(UInt16(clamping: area.x))
        message.appendBigEndian(UInt16(clamping: area.y))
        message.appendBigEndian(UInt16(clamping: area.width))
        message.appendBigEndian(UInt16(clamping: area.height))
        try send(message)
    }

    /// A pointer event: the button mask, then the position in desktop pixels.
    public func pointer(x: Int, y: Int, buttons: UInt8 = 0) throws {
        guard isReady else { return }
        var message = Data([RFB.ClientMessage.pointerEvent.rawValue, buttons])
        message.appendBigEndian(UInt16(clamping: max(0, x)))
        message.appendBigEndian(UInt16(clamping: max(0, y)))
        try send(message)
    }

    /// One key, down or up. The view pairs the two; a chord holds a modifier's down until the
    /// letter's up, then releases it.
    public func key(_ keysym: UInt32, down: Bool) throws {
        guard isReady else { return }
        var message = Data([RFB.ClientMessage.keyEvent.rawValue, down ? 1 : 0, 0, 0])
        message.appendBigEndian(keysym)
        try send(message)
    }

    /// Text as keysym down/up pairs, for the phone's keyboard (see `Keysyms`: Latin-1 is itself,
    /// anything above it X's Unicode keysym, and `type` sends each scalar).
    public func type(_ text: String) throws {
        for keysym in Keysyms.forText(text) {
            try key(keysym, down: true)
            try key(keysym, down: false)
        }
    }

    /// The phone's clipboard to the desktop (RFB §7.5.6): message type 6, three padding bytes, the
    /// text's length and the text itself, Latin-1 only. Sent from the Paste button's one tap — the
    /// host never writes the guest's selection on its own (docs/plans/sandbox-workers.md Part 3).
    public func clientCutText(_ text: String) throws {
        guard isReady else { return }
        let bytes = Self.cutTextBytes(text)
        var message = Data([RFB.ClientMessage.clientCutText.rawValue, 0, 0, 0])
        message.appendBigEndian(UInt32(bytes.count))
        message.append(bytes)
        try send(message)
    }

    /// Extended Clipboard (pseudo-encoding 0xC0A1E5CE): flags are action bits in the top byte and
    /// format bits in the low 16 bits; a caps message carries a u32 max size per format bit.
    private func handleExtendedClipboard(_ payload: Data) throws -> RFBMessage {
        let bytes = [UInt8](payload)
        guard bytes.count >= 4 else { throw RFBError.protocolError("a short extended clipboard") }
        let flags = UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3])
        let actions = flags & 0xFF00_0000
        let formats = flags & 0x0000_FFFF
        if actions & ExtendedClipboard.actionCaps != 0 {
            lock.withLock {
                clipboardActions = actions
                clipboardFormats = formats
            }
            try send(ExtendedClipboard.caps())
            return .clipboardCaps(actions, formats)
        }
        if actions & ExtendedClipboard.actionProvide != 0, formats & ExtendedClipboard.formatText != 0 {
            let archive = Data(bytes[4...])
            guard let inflated = try? ApplePasteboard.inflate(archive, limit: ApplePasteboard.maxArchive) else {
                return .status(0)
            }
            let text = ExtendedClipboard.parseProvidedText(inflated)
            return .serverCutText(text ?? "")
        }
        return .status(0)
    }

    /// Set the desktop's clipboard over Extended Clipboard (UTF-8), when the server negotiated it.
    @discardableResult
    public func clientCutTextExtended(_ text: String) throws -> Bool {
        let (actions, formats) = lock.withLock { (clipboardActions, clipboardFormats) }
        guard isReady, actions & ExtendedClipboard.actionProvide != 0,
            formats & ExtendedClipboard.formatText != 0
        else { return false }
        try send(ExtendedClipboard.provide(text))
        return true
    }

    /// Cut text as the wire sends it: Latin-1, `?` for every scalar outside it (the protocol has no
    /// encoding for them), and never more than `RFB.maxCutText` bytes — a long paste is cut to the
    /// cap rather than refused, because a selection is not a protocol error.
    public static func cutTextBytes(_ text: String) -> Data {
        var bytes = Data()
        bytes.reserveCapacity(min(text.utf8.count, RFB.maxCutText))
        for scalar in text.unicodeScalars {
            guard bytes.count < RFB.maxCutText else { break }
            bytes.append(scalar.value <= 0xFF ? UInt8(scalar.value) : 0x3F) // '?'
        }
        return bytes
    }

    // MARK: - what the server sends

    /// Reads one message and applies it. The caller's loop (`run`) or a test drives this.
    @discardableResult
    public func readMessage() async throws -> RFBMessage {
        let type = try await reader.readUInt8()
        // wrangle: only the wait for a message can be cancelled. A message left half read put every later
        // read out of step, so on a screen that kept moving the rest of a batch worked from an old picture.
        let body = Task { try await readBody(type) }
        return try await withTaskCancellationHandler {
            try await body.value
        } onCancel: {
            let transport = transport
            Task {
                // A server that stalls in the middle must not hold the caller for good.
                let stall = Task {
                    try await Task.sleep(nanoseconds: 5_000_000_000)
                    transport.close()
                }
                _ = await body.result
                stall.cancel()
            }
        }
    }

    private func readBody(_ type: UInt8) async throws -> RFBMessage {
        switch type {
        case RFB.ServerMessage.framebufferUpdate.rawValue:
            let (rects, resized) = try await readFramebufferUpdate()
            // A resize invalidates every pixel the phone holds, so it is answered with a full
            // non-incremental request rather than the incremental one an ordinary update gets.
            if resized {
                try requestFullUpdate()
            } else {
                try settleUpdate()
            }
            return .framebufferUpdate(rects)
        case RFB.ServerMessage.bell.rawValue:
            return .bell
        case RFB.ServerMessage.serverCutText.rawValue:
            _ = try await reader.read(3) // padding
            let rawLength = try await reader.readUInt32()
            if rawLength & 0x8000_0000 != 0 {
                // Extended Clipboard: a negative length, then 4-byte flags and a payload.
                let length = -Int(Int32(bitPattern: rawLength))
                guard length >= 4, length <= RFB.maxExtendedCutText else {
                    throw RFBError.protocolError("a \(length)-byte extended cut text")
                }
                let payload = try await reader.read(length)
                return try handleExtendedClipboard(payload)
            }
            return .serverCutText(
                try await readText(Int(rawLength), cap: RFB.maxCutText, what: "cut text"))
        case ApplePasteboard.miscStatus where apple:
            // u8 pad, u16 size, then a u16 version and the u16 command.
            _ = try await reader.readUInt8()
            let size = Int(try await reader.readUInt16())
            guard size <= 1024 else { throw RFBError.protocolError("a \(size)-byte MiscStatus") }
            let body = [UInt8](try await reader.read(size))
            let command = body.count >= 4 ? UInt16(body[2]) << 8 | UInt16(body[3]) : 0
            if command == ApplePasteboard.pasteboardChanged {
                fetches &+= 1
                try send(ApplePasteboard.fetch(id: fetches))
            }
            return .status(command)
        case ApplePasteboard.pasteboardData where apple:
            // 15 more header bytes: pad, promises, pad, the echoed id, the inflated and the
            // compressed sizes. Then the compressed archive.
            let header = [UInt8](try await reader.read(15))
            func word(_ at: Int) -> Int {
                Int(header[at]) << 24 | Int(header[at + 1]) << 16 | Int(header[at + 2]) << 8 | Int(header[at + 3])
            }
            let inflated = word(7), compressed = word(11)
            guard compressed >= 0, compressed <= 128 * 1024 * 1024 else {
                throw RFBError.protocolError("a \(compressed)-byte pasteboard")
            }
            guard compressed <= ApplePasteboard.maxArchive, inflated <= ApplePasteboard.maxArchive else {
                // A big image on the Mac's clipboard: stepped over, never held.
                var left = compressed
                while left > 0 {
                    let step = min(left, 1 << 20)
                    _ = try await reader.read(step)
                    left -= step
                }
                return .status(ApplePasteboard.pasteboardChanged)
            }
            let archive = try await reader.read(compressed)
            guard
                let text = (try? ApplePasteboard.inflate(archive, limit: ApplePasteboard.maxArchive))
                    .flatMap(ApplePasteboard.text(archive:))
            else { return .status(ApplePasteboard.pasteboardChanged) }
            return .serverCutText(text)
        case RFB.ServerMessage.setColourMapEntries.rawValue:
            _ = try await reader.readUInt8() // padding
            _ = try await reader.readUInt16() // first colour
            let count = Int(try await reader.readUInt16())
            _ = try await reader.read(count * 6) // RGB UInt16 triples
            return .colourMap
        default:
            throw RFBError.unexpected("message type \(type)")
        }
    }

    private func readFramebufferUpdate() async throws -> ([Framebuffer.Rect], Bool) {
        _ = try await reader.readUInt8() // padding
        let count = Int(try await reader.readUInt16())
        var rects: [Framebuffer.Rect] = []
        var resized = false
        // The work one update may ask for: its rects' area at most a few screens, so a few wire
        // bytes (a CopyRect, a ZRLE solid tile) can't buy minutes of copying (review 2026-11-23,
        // P2 4). An honest server sends at most about one screen.
        var work = 0
        lock.withLock { counted.updates += 1 }
        for _ in 0..<count {
            // A closed viewer stops here, not after whatever is still buffered.
            guard !isClosed, !Task.isCancelled else { throw RFBError.closed }
            let x = Int(try await reader.readUInt16())
            let y = Int(try await reader.readUInt16())
            let width = Int(try await reader.readUInt16())
            let height = Int(try await reader.readUInt16())
            let encoding = Int32(bitPattern: try await reader.readUInt32())
            let size = lock.withLock { (screen.width, screen.height) }
            let area = Framebuffer.Rect(x: x, y: y, width: width, height: height)
            // Pseudo-rects (a cursor, a new size) aren't screen work: a cursor is capped on its
            // own, and a new size starts the screen over.
            let pseudo =
                encoding == RFB.Encoding.cursor.rawValue || encoding == RFB.Encoding.desktopSize.rawValue
                || encoding == RFB.Encoding.appleDisplayInfo2.rawValue
                || encoding == RFB.Encoding.extendedClipboard.rawValue
            // Counted once the rect is known to lie on the screen (the switch below refuses one
            // that doesn't, with the message that says so).
            if !pseudo, area.inside(width: size.0, height: size.1) {
                work += width * height
                guard work <= RFBClient.maxUpdateScreens * max(1, size.0 * size.1) else {
                    throw RFBError.protocolError("an update of \(count) rects covering \(work) pixels")
                }
            }
            switch RFB.Encoding(rawValue: encoding) {
            case .cursor:
                // A pseudo-rect: x and y are the hotspot, and its bytes are the bitmap, so it must
                // not be checked (or drawn) as an area of the screen.
                let cursor = try await readCursor(x: x, y: y, width: width, height: height)
                lock.withLock {
                    pointerCursor = cursor
                    counted.cursor += 1
                }
            case .appleDisplayInfo2:
                // A pseudo-rect whose header says nothing: a byte count, then the layout. Capped,
                // as every length the server picks is; 16 displays fit in about 1 KB.
                let length = Int(try await reader.readUInt16())
                guard length <= 8192 else { throw RFBError.protocolError("a \(length)-byte display info") }
                var payload = Data([UInt8(length >> 8), UInt8(length & 0xFF)])
                if length > 0 { payload.append(try await reader.read(length)) }
                let layout = DisplayCrop.parseDisplayInfo2(payload)
                lock.withLock {
                    if !layout.isEmpty { macDisplays = layout }
                    counted.lastRect = "displays \(layout.map { "\($0.id):\($0.x),\($0.y) \($0.width)x\($0.height)" })"
                }
            case .desktopSize:
                // One per update: each is a screen-sized allocation, and a run of them in one update
                // cost nothing on the wire (review round 2, P3 1).
                guard !resized else { throw RFBError.protocolError("two desktop sizes in one update") }
                // Also a pseudo-rect: width and height are the screen's new size, x and y are 0.
                guard x == 0, y == 0 else {
                    throw RFBError.protocolError("a \(width)×\(height) desktop size at \(x),\(y)")
                }
                guard limits.fits(width: width, height: height) else {
                    throw RFBError.desktopTooBig(width: width, height: height, mac: limits.usesDeviceMemory)
                }
                lock.withLock {
                    counted.resizes += 1
                    counted.lastRect = "size \(width)x\(height)"
                    screen.resize(width: width, height: height)
                    server?.width = width
                    server?.height = height
                }
                resized = true
            case let drawing?:
                // Before a byte of it is read: a rect that doesn't lie inside the screen is
                // refused, never clipped. Clipping would mean reading (or skipping) a length the
                // guest chose — a 65535×65535 Raw rect is 17 GB — and a display that sends one is
                // not one to draw (review round 1, P2 1).
                guard area.inside(width: size.0, height: size.1) else {
                    throw RFBError.protocolError(
                        "a \(width)×\(height) rect at \(x),\(y) on a \(size.0)×\(size.1) desktop")
                }
                switch drawing {
                case .raw:
                    // In row bands of at most `RFB.maxRead` bytes: the Mac's 8192-wide screen can
                    // send a Raw rect larger than one read may be, and the band keeps each
                    // allocation bounded whatever the rect.
                    let rowBytes = max(1, width * RFB.bytesPerPixel)
                    let band = max(1, RFB.maxRead / rowBytes)
                    var row = 0
                    var black = true
                    while width > 0, row < height {
                        let rows = min(band, height - row)
                        let bytes = try await reader.read(rows * rowBytes)
                        if black { black = Self.allBlack(bytes) }
                        lock.withLock {
                            screen.putRaw(x: x, y: y + row, width: width, height: rows, bytes: bytes)
                        }
                        row += rows
                    }
                    tally(raw: true, area: area, black: black, encoding: "raw")
                    rects.append(area)
                case .copyRect:
                    let srcX = Int(try await reader.readUInt16())
                    let srcY = Int(try await reader.readUInt16())
                    guard Framebuffer.Rect(x: srcX, y: srcY, width: width, height: height).inside(width: size.0, height: size.1) else {
                        throw RFBError.protocolError(
                            "a \(width)×\(height) copy from \(srcX),\(srcY) on a \(size.0)×\(size.1) desktop")
                    }
                    lock.withLock {
                        screen.copyRect(x: x, y: y, width: width, height: height, srcX: srcX, srcY: srcY)
                        counted.copyRect += 1
                        counted.lastRect = "copy \(width)x\(height) \(srcX),\(srcY)>\(x),\(y)"
                    }
                    rects.append(area)
                case .zrle:
                    guard let zrle else { throw RFBError.unexpected("ZRLE with no decompressor") }
                    // The rect's compressed data is length-prefixed; the length is the guest's, so
                    // it is refused before it is read, not after.
                    let length = Int(try await reader.readUInt32())
                    guard length <= RFB.maxZRLE else {
                        throw RFBError.protocolError(
                            "a \(length)-byte ZRLE rect (Botsun reads at most \(RFB.maxZRLE))")
                    }
                    let compressed = try await reader.read(length)
                    // Decoded outside the lock: a megabyte of Huffman is no reason to hold up the
                    // view's next frame.
                    let pixels = try zrle.decode(rect: area, data: compressed)
                    let dark = pixels.reduce(0) { $0 + ($1 & 0x00FF_FFFF == 0 ? 1 : 0) }
                    let isDark = dark * 20 >= pixels.count * 19
                    tally(raw: false, area: area, black: dark == pixels.count, encoding: "zrle")
                    if isDark { lock.withLock { counted.darkRects += 1 } }
                    let echo = Self.isBlankEcho(area, dark: isDark, after: lastPainted)
                    lastPainted = (area, isDark)
                    if echo {
                        // The Mac's rotated display sends each whole-display picture twice in a
                        // row, the second almost all black (a 20 s recording on e14, 2026-11-23:
                        // every full 2880x5042 rect of the portrait Studio Display was followed
                        // at once by a 97%-black copy). Drawing it blanked the display until the
                        // next whole picture; Apple's own viewer never shows it.
                        lock.withLock { counted.skippedEchoes += 1 }
                        break
                    }
                    lock.withLock {
                        screen.putImage(x: x, y: y, width: width, height: height, pixels: pixels)
                    }
                    rects.append(area)
                case .cursor, .desktopSize, .appleDisplayInfo2, .extendedClipboard:
                    break // Handled above; only here because the switch must be exhaustive.
                }
            case nil:
                throw RFBError.unexpected("encoding \(encoding)")
            }
        }
        return (rects, resized)
    }

    private func tally(raw: Bool, area: Framebuffer.Rect, black: Bool, encoding: String) {
        lock.withLock {
            if raw { counted.raw += 1 } else { counted.zrle += 1 }
            if black {
                counted.blackRects += 1
                counted.blackArea += area.width * area.height
            }
            counted.lastRect = "\(encoding) \(area.width)x\(area.height)@\(area.x),\(area.y)\(black ? " black" : "")"
        }
    }

    static func allBlack(_ bytes: Data) -> Bool {
        bytes.withUnsafeBytes { raw in
            let words = raw.bindMemory(to: UInt32.self)
            return !words.contains { $0 & 0x00FF_FFFF != 0 }
        }
    }

    /// A `Cursor` pseudo-rect: `width * height` BGRA pixels, then a mask that decides which of them
    /// are opaque (1) and which are transparent (0), MSB first and each row padded to a byte.
    private func readCursor(x: Int, y: Int, width: Int, height: Int) async throws -> Framebuffer.Cursor? {
        guard width >= 0, height >= 0, width <= RFB.maxCursorSize, height <= RFB.maxCursorSize else {
            throw RFBError.protocolError(
                "a \(width)×\(height) cursor (Botsun reads at most \(RFB.maxCursorSize)×\(RFB.maxCursorSize))")
        }
        // A 0×0 cursor is a server hiding the pointer: it sends no bytes for it.
        guard width > 0, height > 0 else { return nil }
        let colours = try await reader.read(width * height * RFB.bytesPerPixel)
        let maskRow = (width + 7) / 8
        let mask = try await reader.read(maskRow * height)
        var pixels = [UInt32](repeating: 0, count: width * height)
        colours.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let source = raw.bindMemory(to: UInt8.self)
            for i in 0..<(width * height) {
                pixels[i] =
                    UInt32(source[i * 4]) | UInt32(source[i * 4 + 1]) << 8
                    | UInt32(source[i * 4 + 2]) << 16 | UInt32(source[i * 4 + 3]) << 24
            }
        }
        mask.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let source = raw.bindMemory(to: UInt8.self)
            for row in 0..<height {
                for column in 0..<width {
                    let bit = (source[row * maskRow + column / 8] >> (7 - column % 8)) & 1
                    // The mask is the alpha: a cursor's shape is what its bits leave opaque.
                    pixels[row * width + column] =
                        (pixels[row * width + column] & 0x00FF_FFFF) | (bit == 1 ? 0xFF00_0000 : 0)
                }
            }
        }
        return Framebuffer.Cursor(width: width, height: height, hotspotX: x, hotspotY: y, pixels: pixels)
    }

    /// The update loop: one message at a time, asking again as each lands if nothing is pending.
    public func run(_ onMessage: @escaping @Sendable (RFBMessage) async -> Void) async throws {
        while !isClosed {
            let message = try await readMessage()
            await onMessage(message)
        }
    }

    // MARK: - the screen

    /// The framebuffer as of now. The view copies what it needs and clears what it took.
    public func withFramebuffer<T>(_ body: (inout Framebuffer) -> T) -> T {
        lock.withLock { body(&screen) }
    }

    /// The desktop's pointer bitmap and hotspot, or nil until the desktop sends one (or after it
    /// sends an empty one, which is how a server hides the pointer). It is never in the framebuffer.
    public var cursor: Framebuffer.Cursor? { lock.withLock { pointerCursor } }

    /// Where the Mac says its displays lie, in framebuffer pixels; empty before DisplayInfo2.
    public var displayLayout: [DisplayCrop.Display] { lock.withLock { macDisplays } }

    public var isClosed: Bool { lock.withLock { closed } }

    public func close() {
        let already = lock.withLock { () -> Bool in
            let was = closed
            closed = true
            return was
        }
        guard !already else { return }
        transport.close()
    }

    public static func securityName(_ type: UInt8) -> String {
        switch type {
        case 0: return "an invalid type"
        case 1: return "no security"
        case 2: return "a VNC password"
        case 16: return "Tight"
        case 18: return "TLS"
        case 19: return "VeNCrypt"
        case 30: return "a Mac login (Apple DH)"
        case 33, 35, 36: return "an Apple login type (\(type))"
        default: return "security type \(type)"
        }
    }

    /// One chunk out, through the transport. Locked: a pointer event from the UI and a request from
    /// the read loop must not interleave their bytes.
    private func send(_ bytes: Data) throws {
        guard !isClosed else { throw RFBError.closed }
        try lock.withLock { try transport.send(bytes) }
    }
}

/// Bytes in, counted and ordered across chunk boundaries. RFB's lengths are in bytes and its
/// messages straddle WebSocket frames freely, so everything reads through here.
struct ByteReader {
    private let transport: Transport
    private var buffer = Data()
    private var at = 0 // index into buffer of the next unread byte

    init(_ transport: Transport) {
        self.transport = transport
    }

    mutating func read(_ count: Int) async throws -> Data {
        if count <= 0 { return Data() }
        // A hard ceiling, whatever asked: RFB's lengths are the guest's, and every honest one is
        // checked against the framebuffer before it gets here (review round 1, P2 1).
        guard count <= RFB.maxRead else {
            throw RFBError.protocolError("a \(count)-byte read (Botsun reads at most \(RFB.maxRead))")
        }
        while buffer.count - at < count {
            guard let chunk = try await transport.receive() else { throw RFBError.closed }
            if at > 0 {
                buffer.removeSubrange(0..<at)
                at = 0
            }
            buffer.append(chunk)
        }
        let out = buffer.subdata(in: at..<at + count)
        at += count
        if at == buffer.count {
            buffer.removeAll(keepingCapacity: true)
            at = 0
        }
        return out
    }

    mutating func readUInt8() async throws -> UInt8 {
        try await read(1).first ?? 0
    }

    mutating func readUInt16() async throws -> UInt16 {
        let bytes = try await read(2)
        return bytes.withUnsafeBytes { UInt16(bigEndian: $0.loadUnaligned(as: UInt16.self)) }
    }

    mutating func readUInt32() async throws -> UInt32 {
        let bytes = try await read(4)
        return bytes.withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self)) }
    }

    mutating func readString(count: Int) async throws -> String {
        let bytes = try await read(count)
        // Xvnc's desktop name is ASCII; Latin-1 keeps a stray byte from failing the handshake.
        // wrangle: a Mac sends UTF-8 ("Managed’s Virtual Machine"), so try that first.
        if let text = String(data: bytes, encoding: .utf8) { return text }
        return String(bytes.map { Character(UnicodeScalar($0)) })
    }
}

extension Data {
    mutating func appendBigEndian(_ value: UInt16) {
        append(UInt8(value >> 8))
        append(UInt8(value & 0xFF))
    }

    mutating func appendBigEndian(_ value: UInt32) {
        append(UInt8((value >> 24) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8(value & 0xFF))
    }
}
