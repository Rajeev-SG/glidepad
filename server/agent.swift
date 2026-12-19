// Voice agent host. Available once OpenGCUA is fetched (agent/fetch-opengcua.sh); each phone switches it on
// in its settings (off by default). GLIDEPAD_AGENT=0 hides it entirely.
// Spawns agent/glidepad_agent.py on demand, carries its JSON-lines protocol, and performs its actions
// with the same injector the touchpad uses. Everything here runs on eventQueue.

import Foundation
import CoreGraphics
import AppKit
import ScreenCaptureKit

extension Injector {
    /// Normalised 0...1000 coordinates on the agent's target display -> global points.
    func mainPoint(_ nx: Double, _ ny: Double) -> CGPoint {
        let r = CGDisplayBounds(agentHost.target)
        return CGPoint(x: r.minX + CGFloat(min(max(nx, 0), 1000)) / 1000 * (r.width - 1),
                       y: r.minY + CGFloat(min(max(ny, 0), 1000)) / 1000 * (r.height - 1))
    }
    func mainNorm(_ p: CGPoint) -> (Double, Double) {
        let r = CGDisplayBounds(agentHost.target)
        return (Double((p.x - r.minX) / max(r.width - 1, 1) * 1000), Double((p.y - r.minY) / max(r.height - 1, 1) * 1000))
    }
    func agentMove(_ p: CGPoint) {
        posX = Float(p.x); posY = Float(p.y)
        let type: CGEventType = held[0] ? .leftMouseDragged : .mouseMoved
        CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        lastSet = p
    }
    func agentClick(_ b: UInt8, count: Int, at p: CGPoint?) {
        if let p { agentMove(p) }
        click(b, count: UInt8(count))
    }
    func agentDrag(from a: CGPoint, to b: CGPoint) {
        agentMove(a)
        button(0, down: true)
        usleep(60_000)
        for i in 1...12 {
            let t = CGFloat(i) / 12
            agentMove(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            usleep(15_000)
        }
        button(0, down: false)
    }
    func agentScroll(_ clicks: Int) {
        guard let e = CGEvent(scrollWheelEvent2Source: src, units: .line, wheelCount: 1, wheel1: Int32(clamping: clicks), wheel2: 0, wheel3: 0) else { return }
        e.post(tap: .cghidEventTap)
    }
}

final class AgentHost {
    private var proc: Process?
    private var stdin: FileHandle?
    private var inbuf = Data()
    /// The display the agent sees and acts on: the one the phone's minimap is showing when the request was made.
    private(set) var target: CGDirectDisplayID = CGMainDisplayID()
    private(set) var paused = false
    private var busy = false
    private var idleStop: DispatchWorkItem?
    private let shotPath = NSTemporaryDirectory() + "glidepad-agent-shot.jpg"

    /// Installed and not vetoed: the phone shows its "Voice agent" switch only then. Nothing runs until a phone
    /// with the switch on sends a request.
    var enabled: Bool {
        if env["GLIDEPAD_AGENT"] == "0" { return false }
        let gcua = (env["OPENGCUA_DIR"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory() + "/.glidepad/OpenGCUA")
        let fm = FileManager.default
        return fm.fileExists(atPath: gcua) && fm.fileExists(atPath: agentDir + "/glidepad_agent.py")
    }
    private var agentDir: String {
        if let d = env["AGENT_DIR"], !d.isEmpty { return d }
        return webDir.deletingLastPathComponent().appendingPathComponent("agent").path
    }

    func broadcast(_ o: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: o) else { return }
        let f = [UInt8](d)
        for c in conns.values where c.isWS && !c.closing { c.sendFrame(0x1, f) }
    }
    func hello(_ c: Conn) {
        guard let d = try? JSONSerialization.data(withJSONObject: ["ev": "hello", "agent": enabled, "busy": busy, "paused": paused] as [String: Any]) else { return }
        c.sendFrame(0x1, [UInt8](d))
    }

    private func toChild(_ o: [String: Any]) {
        guard let h = stdin, var d = try? JSONSerialization.data(withJSONObject: o) else { return }
        d.append(10)
        try? h.write(contentsOf: d)
    }

    private func start() -> Bool {
        if let p = proc, p.isRunning { return true }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: env["AGENT_UV"] ?? "/opt/homebrew/bin/uv")
        p.arguments = ["run", "--no-project", "python", agentDir + "/glidepad_agent.py"]
        var e = env
        e["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (e["PATH"] ?? "/usr/bin:/bin")
        p.environment = e
        let inp = Pipe(), outp = Pipe()
        p.standardInput = inp; p.standardOutput = outp
        let dir = NSHomeDirectory() + "/.glidepad"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let logPath = dir + "/agent.log"
        let lfd = open(logPath, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o600)
        p.standardError = lfd >= 0 ? FileHandle(fileDescriptor: lfd, closeOnDealloc: true) : FileHandle.nullDevice
        outp.fileHandleForReading.readabilityHandler = { [self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            eventQueue.async { self.onData(d) }
        }
        p.terminationHandler = { [self] _ in
            eventQueue.async {
                self.killChild()   // never leave an orphaned interpreter behind uv
                self.proc = nil; self.stdin = nil; self.busy = false; self.paused = false; self.inbuf.removeAll()
                self.broadcast(["ev": "state", "state": "off"])
            }
        }
        do { try p.run() } catch {
            broadcast(["ev": "error", "msg": "Could not start the agent: \(error.localizedDescription)"])
            return false
        }
        proc = p; stdin = inp.fileHandleForWriting
        watchLiveness()
        log("agent sidecar started (pid \(p.processIdentifier))")
        return true
    }

    private func stopSidecar() {
        proc?.terminate()
    }

    // Liveness. Python can't preempt model code stuck inside one long C call (it holds the GIL), so the sidecar
    // can't enforce Stop or its step limit on its own. While it works, and right after a stop or takeover, ping it;
    // if it can't answer within a few seconds, kill it. The next request starts a fresh one.
    private var lastPong = Date(), pingTimer: DispatchSourceTimer?
    /// The Python interpreter's own pid (from its "ready" event): `uv run` stays as its parent, so killing
    /// only the Process we launched would leave the stuck interpreter running.
    private var childPid: pid_t = 0
    /// Guard against pid reuse: only ever signal a pid that is still a Python interpreter.
    private func killChild() {
        guard childPid > 0 else { return }
        var buf = [CChar](repeating: 0, count: 4096)
        if proc_pidpath(childPid, &buf, UInt32(buf.count)) > 0, String(cString: buf).lowercased().contains("python") {
            kill(childPid, SIGKILL)
        }
        childPid = 0
    }
    private func probe(within seconds: Double) {
        guard let p = proc, p.isRunning else { return }
        let sent = Date()
        toChild(["cmd": "ping"])
        eventQueue.asyncAfter(deadline: .now() + seconds) { [self] in
            guard let q = proc, q === p, q.isRunning, lastPong < sent else { return }
            log("agent sidecar unresponsive for \(Int(seconds))s; killing pid \(q.processIdentifier)")
            killChild()
            kill(q.processIdentifier, SIGKILL)
            broadcast(["ev": "error", "msg": "The agent got stuck and was stopped."])
        }
    }
    private func watchLiveness() {
        guard pingTimer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: eventQueue)
        t.schedule(deadline: .now() + 10, repeating: 10)
        t.setEventHandler { [self] in if busy || paused { probe(within: 8) } }
        t.resume(); pingTimer = t
    }

    private func onData(_ d: Data) {
        inbuf.append(d)
        while let nl = inbuf.firstIndex(of: 10) {
            let line = inbuf[inbuf.startIndex..<nl]
            inbuf.removeSubrange(inbuf.startIndex...nl)
            if let m = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] { fromChild(m) }
        }
    }

    private func fromChild(_ m: [String: Any]) {
        if let op = m["op"] as? String, let id = m["id"] as? Int { perform(op, id, m); return }
        guard let ev = m["ev"] as? String else { return }
        if ev == "pong" { lastPong = Date(); return }
        if ev == "ready", let pid = (m["pid"] as? NSNumber)?.int32Value, pid > 1, pid != getpid() { childPid = pid }
        if ev == "state", let s = m["state"] as? String {
            busy = ["looking", "thinking", "checking", "acting", "gate"].contains(s)
            if s == "paused" { paused = true } else if s == "idle" || s == "off" { paused = false }
            idleStop?.cancel()
            if s == "idle" {
                let w = DispatchWorkItem { [self] in if !busy && !paused { stopSidecar() } }
                idleStop = w
                eventQueue.asyncAfter(deadline: .now() + 300, execute: w)
            }
        }
        broadcast(m)
    }

    /// Phone -> agent. `a`: say | answer | pause | resume | stop.
    func fromPhone(_ m: [String: Any]) {
        guard enabled else { broadcast(["ev": "error", "msg": "Voice agent isn't installed on this Mac (run agent/fetch-opengcua.sh)"]); return }
        guard let a = m["a"] as? String else { return }
        switch a {
        case "say":
            guard let t = m["text"] as? String, !t.trimmingCharacters(in: .whitespaces).isEmpty, start() else { return }
            paused = false
            if let d = (m["d"] as? NSNumber)?.uint32Value, CGDisplayBounds(d).width > 0 { target = d } else { target = CGMainDisplayID() }
            broadcast(["ev": "target", "d": target])
            toChild(["cmd": "say", "text": String(t.prefix(500))])
        case "answer": toChild(["cmd": "answer", "yes": (m["yes"] as? Bool) ?? false])
        case "pause": if busy { paused = true; toChild(["cmd": "pause"]) }
        case "resume": if paused { paused = false; toChild(["cmd": "resume"]) }
        case "stop": paused = false; toChild(["cmd": "stop"]); probe(within: 4)
        default: break
        }
    }

    /// Any pointer input from the phone while the agent is working takes the pointer and pauses it at once.
    func userTouched() {
        guard busy, !paused else { return }
        paused = true
        toChild(["cmd": "pause"])
        probe(within: 4)
        broadcast(["ev": "state", "state": "paused", "why": "touch"])
    }

    // MARK actions requested by the sidecar
    private func perform(_ op: String, _ id: Int, _ m: [String: Any]) {
        func ack(_ ok: Bool = true, _ extra: [String: Any] = [:]) {
            var r: [String: Any] = ["ack": id, "ok": ok]
            for (k, v) in extra { r[k] = v }
            toChild(r)
        }
        func num(_ k: String) -> Double? { (m[k] as? NSNumber)?.doubleValue }
        if op == "shot" { shot(ack); return }
        if op == "open_app" || op == "open_url" {
            guard !paused else { ack(false, ["err": "paused"]); return }
            var args: [String]
            if op == "open_app" {
                guard let n = m["name"] as? String, !n.isEmpty, n.count < 60, !n.hasPrefix("-") else { ack(false, ["err": "bad app name"]); return }
                args = ["-a", n]
            } else {
                guard let u = m["url"] as? String, let url = URL(string: u), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { ack(false, ["err": "only http(s) URLs"]); return }
                args = ["-a", "Safari", u]
            }
            DispatchQueue.global().async {
                let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/open"); p.arguments = args
                try? p.run(); p.waitUntilExit()
                eventQueue.async { ack(p.terminationStatus == 0, p.terminationStatus == 0 ? [:] : ["err": "open failed"]) }
            }
            return
        }
        guard !paused else { ack(false, ["err": "paused"]); return }
        guard AXIsProcessTrusted() else { ack(false, ["err": "Accessibility is not granted to the server"]); return }
        let pt: CGPoint? = (num("nx") != nil && num("ny") != nil) ? injector.mainPoint(num("nx")!, num("ny")!) : nil
        switch op {
        case "ghost":
            if let p = pt { broadcast(["ev": "ghost", "x": p.x, "y": p.y, "d": target, "label": (m["label"] as? String) ?? ""]) }
            ack()
        case "move": if let p = pt { injector.agentMove(p) }; ack()
        case "click": injector.agentClick(UInt8(min(max(Int(num("button") ?? 0), 0), 2)), count: Int(num("count") ?? 1), at: pt); ack()
        case "drag":
            if let a = (num("fx") != nil && num("fy") != nil) ? injector.mainPoint(num("fx")!, num("fy")!) : nil, let b = pt { injector.agentDrag(from: a, to: b) }
            ack()
        case "scroll": injector.agentScroll(Int(num("clicks") ?? 0)); ack()
        case "key": injector.key(UInt16(num("code") ?? 0), mods: UInt8(num("mods") ?? 0)); ack()
        case "text": injector.text(String((m["s"] as? String ?? "").prefix(2000))); ack()
        case "pos":
            let (x, y) = injector.mainNorm(injector.cursorPoint())
            ack(true, ["nx": x, "ny": y])
        default: ack(false, ["err": "unknown op"])
        }
    }

    /// Target display as a JPEG at point resolution (Retina halved), cursor drawn in, so model coordinates map straight to points.
    private func shot(_ ack: @escaping (Bool, [String: Any]) -> Void) {
        guard CGPreflightScreenCaptureAccess() else { ack(false, ["err": "Screen Recording is not granted to the server"]); return }
        let path = shotPath, id = target
        Task {
            do {
                let c = try await screens.shareable()
                guard let d = c.displays.first(where: { $0.displayID == id }) else { eventQueue.async { ack(false, ["err": "display gone"]) }; return }
                let mine = c.windows.filter { $0.owningApplication?.processID == getpid() }
                let cfg = SCStreamConfiguration()
                let b = CGDisplayBounds(id)
                cfg.width = Int(b.width); cfg.height = Int(b.height)
                cfg.showsCursor = true
                let img = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: d, excludingWindows: mine), configuration: cfg)
                guard let jpeg = jpegData(img, 0.7) else { eventQueue.async { ack(false, ["err": "encode failed"]) }; return }
                try jpeg.write(to: URL(fileURLWithPath: path))
                eventQueue.async { ack(true, ["path": path]) }
            } catch {
                eventQueue.async { ack(false, ["err": "capture failed: \(error.localizedDescription)"]) }
            }
        }
    }
}

let agentHost = AgentHost()
