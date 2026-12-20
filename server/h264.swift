// Hardware H.264 live screen: ScreenCaptureKit stream -> VideoToolbox encoder -> Annex B frames over the WebSocket.
// Only used for phones that announce WebCodecs support (0x14); everyone else keeps the JPEG thumbnails.

import Foundation
import ScreenCaptureKit
import VideoToolbox
import CoreMedia

let h264Width = Int(env["H264_W"] ?? "") ?? 1440
let h264Kbps = Int(env["H264_KBPS"] ?? "") ?? 6000
let h264Fps = Int(env["H264_FPS"] ?? "") ?? 60

final class H264Stream: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let displayID: UInt32
    private let q: DispatchQueue
    private var stream: SCStream?
    private var session: VTCompressionSession?
    private var lastBuf: CVPixelBuffer?
    private var forceKey = true
    private var stopped = false
    private var frameNo: Int64 = 0
    var onStop: (() -> Void)?
    private var kbps = h264Kbps, lastCongest = 0.0, lastRaise = 0.0

    private var timer: DispatchSourceTimer?
    private var skippedForWindow = 0, framesSeen = 0, seenSince = 0.0, lastKeyAt = 0.0, lastFrameAt = 0.0

    private func applyRate() {
        guard let s = session else { return }
        if env["GP_DEBUG"] != nil { log("h264 bitrate \(kbps) kbps") }
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AverageBitRate, value: kbps * 1000 as CFNumber)
        // Cap bursts: keyframes may not exceed ~1.5x the average rate over one second.
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_DataRateLimits, value: [kbps * 1000 / 8 * 3 / 2, 1] as CFArray)
    }

    init(_ id: UInt32) { displayID = id; q = DispatchQueue(label: "touchpad.h264.\(id)", qos: .userInteractive) }

    /// The encoder follows the size of the pictures ScreenCaptureKit actually delivers (AirPlay and mirrored displays can hand back
    /// a different size than asked for): a new size means a new session, hence a new SPS and a forced keyframe. Queue q only.
    private var sessionW = 0, sessionH = 0
    private func ensureSession(_ pb: CVPixelBuffer) -> VTCompressionSession? {
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        if let s = session, w == sessionW, h == sessionH { return s }
        if let old = session { VTCompressionSessionInvalidate(old); session = nil }
        var s: VTCompressionSession?
        let spec = [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true] as CFDictionary
        guard VTCompressionSessionCreate(allocator: nil, width: Int32(w), height: Int32(h), codecType: kCMVideoCodecType_H264,
                                         encoderSpecification: spec, imageBufferAttributes: nil, compressedDataAllocator: nil,
                                         outputCallback: nil, refcon: nil, compressionSessionOut: &s) == noErr, let s else { return nil }
        func set(_ k: CFString, _ v: CFTypeRef) { VTSessionSetProperty(s, key: k, value: v) }
        set(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
        set(kVTCompressionPropertyKey_ProfileLevel, env["H264_PROFILE"] == "main" ? kVTProfileLevel_H264_Main_AutoLevel : kVTProfileLevel_H264_Baseline_AutoLevel)
        set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
        set(kVTCompressionPropertyKey_AverageBitRate, h264Kbps * 1000 as CFNumber)
        set(kVTCompressionPropertyKey_ExpectedFrameRate, h264Fps as CFNumber)
        set(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, 10 as CFNumber)
        set(kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, kCFBooleanTrue)
        VTCompressionSessionPrepareToEncodeFrames(s)
        session = s; sessionW = w; sessionH = h; forceKey = true
        applyRate()
        if env["GP_DEBUG"] != nil { log("h264 session \(w)x\(h) display \(displayID)") }
        return s
    }

    func start(_ c: SCShareableContent) async throws {
        guard let d = c.displays.first(where: { $0.displayID == displayID }) else { throw NSError(domain: "h264", code: 1, userInfo: [NSLocalizedDescriptionKey: "display \(displayID) not in ScreenCaptureKit"]) }
        let w = h264Width & ~1, h = Int((Double(w) * Double(d.height) / Double(max(d.width, 1))).rounded()) & ~1
        let mine = c.windows.filter { $0.owningApplication?.processID == getpid() }
        let cfg = SCStreamConfiguration()
        cfg.width = w; cfg.height = h
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(h264Fps))
        cfg.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        cfg.queueDepth = 3
        cfg.showsCursor = false
        let st = SCStream(filter: SCContentFilter(display: d, excludingWindows: mine), configuration: cfg, delegate: self)
        try st.addStreamOutput(self, type: .screen, sampleHandlerQueue: q)
        try await st.startCapture()
        stream = st
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 0.25, repeating: .milliseconds(250))
        t.setEventHandler { [self] in if let b = lastBuf, CACurrentMediaTime() - lastFrameAt > 0.2 { encode(b, onlyKey: true) } } // static screen: still serve keyframe requests
        t.resume(); timer = t
    }

    func stop() {
        stopped = true
        let st = stream; stream = nil
        timer?.cancel(); timer = nil
        q.async { if let s = self.session { VTCompressionSessionInvalidate(s) }; self.session = nil; self.lastBuf = nil }
        Task { try? await st?.stopCapture() }
    }

    /// New subscriber (or a client that fell behind) needs a fresh keyframe; re-encodes the last picture so a still screen works too.
    func requestKey() { q.async { if let b = self.lastBuf { self.encode(b, onlyKey: true) } } }

    func stream(_ stream: SCStream, didStopWithError error: Error) { stop(); onStop?() }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sb.isValid,
              let atts = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = atts.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        lastBuf = pb; lastFrameAt = CACurrentMediaTime()
        encode(pb)
    }

    func encode(_ pb: CVPixelBuffer, onlyKey: Bool = false) { // internal: bench/synth-h264.swift drives it with synthetic frames
        guard !stopped, let s = ensureSession(pb) else { return }
        let now = CACurrentMediaTime()
        // Ask every viewer of this display: keyframe, delta or skip. Skip the frame before encoding when nobody has room.
        let id = displayID
        let decision: (key: Bool, any: Bool, windowFull: Bool) = eventQueue.sync {
            var key = false, delta = false, full = false
            let subs = conns.values.filter { $0.sub == id && $0.h264 && !$0.closing }
            let adm = subs.map { ($0, $0.videoAdmit(now)) }
            for (c, a) in adm { switch a { case .key: key = true; case .delta: delta = true; case .skip: if !c.probing { full = true } } }
            if onlyKey && !key { return (false, false, false) }
            if key || delta { for (c, a) in adm where a == .skip { c.needKey = true } } // they miss this frame: resync them on the next keyframe
            return (key, key || delta, full)
        }
        framesSeen += 1
        if decision.key { lastKeyAt = now }
        if decision.windowFull && now - lastKeyAt > 0.8 { skippedForWindow += 1 } // skips while a keyframe drains are expected, not congestion
        if now - seenSince > 2 { if now - seenSince > 4 || skippedForWindow * 4 < framesSeen { skippedForWindow = 0 }; framesSeen = 0; seenSince = now } // judge congestion per 2 s: a few skips among many frames are bursts, not a slow link
        if kbps < h264Kbps, now - lastCongest > 4, now - lastRaise > 2 { lastRaise = now; kbps = min(h264Kbps, kbps * 115 / 100); applyRate() }
        if decision.windowFull && skippedForWindow > 20 && skippedForWindow * 4 > framesSeen && now - lastCongest > 2 { // sustained: lower the bitrate 30%
            lastCongest = now; skippedForWindow = 0; kbps = max(600, kbps * 7 / 10); applyRate()
        }
        if !decision.any { return }
        frameNo += 1
        if decision.key { forceKey = true }
        var props: CFDictionary? = nil
        if forceKey { props = [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary; forceKey = false }
        VTCompressionSessionEncodeFrame(s, imageBuffer: pb, presentationTimeStamp: CMTime(value: frameNo, timescale: CMTimeScale(h264Fps)),
                                        duration: .invalid, frameProperties: props, infoFlagsOut: nil) { status, _, sbuf in
            guard status == noErr, let sbuf, let (data, key) = H264Stream.annexB(sbuf) else { return }
            var f: [UInt8] = [0x14, 0, 0, 0, 0, key ? 1 : 0]
            withUnsafeBytes(of: id.littleEndian) { f.replaceSubrange(1..<5, with: $0) }
            f += data
            eventQueue.async { for cn in conns.values where cn.sub == id && cn.h264 && !cn.closing { cn.sendVideo(f, key: key) } }
        }
    }

    /// AVCC (length-prefixed) -> Annex B, with SPS/PPS in front of keyframes.
    static func annexB(_ sb: CMSampleBuffer) -> ([UInt8], Bool)? {
        guard let bb = CMSampleBufferGetDataBuffer(sb) else { return nil }
        let notSync = ((CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]])?.first?[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
        let key = !notSync
        var out: [UInt8] = []
        let sc: [UInt8] = [0, 0, 0, 1]
        if key, let fmt = CMSampleBufferGetFormatDescription(sb) {
            var n = 0
            CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil, parameterSetCountOut: &n, nalUnitHeaderLengthOut: nil)
            for i in 0..<n {
                var p: UnsafePointer<UInt8>?, sz = 0
                if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, parameterSetIndex: i, parameterSetPointerOut: &p, parameterSetSizeOut: &sz, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let p {
                    let nal = Array(UnsafeBufferPointer(start: p, count: sz))
                    out += sc; out += (nal.first.map { $0 & 0x1F } == 7 ? lowLatencySPS(nal) : nal)
                }
            }
        }
        var len = 0, ptr: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(bb, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &len, dataPointerOut: &ptr) == noErr, let ptr else { return nil }
        let base = UnsafeRawPointer(ptr)
        var o = 0
        while o + 4 <= len {
            let n = Int(UInt32(bigEndian: base.loadUnaligned(fromByteOffset: o, as: UInt32.self)))
            o += 4
            guard n > 0, o + n <= len else { break }
            out += sc; out += UnsafeRawBufferPointer(start: base + o, count: n)
            o += n
        }
        return (out, key)
    }
}

/// Starts/stops one H264Stream per display someone is watching with WebCodecs. Called from the thumbnail timer (queue q of ScreenThumbs).
final class H264Streams: @unchecked Sendable {
    private let lock = NSLock()
    private var active: [UInt32: H264Stream] = [:], starting = Set<UInt32>(), warned = false
    private var failures: [UInt32: (n: Int, retryAt: Double)] = [:]

    func update(wanted: Set<UInt32>, content: @escaping (_ fresh: Bool) async throws -> SCShareableContent) {
        lock.lock(); defer { lock.unlock() }
        for (id, s) in active where !wanted.contains(id) { s.stop(); active[id] = nil }
        failures = failures.filter { wanted.contains($0.key) }
        let now = CACurrentMediaTime()
        for id in wanted where active[id] == nil && !starting.contains(id) && now >= (failures[id]?.retryAt ?? 0) {
            starting.insert(id)
            Task {
                let s = H264Stream(id)
                s.onStop = { [weak self, weak s] in self?.lock.withLock { if self?.active[id] === s { self?.active[id] = nil } } }
                do {
                    do { try await s.start(try await content(false)) }
                    catch let e as NSError where e.domain == "h264" && e.code == 1 { try await s.start(try await content(true)) } // display missing from the cached list (AirPlay just connected?): ask again, uncached
                    lock.withLock { active[id] = s; starting.remove(id); failures[id] = nil }
                } catch {
                    s.stop()
                    let w = lock.withLock { () -> Bool in
                        starting.remove(id)
                        let n = (failures[id]?.n ?? 0) + 1
                        failures[id] = (n, CACurrentMediaTime() + min(30, Double(1 << min(n, 5)))) // 2, 4, 8, 16, 30 s
                        let w = warned; warned = true; return w
                    }
                    if !w { log("H.264 stream unavailable, phones stay on JPEG: \(error.localizedDescription)") }
                }
            }
        }
    }
    /// Display arrangement or resolution changed: drop every stream; update() restarts them at the new size.
    func restartAll() { lock.lock(); let all = active; active = [:]; failures = [:]; lock.unlock(); for (_, s) in all { s.stop() } }
    /// True when H.264 for this display keeps failing (not in ScreenCaptureKit, encoder refused): its viewers get JPEG instead of nothing.
    func unavailable(_ id: UInt32) -> Bool { lock.lock(); defer { lock.unlock() }; return active[id] == nil && (failures[id]?.n ?? 0) >= 1 }
    func requestKey(_ id: UInt32) { lock.lock(); let s = active[id]; lock.unlock(); s?.requestKey() }
}
let h264Streams = H264Streams()


// MARK: - SPS rewrite
// VideoToolbox writes an SPS with no VUI, so decoders assume the worst-case reorder depth (about 6 frames at this size,
// roughly 100 ms at 60 fps) and hold that many frames back. We never reorder, so say so: add a VUI bitstream_restriction
// with num_reorder_frames = 0. Handles Baseline/Main SPS without an existing VUI; anything else passes through unchanged.

private struct BitReader {
    let d: [UInt8]; var pos = 0
    mutating func bit() -> Int { let b = (Int(d[pos >> 3]) >> (7 - pos & 7)) & 1; pos += 1; return b }
    mutating func bits(_ n: Int) -> Int { var v = 0; for _ in 0..<n { v = v << 1 | bit() }; return v }
    mutating func ue() -> Int { var z = 0; while bit() == 0 { z += 1; if z > 32 { return 0 } }; return (1 << z) - 1 + bits(z) }
    mutating func se() -> Int { let k = ue(); return k & 1 == 1 ? (k + 1) / 2 : -(k / 2) }
}
private struct BitWriter {
    var out: [UInt8] = [], cur = 0, n = 0
    mutating func bit(_ b: Int) { cur = cur << 1 | b; n += 1; if n == 8 { out.append(UInt8(cur)); cur = 0; n = 0 } }
    mutating func bits(_ v: Int, _ c: Int) { for i in stride(from: c - 1, through: 0, by: -1) { bit((v >> i) & 1) } }
    mutating func ue(_ v: Int) { let x = v + 1; let l = Int.bitWidth - x.leadingZeroBitCount; bits(0, l - 1); bits(x, l) }
    mutating func finish() { bit(1); while n != 0 { bit(0) } }
}

func lowLatencySPS(_ nal: [UInt8]) -> [UInt8] {
    // unescape (00 00 03 -> 00 00)
    var rbsp: [UInt8] = [], zeros = 0
    for b in nal.dropFirst() { if zeros >= 2 && b == 3 { zeros = 0; continue }; rbsp.append(b); zeros = b == 0 ? zeros + 1 : 0 }
    guard rbsp.count > 4, rbsp[0] == 66 || rbsp[0] == 77 else { return nal }
    var r = BitReader(d: rbsp)
    _ = r.bits(24) // profile, constraints, level
    _ = r.ue()     // sps id
    _ = r.ue()     // log2_max_frame_num_minus4
    let poc = r.ue()
    if poc == 0 { _ = r.ue() } else if poc == 1 { _ = r.bit(); _ = r.se(); _ = r.se(); let n = r.ue(); for _ in 0..<min(n, 255) { _ = r.se() } }
    let refs = r.ue(); _ = r.bit(); _ = r.ue(); _ = r.ue()
    if r.bit() == 0 { _ = r.bit() }          // frame_mbs_only / mb_adaptive
    _ = r.bit()                               // direct_8x8
    if r.bit() == 1 { for _ in 0..<4 { _ = r.ue() } } // cropping
    guard r.pos < rbsp.count * 8, r.bit() == 0 else { return nal } // vui_parameters_present_flag must be 0
    var w = BitWriter()
    for i in 0..<(r.pos - 1) { w.bit((Int(rbsp[i >> 3]) >> (7 - i & 7)) & 1) }
    w.bit(1)                                  // vui present
    for _ in 0..<8 { w.bit(0) }               // aspect, overscan, video signal, chroma loc, timing, nal hrd, vcl hrd, pic struct
    w.bit(1)                                  // bitstream_restriction_flag
    w.bit(1); w.ue(0); w.ue(0); w.ue(16); w.ue(16)
    w.ue(0)                                   // max_num_reorder_frames
    w.ue(max(refs, 1))                        // max_dec_frame_buffering
    w.finish()
    var out: [UInt8] = [nal[0]]; zeros = 0
    for b in w.out { if zeros >= 2 && b <= 3 { out.append(3); zeros = 0 }; out.append(b); zeros = b == 0 ? zeros + 1 : 0 }
    return out
}
