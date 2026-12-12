import SwiftUI
import AppKit

// MARK: - Eye tracking (separate object so 20 fps updates only redraw the face)

@MainActor
final class EyeTracker: ObservableObject {
    static let shared = EyeTracker()
    @Published var look: CGSize = .zero      // -1...1 each axis
    @Published var blink = false
    @Published var idleSeconds: Double = 0
    private var last: NSPoint = .zero
    private var timer: Timer?
    private var trail: [(Date, CGFloat)] = []
    private var lastShake = Date.distantPast

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        scheduleBlink()
    }

    func stop() { timer?.invalidate(); timer = nil }

    private func tick() {
        let m = NSEvent.mouseLocation
        if hypot(m.x - last.x, m.y - last.y) > 1 {
            last = m
            idleSeconds = 0
            if AppState.shared.mood == .sleepy { AppState.shared.flash(.surprised, seconds: 1.2) }
        } else {
            idleSeconds += 1.0 / 20
            if idleSeconds > 120, AppState.shared.mood == .idle, !AppState.shared.isExpanded {
                AppState.shared.mood = .sleepy
            }
        }
        guard let screen = NSScreen.screens.first else { return }
        detectShake(m, screen: screen)
        let dx = (m.x - screen.frame.midX) / 500
        let dy = ((screen.frame.maxY - m.y) - 250) / 400
        let new = CGSize(width: max(-1, min(1, dx)), height: max(-1, min(1, dy)))
        if abs(new.width - look.width) > 0.02 || abs(new.height - look.height) > 0.02 { look = new }
    }

    /// Shaking the cursor fast (away from the notch) makes Buddy dizzy, or wakes it up.
    private func detectShake(_ m: NSPoint, screen: NSScreen) {
        let now = Date()
        trail.append((now, m.x))
        trail.removeAll { now.timeIntervalSince($0.0) > 0.8 }
        guard m.y < screen.frame.maxY - 60, now.timeIntervalSince(lastShake) > 2.5, trail.count > 6 else { return }
        let xs = trail.map(\.1)
        var path: CGFloat = 0
        for i in 1..<xs.count { path += abs(xs[i] - xs[i - 1]) }
        if path > 900 && Reversals.count(xs, threshold: 40) >= 4 {
            lastShake = now
            trail.removeAll()
            idleSeconds = 0
            AppState.shared.shaken()
        }
    }

    private func scheduleBlink() {
        DispatchQueue.main.asyncAfter(deadline: .now() + .random(in: 2.2...5.5)) { [weak self] in
            guard let self, self.timer != nil else { return }
            withAnimation(.easeInOut(duration: 0.07)) { self.blink = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.13) {
                withAnimation(.easeInOut(duration: 0.09)) { self.blink = false }
                if Bool.random() && Bool.random() {   // occasional double blink
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                        withAnimation(.easeInOut(duration: 0.07)) { self.blink = true }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                            withAnimation(.easeInOut(duration: 0.09)) { self.blink = false }
                        }
                    }
                }
                self.scheduleBlink()
            }
        }
    }
}

// MARK: - Face

extension Mood {
    var color: Color {
        switch self {
        case .idle, .listening: return Color(red: 0.35, green: 0.85, blue: 1.0)
        case .happy: return Color(red: 0.45, green: 1.0, blue: 0.6)
        case .thinking: return Color(red: 0.75, green: 0.55, blue: 1.0)
        case .sleepy: return Color(white: 0.55)
        case .surprised: return Color(red: 1.0, green: 0.7, blue: 0.3)
        case .love: return Color(red: 1.0, green: 0.45, blue: 0.7)
        case .dizzy: return Color(red: 1.0, green: 0.9, blue: 0.35)
        case .annoyed: return Color(red: 1.0, green: 0.35, blue: 0.3)
        }
    }
}

struct HappyEye: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY), control: CGPoint(x: r.midX, y: r.minY - r.height * 0.6))
        return p
    }
}

// MARK: - Spider-mask look

let spiderRed = Color(red: 0.86, green: 0.07, blue: 0.10)
let spiderDarkRed = Color(red: 0.55, green: 0.02, blue: 0.05)

/// A mask lens: outer corner high, inner corner low (this is the LEFT eye; mirror it for the right).
struct SpiderEye: Shape {
    func path(in r: CGRect) -> Path {
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * r.width, y: r.minY + y * r.height) }
        var p = Path()
        // Teardrop: sharp point at the outer top, round body towards the nose.
        p.move(to: pt(0, 0))
        p.addQuadCurve(to: pt(1, 0.78), control: pt(0.8, 0.02))
        p.addQuadCurve(to: pt(0.55, 1), control: pt(1.02, 1.04))
        p.addQuadCurve(to: pt(0, 0), control: pt(0.12, 0.85))
        p.closeSubpath()
        return p
    }
}

/// Web lines radiating from the top centre, with sagging rings between the spokes.
struct SpiderWeb: Shape {
    var spokes = 11
    var rings = 4
    func path(in r: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: r.midX, y: r.minY - 6)
        let R = hypot(r.width / 2, r.height) + 8
        func dir(_ a: Double) -> CGPoint { CGPoint(x: cos(a), y: sin(a)) }
        let angles = (0..<spokes).map { Double.pi * (0.03 + 0.94 * Double($0) / Double(spokes - 1)) }
        for a in angles {
            let d = dir(a)
            p.move(to: c)
            p.addLine(to: CGPoint(x: c.x + d.x * R, y: c.y + d.y * R))
        }
        for ring in 1...rings {
            let rr = R * CGFloat(ring) / CGFloat(rings) * 0.95
            for i in 0..<(angles.count - 1) {
                let d0 = dir(angles[i]), d1 = dir(angles[i + 1]), dm = dir((angles[i] + angles[i + 1]) / 2)
                p.move(to: CGPoint(x: c.x + d0.x * rr, y: c.y + d0.y * rr))
                p.addQuadCurve(to: CGPoint(x: c.x + d1.x * rr, y: c.y + d1.y * rr),
                               control: CGPoint(x: c.x + dm.x * rr * 0.86, y: c.y + dm.y * rr * 0.86))
            }
        }
        return p
    }
}

/// Little spider emblem (body, head and eight legs).
struct SpiderEmblem: View {
    var color: Color = .black
    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            let cx = w / 2
            var legs = Path()
            for side in [-1.0, 1.0] {
                for (i, dy) in [0.30, 0.42, 0.55, 0.66].enumerated() {
                    let start = CGPoint(x: cx, y: h * dy)
                    let knee = CGPoint(x: cx + side * w * 0.28, y: h * (dy - (i < 2 ? 0.14 : -0.04)))
                    let foot = CGPoint(x: cx + side * w * 0.48, y: h * (i < 2 ? dy - 0.30 : dy + 0.28))
                    legs.move(to: start); legs.addLine(to: knee); legs.addLine(to: foot)
                }
            }
            ctx.stroke(legs, with: .color(color), style: StrokeStyle(lineWidth: max(0.8, w * 0.07), lineCap: .round, lineJoin: .round))
            ctx.fill(Path(ellipseIn: CGRect(x: cx - w * 0.12, y: h * 0.18, width: w * 0.24, height: h * 0.22)), with: .color(color))
            ctx.fill(Path(ellipseIn: CGRect(x: cx - w * 0.15, y: h * 0.38, width: w * 0.30, height: h * 0.46)), with: .color(color))
        }
    }
}

/// Status shown as a tiny spider that glows green / orange / purple.
struct SpiderStatus: View {
    @EnvironmentObject var state: AppState
    @State private var pulse = false
    var body: some View {
        let c: Color = state.isBusy ? .purple : (state.aiReady ? .green : .orange)
        SpiderEmblem(color: .black)
            .frame(width: 13, height: 13)
            .shadow(color: c, radius: pulse ? 3.5 : 1)
            .shadow(color: c.opacity(0.6), radius: 1)
            .onAppear { withAnimation(.easeInOut(duration: 1).repeatForever()) { pulse = true } }
    }
}

/// Red mask background with black web lines.
struct SpiderMaskFill: View {
    var webOpacity: Double = 0.55
    var body: some View {
        ZStack {
            LinearGradient(colors: [spiderRed, spiderDarkRed], startPoint: .top, endPoint: .bottom)
            SpiderWeb().stroke(Color.black.opacity(webOpacity), lineWidth: 0.7)
        }
    }
}

struct FaceView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var eyes = EyeTracker.shared
    var eyeW: CGFloat = 12     // width of one mask lens
    var eyeH: CGFloat = 9
    var spacing: CGFloat = 3
    @State private var spin: CGFloat = 0

    private var outline: CGFloat { max(1.2, eyeW * 0.15) }

    var body: some View {
        let mood = state.mood
        let offset = eyeOffset(mood)
        HStack(spacing: spacing) {
            eye(mood: mood, left: true)
            eye(mood: mood, left: false)
        }
        .offset(offset)
        .shadow(color: mood == .idle ? .black.opacity(0.35) : mood.color.opacity(0.9), radius: mood == .idle ? 1 : 3)
        .animation(.easeOut(duration: 0.12), value: eyes.look)
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: mood)
        .task(id: mood) {
            guard mood == .thinking || mood == .dizzy else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 50_000_000)
                spin += 0.18
            }
        }
        .overlay(alignment: .topTrailing) {
            if mood == .sleepy {
                Text("z").font(.system(size: eyeH * 1.1, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                    .shadow(color: .black, radius: 1)
                    .offset(x: eyeW * 0.9, y: -eyeH * 0.9)
            }
        }
    }

    private func eyeOffset(_ mood: Mood) -> CGSize {
        let maxX: CGFloat = eyeW * 0.25
        let maxY: CGFloat = eyeH * 0.18
        switch mood {
        case .thinking:
            return CGSize(width: cos(spin) * maxX, height: sin(spin) * maxY * 0.5 - maxY)
        case .sleepy:
            return CGSize(width: 0, height: maxY)
        case .dizzy, .annoyed:
            return .zero
        default:
            return CGSize(width: eyes.look.width * maxX, height: eyes.look.height * maxY)
        }
    }

    /// A white mask lens with a thick black rim.
    private func lens(left: Bool, squash: CGFloat = 1, tilt: Double = 0) -> some View {
        ZStack {
            SpiderEye().fill(Color.white)
            SpiderEye().stroke(Color.black, style: StrokeStyle(lineWidth: outline, lineJoin: .round))
        }
        .frame(width: eyeW, height: max(1.5, eyeH * squash))
        .scaleEffect(x: left ? 1 : -1, y: 1)
        .rotationEffect(.degrees(left ? tilt : -tilt))
        .frame(width: eyeW, height: eyeH)
    }

    @ViewBuilder
    private func eye(mood: Mood, left: Bool) -> some View {
        switch mood {
        case .love:
            Image(systemName: "heart.fill").resizable().scaledToFit()
                .foregroundStyle(Color(red: 1, green: 0.85, blue: 0.9))
                .shadow(color: .black, radius: 0.6)
                .frame(width: eyeH * 1.15, height: eyeH * 1.15)
                .scaleEffect(eyes.blink ? 0.8 : 1)
                .frame(width: eyeW, height: eyeH)
        case .dizzy:
            ZStack {
                Capsule().frame(width: eyeH * 1.2, height: max(2, eyeH * 0.26)).rotationEffect(.degrees(45))
                Capsule().frame(width: eyeH * 1.2, height: max(2, eyeH * 0.26)).rotationEffect(.degrees(-45))
            }
            .foregroundStyle(.white)
            .shadow(color: .black, radius: 0.6)
            .rotationEffect(.radians(Double(left ? spin : -spin)))
            .frame(width: eyeW, height: eyeH)
        case .annoyed:
            lens(left: left, squash: 0.45, tilt: 12)
        case .happy:
            ZStack {
                HappyEye().stroke(Color.black, style: StrokeStyle(lineWidth: outline + max(2, eyeH * 0.3), lineCap: .round))
                HappyEye().stroke(Color.white, style: StrokeStyle(lineWidth: max(2, eyeH * 0.3), lineCap: .round))
            }
            .frame(width: eyeW * 0.85, height: eyeH * 0.45)
            .frame(width: eyeW, height: eyeH)
        case .sleepy:
            lens(left: left, squash: 0.18)
        case .surprised:
            lens(left: left, squash: eyes.blink ? 0.15 : 1.25, tilt: -6)
        default:
            lens(left: left, squash: eyes.blink ? 0.12 : 1)
        }
    }
}

// MARK: - Root notch view: Spider-Man hanging from a web thread under the notch

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct NotchRootView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        let g = state.geo
        ZStack(alignment: .top) {
            HangingSpidey()
            if case .peek(let text) = state.mode {
                SpeechBubble(text: text)
                    .offset(x: NotchGeo.figure.width / 2 + 8 + NotchGeo.bubbleWidth / 2,
                            y: g.menuBarHeight + NotchGeo.thread + 6)
                    .transition(.scale(scale: 0.3, anchor: .leading).combined(with: .opacity))
                    .onTapGesture { state.expand() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.spring(response: 0.4, dampingFraction: 0.7), value: state.mode)
        .onExitCommand { state.collapse() }
    }
}

/// Comic-style speech bubble with a tail pointing at Spider-Man.
struct SpeechBubble: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
            .foregroundStyle(.black)
            .lineLimit(3)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 11).padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white)
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(.black, lineWidth: 1.6))
            )
            .overlay(alignment: .topLeading) {
                BubbleTail().fill(.white)
                    .overlay(BubbleTail().stroke(.black, lineWidth: 1.6))
                    .overlay(alignment: .trailing) { Rectangle().fill(.white).frame(width: 2.5, height: 8).offset(x: 1.5) }
                    .frame(width: 10, height: 10).offset(x: -9, y: 12)
            }
            .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
            .frame(width: NotchGeo.bubbleWidth, alignment: .leading)
            .contentShape(Rectangle())
    }
}

struct BubbleTail: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX, y: r.midY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        return p
    }
}

/// Little chibi Spider-Man: big masked head (with the live eyes), red & blue suit.
struct SpideyFigure: View {
    @EnvironmentObject var state: AppState
    var webShot: CGFloat = 0     // 0…1 progress of a web blob flying from his left hand

    var body: some View {
        let s = NotchGeo.figure
        let status: Color = state.isBusy ? .purple : (state.aiReady ? .green : .orange)
        ZStack(alignment: .top) {
            Canvas { ctx, _ in
                let blue = Color(red: 0.12, green: 0.30, blue: 0.80)
                func limb(_ a: CGPoint, _ b: CGPoint, _ c: Color, _ w: CGFloat) {
                    var p = Path(); p.move(to: a); p.addLine(to: b)
                    ctx.stroke(p, with: .color(.black), style: StrokeStyle(lineWidth: w + 2, lineCap: .round))
                    ctx.stroke(p, with: .color(c), style: StrokeStyle(lineWidth: w, lineCap: .round))
                }
                // legs (blue) with red boots
                limb(CGPoint(x: 19, y: 50), CGPoint(x: 15, y: 61), blue, 7)
                limb(CGPoint(x: 27, y: 50), CGPoint(x: 32, y: 60), blue, 7)
                limb(CGPoint(x: 15, y: 61), CGPoint(x: 14, y: 65), spiderRed, 7)
                limb(CGPoint(x: 32, y: 60), CGPoint(x: 34, y: 64), spiderRed, 7)
                // arms: left stretched out (web shooter), right raised
                limb(CGPoint(x: 16, y: 40), CGPoint(x: 5, y: 45), spiderRed, 5.5)
                limb(CGPoint(x: 30, y: 40), CGPoint(x: 41, y: 6), spiderRed, 5.5)
                // torso
                let torso = Path(roundedRect: CGRect(x: 14, y: 33, width: 18, height: 20), cornerRadius: 7)
                ctx.fill(torso, with: .color(.black))
                ctx.fill(Path(roundedRect: CGRect(x: 15, y: 34, width: 16, height: 18), cornerRadius: 6), with: .color(blue))
                ctx.fill(Path(roundedRect: CGRect(x: 17, y: 34, width: 12, height: 12), cornerRadius: 4), with: .color(spiderRed))
            }
            .frame(width: s.width, height: s.height)

            // chest spider: glows with the AI status
            SpiderEmblem(color: .black)
                .frame(width: 7, height: 7)
                .shadow(color: status, radius: 2)
                .offset(y: 36)

            // head
            ZStack {
                SpiderMaskFill(webOpacity: 0.6)
                Circle().stroke(Color.black, lineWidth: 1.4)
                FaceView(eyeW: 13, eyeH: 10, spacing: 1).offset(y: 2)
            }
            .frame(width: 34, height: 34)
            .clipShape(Circle())
            .overlay(Circle().stroke(Color.black, lineWidth: 1.4))
            .offset(y: 1)

            // hand gripping the web, with the loose end of the web dangling
            Canvas { ctx, _ in
                var tailPath = Path()
                tailPath.move(to: CGPoint(x: 41, y: 6))
                tailPath.addQuadCurve(to: CGPoint(x: 45, y: 24), control: CGPoint(x: 47, y: 12))
                ctx.stroke(tailPath, with: .color(.black.opacity(0.6)), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                ctx.stroke(tailPath, with: .color(.white), style: StrokeStyle(lineWidth: 1.1, lineCap: .round))
                let hand = Path(ellipseIn: CGRect(x: 37.5, y: 1.5, width: 7, height: 7))
                ctx.fill(hand, with: .color(spiderRed))
                ctx.stroke(hand, with: .color(.black), lineWidth: 1.1)
            }
            .frame(width: s.width, height: s.height)
            .allowsHitTesting(false)

            // web blob
            if webShot > 0 {
                Image(systemName: "asterisk")
                    .font(.system(size: 9 + 8 * webShot, weight: .bold))
                    .foregroundStyle(.white)
                    .shadow(color: .black, radius: 0.5)
                    .offset(x: -20 - 110 * webShot, y: 40 + 10 * webShot)
                    .opacity(Double(1 - webShot))
            }
        }
        .frame(width: s.width, height: s.height, alignment: .top)
    }
}

enum Stunt: CaseIterable { case swing, bungee, flip, twirl, climb, webShoot, upsideDown }

struct HangingSpidey: View {
    @EnvironmentObject var state: AppState
    @State private var swing: Double = 0      // stunt pendulum, degrees
    @State private var sway = false           // gentle idle sway
    @State private var drop: CGFloat = 0      // extra (or less) thread
    @State private var flip: Double = 0
    @State private var twirl: Double = 0
    @State private var webShot: CGFloat = 0
    @State private var upside = false         // hanging upside-down by his feet
    @State private var hovering = false
    @State private var performing = false
    @State private var rub: [(Date, CGFloat)] = []
    @State private var lastPet = Date.distantPast

    var body: some View {
        let g = state.geo
        let thread = max(0, g.menuBarHeight + NotchGeo.thread + drop + state.stretch)
        VStack(spacing: 0) {
            Rectangle()
                .fill(LinearGradient(colors: [.white.opacity(0.5), .white.opacity(0.95)], startPoint: .top, endPoint: .bottom))
                .frame(width: 1.3, height: thread)
                .shadow(color: .black.opacity(0.5), radius: 0.6)
            SpideyFigure(webShot: webShot)
                .rotation3DEffect(.degrees(twirl), axis: (x: 0, y: 1, z: 0))
                .rotationEffect(.degrees(flip + (upside ? 180 : 0)))
                // Upright, the web goes to his raised hand; upside-down, to his feet.
                .offset(x: upside ? 0 : NotchGeo.centre - NotchGeo.hand)
                .scaleEffect(hovering ? 1.12 : 1, anchor: .top)
                .contentShape(Rectangle())
                .onTapGesture {
                    perform(.flip)
                    state.toggleChat()
                }
                .gesture(pullDown)
                .onHover { h in withAnimation(.spring(response: 0.3)) { hovering = h } }
                .onContinuousHover { phase in petting(phase) }
                .contextMenu { QuickMenu() }
                .help("Click: chat & actions · Right-click: quick actions · Pull down to open")
        }
        .rotationEffect(.degrees(sway ? 3.5 : -3.5), anchor: .top)
        .animation(.easeInOut(duration: 2.3).repeatForever(autoreverses: true), value: sway)
        .rotationEffect(.degrees(swing), anchor: .top)
        .onAppear { sway = true }
        .onChange(of: drop) { _, d in state.hangDrop = max(0, d) }
        // Random stunts every so often.
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(Double.random(in: 9...18) * 1_000_000_000))
                guard state.isEnabled, !state.isDragging, state.mood != .sleepy, state.pending == nil else { continue }
                perform(([.upsideDown] + Stunt.allCases).randomElement()!)   // upside-down a bit more often
            }
        }
        // Stunts that match his mood.
        .onChange(of: state.mood) { _, m in
            switch m {
            case .happy: perform(Bool.random() ? .flip : .webShoot)
            case .love: perform(.twirl)
            case .dizzy: wildSwing()
            case .surprised: perform(.bungee)
            case .annoyed: shake()
            default: break
            }
        }
    }

    // MARK: Gestures

    /// Pull Spider-Man down: the web stretches; pull far enough to open the chat.
    private var pullDown: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { v in
                if !state.isDragging { state.isDragging = true; state.mood = .surprised }
                state.stretch = 90 * (1 - exp(-max(0, v.translation.height) / 90))
            }
            .onEnded { v in
                if v.translation.height > 45 {
                    state.stretch = 0; state.isDragging = false; state.mood = .idle
                    state.expand()
                } else {
                    withAnimation(.interpolatingSpring(stiffness: 220, damping: 6)) { state.stretch = 0 }
                    state.flash(.happy, seconds: 1.2)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { state.isDragging = false }
                }
            }
    }

    private func petting(_ phase: HoverPhase) {
        switch phase {
        case .active(let p):
            let now = Date()
            rub.append((now, p.x))
            rub.removeAll { now.timeIntervalSince($0.0) > 1.3 }
            if Reversals.count(rub.map(\.1), threshold: 8) >= 4, now.timeIntervalSince(lastPet) > 2 {
                rub.removeAll(); lastPet = now
                state.pet()
            }
        case .ended: rub.removeAll()
        }
    }

    // MARK: Stunts

    private func sequence(_ steps: [(Double, () -> Void)]) {
        guard !performing else { return }
        performing = true
        Task { @MainActor in
            for (duration, step) in steps {
                step()
                try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            }
            performing = false
        }
    }

    private func swingThrough(_ angles: [Double], _ t: Double) {
        sequence(angles.map { a in (t, { withAnimation(.easeInOut(duration: t)) { swing = a } }) })
    }

    private func wildSwing() { swingThrough([34, -32, 28, -24, 16, -8, 0], 0.28) }
    private func shake() { swingThrough([-7, 7, -7, 7, -4, 0], 0.07) }

    private func perform(_ s: Stunt) {
        switch s {
        case .swing:
            swingThrough([24, -20, 15, -10, 5, 0], 0.45)
        case .bungee:
            sequence([
                (0.35, { withAnimation(.easeIn(duration: 0.35)) { drop = 52 } }),
                (1.2, { withAnimation(.interpolatingSpring(stiffness: 110, damping: 5)) { drop = 0 } }),
            ])
        case .flip:
            sequence([(0.75, { withAnimation(.easeInOut(duration: 0.7)) { flip += 360 } })])
        case .twirl:
            sequence([(1.1, { withAnimation(.easeInOut(duration: 1.0)) { twirl += 360 } })])
        case .climb:   // zip up into the notch, peek-a-boo, drop back down
            sequence([
                (0.9, { withAnimation(.easeInOut(duration: 0.8)) { drop = -(NotchGeo.thread + 40) } }),
                (1.4, {}),
                (1.0, { withAnimation(.interpolatingSpring(stiffness: 140, damping: 7)) { drop = 0 } }),
            ])
        case .upsideDown:   // flip upside-down, slowly lower on the web, hang and look around, climb back
            sequence([
                (0.7, { withAnimation(.spring(response: 0.6, dampingFraction: 0.65)) { upside = true } }),
                (3.6, { withAnimation(.easeInOut(duration: 3.6)) { drop = 50 } }),
                (3.2, {}),
                (1.6, { withAnimation(.easeInOut(duration: 1.6)) { drop = 0 } }),
                (0.7, { withAnimation(.spring(response: 0.6, dampingFraction: 0.65)) { upside = false } }),
            ])
        case .webShoot:
            sequence([
                (0.6, { webShot = 0.01; withAnimation(.easeOut(duration: 0.6)) { webShot = 1 } }),
                (0.05, { webShot = 0 }),
            ])
        }
    }
}

struct StatusDot: View {
    @EnvironmentObject var state: AppState
    @State private var pulse = false
    var body: some View {
        let c: Color = state.isBusy ? .purple : (state.aiReady ? .green : .orange)
        Circle().fill(c).frame(width: 6, height: 6)
            .shadow(color: c, radius: pulse ? 4 : 1)
            .onAppear { withAnimation(.easeInOut(duration: 1).repeatForever()) { pulse = true } }
    }
}

/// Right-click menu on the notch.
struct QuickMenu: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        Button("💬  Open Chat") { state.expand() }
        Divider()
        Button("⏯  Play / Pause") { QuickActions.media("playpause") }
        Button("⏭  Next Track") { QuickActions.media("next") }
        Button("⏮  Previous Track") { QuickActions.media("previous") }
        Divider()
        Button("🔋  Battery") { QuickActions.battery() }
        Button("🌓  Toggle Dark Mode") { QuickActions.darkMode() }
        Button("📸  Screenshot") { QuickActions.screenshot() }
        Divider()
        Toggle("✋  Hand Gestures (Camera)", isOn: $state.handGestures)
        Toggle("🔈  Speak Replies", isOn: $state.speakReplies)
        Divider()
        Button("⏻  Turn Off Buddy") { state.isEnabled = false }
    }
}

/// Simple wrapping layout for suggestion chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 400
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > maxW, x > 0 { x = 0; y += rowH + spacing; rowH = 0 }
            x += s.width + spacing; rowH = max(rowH, s.height)
        }
        return CGSize(width: maxW, height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing; rowH = max(rowH, s.height)
        }
    }
}
