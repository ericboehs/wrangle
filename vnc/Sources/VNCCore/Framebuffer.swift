// Vendored from botsun ios/Packages/BotsunVNC @ 316b457e; local changes are marked "wrangle:".
import Foundation

/// The screen as pixels the view can draw: one UInt32 per pixel, laid out BGRA in memory (so
/// 0xFFRRGGBB is opaque red, which is also the shape `CGImage` takes with byteOrder32Little and
/// premultipliedFirst). RFB's Raw rects write into it, CopyRect moves within it, and the view
/// layer turns it into a `CGImage` once per frame.
public struct Framebuffer: Sendable {
    /// One rectangle of the screen: what changed, so the view can copy only that.
    public struct Rect: Sendable, Equatable {
        public var x: Int
        public var y: Int
        public var width: Int
        public var height: Int

        public init(x: Int, y: Int, width: Int, height: Int) {
            self.x = x; self.y = y; self.width = width; self.height = height
        }

        /// Clipped to the screen: a server's rect that runs past the edge is dropped, never fatal.
        public func clipped(width: Int, height: Int) -> Rect? {
            let x0 = max(0, x), y0 = max(0, y)
            let x1 = min(width, x + self.width), y1 = min(height, y + self.height)
            guard x1 > x0, y1 > y0 else { return nil }
            return Rect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        }

        /// Whether the rect lies entirely inside `width`×`height` and has an area at all. RFB's
        /// rects are checked with this *before* their bytes are read: a hostile display must not
        /// make the phone allocate a framebuffer-sized buffer it never fills (a 65535×65535 Raw
        /// rect is 17 GB). RFB's coordinates are UInt16, so no sum here overflows.
        public func inside(width: Int, height: Int) -> Bool {
            self.width > 0 && self.height > 0 && x >= 0 && y >= 0
                && x + self.width <= width && y + self.height <= height
        }
    }

    /// The screen's size. 0×0 until ServerInit (or a DesktopSize) says otherwise.
    public private(set) var width: Int
    public private(set) var height: Int
    /// Row-major, `width * height`, 0xFFRRGGBB. Empty until the first resize.
    public private(set) var pixels: [UInt32]
    /// What changed since the last `clearDirty()` (a full frame on a resize).
    public private(set) var dirty: [Rect]

    /// Which screen this is and how many writes it has taken: enough for a view to tell "the same
    /// picture" from "a new one" without comparing megabytes of pixels, so the `CGImage` a view
    /// caches is rebuilt once a frame rather than once a pointer event (review round 2, P2).
    public var revision: Revision { Revision(screen: ObjectIdentifier(identity), writes: writes) }

    /// Equal only for copies of one screen at the same number of writes. This is not a pixel
    /// compare: two screens that merely look alike are never equal, and a copy is equal until
    /// either is written.
    public struct Revision: Equatable, Sendable {
        /// The screen's identity (not a counter), so a reconnect's fresh screen is never mistaken
        /// for the old one that happened to have taken the same number of writes.
        let screen: ObjectIdentifier
        let writes: Int
    }

    /// What `revision.screen` points at: a buffer and its copies share it, a new screen gets one.
    private final class Identity: Sendable {}
    private let identity = Identity()
    /// Bumped by every write to `pixels`. `clearDirty` only empties `dirty`, so it does not.
    private var writes = 0

    public init(width: Int = 0, height: Int = 0) {
        self.width = max(0, width)
        self.height = max(0, height)
        pixels = Array(repeating: 0xFF00_0000, count: self.width * self.height)
        dirty = []
    }

    /// Fills this screen (sized to `area`) from `source`'s pixels inside `area`: `cropped(to:)`'s
    /// copy, row by row.
    mutating func copyPixels(from source: Framebuffer, area: Rect) {
        guard area.width == width, area.height == height else { return }
        for row in 0..<area.height {
            let from = (area.y + row) * source.width + area.x
            pixels.replaceSubrange(row * width..<(row + 1) * width, with: source.pixels[from..<from + area.width])
        }
        writes += 1
    }

    /// A fresh screen (ServerInit, or a DesktopSize). Everything is dirty: the phone has no pixels.
    public mutating func resize(width newWidth: Int, height newHeight: Int) {
        resize(width: newWidth, height: newHeight, beforeAllocation: { _ in })
    }

    mutating func resize(width newWidth: Int, height newHeight: Int, beforeAllocation: (Int) -> Void) {
        let w = max(0, newWidth), h = max(0, newHeight)
        guard w != width || h != height else { return }
        width = w
        height = h
        pixels = []
        beforeAllocation(pixels.capacity)
        pixels = Array(repeating: 0xFF00_0000, count: w * h)
        dirty = [Rect(x: 0, y: 0, width: w, height: h)]
        writes += 1
    }

    /// The pointer, as the desktop drew it: a small BGRA bitmap plus where its hotspot sits. The
    /// `Cursor` pseudo-encoding (RFC 6143 §7.7.5) never writes the framebuffer — the phone draws
    /// this over it — which is why it is a type of its own and not a rect.
    public struct Cursor: Sendable, Equatable {
        public var width: Int
        public var height: Int
        /// The rect's x and y, which is where the bitmap's top-left corner sits under the pointer.
        public var hotspotX: Int
        public var hotspotY: Int
        /// `width * height` pixels, BGRA like the framebuffer, with alpha 0 or 255 from the cursor's
        /// bitmask: a cursor's shape is its mask, so a transparent pixel must stay transparent.
        public var pixels: [UInt32]

        public init(width: Int, height: Int, hotspotX: Int, hotspotY: Int, pixels: [UInt32]) {
            self.width = width
            self.height = height
            self.hotspotX = hotspotX
            self.hotspotY = hotspotY
            self.pixels = pixels
        }

        public func pixel(x: Int, y: Int) -> UInt32? {
            guard x >= 0, y >= 0, x < width, y < height else { return nil }
            return pixels[y * width + x]
        }
    }

    public func pixel(x: Int, y: Int) -> UInt32? {
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        return pixels[y * width + x]
    }

    /// One pixel from a Raw rect. Out-of-range writes are dropped: the rect's own clip decides.
    public mutating func set(x: Int, y: Int, color: UInt32) {
        guard x >= 0, y >= 0, x < width, y < height else { return }
        pixels[y * width + x] = color | 0xFF00_0000 // the wire's alpha is 0; a CGImage needs opaque
        writes += 1
    }

    /// A Raw rect: `bytes` are `width * height` 4-byte pixels, little-endian, in order.
    public mutating func putRaw(x: Int, y: Int, width rectWidth: Int, height rectHeight: Int, bytes: Data) {
        guard rectWidth > 0, rectHeight > 0 else { return }
        let clipped = Rect(x: x, y: y, width: rectWidth, height: rectHeight).clipped(width: width, height: height)
        dirty.append(Rect(x: x, y: y, width: rectWidth, height: rectHeight))
        guard let area = clipped else { return }
        writes += 1

        bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let source = raw.bindMemory(to: UInt8.self)
            for row in 0..<area.height {
                let srcRow = row + (area.y - y)
                for column in 0..<area.width {
                    let srcColumn = column + (area.x - x)
                    let i = (srcRow * rectWidth + srcColumn) * 4
                    guard i + 3 < source.count else { return }
                    let value =
                        UInt32(source[i]) | UInt32(source[i + 1]) << 8
                        | UInt32(source[i + 2]) << 16 | UInt32(source[i + 3]) << 24
                    pixels[(area.y + row) * width + area.x + column] = value | 0xFF00_0000
                }
            }
        }
    }

    /// A rect of already-decoded pixels (ZRLE hands its tiles over this way). Same clipping and
    /// dirtying as `putRaw`; out-of-range writes are dropped.
    public mutating func putImage(x: Int, y: Int, width rectWidth: Int, height rectHeight: Int, pixels source: [UInt32]) {
        guard rectWidth > 0, rectHeight > 0 else { return }
        let clipped = Rect(x: x, y: y, width: rectWidth, height: rectHeight).clipped(width: width, height: height)
        dirty.append(Rect(x: x, y: y, width: rectWidth, height: rectHeight))
        guard let area = clipped, source.count >= rectWidth * rectHeight else { return }
        writes += 1

        for row in 0..<area.height {
            let srcRow = row + (area.y - y)
            for column in 0..<area.width {
                let srcColumn = column + (area.x - x)
                pixels[(area.y + row) * width + area.x + column] =
                    source[srcRow * rectWidth + srcColumn] | 0xFF00_0000
            }
        }
    }

    /// A CopyRect: the destination takes the source's pixels, read first so an overlap copies the
    /// pre-move image (Xvnc uses this for a scroll, and a scroll overlaps by definition).
    public mutating func copyRect(x: Int, y: Int, width rectWidth: Int, height rectHeight: Int, srcX: Int, srcY: Int) {
        let clipped = Rect(x: x, y: y, width: rectWidth, height: rectHeight).clipped(width: width, height: height)
        dirty.append(Rect(x: x, y: y, width: rectWidth, height: rectHeight))
        guard let area = clipped else { return }
        writes += 1

        // Row by row, in the order that never reads a row it already wrote (down when the source
        // is above, up when it is below): no temporary the size of the rect, which a hostile 16-byte
        // CopyRect made 151 MB (review 2026-11-23, P2 4). The callers only pass a source inside the
        // screen.
        let dx = srcX + (area.x - x), dy = srcY + (area.y - y)
        guard dx >= 0, dy >= 0, dx + area.width <= width, dy + area.height <= height else { return }
        let rows: [Int] = dy < area.y ? Array((0..<area.height).reversed()) : Array(0..<area.height)
        let screenWidth = width
        pixels.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            for row in rows {
                let from = base + (dy + row) * screenWidth + dx
                let to = base + (area.y + row) * screenWidth + area.x
                // memmove semantics: a same-row overlap (a sideways copy) is safe too.
                UnsafeMutableRawPointer(to).copyMemory(from: UnsafeRawPointer(from), byteCount: area.width * 4)
            }
        }
    }

    public mutating func clearDirty() {
        dirty.removeAll(keepingCapacity: true)
    }
}
