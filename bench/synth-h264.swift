// Synthetic H.264 streams for the display-switch test. Compiled together with server/h264.swift (see bench/display-switch.sh):
// drives the real H264Stream encoder path with generated pixel buffers (no screen capture, no input, no permissions needed)
// and writes what a phone would receive to a JSON file: per display, the 0x14 frames (key + deltas).
// It also feeds one stream a mid-stream size change, which must produce a new SPS + keyframe by itself.
import Foundation
import CoreMedia
import CoreVideo

let env = ProcessInfo.processInfo.environment
func log(_ s: String) { print("[synth] \(s)") }
let eventQueue = DispatchQueue(label: "synth.events")

final class Conn {
    enum VideoAdmit { case key, delta, skip }
    var sub: UInt32 = 0, h264 = true, closing = false, needKey = true, probing = false
    var frames: [(key: Bool, data: [UInt8])] = []
    func videoAdmit(_ now: Double) -> VideoAdmit { needKey ? .key : .delta }
    func sendVideo(_ f: [UInt8], key: Bool) {
        if key { needKey = false } else if needKey { return }
        frames.append((key, f))
    }
}
var conns: [ObjectIdentifier: Conn] = [:]

func solid(_ w: Int, _ h: Int, y: UInt8, cb: UInt8, cr: UInt8, bump: UInt8 = 0) -> CVPixelBuffer {
    var pb: CVPixelBuffer?
    CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                        [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
    let b = pb!
    CVPixelBufferLockBaseAddress(b, [])
    for (plane, v) in [(0, [y &+ bump]), (1, [cb, cr])] {
        let base = CVPixelBufferGetBaseAddressOfPlane(b, plane)!.assumingMemoryBound(to: UInt8.self)
        let bpr = CVPixelBufferGetBytesPerRowOfPlane(b, plane), rows = CVPixelBufferGetHeightOfPlane(b, plane)
        let cols = CVPixelBufferGetWidthOfPlane(b, plane) * (plane == 0 ? 1 : 2)
        for r in 0..<rows { for c in 0..<cols { base[r * bpr + c] = v[c % v.count] } }
    }
    CVPixelBufferUnlockBaseAddress(b, [])
    return b
}

struct Spec { let id: UInt32, name: String, w: Int, h: Int, y: UInt8, cb: UInt8, cr: UInt8, resizeFrom: (Int, Int)? }
// Sizes follow what the real server asks ScreenCaptureKit for (1440 wide, aspect of each display); the last display starts at
// a different size and switches mid-stream, like an AirPlay display that renegotiates.
let specs = [
    Spec(id: 1, name: "Color LCD",     w: 1440, h: 938, y: 81,  cb: 90,  cr: 240, resizeFrom: nil),   // red
    Spec(id: 2, name: "SONY TV",       w: 1440, h: 810, y: 145, cb: 54,  cr: 34,  resizeFrom: nil),   // green
    Spec(id: 3, name: "Roku Premiere", w: 1440, h: 810, y: 41,  cb: 240, cr: 110, resizeFrom: nil),   // blue (same size as SONY)
    Spec(id: 4, name: "LG HDR WFHD",   w: 1440, h: 608, y: 210, cb: 16,  cr: 146, resizeFrom: nil),   // yellow
    Spec(id: 5, name: "Resizer",       w: 1440, h: 810, y: 170, cb: 166, cr: 16,  resizeFrom: (1280, 720)), // magenta-ish
]
var out: [[String: Any]] = []
for s in specs {
    let c = Conn(); c.sub = s.id
    conns[ObjectIdentifier(c)] = c
    let st = H264Stream(s.id)
    var sizes = [(s.w, s.h)]
    if let r = s.resizeFrom { sizes = [r, (s.w, s.h)] }
    for (si, (w, h)) in sizes.enumerated() {
        if si > 0 { c.needKey = true }          // what a viewer does on its own: the resize must still start with a keyframe
        for i in 0..<20 {
            st.encode(solid(w, h, y: s.y, cb: s.cb, cr: s.cr, bump: UInt8(i % 3)))
            usleep(40_000); eventQueue.sync {}
        }
        usleep(200_000); eventQueue.sync {}
    }
    let fr = c.frames.map { ["key": $0.key, "b64": Data($0.data).base64EncodedString()] as [String: Any] }
    let keys = c.frames.filter { $0.key }.count
    log("\(s.name): \(c.frames.count) frames, \(keys) keyframes")
    out.append(["id": s.id, "name": s.name, "w": s.w, "h": s.h, "color": [Int(s.y), Int(s.cb), Int(s.cr)], "frames": fr])
    conns[ObjectIdentifier(c)] = nil
}
let path = CommandLine.arguments.dropFirst().first ?? "synth-streams.json"
try! JSONSerialization.data(withJSONObject: out).write(to: URL(fileURLWithPath: path))
log("wrote \(path)")
