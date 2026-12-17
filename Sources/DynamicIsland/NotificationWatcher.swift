import AppKit
import ApplicationServices

struct IslandNotification: Identifiable {
    let id = UUID()
    let appName: String
    let title: String
    let body: String
    let icon: NSImage?
    let bundleID: String?
    /// Системный баннер — нажимаем на него, чтобы выполнить действие по умолчанию.
    let element: AXUIElement?
    /// Кнопки уведомления («Ответить», «Отклонить», «Отложить»…), как их отдаёт система.
    var actions: [NotificationAction] = []

    var key: String { "\(appName)|\(title)|\(body)" }

    /// Входящий звонок (FaceTime / «Телефон» через iPhone).
    var isCall: Bool {
        let callApps = ["com.apple.FaceTime", "com.apple.mobilephone", "com.apple.TelephonyUtilities"]
        let name = appName.lowercased(), text = (title + " " + body).lowercased()
        let appIsCall = callApps.contains(bundleID ?? "") || ["facetime", "phone", "телефон"].contains(name)
        let words = ["call", "calling", "звон", "вызов"]
        return appIsCall && (words.contains { text.contains($0) } || actions.contains { $0.isAccept })
    }

    /// «Сообщения» — на них можно ответить прямо из острова.
    var isMessage: Bool {
        bundleID == "com.apple.MobileSMS" || ["messages", "сообщения"].contains(appName.lowercased())
    }
}

/// Кнопка уведомления: либо именованное действие баннера, либо его дочерняя кнопка.
struct NotificationAction: Identifiable {
    let id = UUID()
    let title: String
    let rawName: String?        // "Name:Accept\nTarget:…" — для AXUIElementPerformAction
    let button: AXUIElement?    // или сама кнопка — нажимаем AXPress
    let owner: AXUIElement

    private var t: String { title.lowercased() }
    // Смысл кнопки зависит от приложения: в звонке «Ответить» — принять, в «Сообщениях» — написать ответ.
    var isAccept: Bool { ["accept", "answer", "принять", "ответить"].contains { t.hasPrefix($0) } }
    var isDecline: Bool { ["decline", "reject", "отклонить", "сбросить"].contains { t.hasPrefix($0) } }
    var isReply: Bool { t.hasPrefix("reply") || t == "ответить" }

    @discardableResult
    func perform() -> Bool {
        if let b = button { return AXUIElementPerformAction(b, kAXPressAction as CFString) == .success }
        if let n = rawName { return AXUIElementPerformAction(owner, n as CFString) == .success }
        return false
    }
}

/// Ловит баннеры уведомлений через Универсальный доступ (Accessibility):
/// следит за окнами процесса «Центр уведомлений» и читает тексты появившихся баннеров.
/// Базу уведомлений macOS не трогаем — для неё нужен «Полный доступ к диску».
final class NotificationWatcher {
    var onNotification: ((IslandNotification) -> Void)?
    /// Уведомление пропало из «Центра уведомлений» (звонок закончился, на него ответили на iPhone…).
    var onGone: ((String) -> Void)?
    var onTrustChange: ((Bool) -> Void)?

    private static let ncBundleID = "com.apple.notificationcenterui"
    private static let debugMarker = "DI-TEST"

    private var observer: AXObserver?
    private var trustTimer: Timer?
    private var scanWork: DispatchWorkItem?
    private var seen: [String: Date] = [:]
    private var visibleKeys = Set<String>()

    private(set) var isTrusted = false

    func start() {
        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if AXIsProcessTrustedWithOptions(prompt) {
            setTrusted(true)
            attach()
        } else {
            setTrusted(false)
            trustTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] t in
                guard AXIsProcessTrusted() else { return }
                t.invalidate()
                self?.setTrusted(true)
                self?.attach()
            }
        }

        // «Центр уведомлений» может перезапуститься — переподключаемся.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.bundleIdentifier == Self.ncBundleID, self?.isTrusted == true {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.attach() }
            }
        }
    }

    private func setTrusted(_ value: Bool) {
        if Self.debugEnabled { Self.debugLog("\(Date()) accessibility trusted=\(value)") }
        isTrusted = value
        onTrustChange?(value)
    }

    // MARK: Наблюдение

    private func attach() {
        if let old = observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(old), .defaultMode)
            observer = nil
        }
        guard let nc = NSRunningApplication.runningApplications(withBundleIdentifier: Self.ncBundleID).first
        else { return }

        let pid = nc.processIdentifier
        var obs: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            Unmanaged<NotificationWatcher>.fromOpaque(refcon).takeUnretainedValue().scheduleScan()
        }
        let created = AXObserverCreate(pid, callback, &obs)
        if Self.debugEnabled { Self.debugLog("\(Date()) attach pid=\(pid) observer=\(created.rawValue)") }
        guard created == .success, let obs else { return }

        let app = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for name in [kAXWindowCreatedNotification, kAXCreatedNotification,
                     kAXUIElementDestroyedNotification, kAXLayoutChangedNotification] {
            AXObserverAddNotification(obs, app, name as CFString, refcon)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        observer = obs
        scheduleScan()
    }

    /// Пачку событий склеиваем в один проход; второй проход — когда баннер дорисовался.
    private func scheduleScan() {
        scanWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.scan()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self?.scan() }
        }
        scanWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    private func scan() {
        guard let nc = NSRunningApplication.runningApplications(withBundleIdentifier: Self.ncBundleID).first
        else { return }
        let app = AXUIElementCreateApplication(nc.processIdentifier)
        let windows: [AXUIElement] = Self.attr(app, kAXWindowsAttribute) ?? []

        var banners: [AXUIElement] = []
        var budget = 400
        for w in windows { Self.findBanners(in: w, depth: 0, budget: &budget, into: &banners) }

        if Self.debugEnabled { debugDump(windows) }
        if Self.messengerDebug { structureDump(windows, banners: banners) }

        // Открыт сам «Центр уведомлений» со списком — это не новые уведомления.
        guard banners.count <= 3 else { return }

        let now = Date()
        seen = seen.filter { now.timeIntervalSince($0.value) < 600 }
        var current = Set<String>()

        for banner in banners {
            guard let n = Self.parse(banner) else { continue }
            let key = n.key
            let isNew = !(visibleKeys.contains(key) || seen[key] != nil)
            current.insert(key)
            if isNew {
                seen[key] = now
                if Self.debugEnabled, key.contains(Self.debugMarker) {
                    Self.debugLog("PARSED app=\(n.appName) bundle=\(n.bundleID ?? "-") icon=\(n.icon != nil) title=\(n.title) body=\(n.body)")
                }
                onNotification?(n)
            }
            // Уведомление уже в острове — системный баннер справа сверху не нужен.
            // Алерты с кнопками (напоминания, календарь) не трогаем.
            // Звонок тоже не закрываем: без системного баннера нечем будет ответить.
            if hideSystemBanners, n.canBannerReply {
                // Telegram/WhatsApp: баннер нужен живым, чтобы ответить из острова, — уводим за край экрана.
                Self.hide(banner)
            } else if hideSystemBanners, !n.isCall,
               (Self.attr(banner, kAXSubroleAttribute) as String?) == "AXNotificationCenterBanner" {
                let closed = Self.close(banner)
                if Self.debugEnabled, key.contains(Self.debugMarker) { Self.debugLog("CLOSE banner=\(closed)") }
            }
        }
        for gone in visibleKeys.subtracting(current) { onGone?(gone) }
        visibleKeys = current
    }

    /// Кнопки баннера: именованные действия («Name:Accept…») и дочерние кнопки.
    private static func actions(of banner: AXUIElement) -> [NotificationAction] {
        let skip = ["show details", "show", "close", "clear", "options", "закрыть", "показать", "параметры", "очистить"]
        var result: [NotificationAction] = []
        var names: CFArray?
        if AXUIElementCopyActionNames(banner, &names) == .success, let list = names as? [String] {
            for raw in list where raw.hasPrefix("Name:") {
                let title = raw.dropFirst(5).components(separatedBy: "\n").first ?? ""
                guard !title.isEmpty, !skip.contains(title.lowercased()) else { continue }
                result.append(NotificationAction(title: title, rawName: raw, button: nil, owner: banner))
            }
        }
        var budget = 60
        func walk(_ el: AXUIElement, _ depth: Int) {
            guard depth < 6, budget > 0 else { return }
            budget -= 1
            if (attr(el, kAXRoleAttribute) as String?) == kAXButtonRole {
                let title = (attr(el, kAXTitleAttribute) as String?).flatMap { $0.isEmpty ? nil : $0 }
                    ?? (attr(el, kAXDescriptionAttribute) as String?) ?? ""
                if !title.isEmpty, !skip.contains(title.lowercased()),
                   !result.contains(where: { $0.title == title }) {
                    result.append(NotificationAction(title: title, rawName: nil, button: el, owner: banner))
                }
            }
            for c in (attr(el, kAXChildrenAttribute) as [AXUIElement]? ?? []) { walk(c, depth + 1) }
        }
        walk(banner, 0)
        return Array(result.prefix(4))
    }

    // MARK: Скрытие системных баннеров

    private static let hideKey = "hideSystemBanners"

    var hideSystemBanners: Bool {
        get { UserDefaults.standard.object(forKey: Self.hideKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.hideKey) }
    }

    /// Нажимает «Закрыть» у баннера. Имя действия выглядит как "Name:Close\nTarget:…".
    // MARK: Спрятать баннер, не закрывая (для ответа из острова)

    private static let hiddenY: CGFloat = -3000

    private static func window(of el: AXUIElement) -> AXUIElement? {
        attr(el, kAXWindowAttribute)
    }

    /// Окно баннера — за верхний край экрана: баннер жив (можно ответить), но не виден.
    static func hide(_ banner: AXUIElement) {
        guard let win = window(of: banner) else { return }
        var pos = CGPoint.zero
        if let v: AXValue = attr(win, kAXPositionAttribute) { AXValueGetValue(v, .cgPoint, &pos) }
        guard pos.y != hiddenY else { return }
        var target = CGPoint(x: pos.x, y: hiddenY)
        AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &target)!)
    }

    /// Ответ не понадобился: закрываем спрятанный баннер и возвращаем окно на место.
    static func discardHidden(_ n: IslandNotification) {
        if let b = n.element { _ = close(b) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { _ = restoreWindows() }
    }

    enum ReplyResult { case sent, noField, failed }

    /// Ответ через баннер: «Ответить» → поле ввода → наш текст → «Отправить».
    /// Работает с любым мессенджером, у которого в уведомлении есть быстрый ответ.
    static func replyViaBanner(_ n: IslandNotification, text: String, done: @escaping (ReplyResult) -> Void) {
        guard let banner = n.element, let reply = n.actions.first(where: \.isReply) else { return done(.failed) }
        let win = window(of: banner)
        guard reply.perform() else { return done(.failed) }

        // Поле ввода появляется не сразу — ждём до 2 секунд.
        func attempt(_ tries: Int) {
            let root = win ?? banner
            if let field = findField(in: root) {
                if messengerDebugOn { logStructure(root, note: "reply field found") }
                AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, text as CFString)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    var ok = false
                    if let send = findSendButton(in: root) {
                        ok = AXUIElementPerformAction(send, kAXPressAction as CFString) == .success
                    }
                    if !ok { ok = AXUIElementPerformAction(field, kAXConfirmAction as CFString) == .success }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        _ = restoreWindows()
                        done(ok ? .sent : .failed)
                    }
                }
            } else if tries < 20 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { attempt(tries + 1) }
            } else {
                if messengerDebugOn { logStructure(root, note: "NO reply field") }
                _ = restoreWindows()
                done(.noField)
            }
        }
        attempt(0)
    }

    private static func findField(in el: AXUIElement, depth: Int = 0) -> AXUIElement? {
        guard depth < 14 else { return nil }
        let role: String = attr(el, kAXRoleAttribute) ?? ""
        if role == kAXTextFieldRole || role == kAXTextAreaRole { return el }
        for c in (attr(el, kAXChildrenAttribute) as [AXUIElement]?) ?? [] {
            if let f = findField(in: c, depth: depth + 1) { return f }
        }
        return nil
    }

    private static func findSendButton(in el: AXUIElement, depth: Int = 0) -> AXUIElement? {
        guard depth < 14 else { return nil }
        let role: String = attr(el, kAXRoleAttribute) ?? ""
        if role == kAXButtonRole {
            let label = ((attr(el, kAXTitleAttribute) as String?) ?? "") + " " + ((attr(el, kAXDescriptionAttribute) as String?) ?? "")
            let l = label.lowercased()
            if ["send", "отправить", "reply", "ответить"].contains(where: { l.contains($0) }) { return el }
        }
        for c in (attr(el, kAXChildrenAttribute) as [AXUIElement]?) ?? [] {
            if let b = findSendButton(in: c, depth: depth + 1) { return b }
        }
        return nil
    }

    private static var messengerDebugOn: Bool {
        FileManager.default.fileExists(atPath: logDir.appendingPathComponent("messenger-debug").path)
    }

    /// Устройство окна после нажатия «Ответить» (без текста) — чтобы чинить по журналу.
    private static func logStructure(_ root: AXUIElement, note: String) {
        var lines: [String] = []
        var budget = 300
        var mentions = false
        redacted(root, depth: 0, budget: &budget, into: &lines, mentions: &mentions)
        let entry = "=== \(Date()) REPLY: \(note)\n" + lines.joined(separator: "\n") + "\n"
        let url = logDir.appendingPathComponent("messenger-structure.log")
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(entry.data(using: .utf8)!); try? h.close()
        } else { try? entry.write(to: url, atomically: true, encoding: .utf8) }
    }

    private static func close(_ banner: AXUIElement) -> Bool {
        var names: CFArray?
        guard AXUIElementCopyActionNames(banner, &names) == .success,
              let actions = names as? [String],
              let action = actions.first(where: {
                  $0.hasPrefix("Name:Close") || $0.hasPrefix("Name:Закрыть") || $0 == "AXCancel"
              })
        else { return false }
        return AXUIElementPerformAction(banner, action as CFString) == .success
    }

    // MARK: Разбор дерева

    static func findBanners(in el: AXUIElement, depth: Int, budget: inout Int, into out: inout [AXUIElement]) {
        guard depth < 10, budget > 0 else { return }
        budget -= 1
        let subrole: String = attr(el, kAXSubroleAttribute) ?? ""
        if subrole.hasPrefix("AXNotificationCenterBanner") && subrole != "AXNotificationCenterBannerStack"
            || subrole.hasPrefix("AXNotificationCenterAlert") {
            out.append(el)
            return
        }
        let children: [AXUIElement] = attr(el, kAXChildrenAttribute) ?? []
        for c in children { findBanners(in: c, depth: depth + 1, budget: &budget, into: &out) }
    }

    /// Баннер в macOS 26: AXGroup (sub=AXNotificationCenterBanner),
    /// desc = "Приложение, Заголовок, Подзаголовок, Текст",
    /// дочерние AXStaticText с id = title / subtitle / body.
    private static func parse(_ banner: AXUIElement) -> IslandNotification? {
        var fields: [String: String] = [:]
        var loose: [String] = []
        var budget = 80
        collectTexts(banner, depth: 0, budget: &budget, fields: &fields, loose: &loose)
        let desc: String = attr(banner, kAXDescriptionAttribute) ?? ""

        let title = fields["title"] ?? loose.first ?? ""
        let body = [fields["subtitle"], fields["body"] ?? (fields["title"] == nil ? loose.dropFirst().first : nil)]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        if title.isEmpty && body.isEmpty && desc.isEmpty { return nil }

        // Имя приложения — часть описания до заголовка.
        var appName = ""
        if !title.isEmpty, let r = desc.range(of: ", " + title) {
            appName = String(desc[desc.startIndex..<r.lowerBound])
        } else if let first = desc.components(separatedBy: ", ").first, first != title {
            appName = first
        }
        let app = findApp(named: appName)

        return IslandNotification(
            appName: appName.isEmpty ? "Notification" : appName,
            title: title,
            body: body,
            icon: app.icon,
            bundleID: app.bundleID,
            element: banner,
            actions: actions(of: banner)
        )
    }

    /// Ищет приложение по видимому имени: среди запущенных, затем в папках программ.
    private static func findApp(named name: String) -> (icon: NSImage?, bundleID: String?) {
        guard !name.isEmpty else { return (nil, nil) }
        if let running = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name }) {
            return (running.icon, running.bundleIdentifier)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let dirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities",
                    "/Applications/Utilities", "\(home)/Applications"]
        for dir in dirs {
            let path = "\(dir)/\(name).app"
            if FileManager.default.fileExists(atPath: path) {
                return (NSWorkspace.shared.icon(forFile: path), Bundle(path: path)?.bundleIdentifier)
            }
        }
        return (nil, nil)
    }

    private static func collectTexts(_ el: AXUIElement, depth: Int, budget: inout Int,
                                     fields: inout [String: String], loose: inout [String]) {
        guard depth < 8, budget > 0 else { return }
        budget -= 1
        let role: String = attr(el, kAXRoleAttribute) ?? ""
        if role == kAXStaticTextRole, let v: String = attr(el, kAXValueAttribute) {
            let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
            let id: String = attr(el, kAXIdentifierAttribute) ?? ""
            if !t.isEmpty {
                if ["title", "subtitle", "body"].contains(id) { fields[id] = t } else { loose.append(t) }
            }
        }
        let children: [AXUIElement] = attr(el, kAXChildrenAttribute) ?? []
        for c in children { collectTexts(c, depth: depth + 1, budget: &budget, fields: &fields, loose: &loose) }
    }

    /// Диагностика: можно ли сдвинуть окно баннера (чтобы прятать его, не закрывая).
    static func probeWindows() -> String {
        guard let nc = NSRunningApplication.runningApplications(withBundleIdentifier: ncBundleID).first else { return "no NC" }
        let app = AXUIElementCreateApplication(nc.processIdentifier)
        let windows: [AXUIElement] = attr(app, kAXWindowsAttribute) ?? []
        var out = ["windows=\(windows.count)"]
        for (i, win) in windows.enumerated() {
            var pos = CGPoint.zero, size = CGSize.zero
            if let v: AXValue = attr(win, kAXPositionAttribute) { AXValueGetValue(v, .cgPoint, &pos) }
            if let v: AXValue = attr(win, kAXSizeAttribute) { AXValueGetValue(v, .cgSize, &size) }
            var settable: DarwinBoolean = false
            AXUIElementIsAttributeSettable(win, kAXPositionAttribute as CFString, &settable)
            var banners: [AXUIElement] = []
            var budget = 200
            findBanners(in: win, depth: 0, budget: &budget, into: &banners)
            var moved = "skip"
            if settable.boolValue && !banners.isEmpty {
                var target = CGPoint(x: pos.x, y: -3000)
                let val = AXValueCreate(.cgPoint, &target)!
                let err = AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, val)
                var after = CGPoint.zero
                if let v: AXValue = attr(win, kAXPositionAttribute) { AXValueGetValue(v, .cgPoint, &after) }
                moved = "err=\(err.rawValue) after=\(after)"
            }
            out.append("#\(i) pos=\(pos) size=\(size) positionSettable=\(settable.boolValue) banners=\(banners.count) move=\(moved)")
        }
        return out.joined(separator: "\n")
    }

    /// Вернуть окна «Центра уведомлений» на место (x как было, y = 0).
    static func restoreWindows() -> String {
        guard let nc = NSRunningApplication.runningApplications(withBundleIdentifier: ncBundleID).first else { return "no NC" }
        let app = AXUIElementCreateApplication(nc.processIdentifier)
        let windows: [AXUIElement] = attr(app, kAXWindowsAttribute) ?? []
        var out = ["windows=\(windows.count)"]
        for win in windows {
            var pos = CGPoint.zero
            if let v: AXValue = attr(win, kAXPositionAttribute) { AXValueGetValue(v, .cgPoint, &pos) }
            if pos.y != 0 {
                var p = CGPoint(x: pos.x, y: 0)
                let err = AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &p)!)
                out.append("was \(pos) -> restored err=\(err.rawValue)")
            } else {
                out.append("ok at \(pos)")
            }
        }
        return out.joined(separator: "\n")
    }

    static func attr<T>(_ el: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    // MARK: Действия

    /// Нажимает на системный баннер (откроет нужный чат/письмо); иначе — просто открывает приложение.
    static func open(_ n: IslandNotification) {
        if let el = n.element, AXUIElementPerformAction(el, kAXPressAction as CFString) == .success { return }
        if let id = n.bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }

    // MARK: Отладка
    // Включается файлом ~/Library/Logs/DynamicIsland/debug. Пишет дерево окна,
    // только если в нём есть метка DI-TEST, — настоящие уведомления в лог не попадают.

    private static var logDir: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DynamicIsland")
    }
    private static var debugEnabled: Bool {
        FileManager.default.fileExists(atPath: logDir.appendingPathComponent("debug").path)
    }

    private func debugDump(_ windows: [AXUIElement]) {
        var lines: [String] = []
        var budget = 400
        for w in windows { Self.dump(w, depth: 0, budget: &budget, into: &lines) }
        let text = lines.joined(separator: "\n")
        guard text.contains(Self.debugMarker) else { return }
        Self.debugLog("=== \(Date())\n\(text)")
    }

    private static func debugLog(_ line: String) {
        let url = logDir.appendingPathComponent("ax-dump.log")
        let entry = line + "\n"
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(entry.data(using: .utf8)!); try? h.close()
        } else {
            try? entry.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    // MARK: Диагностика мессенджеров (без текста сообщений)
    // Включается файлом ~/Library/Logs/DynamicIsland/messenger-debug. Пишет только устройство
    // баннеров WhatsApp/Telegram: типы элементов и длину текста — сами сообщения не сохраняются.

    private static var messengerDebug: Bool {
        FileManager.default.fileExists(atPath: logDir.appendingPathComponent("messenger-debug").path)
    }
    private var lastStructure = ""

    private func structureDump(_ windows: [AXUIElement], banners: [AXUIElement]) {
        var lines: [String] = []
        var budget = 400
        var mentions = false
        for w in windows { Self.redacted(w, depth: 0, budget: &budget, into: &lines, mentions: &mentions) }
        guard mentions else { return }
        var parsed: [String] = []
        for b in banners {
            if let n = Self.parse(b) {
                parsed.append("app=\(n.appName) bundle=\(n.bundleID ?? "-") title=\(n.title.count)ch body=\(n.body.count)ch")
            } else {
                parsed.append("PARSE FAILED")
            }
        }
        let text = "banners=\(banners.count) parsed=\(parsed)\n" + lines.joined(separator: "\n")
        guard text != lastStructure else { return }
        lastStructure = text
        let url = Self.logDir.appendingPathComponent("messenger-structure.log")
        let entry = "=== \(Date())\n\(text)\n"
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(entry.data(using: .utf8)!); try? h.close()
        } else {
            try? entry.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private static func redacted(_ el: AXUIElement, depth: Int, budget: inout Int, into out: inout [String], mentions: inout Bool) {
        guard depth < 12, budget > 0 else { return }
        budget -= 1
        let role: String = attr(el, kAXRoleAttribute) ?? "?"
        let sub: String = attr(el, kAXSubroleAttribute) ?? ""
        let ident: String = attr(el, kAXIdentifierAttribute) ?? ""
        let desc: String = attr(el, kAXDescriptionAttribute) ?? ""
        let val: String = attr(el, kAXValueAttribute) ?? ""
        let low = (desc + " " + val).lowercased()
        if low.contains("whatsapp") || low.contains("telegram") { mentions = true }
        // Из описания оставляем только первое слово до запятой (имя приложения), остальное — длина.
        let appPart = desc.split(separator: ",").first.map(String.init) ?? ""
        let isApp = ["whatsapp", "telegram"].contains { appPart.lowercased().contains($0) }
        let descOut = desc.isEmpty ? "" : (isApp ? "\(appPart)+\(desc.count - appPart.count)ch" : "\(desc.count)ch")
        var actions: CFArray?
        AXUIElementCopyActionNames(el, &actions)
        let acts = ((actions as? [String]) ?? []).map { $0.components(separatedBy: "\n").first ?? $0 }.joined(separator: ",")
        out.append(String(repeating: "  ", count: depth) +
                   "\(role) sub=\(sub) id=\(ident) desc=\(descOut) val=\(val.isEmpty ? "" : "\(val.count)ch") actions=\(acts)")
        let children: [AXUIElement] = attr(el, kAXChildrenAttribute) ?? []
        for c in children { redacted(c, depth: depth + 1, budget: &budget, into: &out, mentions: &mentions) }
    }

    private static func dump(_ el: AXUIElement, depth: Int, budget: inout Int, into out: inout [String]) {
        guard depth < 12, budget > 0 else { return }
        budget -= 1
        let role: String = attr(el, kAXRoleAttribute) ?? "?"
        let sub: String = attr(el, kAXSubroleAttribute) ?? ""
        let desc: String = attr(el, kAXDescriptionAttribute) ?? ""
        let val: String = attr(el, kAXValueAttribute) ?? ""
        let ident: String = attr(el, kAXIdentifierAttribute) ?? ""
        var actions: CFArray?
        AXUIElementCopyActionNames(el, &actions)
        let acts = (actions as? [String])?.joined(separator: ",") ?? ""
        out.append(String(repeating: "  ", count: depth) +
                   "\(role) sub=\(sub) id=\(ident) desc=\(desc) val=\(val) actions=\(acts)")
        let children: [AXUIElement] = attr(el, kAXChildrenAttribute) ?? []
        for c in children { dump(c, depth: depth + 1, budget: &budget, into: &out) }
    }
}
