import AppKit
import SwiftUI

// MARK: - Запуск Claude

/// Отвечает через Claude Code CLI (`claude -p`) — по подписке пользователя, без API-ключа.
/// Продолжает разговор через --resume <session_id>.
final class ClaudeRunner: ObservableObject {
    struct Message: Identifiable, Equatable {
        enum Role { case user, claude, error }
        let id = UUID()
        let role: Role
        let text: String
    }

    @Published private(set) var messages: [Message] = []
    @Published private(set) var busy = false
    @Published private(set) var needsLogin = false

    private var sessionID: String?
    private var process: Process?

    /// Где лежит CLI: сначала в PATH-местах, затем встроенный в приложение Claude (самая новая версия).
    static func cliPath() -> String? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        for p in ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude",
                  "\(home)/.claude/local/claude"] where fm.isExecutableFile(atPath: p) {
            return p
        }
        let base = "\(home)/Library/Application Support/Claude/claude-code"
        let versions = ((try? fm.contentsOfDirectory(atPath: base)) ?? [])
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        for v in versions {
            for build in (try? fm.contentsOfDirectory(atPath: "\(base)/\(v)")) ?? [] {
                let p = "\(base)/\(v)/\(build)/claude.app/Contents/MacOS/claude"
                if fm.isExecutableFile(atPath: p) { return p }
            }
        }
        return nil
    }

    /// Отдельная пустая папка: Claude отвечает на вопросы, а не лезет в проекты.
    private static var workDir: URL {
        let d = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/DynamicIsland/Fly")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    func ask(_ question: String) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !busy else { return }
        messages.append(Message(role: .user, text: q))

        guard let cli = Self.cliPath() else {
            messages.append(Message(role: .error, text: "Claude Code CLI not found. Install Claude Code or open the Claude app's Code tab once."))
            return
        }

        busy = true
        let p = Process()
        p.executableURL = URL(fileURLWithPath: cli)
        var args = ["-p", q, "--output-format", "json", "--model", "sonnet",
                    "--allowedTools", "WebSearch", "WebFetch",
                    "--append-system-prompt",
                    "You are Claude, appearing as a small friendly fly on the user's Mac screen. " +
                    "Answer briefly and clearly (usually under 120 words), in the same language as the question. " +
                    "Use plain text or light Markdown."]
        if let id = sessionID { args += ["--resume", id] }
        p.arguments = args
        p.currentDirectoryURL = Self.workDir
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        p.terminationHandler = { [weak self] _ in
            let data = out.fileHandleForReading.readDataToEndOfFile()
            DispatchQueue.main.async { self?.finished(data) }
        }
        do {
            try p.run()
            process = p
        } catch {
            busy = false
            messages.append(Message(role: .error, text: "Couldn't start Claude: \(error.localizedDescription)"))
        }
    }

    private func finished(_ data: Data) {
        busy = false
        process = nil
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            messages.append(Message(role: .error, text: "Claude didn't answer. Try again."))
            return
        }
        let result = json["result"] as? String ?? ""
        if json["is_error"] as? Bool == true {
            if result.localizedCaseInsensitiveContains("not logged in") || result.contains("/login") {
                needsLogin = true
                messages.removeLast()   // вопрос повторим после входа
            } else {
                messages.append(Message(role: .error, text: result.isEmpty ? "Something went wrong." : result))
            }
            return
        }
        needsLogin = false
        if let id = json["session_id"] as? String { sessionID = id }
        messages.append(Message(role: .claude, text: result))
    }

    func cancel() {
        process?.terminate()
        process = nil
        busy = false
    }

    func newChat() {
        cancel()
        messages.removeAll()
        sessionID = nil
    }

    /// Один раз войти в Claude Code: открывает Терминал с командой входа (вход пользователь делает сам).
    func openLogin() {
        guard let cli = Self.cliPath() else { return }
        let script = Self.workDir.appendingPathComponent("claude-login.command")
        let body = """
        #!/bin/zsh
        echo "Sign in to Claude Code (used by the Dynamic Island fly)."
        "\(cli)" auth login
        echo
        echo "Done. You can close this window and ask the fly again."
        """
        try? body.write(to: script, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        NSWorkspace.shared.open(script)
    }
}

// MARK: - Окно чата

final class ChatPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class FlyChat {
    var onClose: (() -> Void)?
    private(set) var isOpen = false
    private let runner = ClaudeRunner()
    private var panel: ChatPanel?
    private var outsideMonitor: Any?

    static let size = CGSize(width: 360, height: 420)

    func open(near point: CGPoint, on screen: NSScreen, centered: Bool = false) {
        if panel == nil {
            let p = ChatPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                              styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.contentView = NSHostingView(rootView: FlyChatView(runner: runner, onClose: { [weak self] in self?.close() }))
            panel = p
        }
        guard let panel else { return }

        // Справа от мухи, если есть место, иначе слева; не вылезаем за экран.
        let vf = screen.visibleFrame
        var x = centered ? point.x - Self.size.width / 2 : point.x + 30
        if !centered && x + Self.size.width > vf.maxX { x = point.x - 30 - Self.size.width }
        var y = point.y - Self.size.height / 2
        y = min(max(y, vf.minY + 8), vf.maxY - Self.size.height - 8)
        panel.setFrameOrigin(CGPoint(x: max(x, vf.minX + 8), y: y))

        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        LockScreenSpace.pin(panel)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            panel.animator().alphaValue = 1
        }
        isOpen = true

        // Клик мимо чата — закрыть.
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.close()
        }
    }

    /// Открыть прямо под островом (муха сидит в нём).
    func openBelowIsland(on screen: NSScreen, notchHeight: CGFloat) {
        let p = CGPoint(x: screen.frame.midX, y: screen.frame.maxY - notchHeight - 14 - Self.size.height / 2)
        open(near: p, on: screen, centered: true)
    }

    /// Не уезжать при листании рабочих столов.
    func pin() { if let panel { LockScreenSpace.pin(panel) } }

    func close() {
        guard isOpen else { return }
        isOpen = false
        if let m = outsideMonitor { NSEvent.removeMonitor(m); outsideMonitor = nil }
        panel?.orderOut(nil)
        onClose?()
    }
}

// MARK: - Вид чата

struct FlyChatView: View {
    @ObservedObject var runner: ClaudeRunner
    let onClose: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    private let orange = Color(red: 0.85, green: 0.47, blue: 0.34)

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.3)
            messages
            input
        }
        .frame(width: FlyChat.size.width, height: FlyChat.size.height)
        .background(background)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(.white.opacity(0.12)))
        .environment(\.colorScheme, .dark)
        .onAppear { focused = true }
        .onExitCommand(perform: onClose)
    }

    @ViewBuilder
    private var background: some View {
        if #available(macOS 26, *) {
            Color.clear.glassEffect(.regular.tint(.black.opacity(0.45)),
                                    in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        } else {
            Color.black.opacity(0.88)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            StarburstShape().fill(orange).frame(width: 16, height: 16)
            Text("Claude").font(.system(size: 14, weight: .semibold))
            Spacer()
            if !runner.messages.isEmpty {
                Button { runner.newChat() } label: {
                    Image(systemName: "square.and.pencil")
                }
                .buttonStyle(.plain).help("New chat")
            }
            Button(action: onClose) {
                Image(systemName: "xmark").font(.system(size: 11, weight: .bold))
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(.white.opacity(0.12)))
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .frame(height: 44)
    }

    private var messages: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if runner.messages.isEmpty && !runner.needsLogin {
                        Text("Hi! I'm flying around your screen.\nAsk me anything.")
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.55))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 6)
                    }
                    ForEach(runner.messages) { m in bubble(m).id(m.id) }
                    if runner.busy { TypingDots().id("typing") }
                    if runner.needsLogin { loginCard }
                }
                .padding(14)
            }
            .onChange(of: runner.messages) { _, ms in
                withAnimation { proxy.scrollTo(ms.last?.id, anchor: .bottom) }
            }
            .onChange(of: runner.busy) { _, b in
                if b { withAnimation { proxy.scrollTo("typing", anchor: .bottom) } }
            }
        }
    }

    @ViewBuilder
    private func bubble(_ m: ClaudeRunner.Message) -> some View {
        switch m.role {
        case .user:
            HStack {
                Spacer(minLength: 40)
                Text(m.text)
                    .font(.system(size: 13))
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(orange.opacity(0.85)))
                    .textSelection(.enabled)
            }
        case .claude:
            Text((try? AttributedString(markdown: m.text,
                    options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(m.text))
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.92))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .error:
            Label(m.text, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(.orange)
        }
    }

    private var loginCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Sign in once").font(.system(size: 13, weight: .semibold))
            Text("The fly answers through Claude Code with your Claude subscription. Sign in in Terminal, then ask again.")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.65))
                .fixedSize(horizontal: false, vertical: true)
            Button("Sign in…") { runner.openLogin() }
                .buttonStyle(.borderedProminent)
                .tint(orange)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14).fill(.white.opacity(0.08)))
    }

    private var input: some View {
        HStack(spacing: 8) {
            TextField("Ask Claude…", text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .lineLimit(1...4)
                .focused($focused)
                .onSubmit(send)
            Button(action: send) {
                Image(systemName: runner.busy ? "stop.fill" : "arrow.up")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(text.isEmpty && !runner.busy ? Color.white.opacity(0.15) : orange))
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.white.opacity(0.08)))
        .padding(10)
    }

    private func send() {
        if runner.busy { runner.cancel(); return }
        let q = text
        text = ""
        runner.ask(q)
    }
}

/// Три точки «печатает…» — анимация только пока Claude думает.
struct TypingDots: View {
    @State private var on = false

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { i in
                Circle().fill(.white.opacity(0.6)).frame(width: 6, height: 6)
                    .scaleEffect(on ? 1 : 0.5)
                    .animation(.easeInOut(duration: 0.5).repeatForever().delay(Double(i) * 0.15), value: on)
            }
        }
        .padding(.vertical, 4)
        .onAppear { on = true }
    }
}

/// Та же звёздочка, что у мухи, — для SwiftUI.
struct StarburstShape: Shape {
    func path(in rect: CGRect) -> Path {
        let r = min(rect.width, rect.height) / 2
        var t = CGAffineTransform(translationX: rect.midX, y: rect.midY).scaledBy(x: 1, y: -1)
        guard let p = FlyController.starburst(radius: r).copy(using: &t) else { return Path() }
        return Path(p)
    }
}
