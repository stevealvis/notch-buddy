import Foundation
import AppKit

/// Talks to a local Ollama server (free, private, runs on the M1).
///
/// Pipeline for each message:
///  1. Detect the language in code (English / Hindi / Hinglish).
///  2. Route: is this an ACTION on the Mac or just CHAT? (keywords first, then a tiny LLM call)
///  3. ACTION → the action model (Qwen, good at tool calling) runs the tools.
///  4. The chat model (Llama 3.2, good at Hindi) writes the spoken reply as a girl, in the user's language.
@MainActor
final class Agent {
    enum Lang { case english, hindi }

    let state: AppState
    let tools: Tools
    private var chat: [[String: Any]] = []          // plain text turns: user / assistant
    private var serveProcess: Process?
    private var readyTask: Task<Bool, Never>?
    private var currentTask: Task<Void, Never>?
    private let base = URL(string: "http://127.0.0.1:11434")!

    init(state: AppState) {
        self.state = state
        self.tools = Tools(state: state)
    }

    // MARK: - Lifecycle

    static func ollamaBinary() -> String? {
        let candidates = [
            "/opt/homebrew/bin/ollama",
            "/opt/homebrew/opt/ollama/bin/ollama",
            "/usr/local/bin/ollama",
            "/Applications/Ollama.app/Contents/Resources/ollama",
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Makes sure the Ollama server is running and both models are downloaded.
    @discardableResult
    func ensureReady() async -> Bool {
        if state.aiReady { return true }
        if let t = readyTask { return await t.value }
        let t = Task { await self.prepare() }
        readyTask = t
        let ok = await t.value
        readyTask = nil
        return ok
    }

    private func prepare() async -> Bool {
        state.status = "Waking up my brain…"
        if !(await ping()) {
            guard let bin = Agent.ollamaBinary() else {
                state.status = "Ollama missing — run: brew install ollama"
                return false
            }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: bin)
            p.arguments = ["serve"]
            var env = ProcessInfo.processInfo.environment
            env["OLLAMA_FLASH_ATTENTION"] = "1"
            env["OLLAMA_MAX_LOADED_MODELS"] = "2"
            p.environment = env
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do { try p.run(); serveProcess = p } catch {
                state.status = "Couldn't start Ollama: \(error.localizedDescription)"
                return false
            }
            for _ in 0..<40 {
                try? await Task.sleep(nanoseconds: 300_000_000)
                if await ping() { break }
            }
        }
        guard await ping() else {
            state.status = "AI server not responding"
            return false
        }
        for m in Set([state.model, state.chatModel]) where !(await hasModel(m)) {
            guard await pull(m) else { return false }
        }
        state.aiReady = true
        state.status = "Ready · local & free · हिंदी + English"
        return true
    }

    /// Frees RAM: unloads the models and stops the server if we started it.
    func shutdown(stopServer: Bool = true) {
        currentTask?.cancel()
        tools.cancelAll()
        state.aiReady = false
        state.isBusy = false
        state.status = "Off"
        let proc = stopServer ? serveProcess : nil
        if stopServer { serveProcess = nil }
        let group = DispatchGroup()
        for m in Set([state.model, state.chatModel]) {
            var req = URLRequest(url: base.appendingPathComponent("api/generate"))
            req.httpMethod = "POST"
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["model": m, "keep_alive": 0])
            req.timeoutInterval = 3
            group.enter()
            URLSession.shared.dataTask(with: req) { _, _, _ in group.leave() }.resume()
        }
        group.notify(queue: .main) { proc?.terminate() }
    }

    func terminateServerNow() {
        serveProcess?.terminate()
        serveProcess = nil
    }

    func modelChanged() {
        state.aiReady = false
        Task { await ensureReady() }
    }

    func clear() {
        currentTask?.cancel()
        chat.removeAll()
        state.messages.removeAll()
        state.isBusy = false
        state.mood = .idle
    }

    // MARK: - Chat

    func send(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !state.isBusy else { return }
        state.messages.append(ChatMessage(role: .user, text: text))
        state.stopSpeaking()
        currentTask = Task { await self.run(text) }
    }

    func stop() {
        currentTask?.cancel()
        state.isBusy = false
        state.mood = .idle
        state.stopSpeaking()
    }

    private func run(_ text: String) async {
        state.isBusy = true
        state.mood = .thinking
        defer { state.isBusy = false }

        guard await ensureReady() else {
            fail("My brain isn't available yet: \(state.status)")
            return
        }
        let lang = Agent.detectLanguage(text)

        do {
            var reply: String?
            if await isAction(text), let done = try await runActions(text) {
                if Task.isCancelled { return }
                // English: the action model's own summary is fine. Hindi: let the chat model say it properly.
                if lang == .english, let s = done.reply, !s.isEmpty { reply = s }
                else { reply = try await talk(text, lang: lang, actions: done.summary) }
            } else {
                reply = try await talk(text, lang: lang, actions: nil)
            }
            if Task.isCancelled { return }
            let final = (reply?.isEmpty == false ? reply! : (lang == .hindi ? "हो गया!" : "Done!"))
            chat.append(["role": "user", "content": text])
            chat.append(["role": "assistant", "content": final])
            if chat.count > 16 { chat.removeFirst(chat.count - 16) }
            state.messages.append(ChatMessage(role: .assistant, text: final))
            state.flash(.happy)
            state.speak(final)
            if !state.isExpanded { state.peek(final, seconds: 8) }
        } catch {
            if !Task.isCancelled { fail("I couldn't reach my brain (\(error.localizedDescription)).") }
        }
    }

    private func fail(_ text: String) {
        state.messages.append(ChatMessage(role: .error, text: text))
        state.flash(.surprised, seconds: 3)
    }

    // MARK: - Language

    private static let hinglishWords: Set<String> = [
        "hai", "hain", "ho", "hoon", "hu", "kya", "kyu", "kyun", "kaise", "kaisa", "kaisi", "kab", "kahan", "kaun", "kitna", "kitni",
        "mujhe", "mera", "meri", "mere", "tum", "tumhara", "tumhari", "aap", "aapka", "apna", "hum", "humko",
        "karo", "kar", "karna", "karti", "karta", "kardo", "dijiye", "do", "dena", "batao", "bata", "bolo", "sunao", "suna",
        "chalao", "khol", "kholo", "band", "dhundho", "yaad", "dilana", "nahi", "nahin", "haan", "han", "acha", "accha", "achha",
        "theek", "thik", "yaar", "bhai", "kuch", "sab", "abhi", "aaj", "kal", "ek", "aur", "lekin", "bahut", "bohot", "thoda",
        "ka", "ki", "ke", "ko", "se", "mein", "par", "wala", "wali", "tha", "thi", "raha", "rahi", "gaya", "gayi", "sakti", "sakta",
        "chahiye", "paani", "gaana", "gana", "awaaz", "mausam", "namaste", "shukriya", "dhanyavad", "matlab", "samjhao",
    ]
    private static let englishOverlap: Set<String> = ["do", "to", "me", "the", "a", "is", "par", "band", "ho", "hu"]

    static func detectLanguage(_ s: String) -> Lang {
        if s.unicodeScalars.contains(where: { (0x0900...0x097F).contains($0.value) }) { return .hindi }
        let words = s.lowercased().split { !$0.isLetter }.map(String.init)
        guard !words.isEmpty else { return .english }
        let strong = words.filter { hinglishWords.contains($0) && !englishOverlap.contains($0) }.count
        let weak = words.filter { hinglishWords.contains($0) && englishOverlap.contains($0) }.count
        let score = Double(strong) + Double(weak) * 0.3
        return (strong >= 2 || (strong >= 1 && words.count <= 3) || score / Double(words.count) >= 0.3) ? .hindi : .english
    }

    // MARK: - Routing

    private static let actionKeywords = [
        "open", "launch", "quit", "close ", "search", "google", "youtube", "play", "pause", "next song", "next track", "previous",
        "volume", "mute", "dark mode", "light mode", "screenshot", "remind", "timer", "alarm", "note", "battery", "disk", "storage",
        "weather", "clipboard", "copy ", "run ", "command", "terminal", "find ", "downloads", "desktop", "spotify", "safari", "chrome",
        "sleep display", "khol", "chalao", "chala do", "band kar", "dhundh", "yaad dila", "awaaz", "aawaz", "gaana", "gana", "mausam",
        "खोल", "चला", "बंद", "याद", "मौसम", "बैटरी", "आवाज़", "आवाज", "गाना", "स्क्रीनशॉट", "ढूंढ",
    ]

    private func isAction(_ text: String) async -> Bool {
        let t = text.lowercased()
        if Agent.actionKeywords.contains(where: { t.contains($0) }) { return true }
        let sys = """
        Classify the user's message to a Mac assistant. Reply with exactly one word:
        ACTION - the user wants something done on the computer: open/close an app or website, search the web, play/pause/next music, change volume or dark mode, find or open files, take a screenshot, set a reminder or timer, save a note, check battery/disk/weather, copy to clipboard, run a command.
        CHAT - anything else: questions, facts, jokes, advice, conversation, greetings, explanations, math.
        The message may be English, Hindi or Hinglish.
        """
        let body: [String: Any] = [
            "model": state.chatModel, "stream": false, "keep_alive": "20m",
            "options": ["temperature": 0, "num_predict": 4],
            "messages": [["role": "system", "content": sys], ["role": "user", "content": text]],
        ]
        guard let json = try? await post("api/chat", body, timeout: 60),
              let answer = (json["message"] as? [String: Any])?["content"] as? String else { return false }
        return !answer.uppercased().contains("CHAT")
    }

    // MARK: - Actions (tool calling)

    struct ActionResult { let summary: String; let reply: String? }

    /// Runs the tool loop. Returns nil if the model decided no tool was needed.
    private func runActions(_ text: String) async throws -> ActionResult? {
        var msgs: [[String: Any]] = [["role": "system", "content": agentPrompt()]]
        msgs += chat.suffix(4)
        msgs.append(["role": "user", "content": text])
        var results: [String] = []

        for _ in 0..<6 {
            try Task.checkCancellation()
            let body: [String: Any] = [
                "model": state.model, "messages": msgs, "tools": Tools.schema,
                "stream": false, "keep_alive": "20m",
                "options": ["temperature": 0.2, "num_ctx": 4096],
            ]
            let json = try await post("api/chat", body, timeout: 240)
            if let err = json["error"] as? String { throw NSError(domain: "Ollama", code: 1, userInfo: [NSLocalizedDescriptionKey: err]) }
            guard let message = json["message"] as? [String: Any] else { break }
            let content = (message["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let calls = message["tool_calls"] as? [[String: Any]] ?? []
            if calls.isEmpty {
                return results.isEmpty ? nil : ActionResult(summary: results.joined(separator: "\n"), reply: content)
            }
            msgs.append(message)
            for call in calls {
                guard let fn = call["function"] as? [String: Any], let name = fn["name"] as? String else { continue }
                var args = fn["arguments"] as? [String: Any] ?? [:]
                if args.isEmpty, let s = fn["arguments"] as? String, let d = s.data(using: .utf8),
                   let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { args = o }
                state.messages.append(ChatMessage(role: .tool, text: Tools.describe(name, args)))
                let result = await tools.run(name, args)
                try Task.checkCancellation()
                results.append("\(Tools.describe(name, args)) → \(result.prefix(600))")
                msgs.append(["role": "tool", "content": result, "tool_name": name])
            }
        }
        return results.isEmpty ? nil : ActionResult(summary: results.joined(separator: "\n"), reply: nil)
    }

    // MARK: - Talking (persona + language)

    private func talk(_ text: String, lang: Lang, actions: String?) async throws -> String {
        var sys = personaPrompt()
        if let actions {
            sys += """


            You just performed these actions on the user's Mac. Results:
            \(actions.prefix(1500))
            Tell the user briefly what happened (or what went wrong). Do not invent anything beyond these results.
            """
        }
        sys += lang == .hindi
            ? "\n\nFor this message: Reply in Hindi only, in Devanagari script (हिंदी), as a girl (feminine verb forms)."
            : "\n\nFor this message: Reply in English only."
        let body: [String: Any] = [
            "model": state.chatModel,
            "messages": [["role": "system", "content": sys]] + chat.suffix(10) + [["role": "user", "content": text]],
            "stream": false, "keep_alive": "20m",
            "options": ["temperature": 0.5, "num_ctx": 4096],
        ]
        let json = try await post("api/chat", body, timeout: 240)
        if let err = json["error"] as? String { throw NSError(domain: "Ollama", code: 1, userInfo: [NSLocalizedDescriptionKey: err]) }
        return ((json["message"] as? [String: Any])?["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func now() -> String {
        let f = DateFormatter()
        f.dateFormat = "EEEE, d MMMM yyyy, h:mm a"
        return f.string(from: Date())
    }

    private func personaPrompt() -> String {
        """
        You are Buddy, a cheerful, warm and witty girl who lives in the notch of the user's MacBook as their AI companion.
        LANGUAGE — the most important rule:
        - If the user's message is in English, reply ONLY in English.
        - If the user's message is in Hindi or Hinglish (Hindi in English letters), reply ONLY in Hindi using Devanagari script (हिंदी), never in Roman letters.
        - When speaking Hindi you are a girl, so use feminine verb forms: "मैं ठीक हूँ", "मैं कर सकती हूँ", "मैं बताती हूँ".
        Keep replies short and natural: 1-3 sentences, simple everyday words, no emojis, no markdown (your replies are read aloud).
        You can also control the Mac (open apps, music, volume, reminders, notes, files, screenshots, weather and more).
        Current date/time: \(now()).
        """
    }

    private func agentPrompt() -> String {
        """
        You control the user's Mac (Apple M1, macOS) with tools. The user may write in English, Hindi or Hinglish.
        Call the right tool(s) for what the user asks. Never make up tool results. Use run_shell only when no other tool fits.
        After the tools run, reply with one short English sentence saying what you did.
        Current date/time: \(now()). Home folder: \(NSHomeDirectory()).
        """
    }

    // MARK: - HTTP

    private func ping() async -> Bool {
        var req = URLRequest(url: base.appendingPathComponent("api/version"))
        req.timeoutInterval = 1.5
        guard let (_, resp) = try? await URLSession.shared.data(for: req) else { return false }
        return (resp as? HTTPURLResponse)?.statusCode == 200
    }

    private func hasModel(_ name: String) async -> Bool {
        guard let (data, _) = try? await URLSession.shared.data(from: base.appendingPathComponent("api/tags")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = json["models"] as? [[String: Any]] else { return false }
        let full = name.contains(":") ? name : name + ":latest"
        return models.contains { ($0["name"] as? String) == full || ($0["model"] as? String) == full }
    }

    private func pull(_ name: String) async -> Bool {
        state.status = "Downloading brain (\(name))…"
        state.peek("Downloading my free AI brain (\(name)). This takes a few minutes…", seconds: 8)
        var req = URLRequest(url: base.appendingPathComponent("api/pull"))
        req.httpMethod = "POST"
        req.timeoutInterval = 3600
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["model": name, "stream": true])
        do {
            let (bytes, _) = try await URLSession.shared.bytes(for: req)
            for try await line in bytes.lines {
                guard let d = line.data(using: .utf8),
                      let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { continue }
                if let e = j["error"] as? String { state.status = "Download failed: \(e)"; return false }
                if let total = j["total"] as? Double, let done = j["completed"] as? Double, total > 0 {
                    state.status = "Downloading \(name)… \(Int(done / total * 100))%"
                } else if let s = j["status"] as? String {
                    state.status = s.capitalized
                    if s == "success" { return true }
                }
            }
            return await hasModel(name)
        } catch {
            state.status = "Download failed: \(error.localizedDescription)"
            return false
        }
    }

    private func post(_ path: String, _ body: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
        var req = URLRequest(url: base.appendingPathComponent(path))
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, _) = try await URLSession.shared.data(for: req)
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}
