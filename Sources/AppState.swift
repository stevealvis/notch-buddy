import SwiftUI
import AppKit
import AVFoundation

enum Mood: Equatable { case idle, happy, thinking, sleepy, surprised, listening, love, dizzy, annoyed }

enum NotchMode: Equatable { case collapsed, peek(String), expanded }

struct ChatMessage: Identifiable, Equatable {
    enum Role { case user, assistant, tool, error }
    let id = UUID()
    let role: Role
    var text: String
}

struct PendingConfirmation: Identifiable {
    let id = UUID()
    let title: String
    let detail: String
    let resolve: (Bool) -> Void
}

/// Screen geometry for the notch area.
struct NotchGeo: Equatable {
    var screenFrame: CGRect = .zero
    var menuBarHeight: CGFloat = 24
    var hasNotch = false
    var notchWidth: CGFloat = 0

    // Spider-Man hanging on a web thread below the notch.
    static let thread: CGFloat = 20              // visible web below the menu bar
    static let figure = CGSize(width: 46, height: 68)
    static let bungee: CGFloat = 56              // room for drops / bounces
    static let bubbleWidth: CGFloat = 250
    static let centre: CGFloat = 23              // x of the figure's middle
    static let hand: CGFloat = 41                // x of the hand that holds the web

    var hangHeight: CGFloat { menuBarHeight + NotchGeo.thread + NotchGeo.figure.height + NotchGeo.bungee }
    var collapsed: CGSize { CGSize(width: 230, height: hangHeight) }
    var peek: CGSize { CGSize(width: (NotchGeo.figure.width / 2 + 12 + NotchGeo.bubbleWidth) * 2 + 10, height: hangHeight) }
    var expanded: CGSize { CGSize(width: 470, height: 580) }
}

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    // Master switch: when false, the whole companion is off.
    @Published var isEnabled: Bool {
        didSet {
            guard oldValue != isEnabled else { return }
            UserDefaults.standard.set(isEnabled, forKey: "enabled")
            onEnabledChange?(isEnabled)
        }
    }
    @Published var speakReplies: Bool {
        didSet { UserDefaults.standard.set(speakReplies, forKey: "speak") }
    }
    @Published var model: String {
        didSet { UserDefaults.standard.set(model, forKey: "model") }
    }

    @Published var chatModel: String {
        didSet { UserDefaults.standard.set(chatModel, forKey: "chatModel") }
    }
    @Published var voiceID: String {
        didSet { UserDefaults.standard.set(voiceID, forKey: "voiceID") }
    }
    // Chat panel preferences
    @Published var chatPinned: Bool { didSet { UserDefaults.standard.set(chatPinned, forKey: "pinned") } }
    @Published var appearance: String { didSet { UserDefaults.standard.set(appearance, forKey: "appearance") } }   // light / dark / auto
    @Published var glassOpacity: Double { didSet { UserDefaults.standard.set(glassOpacity, forKey: "glass") } }
    @Published var fadeWhenIdle: Bool { didSet { UserDefaults.standard.set(fadeWhenIdle, forKey: "fade") } }
    @Published var focusTick = 0
    @Published var chatHovering = false

    @Published var handGestures: Bool {
        didSet { UserDefaults.standard.set(handGestures, forKey: "hands") }
    }

    @Published var mode: NotchMode = .collapsed
    @Published var reaction: String?          // short text shown in the chat header
    @Published var stretch: CGFloat = 0       // rubber-band pull on the notch
    @Published var isDragging = false
    @Published var hangDrop: CGFloat = 0      // how far Spider-Man has lowered himself on the web
    @Published var mood: Mood = .idle
    @Published var messages: [ChatMessage] = []
    @Published var isBusy = false
    @Published var aiReady = false
    @Published var status = "Starting…"
    @Published var pending: PendingConfirmation?
    @Published var geo = NotchGeo()

    var onEnabledChange: ((Bool) -> Void)?
    var dockChat: ((Bool) -> Void)?
    weak var agent: Agent?

    private var peekTask: Task<Void, Never>?
    private var moodTask: Task<Void, Never>?
    private let synth = AVSpeechSynthesizer()

    private init() {
        let d = UserDefaults.standard
        isEnabled = d.object(forKey: "enabled") as? Bool ?? true
        speakReplies = d.object(forKey: "speak") as? Bool ?? false
        model = d.string(forKey: "model") ?? "qwen2.5:3b"
        handGestures = d.object(forKey: "hands") as? Bool ?? false
        chatPinned = d.object(forKey: "pinned") as? Bool ?? true
        appearance = d.string(forKey: "appearance") ?? "light"
        glassOpacity = d.object(forKey: "glass") as? Double ?? 0.55
        fadeWhenIdle = d.object(forKey: "fade") as? Bool ?? true
        chatModel = d.string(forKey: "chatModel") ?? "llama3.2:3b"
        voiceID = d.string(forKey: "voiceID") ?? ""
    }

    // MARK: Gesture reactions

    private var reactionTask: Task<Void, Never>?
    private var pokeCount = 0
    private var lastPoke = Date.distantPast

    /// A quick emotional reaction: header text when chat is open, a peek otherwise.
    func react(_ text: String, mood m: Mood, seconds: Double = 2.5) {
        guard isEnabled else { return }
        flash(m, seconds: seconds)
        if isExpanded {
            reaction = text
            reactionTask?.cancel()
            reactionTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.reaction = nil
            }
        } else if !isDragging {
            peek(text, seconds: seconds + 1)
        }
    }

    func pet() {
        react(["Purrr… 🥰", "Hehe, that's nice ♥", "More pets please!", "I like you too 💕", "✨ happy buddy ✨"].randomElement()!, mood: .love)
    }

    func shaken() {
        if mood == .sleepy {
            react("Whoa! I'm awake, I'm awake! 😳", mood: .surprised)
        } else {
            react(["Wheee! 😵‍💫", "Stop shaking, I'm dizzy!", "@_@ the world is spinning", "Earthquake?! 🌋"].randomElement()!, mood: .dizzy, seconds: 2)
        }
    }

    func poke() {
        pokeCount = Date().timeIntervalSince(lastPoke) < 3 ? pokeCount + 1 : 1
        lastPoke = Date()
        switch pokeCount {
        case 1: react("Hey! 👀", mood: .surprised, seconds: 1.5)
        case 2...3: react("Hehe, that tickles!", mood: .happy, seconds: 1.5)
        case 4...5: react("Stop poking me 😤", mood: .annoyed)
        case 6...7: react("I'm warning you… 😠", mood: .annoyed)
        default: react("Fine. I'm ignoring you now. 😑", mood: .sleepy, seconds: 3)
        }
    }

    var isExpanded: Bool { mode == .expanded }

    func expand() {
        guard isEnabled else { return }
        mode = .expanded
        focusTick += 1
    }

    func collapse() {
        guard pending == nil else { return }
        mode = .collapsed
    }

    func toggleChat() {
        guard isEnabled else { return }
        if isExpanded { collapse() } else { expand() }
    }

    /// Briefly drops a little message out of the notch.
    func peek(_ text: String, seconds: Double = 6) {
        guard isEnabled else { return }
        if isExpanded {
            messages.append(ChatMessage(role: .assistant, text: text))
            return
        }
        mode = .peek(text)
        peekTask?.cancel()
        peekTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            if case .peek = self.mode { self.mode = .collapsed }
        }
    }

    /// Shows a mood for a while, then returns to idle.
    func flash(_ m: Mood, seconds: Double = 2.5) {
        mood = m
        moodTask?.cancel()
        moodTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            if self.mood == m { self.mood = .idle }
        }
    }

    /// Asks the user to approve a risky action. Opens the chat if needed.
    func confirm(title: String, detail: String) async -> Bool {
        mode = .expanded
        mood = .surprised
        return await withCheckedContinuation { cont in
            pending = PendingConfirmation(title: title, detail: detail) { [weak self] ok in
                self?.pending = nil
                self?.mood = .thinking
                cont.resume(returning: ok)
            }
        }
    }

    // MARK: Voice (a girl's voice that speaks Hindi and English)

    /// Female Hindi / Indian-English voices installed on this Mac, Hindi first, best quality first.
    static func girlVoices() -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { ["hi-IN", "en-IN"].contains($0.language) && ($0.gender == .female || $0.name.contains("Lekha")) }
            .sorted {
                if ($0.language == "hi-IN") != ($1.language == "hi-IN") { return $0.language == "hi-IN" }
                return $0.quality.rawValue > $1.quality.rawValue
            }
    }

    var voice: AVSpeechSynthesisVoice? {
        if !voiceID.isEmpty, let v = AVSpeechSynthesisVoice(identifier: voiceID) { return v }
        return AppState.girlVoices().first ?? AVSpeechSynthesisVoice(language: "hi-IN")
    }

    /// Removes emoji / markdown so the voice doesn't read them out.
    static func speakable(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for u in text.unicodeScalars {
            let p = u.properties
            if p.isEmojiPresentation || (p.isEmoji && u.value > 0xFF && u.value != 0x200D) || u.value == 0xFE0F { continue }
            if "*`#_~>|".unicodeScalars.contains(u) { continue }
            out.append(u)
        }
        return String(out).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func speak(_ text: String, force: Bool = false) {
        guard (speakReplies || force), isEnabled else { return }
        synth.stopSpeaking(at: .immediate)
        let u = AVSpeechUtterance(string: AppState.speakable(text))
        u.voice = voice
        u.rate = AVSpeechUtteranceDefaultSpeechRate * 0.98
        u.pitchMultiplier = 1.08
        synth.speak(u)
    }

    func stopSpeaking() { synth.stopSpeaking(at: .immediate) }
}
