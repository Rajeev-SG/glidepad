// phone-touchpad server: HTTP static files + WebSocket -> CGEvent mouse/keyboard injection.
// Build: ../build.sh   (swiftc -O, no third-party deps)

import Foundation
import Network
import CoreGraphics
import ApplicationServices
import CryptoKit
import AppKit
import QuartzCore
import ScreenCaptureKit
import ImageIO
import UniformTypeIdentifiers
import IOKit.pwr_mgt

setvbuf(stdout, nil, _IOLBF, 0)
func log(_ s: String) { print("[touchpad] \(s)") }

// MARK: - Config

let env = ProcessInfo.processInfo.environment
let port = UInt16(env["PORT"] ?? "") ?? 8787
let extraHosts = Set((env["ALLOWED_HOSTS"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() })

/// Hostname part of a Host header ("name:port", "[v6]:port").
func hostName(_ h: String) -> String {
    let h = h.lowercased()
    if h.hasPrefix("["), let e = h.firstIndex(of: "]") { return String(h[h.index(after: h.startIndex)..<e]) }
    if let c = h.lastIndex(of: ":"), h.firstIndex(of: ":") == c { return String(h[..<c]) }
    return h
}
func hostAllowed(_ h: String) -> Bool {
    let n = hostName(h)
    if ["localhost", "127.0.0.1", "::1"].contains(n) || n.hasSuffix(".ts.net") || extraHosts.contains(n) { return true }
    let o = n.split(separator: ".").compactMap { UInt8($0) }          // Tailscale CGNAT 100.64.0.0/10
    if o.count == 4, n.split(separator: ".").count == 4, o[0] == 100, (64...127).contains(o[1]) { return true }
    return n.hasPrefix("fd7a:115c:a1e0:")                              // Tailscale IPv6
}
/// "https://host:port" -> "host:port" (default ports dropped, matching what browsers put in Host).
func originHost(_ o: String) -> String {
    guard let u = URLComponents(string: o.lowercased()), let h = u.host else { return "" }
    let hb = h.contains(":") ? "[\(h)]" : h
    if let p = u.port, !((u.scheme == "https" && p == 443) || (u.scheme == "http" && p == 80)) { return "\(hb):\(p)" }
    return hb
}
let webDir: URL = {
    if let w = env["WEB_DIR"], !w.isEmpty { return URL(fileURLWithPath: w).standardizedFileURL.resolvingSymlinksInPath() }
    let exe = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath()
    return exe.deletingLastPathComponent().appendingPathComponent("../web").standardizedFileURL.resolvingSymlinksInPath()
}()

/// Everything (connection callbacks, frame parsing, event posting) runs on this one serial queue.
let eventQueue = DispatchQueue(label: "touchpad.events", qos: .userInteractive)
let listenerQueue = DispatchQueue(label: "touchpad.listener", qos: .userInitiated)

// MARK: - Accessibility

log("build 2026-12-19 cursor-glow")
let axTrusted = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
log("Accessibility trusted: \(axTrusted)\(axTrusted ? "" : " (grant in System Settings > Privacy & Security > Accessibility, then restart)")")

// MARK: - Cursor glow (shows only while the phone is driving the cursor)

/// A soft halo that sits behind the visual body of the cursor (not its hotspot), plus click ripples.
/// Halo bitmaps are pre-rendered once per colour so frames only move a window.
final class CursorFX {
    // Written from eventQueue, read on main. Coalesced: at most one pending main-thread update.
    private let lock = NSLock()
    private var pt = CGPoint.zero, mode: UInt8 = 0, ripples: [UInt8] = [], pending = false

    // Main thread only.
    private(set) var panel: NSPanel?
    private let halo = CALayer()
    private var visible = false, lastActivity = CFAbsoluteTimeGetCurrent(), curMode: UInt8 = 255
    private var offset = CGPoint(x: 5, y: 8) // hotspot -> visual centre of the cursor, in points
    private var images: [UInt8: CGImage] = [:]
    private let size: CGFloat = 132

    /// mode: 0 move, 1 button held, 2 scroll. ripple: 0 none, 1 left click, 2 right click.
    func post(_ p: CGPoint, mode m: UInt8, ripple: UInt8 = 0) {
        lock.lock()
        pt = p; mode = m
        if ripple != 0 { ripples.append(ripple) }
        let schedule = !pending; pending = true
        lock.unlock()
        if schedule { DispatchQueue.main.async { self.apply() } }
    }

    private func rgb(_ m: UInt8) -> (CGFloat, CGFloat, CGFloat) {
        switch m {
        case 1: return (1.0, 0.62, 0.22)   // amber: button held / dragging
        case 2: return (0.2, 0.95, 0.78)   // teal: scrolling
        case 3: return (1.0, 0.35, 0.8)    // pink: right click
        default: return (0.38, 0.78, 1.0)  // cyan: moving
        }
    }

    /// Smooth gaussian-like falloff, premultiplied, rendered at 2x.
    private func haloImage(_ m: UInt8) -> CGImage? {
        if let i = images[m] { return i }
        let px = Int(size * 2)
        guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let (r, g, b) = rgb(m)
        var comps: [CGFloat] = [], locs: [CGFloat] = []
        for i in 0...16 {
            let t = CGFloat(i) / 16
            let a = 0.5 * exp(-t * t * 4.2) * (1 - t) // soft core, zero at the edge
            comps += [r, g, b, a]; locs.append(t)
        }
        let grad = CGGradient(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colorComponents: comps, locations: locs, count: locs.count)!
        let c = CGPoint(x: px / 2, y: px / 2)
        ctx.drawRadialGradient(grad, startCenter: c, startRadius: 0, endCenter: c, endRadius: CGFloat(px) / 2, options: [])
        let img = ctx.makeImage()
        images[m] = img
        return img
    }

    private func refreshOffset() {
        guard let cur = NSCursor.currentSystem else { return }
        let s = cur.image.size, h = cur.hotSpot // hotSpot is from the image's top-left, y down
        guard s.width > 0, s.width < 128 else { return }
        offset = CGPoint(x: s.width / 2 - h.x, y: s.height / 2 - h.y)
    }

    func setup() {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: size, height: size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
        p.ignoresMouseEvents = true; p.level = .screenSaver; p.alphaValue = 0
        p.animationBehavior = .none
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let v = NSView(frame: NSRect(x: 0, y: 0, width: size, height: size)); v.wantsLayer = true
        let root = v.layer!
        halo.frame = root.bounds
        halo.contentsGravity = .resize
        halo.compositingFilter = "screenBlendMode"
        root.addSublayer(halo)
        p.contentView = v
        panel = p
        setMode(0)
        refreshOffset()
        p.orderFrontRegardless()
        Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [self] _ in
            guard visible else { return }
            refreshOffset() // cursor shape (arrow, I-beam, hand) changes where its body is
            if CFAbsoluteTimeGetCurrent() - lastActivity > 0.9 {
                visible = false
                NSAnimationContext.runAnimationGroup { $0.duration = 0.5; panel?.animator().alphaValue = 0 }
            }
        }
    }

    private func setMode(_ m: UInt8) {
        guard m != curMode else { return }
        curMode = m
        let t = CATransition(); t.type = .fade; t.duration = 0.18
        halo.add(t, forKey: "fade")
        halo.contents = haloImage(m)
    }

    private func apply() {
        lock.lock()
        let p = pt, m = mode, rs = ripples
        ripples.removeAll(keepingCapacity: true); pending = false
        lock.unlock()
        guard let panel else { return }
        let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? 0
        let cx = p.x + offset.x, cy = p.y + offset.y
        panel.setFrameOrigin(NSPoint(x: (cx - size / 2).rounded(), y: (primaryMaxY - cy - size / 2).rounded()))
        lastActivity = CFAbsoluteTimeGetCurrent()
        setMode(m)
        if !visible {
            visible = true
            refreshOffset()
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.12; panel.animator().alphaValue = 1 }
        }
        for r in rs { ripple(r == 2 ? 3 : m) }
    }

    private func ripple(_ m: UInt8) {
        guard let root = panel?.contentView?.layer else { return }
        let (r, g, b) = rgb(m)
        let col = CGColor(srgbRed: r, green: g, blue: b, alpha: 1)
        // Ripples centre on the hotspot (where the click lands), not the cursor body.
        let c = CGPoint(x: size / 2 - offset.x, y: size / 2 + offset.y)
        for (i, (r0, w)) in [(CGFloat(26), CGFloat(1.6)), (CGFloat(18), CGFloat(1))].enumerated() {
            let l = CAShapeLayer()
            l.bounds = CGRect(x: 0, y: 0, width: r0 * 2, height: r0 * 2)
            l.position = c
            l.path = CGPath(ellipseIn: l.bounds.insetBy(dx: w, dy: w), transform: nil)
            l.fillColor = i == 0 ? col.copy(alpha: 0.10) : nil
            l.strokeColor = col.copy(alpha: 0.9); l.lineWidth = w
            l.opacity = 0
            root.addSublayer(l)
            let s = CABasicAnimation(keyPath: "transform.scale"); s.fromValue = 0.2; s.toValue = 1.5
            let o = CAKeyframeAnimation(keyPath: "opacity"); o.values = [0, 1, 0]; o.keyTimes = [0, 0.15, 1]
            let g = CAAnimationGroup(); g.animations = [s, o]; g.duration = 0.45 + Double(i) * 0.12
            g.beginTime = CACurrentMediaTime() + Double(i) * 0.05
            g.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.3, 1)
            g.fillMode = .backwards
            CATransaction.begin()
            CATransaction.setCompletionBlock { l.removeFromSuperlayer() }
            l.add(g, forKey: "r")
            CATransaction.commit()
        }
    }
}
let cursorFX = CursorFX()

// MARK: - Input injection (eventQueue only)

final class Injector {
    let src = CGEventSource(stateID: .hidSystemState)
    var posX: Float = 0, posY: Float = 0
    var lastSet = CGPoint.zero
    var held: [Bool] = [false, false, false] // left, right, middle
    var scrollAccX: Float = 0, scrollAccY: Float = 0
    var displays: [CGRect] = []
    var displaysStamp: UInt64 = 0

    init() {
        let p = currentCursor()
        posX = Float(p.x); posY = Float(p.y); lastSet = p
        refreshDisplays()
        // Display config changes: refresh lazily (cheap anyway) every 2s worth of moves.
        CGDisplayRegisterReconfigurationCallback({ _, _, _ in
            eventQueue.async { injector.displaysStamp = 0 }
        }, nil)
    }

    func currentCursor() -> CGPoint { CGEvent(source: nil)?.location ?? .zero }

    func refreshDisplays() {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(max(count, 1)))
        CGGetActiveDisplayList(count, &ids, &count)
        displays = ids.prefix(Int(count)).map { CGDisplayBounds($0) }
        if displays.isEmpty { displays = [CGDisplayBounds(CGMainDisplayID())] }
        displaysStamp = DispatchTime.now().uptimeNanoseconds
    }

    /// Clamp to the nearest active display rect (so the cursor never parks in a gap between displays).
    func clamp(_ x: Float, _ y: Float) -> (Float, Float) {
        let now = DispatchTime.now().uptimeNanoseconds
        if now &- displaysStamp > 2_000_000_000 { refreshDisplays() }
        var best: (Float, Float) = (x, y)
        var bestD = Float.greatestFiniteMagnitude
        for r in displays {
            let minX = Float(r.minX), maxX = Float(r.maxX) - 1
            let minY = Float(r.minY), maxY = Float(r.maxY) - 1
            let cx = min(max(x, minX), maxX), cy = min(max(y, minY), maxY)
            let d = (cx - x) * (cx - x) + (cy - y) * (cy - y)
            if d == 0 { return (x, y) }
            if d < bestD { bestD = d; best = (cx, cy) }
        }
        return best
    }

    func cgButton(_ b: UInt8) -> CGMouseButton { b == 1 ? .right : (b == 2 ? .center : .left) }

    func move(_ dx: Float, _ dy: Float) {
        guard dx.isFinite, dy.isFinite else { return }
        let real = currentCursor()
        if abs(real.x - lastSet.x) > 2 || abs(real.y - lastSet.y) > 2 {
            posX = Float(real.x); posY = Float(real.y)
        }
        let (nx, ny) = clamp(posX + dx, posY + dy)
        posX = nx; posY = ny
        let p = CGPoint(x: CGFloat(nx), y: CGFloat(ny))
        let type: CGEventType; let btn: CGMouseButton
        if held[0] { type = .leftMouseDragged; btn = .left }
        else if held[1] { type = .rightMouseDragged; btn = .right }
        else if held[2] { type = .otherMouseDragged; btn = .center }
        else { type = .mouseMoved; btn = .left }
        guard let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: p, mouseButton: btn) else { return }
        e.setDoubleValueField(.mouseEventDeltaX, value: Double(dx))
        e.setDoubleValueField(.mouseEventDeltaY, value: Double(dy))
        e.post(tap: .cghidEventTap)
        lastSet = p
        cursorFX.post(p, mode: held[0] || held[1] || held[2] ? 1 : 0)
    }

    func cursorPoint() -> CGPoint {
        let real = currentCursor()
        if abs(real.x - lastSet.x) > 2 || abs(real.y - lastSet.y) > 2 {
            posX = Float(real.x); posY = Float(real.y); lastSet = real
        }
        return CGPoint(x: CGFloat(posX), y: CGFloat(posY))
    }

    func postButton(_ b: UInt8, down: Bool, clickState: Int64 = 1, at p: CGPoint) {
        let type: CGEventType
        switch (b, down) {
        case (1, true): type = .rightMouseDown
        case (1, false): type = .rightMouseUp
        case (2, true): type = .otherMouseDown
        case (2, false): type = .otherMouseUp
        case (_, true): type = .leftMouseDown
        default: type = .leftMouseUp
        }
        guard let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: p, mouseButton: cgButton(b)) else { return }
        e.setIntegerValueField(.mouseEventClickState, value: clickState)
        if b == 2 { e.setIntegerValueField(.mouseEventButtonNumber, value: 2) }
        e.post(tap: .cghidEventTap)
    }

    func button(_ b: UInt8, down: Bool) {
        guard b <= 2 else { return }
        if held[Int(b)] == down { return } // ignore duplicate state
        held[Int(b)] = down
        let p = cursorPoint()
        postButton(b, down: down, at: p)
        cursorFX.post(p, mode: down ? 1 : 0, ripple: down ? (b == 1 ? 2 : 1) : 0)
    }

    func click(_ b: UInt8, count: UInt8) {
        guard b <= 2 else { return }
        let n = Int64(min(max(count, 1), 3))
        let p = cursorPoint()
        for s in 1...n {
            postButton(b, down: true, clickState: s, at: p)
            postButton(b, down: false, clickState: s, at: p)
        }
        cursorFX.post(p, mode: 0, ripple: b == 1 ? 2 : 1)
    }

    func scroll(_ dx: Float, _ dy: Float) {
        guard dx.isFinite, dy.isFinite else { return }
        scrollAccX += dx; scrollAccY += dy
        let iy = scrollAccY.rounded(.towardZero), ix = scrollAccX.rounded(.towardZero)
        if iy == 0 && ix == 0 { return }
        cursorFX.post(CGPoint(x: CGFloat(posX), y: CGFloat(posY)), mode: 2)
        scrollAccY -= iy; scrollAccX -= ix
        let wy = Int32(clamping: Int(iy)), wx = Int32(clamping: Int(ix))
        guard let e = CGEvent(scrollWheelEvent2Source: src, units: .pixel, wheelCount: 2, wheel1: wy, wheel2: wx, wheel3: 0) else { return }
        e.post(tap: .cghidEventTap)
    }

    func scrollEnd() { scrollAccX = 0; scrollAccY = 0 }

    /// Warp to a point given as fractions of a display's bounds (minimap tap).
    func teleport(display id: UInt32, fx: Float, fy: Float) {
        guard fx.isFinite, fy.isFinite else { return }
        let r = CGDisplayBounds(id)
        guard r.width > 0 else { return }
        let x = Float(r.minX) + min(max(fx, 0), 1) * Float(r.width - 1)
        let y = Float(r.minY) + min(max(fy, 0), 1) * Float(r.height - 1)
        posX = x; posY = y
        let p = CGPoint(x: CGFloat(x), y: CGFloat(y))
        let type: CGEventType = held[0] ? .leftMouseDragged : (held[1] ? .rightMouseDragged : .mouseMoved)
        CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: p, mouseButton: held[1] ? .right : .left)?
            .post(tap: .cghidEventTap)
        lastSet = p
        cursorFX.post(p, mode: 0, ripple: 1)
    }

    func key(_ code: UInt16, mods: UInt8) {
        var flags: CGEventFlags = []
        if mods & 1 != 0 { flags.insert(.maskCommand) }
        if mods & 2 != 0 { flags.insert(.maskShift) }
        if mods & 4 != 0 { flags.insert(.maskAlternate) }
        if mods & 8 != 0 { flags.insert(.maskControl) }
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down) else { continue }
            e.flags = flags
            e.post(tap: .cghidEventTap)
        }
    }

    func text(_ s: String) {
        var chunk: [UniChar] = []
        func flush() {
            guard !chunk.isEmpty else { return }
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down) else { continue }
                e.flags = []
                chunk.withUnsafeBufferPointer { e.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress) }
                e.post(tap: .cghidEventTap)
            }
            chunk.removeAll(keepingCapacity: true)
        }
        var prevCR = false
        for u in s.utf16 {
            if u == 0x0A || u == 0x0D {
                if u == 0x0A && prevCR { prevCR = false; continue } // CRLF -> one Return
                prevCR = (u == 0x0D)
                flush(); key(36, mods: 0)
                continue
            }
            prevCR = false
            // Avoid splitting a surrogate pair across chunks.
            if chunk.count >= 20 || (chunk.count == 19 && UTF16.isLeadSurrogate(u)) { flush() }
            chunk.append(u)
        }
        flush()
    }
}

let injector: Injector = eventQueue.sync { Injector() }

// MARK: - Remote address filter

func allowed(_ endpoint: NWEndpoint) -> Bool {
    guard case let .hostPort(host, _) = endpoint else { return false }
    func v4ok(_ b: [UInt8]) -> Bool {
        b.count == 4 && (b[0] == 127 || (b[0] == 100 && (b[1] & 0xC0) == 64))
    }
    switch host {
    case .ipv4(let a): return v4ok([UInt8](a.rawValue))
    case .ipv6(let a):
        let b = [UInt8](a.rawValue)
        guard b.count == 16 else { return false }
        if b[0..<15].allSatisfy({ $0 == 0 }) && b[15] == 1 { return true } // ::1
        if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xFF && b[11] == 0xFF { return v4ok(Array(b[12..<16])) } // v4-mapped
        return b[0] == 0xFD && b[1] == 0x7A && b[2] == 0x11 && b[3] == 0x5C && b[4] == 0xA1 && b[5] == 0xE0 // fd7a:115c:a1e0::/48
    default: return false
    }
}

// MARK: - HTTP / WebSocket connection (eventQueue only)

let contentTypes: [String: String] = [
    "html": "text/html; charset=utf-8", "htm": "text/html; charset=utf-8",
    "js": "text/javascript; charset=utf-8", "mjs": "text/javascript; charset=utf-8",
    "css": "text/css; charset=utf-8", "json": "application/json; charset=utf-8",
    "webmanifest": "application/manifest+json; charset=utf-8",
    "png": "image/png", "svg": "image/svg+xml", "ico": "image/x-icon", "txt": "text/plain; charset=utf-8",
]

final class Conn {
    let c: NWConnection
    var buf: [UInt8] = []
    var isWS = false
    var fragOpcode: UInt8 = 0
    var fragData: [UInt8] = []
    var closed = false
    var closing = false // close frame queued; ignore further input
    var sub: UInt32 = 0 // display the minimap is watching (0 = none)
    var h264 = false   // phone can decode WebCodecs H.264: minimap comes as video, not JPEG
    var needKey = true // video: skip delta frames until the next keyframe
    var videoPending = 0, jpegPending = 0 // legacy pages that never announce flow control (0x18)

    // Flow control (phone announces 0x18, then acks cumulative media bytes with 0x15). Media (video, JPEG) is cut into small
    // chunks and released only while bytes in flight stay under a window of about the bandwidth-delay product, so the pipe never
    // holds more than a few ms of media ahead of an input echo (pong, cursor feed), which are written immediately and so
    // wait behind at most one window, not behind whole frames. Window = 1.25 x best delivery rate x min RTT (BBR-style probe).
    struct MFrame { var chunks: [[UInt8]]; var idx = 0; var kind: UInt8 }
    var flow = false
    var sentBytes: UInt32 = 0, ackedBytes: UInt32 = 0
    var sendLog: [(end: UInt32, t: Double)] = []
    var mediaQ: [MFrame] = [], queuedBytes = 0
    var maxRate = 0.0, minRTT = 0.1, minRTTAt = 0.0, bucketT = 0.0, bucketBytes = 0, bucketSat = false
    var probeEnded = 0.0
    var probeUntil = 0.0, probeMin = Double.infinity // ProbeRTT: every 5 s briefly shrink the window so the queue drains and minRTT is the true path RTT, not path + our own queue
    var startup = true, noGrow = 0 // startup: window gain 2 until the delivery rate stops growing
    let chunkSize = 2048
    var inflight: Int { Int(sentBytes &- ackedBytes) }
    var baseWindow: Int { maxRate > 0 ? max(32 * 1024, Int((startup ? 2.0 : 1.08) * maxRate * (minRTT + 0.010)) + 2048) : 64 * 1024 } // +10 ms: the phone acks on an 8 ms timer, which a lightly loaded path's min RTT sample does not include
    /// ProbeRTT only halves the window (never below 8 KB) and is short; skips caused by it must not count as congestion (see `probing`).
    var window: Int { CACurrentMediaTime() < probeUntil ? max(8 * 1024, baseWindow / 2) : baseWindow }
    /// True during a ProbeRTT and for 1 s after: the encoder must not read frame skips in this period as a sign of a slow link.
    var probing: Bool { let n = CACurrentMediaTime(); return n < probeUntil || n < probeEnded + 1.0 }
    var backlog: Int { inflight + queuedBytes }
    var lastKeyAsk = 0.0
    var zoom = false   // landscape typing view: magnified region around the cursor
    var zoomAspect: Float = 4
    let maxMessage = 1 << 20

    init(_ c: NWConnection) { self.c = c }

    func start() {
        c.stateUpdateHandler = { [self] st in
            switch st {
            case .failed:
                close()
            case .cancelled:
                closed = true
                c.stateUpdateHandler = nil
                conns.removeValue(forKey: ObjectIdentifier(self))
            default: break
            }
        }
        c.start(queue: eventQueue)
        receive()
    }

    func receive() {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, isComplete, error in
            if let data, !data.isEmpty {
                buf.append(contentsOf: data)
                if isWS { processWS() } else { processHTTP() }
            }
            if closed || closing { return }
            if isComplete || error != nil { close(); return }
            receive()
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        c.cancel()
    }

    func sendAndClose(_ d: Data) {
        closing = true
        c.send(content: d, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [self] _ in close() })
    }

    // MARK HTTP
    func processHTTP() {
        guard let end = findHeaderEnd() else {
            if buf.count > 16384 { respond(431, "Request Header Fields Too Large") }
            return
        }
        let head = String(decoding: buf[0..<end], as: UTF8.self)
        let rest = Array(buf[(end + 4)...])
        buf.removeAll()
        var lines = head.components(separatedBy: "\r\n")
        let reqLine = lines.removeFirst().split(separator: " ")
        guard reqLine.count >= 2 else { respond(400, "Bad Request"); return }
        let method = String(reqLine[0])
        var headers: [String: String] = [:]
        for l in lines {
            guard let i = l.firstIndex(of: ":") else { continue }
            headers[l[..<i].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var target = String(reqLine[1])
        if let q = target.firstIndex(where: { $0 == "?" || $0 == "#" }) { target = String(target[..<q]) }

        // DNS-rebinding guard: only answer for loopback, Tailscale names/IPs, or hosts listed in ALLOWED_HOSTS.
        guard let host = headers["host"], hostAllowed(host) else { respond(403, "Forbidden"); return }

        if method == "GET" && target == "/ws" && (headers["upgrade"]?.lowercased() == "websocket") {
            // Cross-site WebSocket hijacking guard: a browser page may only connect from this server's own origin.
            if let origin = headers["origin"], originHost(origin) != host.lowercased() { respond(403, "Forbidden"); return }
            guard let key = headers["sec-websocket-key"] else { respond(400, "Bad Request"); return }
            let accept = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
            let resp = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
            c.send(content: Data(resp.utf8), completion: .idempotent)
            isWS = true
            log("WebSocket connected: \(c.endpoint)")
            sendFrame(0x2, mediaFrame)
            sendFrame(0x2, displaysFrame)
            agentHost.hello(self)
            buf = rest
            if !buf.isEmpty { processWS() }
            return
        }
        guard method == "GET" || method == "HEAD" else { respond(405, "Method Not Allowed"); return }
        serveFile(target, headOnly: method == "HEAD")
    }

    func findHeaderEnd() -> Int? {
        guard buf.count >= 4 else { return nil }
        for i in 0...(buf.count - 4) where buf[i] == 13 && buf[i + 1] == 10 && buf[i + 2] == 13 && buf[i + 3] == 10 { return i }
        return nil
    }

    func respond(_ code: Int, _ reason: String, body: Data? = nil, type: String = "text/plain; charset=utf-8", headOnly: Bool = false) {
        let b = body ?? Data("\(code) \(reason)\n".utf8)
        var h = "HTTP/1.1 \(code) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(b.count)\r\n"
        h += "Cache-Control: no-cache\r\nConnection: close\r\nX-Content-Type-Options: nosniff\r\n\r\n"
        var out = Data(h.utf8)
        if !headOnly { out.append(b) }
        sendAndClose(out)
    }

    func serveFile(_ rawPath: String, headOnly: Bool) {
        guard let decoded = rawPath.removingPercentEncoding, decoded.hasPrefix("/"), !decoded.contains("\0") else {
            respond(400, "Bad Request"); return
        }
        var rel = String(decoded.dropFirst())
        if rel.isEmpty || rel.hasSuffix("/") { rel += "index.html" }
        let parts = rel.split(separator: "/", omittingEmptySubsequences: false)
        if parts.contains(where: { $0 == ".." || $0 == "." || $0.isEmpty || $0.contains("\\") }) { respond(403, "Forbidden"); return }
        let url = webDir.appendingPathComponent(rel).standardizedFileURL.resolvingSymlinksInPath()
        guard url.path.hasPrefix(webDir.path + "/") else { respond(403, "Forbidden"); return }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue,
              let data = try? Data(contentsOf: url) else { respond(404, "Not Found"); return }
        let type = contentTypes[url.pathExtension.lowercased()] ?? "application/octet-stream"
        respond(200, "OK", body: data, type: type, headOnly: headOnly)
    }

    // MARK WebSocket
    func sendFrame(_ opcode: UInt8, _ payload: [UInt8], thenClose: Bool = false, completion: NWConnection.SendCompletion = .idempotent) {
        var f: [UInt8] = [0x80 | opcode]
        let n = payload.count
        if n < 126 { f.append(UInt8(n)) }
        else if n < 65536 { f += [126, UInt8(n >> 8), UInt8(n & 0xFF)] }
        else { f.append(127); for s in stride(from: 56, through: 0, by: -8) { f.append(UInt8((UInt64(n) >> UInt64(s)) & 0xFF)) } }
        f += payload
        if thenClose { closing = true; sendAndClose(Data(f)) }
        else { c.send(content: Data(f), completion: completion) }
    }

    /// Queue a media message (starts with its own type byte). A newer frame replaces older frames that have not started sending.
    /// Old pages (no 0x18) get the message written straight out. eventQueue only.
    func enqueueMedia(_ m: [UInt8], supersede: Bool) {
        guard flow else { sendFrame(0x2, m, completion: .idempotent); return }
        var chunks: [[UInt8]] = []
        if m.count <= chunkSize { chunks = [m] } else {
            var o = 0
            while o < m.count { let e = min(o + chunkSize, m.count); chunks.append([0x17, e == m.count ? 1 : 0] + m[o..<e]); o = e }
        }
        let kind = m[0]
        // Only a frame of the same kind replaces unstarted frames: a JPEG must never delete queued H.264 deltas (the next delta would reference a lost frame).
        if supersede { mediaQ.removeAll { $0.idx == 0 && $0.kind == kind }; queuedBytes = mediaQ.reduce(0) { $0 + $1.chunks[$1.idx...].reduce(0) { $0 + $1.count } } }
        queuedBytes += chunks.reduce(0) { $0 + $1.count }
        mediaQ.append(MFrame(chunks: chunks, kind: kind))
        pump()
    }
    func pump() {
        while !mediaQ.isEmpty, !closing, inflight == 0 || inflight < window {
            let c = mediaQ[0].chunks[mediaQ[0].idx]
            mediaQ[0].idx += 1
            if mediaQ[0].idx == mediaQ[0].chunks.count { mediaQ.removeFirst() }
            queuedBytes -= c.count
            sentBytes = sentBytes &+ UInt32(c.count)
            sendLog.append((sentBytes, CACurrentMediaTime()))
            sendFrame(0x2, c, completion: .idempotent)
        }
    }
    /// 0x15: the phone has received this many media bytes in total.
    func mediaAck(_ total: UInt32) {
        let now = CACurrentMediaTime()
        let d = Int(total &- ackedBytes)
        guard d > 0, d <= inflight else { return }
        if inflight >= window / 2 { bucketSat = true }
        ackedBytes = total
        var rtt = -1.0
        while let f = sendLog.first, Int32(bitPattern: f.end &- total) <= 0 { rtt = now - f.t; sendLog.removeFirst() }
        if rtt > 0 {
            if rtt < minRTT { minRTT = max(rtt, 0.002) }
            if now < probeUntil { probeMin = min(probeMin, rtt) }
        }
        if probeUntil > 0, now >= probeUntil, probeMin.isFinite { minRTT = max(probeMin, 0.002); probeMin = .infinity; probeUntil = 0; probeEnded = now; minRTTAt = now }
        else if probeUntil == 0, !startup, now - minRTTAt > 5 { probeUntil = now + max(0.25, minRTT * 3); probeMin = .infinity }
        bucketBytes += d
        if bucketT == 0 { bucketT = now }
        if now - bucketT >= 0.2 {
            let rate = Double(bucketBytes) / (now - bucketT)
            if rate > maxRate * 1.25 { maxRate = rate; noGrow = 0 }
            else {
                if startup { if rate > maxRate { maxRate = rate } }
                else if bucketSat { maxRate = maxRate * 0.8 + rate * 0.2 } // steady state: smooth, not a max filter (which latches on ack-batching noise)
                if bucketSat { noGrow += 1; if noGrow >= 3 { startup = false } }
            }
            bucketBytes = 0; bucketT = now; bucketSat = false
            if env["GP_DEBUG"] != nil { log("flow rate=\(Int(maxRate/1024))KB/s rtt=\(Int(minRTT*1000))ms win=\(window/1024)KB inflight=\(inflight/1024)KB queued=\(queuedBytes/1024)KB startup=\(startup)") }
        }
        pump()
    }

    /// JPEG thumbnail with backpressure: if the link is full, drop this one and let the next capture (forced, even if the
    /// screen then stops changing) carry the latest picture. eventQueue only.
    func sendThumb(_ f: [UInt8], display: UInt32) {
        if flow {
            if backlog > window { screens.forceNext(display); return }
            enqueueMedia(f, supersede: true); return
        }
        if jpegPending >= 2 { screens.forceNext(display); return }
        jpegPending += 1
        sendFrame(0x2, f, completion: .contentProcessed { [self] _ in eventQueue.async { self.jpegPending -= 1 } })
    }

    /// What the encoder should do for this viewer right now. eventQueue only.
    /// - key: needs a keyframe (never gated on the window; re-asked when nothing is queued or in flight, or after 1 s)
    /// - delta: has room
    /// - skip: link is full; the encoder drops the frame BEFORE encoding, so no encoded delta is ever thrown away
    enum VideoAdmit { case key, delta, skip }
    func videoAdmit(_ now: Double) -> VideoAdmit {
        if needKey {
            if (flow ? backlog == 0 : videoPending == 0) || now - lastKeyAsk > 1.0 { lastKeyAsk = now; return .key }
            return .skip
        }
        if flow ? backlog > window : videoPending >= 8 { return .skip }
        return .delta
    }

    /// Send an encoded H.264 frame. Keyframes always go; deltas go unless this viewer is waiting for a keyframe. eventQueue only.
    func sendVideo(_ f: [UInt8], key: Bool) {
        if key { needKey = false } else if needKey { return }
        if flow { enqueueMedia(f, supersede: key); return }
        if !key && videoPending >= 16 { needKey = true; return } // safety net: socket stuck, resync on the next keyframe
        videoPending += 1
        sendFrame(0x2, f, completion: .contentProcessed { [self] _ in eventQueue.async { self.videoPending -= 1 } })
    }

    func processWS() {
        var off = 0
        let b = buf
        let total = b.count
        loop: while !closed && !closing {
            guard total - off >= 2 else { break }
            let b0 = b[off], b1 = b[off + 1]
            let fin = b0 & 0x80 != 0, opcode = b0 & 0x0F
            let masked = b1 & 0x80 != 0
            var len = Int(b1 & 0x7F)
            var p = off + 2
            if len == 126 {
                guard total - p >= 2 else { break }
                len = Int(b[p]) << 8 | Int(b[p + 1]); p += 2
            } else if len == 127 {
                guard total - p >= 8 else { break }
                var l: UInt64 = 0
                for i in 0..<8 { l = l << 8 | UInt64(b[p + i]) }
                p += 8
                guard l <= UInt64(maxMessage) else { wsClose(1009); return }
                len = Int(l)
            }
            guard masked else { wsClose(1002); return } // client frames must be masked
            guard total - p >= 4 + len else { break }
            let m0 = b[p], m1 = b[p + 1], m2 = b[p + 2], m3 = b[p + 3]
            p += 4
            var payload = [UInt8](repeating: 0, count: len)
            for i in 0..<len {
                let mk: UInt8
                switch i & 3 { case 0: mk = m0; case 1: mk = m1; case 2: mk = m2; default: mk = m3 }
                payload[i] = b[p + i] ^ mk
            }
            off = p + len

            switch opcode {
            case 0x8: // close
                sendFrame(0x8, payload.count >= 2 ? Array(payload[0..<2]) : [], thenClose: true)
                break loop
            case 0x9: sendFrame(0xA, payload) // ping -> pong
            case 0xA: break // pong
            case 0x1, 0x2:
                if fin { handleMessage(opcode, payload) }
                else { fragOpcode = opcode; fragData = payload }
            case 0x0:
                guard fragOpcode != 0 else { wsClose(1002); return }
                fragData += payload
                if fragData.count > maxMessage { wsClose(1009); return }
                if fin { handleMessage(fragOpcode, fragData); fragOpcode = 0; fragData = [] }
            default: wsClose(1002); return
            }
        }
        if off > 0 { buf.removeFirst(min(off, buf.count)) }
        if buf.count > maxMessage + 16 { wsClose(1009) }
    }

    func wsClose(_ code: UInt16) {
        sendFrame(0x8, [UInt8(code >> 8), UInt8(code & 0xFF)], thenClose: true)
    }

    func handleMessage(_ opcode: UInt8, _ m: [UInt8]) {
        if opcode == 0x1 { // text frames carry voice-agent messages as JSON
            if let j = (try? JSONSerialization.jsonObject(with: Data(m))) as? [String: Any] { agentHost.fromPhone(j) }
            return
        }
        guard opcode == 0x2, let type = m.first else { return } // otherwise binary protocol
        @inline(__always) func u32(_ o: Int) -> UInt32 {
            UInt32(m[o]) | UInt32(m[o + 1]) << 8 | UInt32(m[o + 2]) << 16 | UInt32(m[o + 3]) << 24
        }
        @inline(__always) func f32(_ o: Int) -> Float {
            Float(bitPattern: UInt32(m[o]) | UInt32(m[o + 1]) << 8 | UInt32(m[o + 2]) << 16 | UInt32(m[o + 3]) << 24)
        }
        if [0x01, 0x02, 0x04, 0x05, 0x0D].contains(type) { agentHost.userTouched() } // touching the pad takes over from the agent
        switch type {
        case 0x01 where m.count >= 9: injector.move(f32(1), f32(5))
        case 0x02 where m.count >= 2: injector.button(m[1], down: true)
        case 0x03 where m.count >= 2: injector.button(m[1], down: false)
        case 0x04 where m.count >= 3: injector.click(m[1], count: m[2])
        case 0x05 where m.count >= 9: injector.scroll(f32(1), f32(5))
        case 0x06: injector.scrollEnd()
        case 0x07: injector.text(String(decoding: m[1...], as: UTF8.self))
        case 0x08 where m.count >= 4: injector.key(UInt16(m[1]) | UInt16(m[2]) << 8, mods: m[3])
        case 0x09 where m.count >= 5: sendFrame(0x2, Array(m[0..<5]))
        case 0x0B where m.count >= 2: postMediaKey(m[1])
        case 0x11 where m.count >= 5:
            sub = u32(1); needKey = true; lastKeyAsk = 0
            if sub != 0 { screens.forceNext(sub); lastCursorSent = .zero; if h264 { h264Streams.requestKey(sub) } }
        case 0x18: flow = true
        case 0x15 where m.count >= 5: if flow { mediaAck(u32(1)) }
        case 0x14 where m.count >= 2:
            h264 = m[1] == 1; needKey = true; lastKeyAsk = 0
            if h264 && sub != 0 { h264Streams.requestKey(sub) }
        case 0x12 where m.count >= 2:
            zoom = m[1] == 1
            if m.count >= 6 { let a = f32(2); if a.isFinite { zoomAspect = min(max(a, 1), 12) } }
            if zoom { screens.forceZoom() }
        case 0x0D where m.count >= 13: injector.teleport(display: u32(1), fx: f32(5), fy: f32(9))
        default: break
        }
    }
}

var conns: [ObjectIdentifier: Conn] = [:] // eventQueue only

// MARK: - Minimap: display list, cursor feed, live thumbnails

/// Frame 0x0E + JSON. eventQueue only.
var displaysFrame: [UInt8] = [0x0E] + Array(#"{"displays":[]}"#.utf8)

func displayAt(_ p: CGPoint) -> UInt32 {
    var id: CGDirectDisplayID = 0, n: UInt32 = 0
    CGGetDisplaysWithPoint(p, 1, &id, &n)
    return n > 0 ? id : CGMainDisplayID()
}

/// Main thread (needs NSScreen for names).
func refreshDisplayList() {
    var count: UInt32 = 0
    CGGetActiveDisplayList(0, nil, &count)
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(max(count, 1)))
    CGGetActiveDisplayList(count, &ids, &count)
    var names: [UInt32: String] = [:]
    for s in NSScreen.screens {
        if let n = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber { names[n.uint32Value] = s.localizedName }
    }
    let list: [[String: Any]] = ids.prefix(Int(count)).map { id in
        let b = CGDisplayBounds(id)
        return ["id": id, "name": names[id] ?? "Display", "x": b.minX, "y": b.minY, "w": b.width, "h": b.height, "main": CGDisplayIsMain(id) != 0]
    }
    let json: [String: Any] = ["displays": list, "cursorDisplay": displayAt(CGEvent(source: nil)?.location ?? .zero)]
    guard let data = try? JSONSerialization.data(withJSONObject: json) else { return }
    let f = [UInt8(0x0E)] + Array(data)
    eventQueue.async {
        guard f != displaysFrame else { return }
        displaysFrame = f
        for c in conns.values where c.isWS && !c.closing { c.sendFrame(0x2, f) }
    }
    screens.invalidate()
    h264Streams.restartAll()
}

/// Cursor feed for subscribed minimaps, ~30 Hz, only when it moved.
var lastCursorSent = CGPoint.zero // eventQueue only
let cursorTimer = DispatchSource.makeTimerSource(queue: eventQueue)
cursorTimer.schedule(deadline: .now(), repeating: .milliseconds(33), leeway: .milliseconds(5))
cursorTimer.setEventHandler {
    guard conns.values.contains(where: { $0.sub != 0 }) else { return }
    let p = CGEvent(source: nil)?.location ?? .zero
    guard p != lastCursorSent else { return }
    lastCursorSent = p
    var f = [UInt8](repeating: 0, count: 13)
    f[0] = 0x10
    withUnsafeBytes(of: Float(p.x).bitPattern.littleEndian) { f.replaceSubrange(1..<5, with: $0) }
    withUnsafeBytes(of: Float(p.y).bitPattern.littleEndian) { f.replaceSubrange(5..<9, with: $0) }
    withUnsafeBytes(of: displayAt(p).littleEndian) { f.replaceSubrange(9..<13, with: $0) }
    for c in conns.values where c.sub != 0 && !c.closing { c.sendFrame(0x2, f) }
}
cursorTimer.resume()

/// Low-fps JPEG thumbnails of only the displays someone is watching (ScreenCaptureKit, cursor not drawn:
/// the phone draws the live cursor itself, and our glow window is excluded).
let thumbMs = Int(env["THUMB_MS"] ?? "") ?? 33        // timer period
let thumbEvery = Int(env["THUMB_EVERY"] ?? "") ?? 1    // capture every Nth tick
let thumbW = Double(env["THUMB_W"] ?? "") ?? 1280
let thumbQ = Double(env["THUMB_Q"] ?? "") ?? 0.6
/// Does this viewer get JPEG thumbnails of display `id`? Phones without WebCodecs always; phones with it only while H.264 for that display is down.
func jpegWanted(_ c: Conn, _ id: UInt32) -> Bool {
    c.sub == id && !c.closing && (!c.h264 || h264Streams.unavailable(id))
}
final class ScreenThumbs: @unchecked Sendable {
    private let q = DispatchQueue(label: "touchpad.thumbs", qos: .utility)
    private var content: SCShareableContent?, contentAt = Date.distantPast
    private var inFlight = Set<UInt32>(), last: [UInt32: Data] = [:], unchangedStreak: [UInt32: Int] = [:]
    private var warned = false

    func invalidate() { q.async { self.content = nil } }
    func zoomDone() { q.async { self.zoomInFlight = false } }
    func zoomChanged(_ j: Data) -> Bool { q.sync { if self.lastZoom == j { return false }; self.lastZoom = j; return true } }
    func shareable(fresh: Bool = false) async throws -> SCShareableContent {
        if !fresh, let c = q.sync(execute: { Date().timeIntervalSince(self.contentAt) < 10 ? self.content : nil }) { return c }
        let c = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        q.async { self.content = c; self.contentAt = Date() }
        return c
    }
    func forceNext(_ id: UInt32) { q.async { self.last[id] = nil } }
    func forceZoom() { q.async { self.lastZoom = nil } }
    private var zoomInFlight = false, lastZoom: Data?, tick = 0

    func start() {
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 0.5, repeating: .milliseconds(thumbMs), leeway: .milliseconds(max(thumbMs / 5, 2)))
        t.setEventHandler { [self] in
            tick += 1
            let (wantedAll, zoomWanted) = eventQueue.sync {
                (Set(conns.values.compactMap { $0.sub == 0 || $0.closing ? nil : $0.sub }), conns.values.contains { $0.zoom && !$0.closing })
            }
            let vid = eventQueue.sync { Set(conns.values.compactMap { $0.sub != 0 && $0.h264 && !$0.closing ? $0.sub : nil }) }
            if tick % 6 == 0 || !vid.isEmpty { h264Streams.update(wanted: vid) { fresh in try await self.shareable(fresh: fresh) } }
            // JPEG for phones without video, and for a display whose H.264 stream cannot start (see jpegWanted).
            let wanted = wantedAll.filter { id in eventQueue.sync { conns.values.contains { jpegWanted($0, id) } } }
            if zoomWanted && !zoomInFlight { zoomInFlight = true; captureZoom() } // ~6 fps
            if tick % thumbEvery == 0 {
                for id in wanted where !inFlight.contains(id) {
                    // Idle screen: poll at ~1/6 rate until something changes, then snap back to full rate.
                    if unchangedStreak[id, default: 0] >= 8 && tick % 6 != 0 { continue }
                    inFlight.insert(id); capture(id)
                }
            }
        }
        t.resume()
        objc_setAssociatedObject(self, "t", t, .OBJC_ASSOCIATION_RETAIN)
    }

    private func capture(_ id: UInt32) {
        let cached = (Date().timeIntervalSince(contentAt) < 10) ? content : nil
        Task {
            defer { q.async { self.inFlight.remove(id) } }
            do {
                let c: SCShareableContent
                if let cached { c = cached } else {
                    c = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                    q.async { self.content = c; self.contentAt = Date() }
                }
                var shown = c
                if !c.displays.contains(where: { $0.displayID == id }) { shown = try await self.shareable(fresh: true) } // cached list predates this display
                guard let d = shown.displays.first(where: { $0.displayID == id }) else { return }
                let mine = shown.windows.filter { $0.owningApplication?.processID == getpid() }
                let filter = SCContentFilter(display: d, excludingWindows: mine)
                let cfg = SCStreamConfiguration()
                let w = thumbW, h = (w * Double(d.height) / Double(max(d.width, 1))).rounded()
                cfg.width = Int(w); cfg.height = Int(h)
                cfg.showsCursor = false
                cfg.captureResolution = .nominal
                let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
                let out = NSMutableData()
                guard let dst = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return }
                CGImageDestinationAddImage(dst, img, [kCGImageDestinationLossyCompressionQuality: thumbQ] as CFDictionary)
                guard CGImageDestinationFinalize(dst) else { return }
                let jpeg = out as Data
                let changed: Bool = q.sync {
                    if self.last[id] == jpeg { self.unchangedStreak[id, default: 0] += 1; return false }
                    self.last[id] = jpeg; self.unchangedStreak[id] = 0; return true
                }
                guard changed else { return }
                var f = [UInt8](repeating: 0, count: 5); f[0] = 0x0F
                withUnsafeBytes(of: id.littleEndian) { f.replaceSubrange(1..<5, with: $0) }
                f += jpeg
                eventQueue.async { for cn in conns.values where jpegWanted(cn, id) { cn.sendThumb(f, display: id) } }
            } catch {
                q.async { if !self.warned { self.warned = true; log("Screen capture unavailable (grant Screen Recording): \(error.localizedDescription)") } }
            }
        }
    }
}
let screens = ScreenThumbs()

extension ScreenThumbs {
    /// Magnified strip around the cursor (cursor and caret drawn in) for typing in landscape.
    func captureZoom() {
        let p = CGEvent(source: nil)?.location ?? .zero
        let id = displayAt(p)
        let aspect = CGFloat(eventQueue.sync { conns.values.filter { $0.zoom }.map(\.zoomAspect).max() ?? 4 })
        Task {
            defer { self.zoomDone() }
            do {
                let c = try await self.shareable()
                guard let d = c.displays.first(where: { $0.displayID == id }) else { return }
                let b = CGDisplayBounds(id)
                var rh = min(150.0, b.height), rw = rh * aspect // readable text height; width follows the phone's view
                if rw > b.width { rw = b.width; rh = rw / aspect }
                // Centre on the cursor, a little to the right (text you type extends rightwards), clamped to the display.
                let x = min(max(p.x - b.minX - rw * 0.4, 0), b.width - rw)
                let y = min(max(p.y - b.minY - rh / 2, 0), b.height - rh)
                let mine = c.windows.filter { $0.owningApplication?.processID == getpid() }
                let cfg = SCStreamConfiguration()
                cfg.sourceRect = CGRect(x: x, y: y, width: rw, height: rh)
                let mode = CGDisplayCopyDisplayMode(id)
                let scale = mode.map { CGFloat($0.pixelWidth) / CGFloat(max($0.width, 1)) } ?? 1
                cfg.width = Int(rw * scale); cfg.height = Int(rh * scale)
                cfg.showsCursor = true
                let img = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: d, excludingWindows: mine), configuration: cfg)
                guard let jpeg = jpegData(img, 0.7), self.zoomChanged(jpeg) else { return }
                var f: [UInt8] = [0x13]
                for v in [Float(b.minX + x), Float(b.minY + y), Float(rw), Float(rh)] { withUnsafeBytes(of: v.bitPattern.littleEndian) { f += $0 } }
                f += jpeg
                eventQueue.async { for cn in conns.values where cn.zoom && !cn.closing { cn.enqueueMedia(f, supersede: true) } }
            } catch {}
        }
    }
}

func jpegData(_ img: CGImage, _ q: Double) -> Data? {
    let out = NSMutableData()
    guard let dst = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(dst, img, [kCGImageDestinationLossyCompressionQuality: q] as CFDictionary)
    return CGImageDestinationFinalize(dst) ? out as Data : nil
}

// MARK: - Media keys + "is something playing" detection

/// 0 play/pause, 1 next, 2 previous. Sent as HID system-defined media keys, so macOS routes
/// them to whatever app is "Now Playing" (browser video, Music, QuickTime, Spotify...).
func postMediaKey(_ action: UInt8) {
    let key: Int = action == 1 ? 17 : (action == 2 ? 18 : 16) // NX_KEYTYPE_NEXT / PREVIOUS / PLAY
    for down in [true, false] {
        let flags = NSEvent.ModifierFlags(rawValue: down ? 0xa00 : 0xb00)
        let data1 = (key << 16) | ((down ? 0xa : 0xb) << 8)
        NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags, timestamp: 0,
                           windowNumber: 0, context: nil, subtype: 8, data1: data1, data2: -1)?
            .cgEvent?.post(tap: .cghidEventTap)
    }
}

/// Frame 0x0C: u8 active, then UTF-8 label. eventQueue only.
var mediaFrame: [UInt8] = [0x0C, 0]

/// Power assertions are the cheapest public signal that media is playing: browsers take
/// "Video Wake Lock", coreaudiod takes one while audio plays, AirPlay takes one while mirroring.
func detectMedia() -> [UInt8] {
    var ref: Unmanaged<CFDictionary>?
    guard IOPMCopyAssertionsByProcess(&ref) == kIOReturnSuccess,
          let dict = ref?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [0x0C, 0] }
    let hints = ["video", "audio", "airplay", "media", "playback", "playing"]
    var apps: [String] = []
    var airplay = false
    for (pid, list) in dict {
        for a in list {
            let name = ((a["AssertName"] as? String) ?? "").lowercased()
            guard hints.contains(where: { name.contains($0) }) else { continue }
            if name.contains("airplay") { airplay = true; continue }
            let app = NSRunningApplication(processIdentifier: pid_t(pid.int32Value))?.localizedName
                ?? (name.contains("audio") ? "Audio" : "Media")
            if app != "coreaudiod", !apps.contains(app) { apps.append(app) }
            else if app == "coreaudiod", !apps.contains("Audio") { apps.append("Audio") }
        }
    }
    if apps.isEmpty && !airplay { return [0x0C, 0] }
    var label = apps.isEmpty ? "AirPlay" : apps.joined(separator: ", ")
    if airplay && !apps.isEmpty { label += " → AirPlay" }
    return [0x0C, 1] + Array(label.utf8.prefix(60))
}

let mediaTimer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
mediaTimer.schedule(deadline: .now(), repeating: 1.5, leeway: .milliseconds(300))
mediaTimer.setEventHandler {
    let f = detectMedia()
    eventQueue.async {
        guard f != mediaFrame else { return }
        mediaFrame = f
        for c in conns.values where c.isWS && !c.closing { c.sendFrame(0x2, f) }
    }
}
mediaTimer.resume()

// MARK: - Listener

let tcp = NWProtocolTCP.Options()
tcp.noDelay = true
let params = NWParameters(tls: nil, tcp: tcp)
params.allowLocalEndpointReuse = true

let listener: NWListener
do {
    listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
} catch {
    log("Failed to create listener on port \(port): \(error)")
    exit(1)
}

listener.newConnectionHandler = { conn in
    guard allowed(conn.endpoint) else {
        log("Rejected connection from \(conn.endpoint)")
        conn.cancel()
        return
    }
    eventQueue.async {
        let cn = Conn(conn)
        conns[ObjectIdentifier(cn)] = cn
        cn.start()
    }
}
listener.stateUpdateHandler = { st in
    switch st {
    case .ready: log("Listening on port \(port) (all interfaces; loopback + Tailscale only). Web dir: \(webDir.path)")
    case .failed(let e): log("Listener failed: \(e)"); exit(1)
    default: break
    }
}
listener.start(queue: listenerQueue)

signal(SIGINT) { _ in exit(0) }
signal(SIGTERM) { _ in exit(0) }
// AppKit run loop (no Dock icon) so the cursor glow overlay can draw.
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
DispatchQueue.main.async {
    cursorFX.setup()
    refreshDisplayList()
    NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in refreshDisplayList() }
    if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
    screens.start()
}
app.run()
