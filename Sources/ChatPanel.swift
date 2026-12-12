import AppKit
import SwiftUI
import Combine

// MARK: - Side chat panel (glass, docked to the side, draggable, resizable)

final class ChatWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class ChatPanelController: NSObject, NSWindowDelegate {
    let panel: ChatWindow
    let state: AppState
    private var bag = Set<AnyCancellable>()
    static let minSize = CGSize(width: 330, height: 400)

    init(state: AppState) {
        self.state = state
        panel = ChatWindow(contentRect: NSRect(x: 0, y: 0, width: 390, height: 600),
                           styleMask: [.borderless, .nonactivatingPanel, .resizable],
                           backing: .buffered, defer: false)
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.minSize = ChatPanelController.minSize
        panel.delegate = self

        let host = FirstMouseHostingView(rootView: AnyView(ChatView().environmentObject(state)))
        host.sizingOptions = []
        panel.contentView = host
        panel.setFrame(savedFrame() ?? dockedFrame(right: true), display: false)
        state.dockChat = { [weak self] right in self?.dock(right: right) }

        state.$mode.removeDuplicates().sink { [weak self] m in
            DispatchQueue.main.async { self?.show(m == .expanded) }
        }.store(in: &bag)
        state.$appearance.sink { [weak self] a in
            self?.panel.appearance = a == "light" ? NSAppearance(named: .aqua) : a == "dark" ? NSAppearance(named: .darkAqua) : nil
        }.store(in: &bag)
        state.$chatPinned.sink { [weak self] p in
            self?.panel.level = p ? .floating : .normal
        }.store(in: &bag)
        Publishers.Merge4(state.$chatHovering.map { _ in () }, state.$fadeWhenIdle.map { _ in () },
                          state.$isBusy.map { _ in () }, state.$pending.map { _ in () })
            .sink { [weak self] in DispatchQueue.main.async { self?.updateFade() } }
            .store(in: &bag)
    }

    // MARK: Show / hide

    private func show(_ on: Bool) {
        if on {
            if !panel.isVisible {
                if !isOnScreen(panel.frame) { panel.setFrame(dockedFrame(right: true), display: false) }
                panel.alphaValue = 0
                panel.makeKeyAndOrderFront(nil)
                NSAnimationContext.runAnimationGroup { $0.duration = 0.18; panel.animator().alphaValue = 1 }
            } else {
                panel.makeKeyAndOrderFront(nil)
                updateFade()
            }
        } else if panel.isVisible {
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.15; panel.animator().alphaValue = 0 }) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.state.mode != .expanded else { return }
                    self.panel.orderOut(nil)
                }
            }
        }
    }

    /// "Ghost mode": the panel becomes see-through when you're not using it, so you can see your work.
    private func updateFade() {
        guard panel.isVisible, state.isExpanded else { return }
        let active = state.chatHovering || panel.isKeyWindow || state.pending != nil
        let target: CGFloat = (!state.fadeWhenIdle || active) ? 1 : 0.35
        guard abs(panel.alphaValue - target) > 0.01 else { return }
        NSAnimationContext.runAnimationGroup { $0.duration = 0.25; panel.animator().alphaValue = target }
    }

    func windowDidBecomeKey(_ notification: Notification) { updateFade() }

    func windowDidResignKey(_ notification: Notification) {
        if !state.chatPinned && state.isExpanded && state.pending == nil && !state.isBusy {
            state.collapse()
        } else {
            updateFade()
        }
    }

    func windowDidMove(_ notification: Notification) { saveFrame() }
    func windowDidResize(_ notification: Notification) { saveFrame() }

    // MARK: Position

    func dock(right: Bool) {
        panel.setFrame(dockedFrame(right: right), display: true, animate: true)
        saveFrame()
    }

    private func dockedFrame(right: Bool) -> NSRect {
        let vf = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        let w: CGFloat = max(ChatPanelController.minSize.width, panel.frame.width > 10 ? panel.frame.width : 390)
        let h: CGFloat = min(640, vf.height - 24)
        let x = right ? vf.maxX - w - 12 : vf.minX + 12
        return NSRect(x: x, y: vf.maxY - h - 10, width: w, height: h)
    }

    private func isOnScreen(_ r: NSRect) -> Bool {
        NSScreen.screens.contains { $0.visibleFrame.intersection(r).width > 120 }
    }

    private func saveFrame() {
        UserDefaults.standard.set(NSStringFromRect(panel.frame), forKey: "chatFrame")
    }

    private func savedFrame() -> NSRect? {
        guard let s = UserDefaults.standard.string(forKey: "chatFrame") else { return nil }
        let r = NSRectFromString(s)
        return r.width >= ChatPanelController.minSize.width && isOnScreen(r) ? r : nil
    }
}

// MARK: - AppKit helpers

/// Frosted-glass background that blurs whatever is behind the window.
struct GlassBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .popover
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

/// Drag the window by this area.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override func mouseDown(with e: NSEvent) { window?.performDrag(with: e) }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ v: NSView, context: Context) {}
}

/// Resize grip for the bottom-right corner (keeps the top edge in place).
struct ResizeGrip: NSViewRepresentable {
    final class GripView: NSView {
        private var start: NSPoint = .zero
        private var startFrame: NSRect = .zero
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
        override func mouseDown(with e: NSEvent) {
            start = NSEvent.mouseLocation
            startFrame = window?.frame ?? .zero
        }
        override func mouseDragged(with e: NSEvent) {
            guard let w = window else { return }
            let p = NSEvent.mouseLocation
            let width = max(ChatPanelController.minSize.width, startFrame.width + (p.x - start.x))
            let height = max(ChatPanelController.minSize.height, startFrame.height - (p.y - start.y))
            w.setFrame(NSRect(x: startFrame.minX, y: startFrame.maxY - height, width: width, height: height), display: true)
        }
    }
    func makeNSView(context: Context) -> NSView { GripView() }
    func updateNSView(_ v: NSView, context: Context) {}
}

// MARK: - Chat UI

struct ChatView: View {
    @EnvironmentObject var state: AppState
    @State private var input = ""
    @State private var showSettings = false
    @FocusState private var focused: Bool

    private let suggestions = [
        "How's my battery?", "Toggle dark mode", "Remind me in 10 min to stretch",
        "Find my PDF files", "What's the weather?", "Mujhe ek joke sunao",
    ]

    var body: some View {
        VStack(spacing: 0) {
            header
            quickBar
            Divider().opacity(0.5)
            messages
            if let p = state.pending { confirmCard(p) }
            inputBar
        }
        .background(
            ZStack {
                GlassBackground()
                Color(nsColor: .windowBackgroundColor).opacity(state.glassOpacity)
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        .overlay(alignment: .bottomTrailing) {
            ZStack {
                ResizeGrip()
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 8, weight: .semibold)).foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(90)).allowsHitTesting(false)
            }
            .frame(width: 16, height: 16).padding(3)
        }
        .onHover { state.chatHovering = $0 }
        .onExitCommand { state.collapse() }
        .onChange(of: state.focusTick) { _, _ in focused = true }
        .onAppear { focused = true }
        .background {   // keyboard shortcuts
            Button("") { state.agent?.clear() }.keyboardShortcut("k", modifiers: .command).hidden()
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            ZStack {
                SpiderMaskFill(webOpacity: 0.6).frame(width: 36, height: 36).clipShape(Circle())
                    .overlay(Circle().stroke(Color.black, lineWidth: 1.2))
                FaceView(eyeW: 13, eyeH: 10, spacing: 1)
            }
            .contentShape(Circle())
            .onTapGesture { state.poke() }
            .help("Poke me!")

            VStack(alignment: .leading, spacing: 1) {
                Text("Buddy").font(.system(size: 14, weight: .semibold))
                HStack(spacing: 5) {
                    StatusDot()
                    Text(state.reaction ?? state.status)
                        .font(.system(size: 10.5))
                        .foregroundStyle(state.reaction == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(state.mood.color))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            headerButton(state.chatPinned ? "pin.fill" : "pin", on: state.chatPinned,
                         help: state.chatPinned ? "Pinned: stays open while you work" : "Unpinned: closes when you click elsewhere") {
                state.chatPinned.toggle()
            }
            headerButton(state.speakReplies ? "speaker.wave.2.fill" : "speaker.slash", on: state.speakReplies, help: "Speak replies") {
                state.speakReplies.toggle()
                if !state.speakReplies { state.stopSpeaking() }
            }
            headerButton("slider.horizontal.3", on: showSettings, help: "Settings") { showSettings.toggle() }
                .popover(isPresented: $showSettings, arrowEdge: .bottom) { SettingsPopover().environmentObject(state) }
            headerButton("xmark", on: false, help: "Close (Esc)") { state.collapse() }
        }
        .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 8)
        .background(WindowDragArea())
    }

    private func headerButton(_ icon: String, on: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 26, height: 26)
                .foregroundStyle(on ? Color.accentColor : Color.secondary)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(on ? 0.08 : 0.0001)))
        }
        .buttonStyle(.plain).help(help)
    }

    // MARK: Quick actions

    private var quickBar: some View {
        HStack(spacing: 6) {
            quick("doc.on.clipboard", "Explain my clipboard") {
                state.agent?.send("Read my clipboard and briefly explain or summarize what's in it.")
            }
            quick("square.and.pencil", "Quick note") { input = "Save a note: "; focused = true }
            quick("battery.75percent", "Battery") { QuickActions.battery() }
            quick("circle.lefthalf.filled", "Dark / light mode") { QuickActions.darkMode() }
            quick("playpause.fill", "Play / pause music") { QuickActions.media("playpause") }
            quick("camera.viewfinder", "Screenshot") { QuickActions.screenshot() }
            Spacer(minLength: 0)
            quick("plus.bubble", "New chat (⌘K)") { state.agent?.clear() }
        }
        .padding(.horizontal, 12).padding(.bottom, 8)
    }

    private func quick(_ icon: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 12))
                .frame(width: 30, height: 26)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.06)))
                .foregroundStyle(.primary.opacity(0.75))
        }
        .buttonStyle(.plain).help(help)
    }

    // MARK: Messages

    private var messages: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if state.messages.isEmpty { emptyState }
                    ForEach(state.messages) { m in MessageRow(message: m).id(m.id) }
                    if state.isBusy { TypingDots().id("typing") }
                }
                .padding(12)
            }
            .onChange(of: state.messages.count) { _, _ in
                withAnimation { proxy.scrollTo(state.messages.last?.id, anchor: .bottom) }
            }
            .onChange(of: state.isBusy) { _, busy in
                if busy { withAnimation { proxy.scrollTo("typing", anchor: .bottom) } }
            }
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(greeting()).font(.system(size: 15, weight: .semibold))
            Text("Ask me anything in English or हिंदी, or tell me to do something on your Mac. I run 100% locally — free and private.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            FlowLayout(spacing: 6) {
                ForEach(suggestions, id: \.self) { s in
                    Button { state.agent?.send(s) } label: {
                        Text(s).font(.system(size: 11.5))
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                            .foregroundStyle(Color.accentColor)
                    }.buttonStyle(.plain)
                }
            }
            Text("Tips: ⌥Space opens/closes · ⌘K new chat · drag the header to move · drag the corner to resize · rub the notch to pet me")
                .font(.system(size: 10.5)).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
    }

    private func confirmCard(_ p: PendingConfirmation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(p.title, systemImage: "lock.shield.fill").font(.system(size: 12, weight: .semibold)).foregroundStyle(.orange)
            Text(p.detail).font(.system(size: 12, design: .monospaced))
                .textSelection(.enabled)
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
            HStack {
                Spacer()
                Button("Deny") { p.resolve(false) }.keyboardShortcut(.cancelAction)
                Button("Allow") { p.resolve(true) }.keyboardShortcut(.defaultAction).tint(.orange)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.orange.opacity(0.12)))
        .padding(.horizontal, 12).padding(.bottom, 8)
    }

    // MARK: Input

    private var inputBar: some View {
        HStack(spacing: 8) {
            TextField("Ask Buddy… (English / हिंदी)", text: $input, axis: .vertical)
                .lineLimit(1...5)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($focused)
                .onSubmit(send)
                .disabled(state.pending != nil)
            if state.isBusy {
                Button { state.agent?.stop() } label: {
                    Image(systemName: "stop.circle.fill").font(.system(size: 20)).foregroundStyle(.secondary)
                }.buttonStyle(.plain).help("Stop")
            } else {
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 22))
                        .foregroundStyle(input.isEmpty ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Color.accentColor))
                }.buttonStyle(.plain).disabled(input.isEmpty)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(focused ? Color.accentColor.opacity(0.5) : Color.primary.opacity(0.08), lineWidth: 1))
        .padding(.horizontal, 12).padding(.bottom, 12).padding(.top, 6)
    }

    private func send() {
        let t = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        input = ""
        state.agent?.send(t)
    }

    private func greeting() -> String {
        let h = Calendar.current.component(.hour, from: Date())
        let part = h < 5 ? "Up late" : h < 12 ? "Good morning" : h < 17 ? "Good afternoon" : h < 22 ? "Good evening" : "Up late"
        return "\(part)! 👋 What can I do for you?"
    }
}

// MARK: - Message row with copy / speak actions

struct MessageRow: View {
    @EnvironmentObject var state: AppState
    let message: ChatMessage
    @State private var hover = false
    @State private var copied = false

    var body: some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 40)
                Text(message.text).font(.system(size: 13)).foregroundStyle(.white)
                    .textSelection(.enabled)
                    .padding(.horizontal, 11).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.accentColor))
            }
        case .assistant:
            VStack(alignment: .leading, spacing: 3) {
                Text(markdown(message.text)).font(.system(size: 13))
                    .textSelection(.enabled)
                    .padding(.horizontal, 11).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.primary.opacity(0.07)))
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 10) {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(message.text, forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                    } label: { Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") }
                    Button { state.speak(message.text, force: true) } label: { Label("Speak", systemImage: "speaker.wave.2") }
                }
                .font(.system(size: 10.5))
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .padding(.leading, 6)
                .opacity(hover || copied ? 1 : 0)
            }
            .onHover { hover = $0 }
        case .tool:
            HStack(spacing: 6) {
                Image(systemName: "gearshape.fill").font(.system(size: 9))
                Text(message.text).font(.system(size: 11, design: .monospaced)).lineLimit(2)
            }
            .foregroundStyle(.purple.opacity(0.85))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(Color.purple.opacity(0.08)))
        case .error:
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                Text(message.text).font(.system(size: 12)).textSelection(.enabled)
            }
            .foregroundStyle(.orange)
        }
    }

    private func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

struct TypingDots: View {
    @State private var phase = 0
    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3) { i in
                Circle().fill(Color.purple).frame(width: 6, height: 6).opacity(phase == i ? 0.9 : 0.25)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 13).fill(Color.primary.opacity(0.06)))
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 280_000_000)
                withAnimation(.easeInOut(duration: 0.2)) { phase = (phase + 1) % 3 }
            }
        }
    }
}

// MARK: - Settings popover

struct SettingsPopover: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Buddy").font(.headline)
                Spacer()
                Toggle("Power", isOn: $state.isEnabled).toggleStyle(.switch).controlSize(.small)
            }
            Divider()
            Text("Appearance").font(.caption).foregroundStyle(.secondary)
            Picker("", selection: $state.appearance) {
                Text("Light").tag("light")
                Text("Dark").tag("dark")
                Text("Auto").tag("auto")
            }
            .pickerStyle(.segmented).labelsHidden()

            VStack(alignment: .leading, spacing: 4) {
                Text("Background").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Image(systemName: "circle.dotted").foregroundStyle(.secondary)
                    Slider(value: $state.glassOpacity, in: 0...1)
                    Image(systemName: "circle.fill").foregroundStyle(.secondary)
                }
                Text("See-through ← → Solid").font(.system(size: 10)).foregroundStyle(.tertiary)
            }

            Toggle("Fade when I'm not using it", isOn: $state.fadeWhenIdle)
            Toggle("Keep open while I work (pin)", isOn: $state.chatPinned)
            Toggle("Speak replies (Hindi voice)", isOn: $state.speakReplies)
            Toggle("Hand gestures (camera)", isOn: $state.handGestures)
            Divider()
            HStack {
                Text("Dock").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("◧ Left") { state.dockChat?(false) }
                Button("Right ◨") { state.dockChat?(true) }
            }
            .controlSize(.small)
        }
        .toggleStyle(.checkbox)
        .padding(14)
        .frame(width: 260)
    }
}
