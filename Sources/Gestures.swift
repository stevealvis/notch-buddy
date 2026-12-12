import AppKit
import AVFoundation
import Vision

/// Counts back-and-forth direction changes in a series of positions (used for wave, rub and shake).
enum Reversals {
    static func count(_ xs: [CGFloat], threshold: CGFloat) -> Int {
        guard var ext = xs.first else { return 0 }
        var dir = 0, n = 0
        for x in xs.dropFirst() {
            if dir >= 0 && x < ext - threshold {
                if dir == 1 { n += 1 }
                dir = -1; ext = x
            } else if dir <= 0 && x > ext + threshold {
                if dir == -1 { n += 1 }
                dir = 1; ext = x
            } else if (dir == 1 && x > ext) || (dir == -1 && x < ext) {
                ext = x
            }
        }
        return n
    }
}

// MARK: - Hand gestures (FaceTime camera + Apple Vision, all on-device)

enum HandGesture {
    case wave, openPalm, pointUp, peace, thumbsUp, fist
}

final class HandGestureEngine: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    /// Called on the main thread.
    var onGesture: ((HandGesture) -> Void)?

    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "buddy.hands", qos: .userInitiated)
    private let request: VNDetectHumanHandPoseRequest = {
        let r = VNDetectHumanHandPoseRequest()
        r.maximumHandCount = 1
        return r
    }()
    private var configured = false
    private var wanted = false

    // Detection state (only touched on `queue`)
    private var lastFrame: CFTimeInterval = 0
    private var candidate: HandGesture?
    private var candidateSince: CFTimeInterval = 0
    private var lastFired: HandGesture?
    private var lastFireTime: CFTimeInterval = 0
    private var palmXs: [(CFTimeInterval, CGFloat)] = []

    func start(_ done: @escaping (Bool, String?) -> Void) {
        wanted = true
        let finish = { (ok: Bool, msg: String?) in DispatchQueue.main.async { done(ok, msg) } }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            run(finish)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                ok ? self.run(finish) : finish(false, "Camera access was denied.")
            }
        default:
            finish(false, "Camera is blocked. Allow it in System Settings → Privacy & Security → Camera.")
        }
    }

    func stop() {
        wanted = false
        queue.async {
            if self.session.isRunning { self.session.stopRunning() }
            self.candidate = nil
            self.palmXs.removeAll()
        }
    }

    private func run(_ finish: @escaping (Bool, String?) -> Void) {
        queue.async {
            guard self.wanted else { return }
            if !self.configured {
                self.session.beginConfiguration()
                if self.session.canSetSessionPreset(.vga640x480) { self.session.sessionPreset = .vga640x480 }
                guard let cam = AVCaptureDevice.default(for: .video),
                      let input = try? AVCaptureDeviceInput(device: cam),
                      self.session.canAddInput(input) else {
                    self.session.commitConfiguration()
                    finish(false, "No camera found.")
                    return
                }
                self.session.addInput(input)
                let out = AVCaptureVideoDataOutput()
                out.alwaysDiscardsLateVideoFrames = true
                out.setSampleBufferDelegate(self, queue: self.queue)
                if self.session.canAddOutput(out) { self.session.addOutput(out) }
                self.session.commitConfiguration()
                self.configured = true
            }
            if !self.session.isRunning { self.session.startRunning() }
            finish(true, nil)
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = CACurrentMediaTime()
        guard now - lastFrame > 0.11 else { return }          // ~9 fps is plenty, keeps CPU low
        lastFrame = now
        guard let pixels = CMSampleBufferGetImageBuffer(buffer) else { return }
        try? VNImageRequestHandler(cvPixelBuffer: pixels, orientation: .up).perform([request])
        if let hand = request.results?.first {
            let (g, x) = classify(hand)
            update(g, x, now)
        } else {
            update(nil, nil, now)
        }
    }

    private func classify(_ o: VNHumanHandPoseObservation) -> (HandGesture?, CGFloat?) {
        guard let pts = try? o.recognizedPoints(.all) else { return (nil, nil) }
        func p(_ j: VNHumanHandPoseObservation.JointName) -> CGPoint? {
            guard let q = pts[j], q.confidence > 0.3 else { return nil }
            return q.location
        }
        func d(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
        guard let wrist = p(.wrist), let midMCP = p(.middleMCP) else { return (nil, nil) }
        let size = d(wrist, midMCP)
        guard size > 0.02 else { return (nil, nil) }

        func extended(_ tip: VNHumanHandPoseObservation.JointName, _ pip: VNHumanHandPoseObservation.JointName) -> Bool? {
            guard let t = p(tip), let q = p(pip) else { return nil }
            return d(t, wrist) > d(q, wrist) * 1.15
        }
        guard let index = extended(.indexTip, .indexPIP),
              let middle = extended(.middleTip, .middlePIP),
              let ring = extended(.ringTip, .ringPIP),
              let little = extended(.littleTip, .littlePIP) else { return (nil, wrist.x) }

        var thumbOut = false, thumbUp = false
        if let tt = p(.thumbTip), let ti = p(.thumbIP), let im = p(.indexMCP) {
            thumbOut = d(tt, im) > d(ti, im) * 1.2 && d(tt, im) > size * 0.6
            let others = [p(.indexTip), p(.middleTip), p(.ringTip), p(.littleTip)].compactMap { $0?.y }
            thumbUp = thumbOut && tt.y > wrist.y + size * 0.8 && tt.y > (others.max() ?? 0)
        }

        let n = [index, middle, ring, little].filter { $0 }.count
        let g: HandGesture?
        if n == 4 { g = .openPalm }
        else if n == 0 && thumbUp { g = .thumbsUp }
        else if n == 0 && !thumbOut { g = .fist }
        else if index && !middle && !ring && !little, let tip = p(.indexTip), tip.y > wrist.y + size { g = .pointUp }
        else if index && middle && !ring && !little { g = .peace }
        else { g = nil }
        return (g, wrist.x)
    }

    private func update(_ g: HandGesture?, _ x: CGFloat?, _ now: CFTimeInterval) {
        // Wave = open palm moving side to side.
        if g == .openPalm, let x { palmXs.append((now, x)) }
        palmXs.removeAll { now - $0.0 > 1.6 }
        if Reversals.count(palmXs.map(\.1), threshold: 0.035) >= 2 {
            palmXs.removeAll()
            fire(.wave, now)
            candidate = nil
            return
        }

        guard let g else { candidate = nil; lastFired = nil; return }
        if g != lastFired { lastFired = nil }            // a new pose re-arms gestures
        if g != candidate { candidate = g; candidateSince = now; return }

        let hold: CFTimeInterval = g == .thumbsUp ? 0.45 : 0.8
        guard now - candidateSince >= hold, lastFired != g else { return }
        if g == .openPalm {                               // a moving palm is a wave in progress, not a hold
            let recent = palmXs.filter { now - $0.0 < 0.6 }.map(\.1)
            if let lo = recent.min(), let hi = recent.max(), hi - lo > 0.05 { return }
        }
        fire(g, now)
    }

    private func fire(_ g: HandGesture, _ now: CFTimeInterval) {
        guard now - lastFireTime > 1.5 else { return }
        lastFireTime = now
        lastFired = g
        DispatchQueue.main.async { self.onGesture?(g) }
    }
}

// MARK: - Quick actions used by gestures and the right-click menu

@MainActor
enum QuickActions {
    static func media(_ action: String) {
        Task { _ = await AppState.shared.agent?.tools.run("media_control", ["action": action]) }
    }

    static func battery() {
        Task {
            let r = await Shell.run("/usr/bin/pmset", ["-g", "batt"])
            let pct = r.output.range(of: #"\d+%"#, options: .regularExpression).map { String(r.output[$0]) } ?? "?"
            let charging = r.output.contains("AC Power") ? " · charging ⚡️" : ""
            AppState.shared.react("🔋 \(pct)\(charging)", mood: .happy, seconds: 3)
        }
    }

    static func darkMode() {
        Task { _ = await AppState.shared.agent?.tools.run("set_brightness_mode", ["mode": "toggle"]) }
    }

    static func screenshot() {
        Task {
            let r = await AppState.shared.agent?.tools.run("take_screenshot", [:]) ?? ""
            AppState.shared.react(r.hasPrefix("Screenshot saved") ? "📸 Saved to Desktop" : "📸 Screenshot failed", mood: .happy)
        }
    }
}
