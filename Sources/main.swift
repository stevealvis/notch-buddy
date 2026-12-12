import AppKit
import SwiftUI
import Carbon.HIToolbox
import Combine
import ServiceManagement

// MARK: - Floating notch panel

final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class NotchController: NSObject, NSWindowDelegate {
    let panel: NotchPanel
    let state: AppState
    private var bag = Set<AnyCancellable>()
    private var shrinkWork: DispatchWorkItem?
    private var scrollMonitor: Any?
    private var swipe = CGPoint.zero
    private var swipeFired = false
    private var lastScroll = Date.distantPast
    private var hitTimer: Timer?

    init(state: AppState) {
        self.state = state
        panel = NotchPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 40),
                           styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered, defer: false)
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.delegate = self

        let host = FirstMouseHostingView(rootView: AnyView(NotchRootView().environmentObject(state)))
        host.sizingOptions = []
        panel.contentView = host

        updateGeometry()
        state.$mode.removeDuplicates().sink { [weak self] m in
            DispatchQueue.main.async { self?.apply(m) }
        }.store(in: &bag)
        state.$isDragging.removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { guard let self else { return }; self.apply(self.state.mode) }
        }.store(in: &bag)
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
            MainActor.assumeIsolated { self?.handleScroll(e) ?? e }
        }
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.updateGeometry() }.store(in: &bag)
        hitTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateMousePassThrough() }
        }
    }

    /// The panel is mostly empty space around Spider-Man: let clicks there reach the apps below.
    private func updateMousePassThrough() {
        let m = NSEvent.mouseLocation
        let g = state.geo, s = g.screenFrame
        let fromTop = s.maxY - m.y, dx = m.x - s.midX
        let top = g.menuBarHeight + NotchGeo.thread - 6 + state.stretch
        // He hangs a little left of the web (holding it in his raised hand) and may have lowered himself.
        var hit = dx >= -(NotchGeo.figure.width + 14) && dx <= 30 && fromTop >= top
            && fromTop <= top + NotchGeo.figure.height + 18 + state.hangDrop
        if case .peek = state.mode, dx >= NotchGeo.figure.width / 2, dx <= NotchGeo.figure.width / 2 + 20 + NotchGeo.bubbleWidth,
           fromTop >= top, fromTop <= top + 80 { hit = true }
        if state.isDragging { hit = true }
        if panel.ignoresMouseEvents == hit { panel.ignoresMouseEvents = !hit }
    }

    func updateGeometry() {
        guard let screen = NSScreen.screens.first else { return }
        var g = NotchGeo()
        g.screenFrame = screen.frame
        let topInset = screen.safeAreaInsets.top
        g.hasNotch = topInset > 0
        let mb = screen.frame.maxY - screen.visibleFrame.maxY
        g.menuBarHeight = g.hasNotch ? topInset : (mb >= 20 && mb <= 50 ? mb : 24)
        if g.hasNotch, let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea {
            g.notchWidth = screen.frame.width - l.width - r.width
        }
        state.geo = g
        panel.setFrame(frame(for: state.mode), display: true)
    }

    private func frame(for mode: NotchMode) -> NSRect {
        let g = state.geo
        var size: CGSize
        switch mode {
        case .peek: size = g.peek
        case .collapsed, .expanded: size = g.collapsed   // chat lives in its own side panel
        }
        if state.isDragging { size.height += 110 }
        let s = g.screenFrame
        return NSRect(x: s.midX - size.width / 2, y: s.maxY - size.height, width: size.width, height: size.height)
    }

    private func apply(_ mode: NotchMode) {
        shrinkWork?.cancel()
        let target = frame(for: mode)
        if target.width >= panel.frame.width - 1 && target.height >= panel.frame.height - 1 {
            panel.setFrame(target, display: true)          // grow first, SwiftUI animates inside
        } else {
            let work = DispatchWorkItem { [weak self] in   // shrink after the animation finishes
                guard let self, self.state.mode == mode else { return }
                self.panel.setFrame(self.frame(for: mode), display: true)
            }
            shrinkWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
        }
        if mode == .expanded, state.mood == .sleepy { state.mood = .idle }
    }

    /// Trackpad / mouse-wheel gestures over the notch.
    private func handleScroll(_ e: NSEvent) -> NSEvent? {
        guard e.window === panel, e.momentumPhase.isEmpty else { return e }
        if e.phase == .began || (e.phase.isEmpty && Date().timeIntervalSince(lastScroll) > 0.4) {
            swipe = .zero
            swipeFired = false
        }
        lastScroll = Date()
        // Normalise so +y = fingers moved down, +x = fingers moved right.
        let k: CGFloat = e.isDirectionInvertedFromDevice ? 1 : -1
        let scale: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 10
        swipe.x += e.scrollingDeltaX * k * scale
        swipe.y += e.scrollingDeltaY * k * scale

        switch state.mode {
        case .collapsed, .peek:
            if !swipeFired {
                if swipe.y > 30 && abs(swipe.y) > abs(swipe.x) {
                    swipeFired = true
                    state.expand()
                } else if abs(swipe.x) > 70 && abs(swipe.x) > abs(swipe.y) * 1.5 {
                    swipeFired = true
                    let next = swipe.x > 0
                    QuickActions.media(next ? "next" : "previous")
                    state.react(next ? "⏭ Next track" : "⏮ Previous track", mood: .happy, seconds: 1.5)
                }
            }
            return nil
        case .expanded:
            // Swipe up on the notch closes the chat.
            if !swipeFired && swipe.y < -40 && abs(swipe.y) > abs(swipe.x) {
                swipeFired = true
                state.collapse()
            }
            return nil
        }
    }

    func setVisible(_ on: Bool) {
        if on { panel.orderFrontRegardless() } else { panel.orderOut(nil) }
    }
}

// MARK: - Global hotkey (⌥ Space) — Carbon, no Accessibility permission needed

final class HotKey {
    static var action: (() -> Void)?
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?

    init(keyCode: Int = kVK_Space, modifiers: Int = optionKey) {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { HotKey.action?() }
            return noErr
        }, 1, &spec, nil, &handler)
        let id = EventHotKeyID(signature: OSType(0x4E425544), id: 1) // 'NBUD'
        RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), id, GetApplicationEventTarget(), 0, &ref)
    }
}

// MARK: - App delegate + menu bar switch

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var notch: NotchController!
    private var chatPanel: ChatPanelController!
    private var agent: Agent!
    private var hotKey: HotKey?
    private var powerSwitch: NSSwitch?
    private var bag = Set<AnyCancellable>()
    private var batteryTimer: Timer?
    private var warnedBattery = false
    private let hands = HandGestureEngine()
    let state = AppState.shared

    func applicationDidFinishLaunching(_ n: Notification) {
        agent = Agent(state: state)
        state.agent = agent
        notch = NotchController(state: state)
        chatPanel = ChatPanelController(state: state)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        hotKey = HotKey()
        HotKey.action = { [weak self] in self?.state.toggleChat() }

        state.onEnabledChange = { [weak self] on in self?.applyEnabled(on) }
        state.$isEnabled.sink { [weak self] on in
            DispatchQueue.main.async { self?.refreshIcon(); self?.powerSwitch?.state = on ? .on : .off }
        }.store(in: &bag)

        hands.onGesture = { [weak self] g in self?.handleHand(g) }
        state.$handGestures.dropFirst().removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateHands(announce: true) }
        }.store(in: &bag)

        applyEnabled(state.isEnabled)
    }

    // MARK: Hand gestures

    private func updateHands(announce: Bool) {
        guard state.isEnabled && state.handGestures else { hands.stop(); return }
        hands.start { [weak self] ok, err in
            guard let self else { return }
            if !ok {
                self.state.handGestures = false
                self.state.peek("📷 \(err ?? "Camera unavailable")", seconds: 8)
            } else if announce {
                self.state.react("✋ Hand gestures on — wave at me!", mood: .happy, seconds: 3)
            }
        }
    }

    private func handleHand(_ g: HandGesture) {
        guard state.isEnabled, state.handGestures, state.pending == nil else { return }
        switch g {
        case .wave:
            state.react(["👋 Hi there!", "👋 Hello, friend!", "👋 Hey hey!"].randomElement()!, mood: .happy)
        case .openPalm:
            QuickActions.media("playpause")
            state.react("✋ Play / Pause", mood: .listening, seconds: 1.5)
        case .pointUp:
            state.expand()
            state.react("☝️ Yes? I'm listening", mood: .listening)
        case .peace:
            QuickActions.media("next")
            state.react("✌️ Next track", mood: .happy, seconds: 1.5)
        case .thumbsUp:
            state.react(["👍 Yay!", "👍 You got it!", "👍 Thanks!"].randomElement()!, mood: .love)
        case .fist:
            if state.isExpanded { state.collapse() }
            state.react("✊ Got it", mood: .idle, seconds: 1.5)
        }
    }

    func applicationWillTerminate(_ n: Notification) {
        agent.terminateServerNow()
    }

    private func applyEnabled(_ on: Bool) {
        refreshIcon()
        if on {
            notch.setVisible(true)
            EyeTracker.shared.start()
            state.mood = .surprised
            state.peek(greeting(), seconds: 5)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                if self?.state.mood == .surprised { self?.state.mood = .idle }
            }
            Task { [weak self] in
                guard let self else { return }
                if await self.agent.ensureReady() == false {
                    self.state.peek("⚠️ \(self.state.status)", seconds: 8)
                }
            }
            startBatteryWatch()
            updateHands(announce: false)
        } else {
            hands.stop()
            state.pending?.resolve(false)
            state.mode = .collapsed
            state.stopSpeaking()
            agent.shutdown()
            EyeTracker.shared.stop()
            batteryTimer?.invalidate(); batteryTimer = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self, !self.state.isEnabled else { return }
                self.notch.setVisible(false)
            }
        }
    }

    private func greeting() -> String {
        let h = Calendar.current.component(.hour, from: Date())
        let options: [String] = h < 12 ? ["Good morning! ☀️ ⌥Space to chat", "Morning! Ready when you are ☕️"]
            : h < 18 ? ["Hey there! 👋 Press ⌥Space to chat", "I'm awake! Click me anytime"]
            : ["Good evening! 🌙 ⌥Space to chat", "Evening! Need anything?"]
        return options.randomElement()!
    }

    private func startBatteryWatch() {
        batteryTimer?.invalidate()
        batteryTimer = Timer.scheduledTimer(withTimeInterval: 90, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.checkBattery() }
        }
    }

    private func checkBattery() async {
        let r = await Shell.run("/usr/bin/pmset", ["-g", "batt"])
        guard let range = r.output.range(of: #"(\d+)%"#, options: .regularExpression),
              let pct = Int(r.output[range].dropLast()) else { return }
        let charging = r.output.contains("AC Power")
        if pct <= 15 && !charging && !warnedBattery {
            warnedBattery = true
            state.flash(.surprised, seconds: 4)
            state.peek("🪫 Battery at \(pct)% — feed me a charger, please!", seconds: 10)
        } else if charging || pct > 20 {
            warnedBattery = false
        }
    }

    private func refreshIcon() {
        let name = state.isEnabled ? "face.smiling.inverse" : "moon.zzz"
        let img = NSImage(systemSymbolName: name, accessibilityDescription: "Notch Buddy")
        img?.isTemplate = true
        statusItem?.button?.image = img
        statusItem?.button?.appearsDisabled = !state.isEnabled
    }

    // Rebuild the menu each time it opens.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        // Big power switch row
        let row = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 34))
        let label = NSTextField(labelWithString: "Notch Buddy")
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.frame = NSRect(x: 14, y: 8, width: 150, height: 18)
        let sw = NSSwitch(frame: NSRect(x: 180, y: 5, width: 44, height: 24))
        sw.state = state.isEnabled ? .on : .off
        sw.target = self
        sw.action = #selector(switchChanged(_:))
        row.addSubview(label); row.addSubview(sw)
        powerSwitch = sw
        let rowItem = NSMenuItem(); rowItem.view = row
        menu.addItem(rowItem)

        let status = NSMenuItem(title: state.isEnabled ? "AI: \(state.status)" : "Companion is off — AI unloaded", action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())

        let chat = NSMenuItem(title: "Open Chat   ⌥Space", action: #selector(openChat), keyEquivalent: "")
        chat.isEnabled = state.isEnabled
        menu.addItem(chat)

        let speak = NSMenuItem(title: "Speak Replies Out Loud", action: #selector(toggleSpeak), keyEquivalent: "")
        speak.state = state.speakReplies ? .on : .off
        menu.addItem(speak)

        let handsItem = NSMenuItem(title: "Hand Gestures (Camera)", action: #selector(toggleHands), keyEquivalent: "")
        handsItem.state = state.handGestures ? .on : .off
        handsItem.isEnabled = state.isEnabled
        menu.addItem(handsItem)

        // Voice picker (girl voices: Hindi first)
        let voiceMenu = NSMenu()
        let current = state.voice?.identifier
        for v in AppState.girlVoices() {
            let lang = v.language == "hi-IN" ? "Hindi + English" : "Indian English"
            let q = v.quality == .premium ? " · Premium" : v.quality == .enhanced ? " · Enhanced" : ""
            let it = NSMenuItem(title: "\(v.name) — \(lang)\(q)", action: #selector(pickVoice(_:)), keyEquivalent: "")
            it.representedObject = v.identifier
            it.state = v.identifier == current ? .on : .off
            it.target = self
            voiceMenu.addItem(it)
        }
        voiceMenu.addItem(.separator())
        let test = NSMenuItem(title: "▶︎ Test Voice", action: #selector(testVoice), keyEquivalent: "")
        test.target = self
        voiceMenu.addItem(test)
        let more = NSMenuItem(title: "Get Better Voices… (System Settings)", action: #selector(moreVoices), keyEquivalent: "")
        more.target = self
        voiceMenu.addItem(more)
        let voiceItem = NSMenuItem(title: "Voice", action: nil, keyEquivalent: "")
        voiceItem.submenu = voiceMenu
        menu.addItem(voiceItem)

        // Brains: one model for talking (Hindi), one for doing things on the Mac
        let brainMenu = NSMenu()
        brainMenu.addItem(NSMenuItem.sectionHeader(title: "Talking (Hindi + English)"))
        for (id, desc) in [("llama3.2:3b", "Llama 3.2 3B — good Hindi (recommended)"),
                           ("qwen2.5:3b", "Qwen 2.5 3B — English only, saves RAM")] {
            let it = NSMenuItem(title: desc, action: #selector(pickChatModel(_:)), keyEquivalent: "")
            it.representedObject = id
            it.state = state.chatModel == id ? .on : .off
            it.target = self
            brainMenu.addItem(it)
        }
        brainMenu.addItem(NSMenuItem.sectionHeader(title: "Doing things on the Mac"))
        for (id, desc) in [("qwen2.5:3b", "Qwen 2.5 3B — reliable tool use (recommended)"),
                           ("qwen2.5:7b", "Qwen 2.5 7B — smarter, slower, needs RAM")] {
            let it = NSMenuItem(title: desc, action: #selector(pickModel(_:)), keyEquivalent: "")
            it.representedObject = id
            it.state = state.model == id ? .on : .off
            it.target = self
            brainMenu.addItem(it)
        }
        let modelItem = NSMenuItem(title: "AI Brain", action: nil, keyEquivalent: "")
        modelItem.submenu = brainMenu
        menu.addItem(modelItem)

        menu.addItem(NSMenuItem(title: "Clear Conversation", action: #selector(clearChat), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Open Notes Folder", action: #selector(openNotes), keyEquivalent: ""))
        menu.addItem(.separator())

        let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(NSMenuItem(title: "Quit Notch Buddy", action: #selector(quit), keyEquivalent: "q"))
        for item in menu.items where item.action != nil { item.target = self }
    }

    @objc private func switchChanged(_ sender: NSSwitch) { state.isEnabled = sender.state == .on }
    @objc private func openChat() { state.expand() }
    @objc private func toggleSpeak() { state.speakReplies.toggle() }
    @objc private func toggleHands() { state.handGestures.toggle() }
    @objc private func clearChat() { agent.clear() }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func pickModel(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, id != state.model else { return }
        agent.shutdown(stopServer: false)
        state.model = id
        if state.isEnabled { agent.modelChanged() }
    }

    @objc private func pickChatModel(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, id != state.chatModel else { return }
        agent.shutdown(stopServer: false)
        state.chatModel = id
        if state.isEnabled { agent.modelChanged() }
    }

    @objc private func pickVoice(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        state.voiceID = id
        testVoice()
    }

    @objc private func testVoice() {
        state.speak("नमस्ते! मैं बडी हूँ, आपकी दोस्त। Hello! I can talk in Hindi and English.", force: true)
    }

    @objc private func moreVoices() {
        let url = URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?SpokenContent")!
        NSWorkspace.shared.open(url)
    }

    @objc private func openNotes() {
        try? FileManager.default.createDirectory(at: Tools.notesFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(Tools.notesFolder)
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            let a = NSAlert()
            a.messageText = "Couldn't change login item"
            a.informativeText = "Move Notch Buddy to /Applications and try again.\n\(error.localizedDescription)"
            a.runModal()
        }
    }
}

// MARK: - Entry point

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
