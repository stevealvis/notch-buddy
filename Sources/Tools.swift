import Foundation
import AppKit

enum Shell {
    struct Result { let status: Int32; let output: String }

    static func run(_ path: String, _ args: [String], timeout: TimeInterval = 30) async -> Result {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: path)
                p.arguments = args
                var env = ProcessInfo.processInfo.environment
                env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:" + (env["PATH"] ?? "")
                p.environment = env
                let pipe = Pipe()
                p.standardOutput = pipe
                p.standardError = pipe
                p.standardInput = FileHandle.nullDevice
                do { try p.run() } catch {
                    cont.resume(returning: Result(status: -1, output: error.localizedDescription)); return
                }
                let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                killer.cancel()
                let out = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                cont.resume(returning: Result(status: p.terminationStatus, output: out))
            }
        }
    }

    static func osascript(_ script: String) async -> Result {
        await run("/usr/bin/osascript", ["-e", script])
    }
}

/// Everything Buddy can do on the Mac.
@MainActor
final class Tools {
    unowned let state: AppState
    private var reminders: [UUID: Task<Void, Never>] = [:]

    init(state: AppState) { self.state = state }

    func cancelAll() {
        reminders.values.forEach { $0.cancel() }
        reminders.removeAll()
    }

    static let notesFolder = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Documents/Notch Buddy Notes")

    // MARK: Schema sent to the model

    private static func fn(_ name: String, _ desc: String, _ params: [String: (String, String)] = [:], required: [String] = [], enums: [String: [String]] = [:]) -> [String: Any] {
        var props: [String: Any] = [:]
        for (k, v) in params {
            var p: [String: Any] = ["type": v.0, "description": v.1]
            if let e = enums[k] { p["enum"] = e }
            props[k] = p
        }
        return ["type": "function", "function": [
            "name": name, "description": desc,
            "parameters": ["type": "object", "properties": props, "required": required],
        ]]
    }

    static let schema: [[String: Any]] = [
        fn("open_app", "Open / launch a Mac application.", ["name": ("string", "App name, e.g. Safari, Notes, Spotify, Calculator")], required: ["name"]),
        fn("quit_app", "Quit a running Mac application.", ["name": ("string", "App name")], required: ["name"]),
        fn("open_url", "Open a website in the default browser.", ["url": ("string", "Website URL or domain")], required: ["url"]),
        fn("web_search", "Search the web (or YouTube) in the browser.", ["query": ("string", "What to search for"), "site": ("string", "google or youtube")], required: ["query"], enums: ["site": ["google", "youtube"]]),
        fn("find_files", "Find files in the user's home folder by name.", ["query": ("string", "Part of the file name, e.g. resume or .pdf")], required: ["query"]),
        fn("open_path", "Open a file or folder (e.g. Downloads, Desktop or a full path) in Finder or its default app.", ["path": ("string", "Folder name like Downloads, or a full path")], required: ["path"]),
        fn("set_volume", "Set the output volume (0-100), or mute.", ["level": ("integer", "0 to 100")], required: ["level"]),
        fn("set_brightness_mode", "Switch macOS between dark mode and light mode.", ["mode": ("string", "dark, light or toggle")], required: ["mode"], enums: ["mode": ["dark", "light", "toggle"]]),
        fn("system_info", "Get battery level, charging state, disk space, memory, uptime and current time."),
        fn("media_control", "Control music playback in Spotify or Music.", ["action": ("string", "play, pause, next, previous")], required: ["action"], enums: ["action": ["play", "pause", "next", "previous"]]),
        fn("create_note", "Save a note as a text file the user can read later.", ["title": ("string", "Short title"), "content": ("string", "Note text")], required: ["title", "content"]),
        fn("set_reminder", "Remind the user about something after some minutes. Buddy will pop out of the notch and say it.", ["message": ("string", "What to remind about"), "minutes": ("number", "Minutes from now")], required: ["message", "minutes"]),
        fn("take_screenshot", "Take a screenshot of the screen and save it to the Desktop."),
        fn("clipboard", "Read the clipboard text, or copy text to the clipboard.", ["action": ("string", "read or write"), "text": ("string", "Text to copy when writing")], required: ["action"], enums: ["action": ["read", "write"]]),
        fn("get_weather", "Get the current weather.", ["city": ("string", "City name; leave empty for current location")]),
        fn("sleep_display", "Turn the display off / put the screen to sleep."),
        fn("run_shell", "Run a zsh terminal command on the Mac and return its output. The user must approve it first. Use only when no other tool fits.", ["command": ("string", "The shell command")], required: ["command"]),
    ]

    /// Human-readable label shown in the chat while a tool runs.
    static func describe(_ name: String, _ a: [String: Any]) -> String {
        func s(_ k: String) -> String { "\(a[k] ?? "")" }
        switch name {
        case "open_app": return "Opening \(s("name"))"
        case "quit_app": return "Quitting \(s("name"))"
        case "open_url": return "Opening \(s("url"))"
        case "web_search": return "Searching “\(s("query"))”"
        case "find_files": return "Looking for “\(s("query"))”"
        case "open_path": return "Opening \(s("path"))"
        case "set_volume": return "Volume → \(s("level"))"
        case "set_brightness_mode": return "Appearance → \(s("mode"))"
        case "system_info": return "Checking your Mac"
        case "media_control": return "Music: \(s("action"))"
        case "create_note": return "Writing note “\(s("title"))”"
        case "set_reminder": return "Reminder in \(s("minutes")) min"
        case "take_screenshot": return "Taking a screenshot"
        case "clipboard": return "Clipboard: \(s("action"))"
        case "get_weather": return "Checking the weather"
        case "sleep_display": return "Sleeping the display"
        case "run_shell": return "$ \(s("command"))"
        default: return name
        }
    }

    // MARK: Execution

    func run(_ name: String, _ a: [String: Any]) async -> String {
        func str(_ k: String) -> String { (a[k].map { "\($0)" } ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        func num(_ k: String) -> Double? {
            if let d = a[k] as? Double { return d }
            if let i = a[k] as? Int { return Double(i) }
            return Double(str(k))
        }

        switch name {
        case "open_app":
            let n = str("name")
            let r = await Shell.run("/usr/bin/open", ["-a", n])
            return r.status == 0 ? "Opened \(n)." : "Could not open \(n): \(r.output)"

        case "quit_app":
            let n = str("name").replacingOccurrences(of: "\"", with: "")
            let r = await Shell.osascript("tell application \"\(n)\" to quit")
            return r.status == 0 ? "Quit \(n)." : "Could not quit \(n): \(r.output)"

        case "open_url":
            var u = str("url")
            if !u.contains("://") { u = "https://" + u }
            guard let url = URL(string: u) else { return "Invalid URL." }
            NSWorkspace.shared.open(url)
            return "Opened \(u)."

        case "web_search":
            let q = str("query").addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            let yt = str("site").lowercased() == "youtube"
            let u = yt ? "https://www.youtube.com/results?search_query=\(q)" : "https://www.google.com/search?q=\(q)"
            NSWorkspace.shared.open(URL(string: u)!)
            return "Opened search results for \(str("query"))."

        case "find_files":
            let r = await Shell.run("/usr/bin/mdfind", ["-onlyin", NSHomeDirectory(), "-name", str("query")], timeout: 15)
            let lines = r.output.split(separator: "\n").filter { !$0.contains("/Library/") && !$0.contains("/.") }
            if lines.isEmpty { return "No files found matching \(str("query"))." }
            return "Found \(lines.count) files. Top results:\n" + lines.prefix(12).joined(separator: "\n")

        case "open_path":
            var p = str("path")
            let known = ["downloads", "desktop", "documents", "pictures", "music", "movies", "applications"]
            if known.contains(p.lowercased()) { p = NSHomeDirectory() + "/" + p.capitalized }
            p = (p as NSString).expandingTildeInPath
            guard FileManager.default.fileExists(atPath: p) else { return "Path not found: \(p)" }
            NSWorkspace.shared.open(URL(fileURLWithPath: p))
            return "Opened \(p)."

        case "set_volume":
            let v = Int(max(0, min(100, num("level") ?? 50)))
            _ = await Shell.osascript("set volume output volume \(v) without output muted")
            return "Volume set to \(v)%."

        case "set_brightness_mode":
            let m = str("mode").lowercased()
            let value = m == "dark" ? "true" : m == "light" ? "false" : "not dark mode"
            let r = await Shell.osascript("tell application \"System Events\" to tell appearance preferences to set dark mode to \(value)")
            return r.status == 0 ? "Appearance changed." : "Couldn't change appearance (allow Notch Buddy to control System Events in Privacy settings): \(r.output)"

        case "system_info":
            let batt = await Shell.run("/usr/bin/pmset", ["-g", "batt"])
            let disk = await Shell.run("/bin/df", ["-h", "/System/Volumes/Data"])
            let mem = ProcessInfo.processInfo.physicalMemory / 1_073_741_824
            let up = Int(ProcessInfo.processInfo.systemUptime / 3600)
            let diskLine = disk.output.split(separator: "\n").last.map(String.init) ?? ""
            return """
            Battery: \(batt.output.split(separator: "\n").last.map(String.init) ?? "unknown")
            Disk (size used avail capacity): \(diskLine)
            RAM: \(mem) GB. Uptime: \(up) hours. Time: \(Date().formatted(date: .abbreviated, time: .shortened))
            """

        case "media_control":
            let action = str("action").lowercased()
            let cmd = ["play": "play", "pause": "pause", "next": "next track", "previous": "previous track"][action] ?? "playpause"
            let script = """
            if application "Spotify" is running then
              tell application "Spotify" to \(cmd)
              return "Spotify"
            else
              tell application "Music" to \(cmd)
              return "Music"
            end if
            """
            let r = await Shell.osascript(script)
            return r.status == 0 ? "Done (\(r.output))." : "Couldn't control music: \(r.output)"

        case "create_note":
            let title = str("title").replacingOccurrences(of: "/", with: "-")
            try? FileManager.default.createDirectory(at: Tools.notesFolder, withIntermediateDirectories: true)
            let file = Tools.notesFolder.appendingPathComponent((title.isEmpty ? "Note" : title) + ".md")
            let text = "# \(title)\n\n\(str("content"))\n\n_Saved by Notch Buddy on \(Date().formatted())_\n"
            do { try text.write(to: file, atomically: true, encoding: .utf8) } catch { return "Failed: \(error.localizedDescription)" }
            return "Saved note to \(file.path)."

        case "set_reminder":
            let minutes = max(0.1, num("minutes") ?? 5)
            let msg = str("message")
            let id = UUID()
            reminders[id] = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(minutes * 60 * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                self.reminders[id] = nil
                NSSound(named: "Glass")?.play()
                self.state.flash(.surprised, seconds: 4)
                self.state.peek("⏰ Reminder: \(msg)", seconds: 15)
                self.state.speak("Reminder: \(msg)", force: true)
            }
            let when = Date().addingTimeInterval(minutes * 60).formatted(date: .omitted, time: .shortened)
            return "Reminder set for \(when): \(msg)."

        case "take_screenshot":
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
            let path = NSHomeDirectory() + "/Desktop/Buddy Screenshot \(f.string(from: Date())).png"
            let collapsedBefore = !state.isExpanded
            if !collapsedBefore { state.mode = .collapsed; try? await Task.sleep(nanoseconds: 600_000_000) }
            let r = await Shell.run("/usr/sbin/screencapture", ["-x", path])
            if !collapsedBefore { state.mode = .expanded }
            return r.status == 0 ? "Screenshot saved to \(path)." : "Screenshot failed (allow Screen Recording for Notch Buddy): \(r.output)"

        case "clipboard":
            let pb = NSPasteboard.general
            if str("action").lowercased() == "write" {
                pb.clearContents()
                pb.setString(str("text"), forType: .string)
                return "Copied to clipboard."
            }
            let t = pb.string(forType: .string) ?? ""
            return t.isEmpty ? "Clipboard is empty." : "Clipboard contains:\n" + String(t.prefix(2000))

        case "get_weather":
            let city = str("city").replacingOccurrences(of: " ", with: "+")
            let encoded = city.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""
            guard let url = URL(string: "https://wttr.in/\(encoded)?format=%l:+%C+%t+(feels+%f),+humidity+%h,+wind+%w") else { return "Bad city." }
            var req = URLRequest(url: url); req.timeoutInterval = 10
            req.setValue("curl/8", forHTTPHeaderField: "User-Agent")
            guard let (data, _) = try? await URLSession.shared.data(for: req) else { return "Weather service unreachable." }
            return String(decoding: data, as: UTF8.self)

        case "sleep_display":
            _ = await Shell.run("/usr/bin/pmset", ["displaysleepnow"])
            return "Display is asleep."

        case "run_shell":
            let cmd = str("command")
            guard !cmd.isEmpty else { return "No command given." }
            let ok = await state.confirm(title: "Buddy wants to run a command", detail: cmd)
            guard ok else { return "The user DENIED running this command. Do not retry it." }
            let r = await Shell.run("/bin/zsh", ["-lc", cmd], timeout: 60)
            let out = r.output.isEmpty ? "(no output)" : String(r.output.prefix(3000))
            return "Exit code \(r.status). Output:\n\(out)"

        default:
            return "Unknown tool \(name)."
        }
    }
}
