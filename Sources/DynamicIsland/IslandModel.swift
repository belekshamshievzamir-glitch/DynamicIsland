import AppKit
import Combine
import SwiftUI

final class IslandModel: ObservableObject {
    enum Mode: Equatable {
        case closed
        case compactMusic
        case compactCharging
        case compactTimer
        case compactDownload
        case compactClaude
        case compactPrivacy
        case compactFly      // муха сидит в острове
        case activity
        case unlock
        case notification
        case volume          // индикатор громкости или яркости (см. hudKind)
        case screenshot
        case landed          // только что скачанный файл
        case clip            // умный буфер: подсказка к скопированному
        case shelfDrop
        case convert         // карточка конвертации файла
        case expanded

        /// Большие режимы рисуются стеклом Liquid Glass; маленькие — чёрные, чтобы сливаться с вырезом.
        var isLarge: Bool {
            [.notification, .volume, .screenshot, .landed, .clip, .shelfDrop, .convert, .expanded].contains(self)
        }
    }

    enum HUDKind { case volume, brightness }

    /// Вкладки раскрытого острова.
    enum Tab: String, CaseIterable {
        case home, shelf, clipboard, mirror
        var icon: String {
            switch self {
            case .home: return "house.fill"
            case .shelf: return "tray.fill"
            case .clipboard: return "list.clipboard.fill"
            case .mirror: return "camera.fill"
            }
        }
    }

    /// Ширина каждого «крыла» острова по бокам выреза для коротких событий.
    static let activitySide: CGFloat = 126

    /// Высоты секций раскрытого острова — общие для модели и вида.
    enum Section {
        static let player: CGFloat = 150
        static let playerNoProgress: CGFloat = 118
        static let idle: CGFloat = 80
        static let quickActions: CGFloat = 44
        static let strip: CGFloat = 34
        static let timer: CGFloat = 54
        static let shelfTab: CGFloat = 104
        static let emptyTab: CGFloat = 60
        static let clipboardRow: CGFloat = 30
        static let mirror: CGFloat = 196
        static let bottom: CGFloat = 12
    }

    @Published var notchSize: CGSize
    @Published var hasNotch = true
    @Published var isExpanded = false {
        didSet {
            if !isExpanded && tab == .mirror { tab = .home }   // камеру не держим включённой
            // Скорость сети считаем только пока остров раскрыт.
            if isExpanded && Feature.network.isOn { network.startSampling() } else { network.stopSampling() }
        }
    }
    @Published var tab: Tab = .home
    /// Содержимое вкладки едет за пальцами во время свайпа.
    @Published var swipeOffset: CGFloat = 0

    /// Соседняя вкладка. Зеркало свайпом не открывается — иначе камера включалась бы случайно.
    func switchTab(by step: Int) -> Bool {
        let order = Tab.allCases
        guard let i = order.firstIndex(of: tab), order.indices.contains(i + step) else { return false }
        let next = order[i + step]
        guard next != .mirror else { return false }
        tab = next
        return true
    }
    @Published private(set) var chargingFlash = false
    @Published private(set) var notification: IslandNotification?
    @Published private(set) var notificationsAllowed = false
    @Published private(set) var activity: IslandActivity?
    @Published private(set) var volumeHUD = false
    @Published private(set) var hudKind: HUDKind = .volume
    @Published private(set) var screenshot: URL?
    /// Состояние каждой сессии Claude Code отдельно: одна может ждать вас, пока другая работает.
    private struct ClaudeSession {
        var since: Date?          // работает с…
        var lastSeen = Date()     // последний сигнал
        var attention: String?    // ждёт вас: «Needs permission», «Your turn»…
        var attentionAt = Date()
    }
    @Published private var claudeSessions: [String: ClaudeSession] = [:]
    private var claudeWatch: Timer?

    /// Какая-то сессия работает — с какого момента (самая ранняя).
    var claudeSince: Date? { claudeSessions.values.compactMap(\.since).min() }
    /// Какая-то сессия ждёт вас — показываем её просьбу (приоритетнее «работает»).
    var claudeAttention: String? {
        claudeSessions.values.filter { $0.attention != nil }
            .max { $0.attentionAt < $1.attentionAt }?.attention
    }
    @Published var dropTargeting = false

    /// Муха Claude «живёт» в острове (её положили туда перетаскиванием). Запоминается.
    @Published var flyDocked: Bool = UserDefaults.standard.bool(forKey: "flyDocked") {
        didSet { UserDefaults.standard.set(flyDocked, forKey: "flyDocked") }
    }
    /// Муху тащат над вырезом — остров подсвечивается, показывая, что её можно отпустить.
    @Published var flyDockHover = false
    /// Муху вытаскивают из острова — остров не схлопываем, пока тянут.
    @Published var flyDragging = false
    @Published private(set) var unlocking = false
    @Published private(set) var yielding = false

    @Published var liquidGlass: Bool = Feature.liquidGlass.isOn {
        didSet { Feature.liquidGlass.isOn = liquidGlass }
    }

    let player = NowPlayingService()
    let battery = BatteryService()
    let notifications = NotificationWatcher()
    let volume = VolumeService()
    let brightness = BrightnessService()
    let privacy = PrivacyMonitor()
    let timer = TimerService()
    let calendar = CalendarService()
    let shelf = ShelfStore()
    let downloads = DownloadWatcher()
    private let downloadsFolder = DownloadsFolderWatcher()
    private let iCloudDownloads = DownloadsFolderWatcher(folder: DownloadsFolderWatcher.iCloudDownloads)
    private let iCloudIsland = DownloadsFolderWatcher(folder: DownloadsFolderWatcher.iCloudIsland)
    private let iCloudRoot = DownloadsFolderWatcher(folder: DownloadsFolderWatcher.iCloud, cloudOriginOnly: true)
    private let telegramFolder = DownloadsFolderWatcher(folder: DownloadsFolderWatcher.telegram)
    let clipboard = ClipboardHistory()
    let weather = WeatherService()
    let unread = UnreadBadges()
    let network = NetworkMonitor()
    private let screenshots = ScreenshotWatcher()
    private let system = SystemEvents()

    /// Остров на экране блокировки (отдельное окно). Если система не дала его показать —
    /// анимация успеха играется в обычном острове после разблокировки.
    let lockState = LockState()
    var lockScreenAvailable = false

    private var bag = Set<AnyCancellable>()
    private var flashWork: DispatchWorkItem?
    private var notificationWork: DispatchWorkItem?
    private var volumeWork: DispatchWorkItem?
    private var activityWork: DispatchWorkItem?
    private var screenshotWork: DispatchWorkItem?
    private var yieldWork: DispatchWorkItem?
    private var unlockWork: DispatchWorkItem?
    private var lockWork: DispatchWorkItem?
    private var queue: [IslandNotification] = []
    private var activityQueue: [IslandActivity] = []
    private var capsOn = NSEvent.modifierFlags.contains(.capsLock)

    init(notchSize: CGSize) {
        self.notchSize = notchSize

        let publishers: [ObservableObjectPublisher] = [
            player.objectWillChange, battery.objectWillChange, volume.objectWillChange,
            brightness.objectWillChange, privacy.objectWillChange, timer.objectWillChange,
            calendar.objectWillChange, shelf.objectWillChange, downloads.objectWillChange,
            unread.objectWillChange, network.objectWillChange,
            clipboard.objectWillChange, weather.objectWillChange,
        ]
        for p in publishers {
            p.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
        }

        battery.onPluggedIn = { [weak self] in self?.flashCharging() }
        battery.onLow = { [weak self] level in
            self?.show(IslandActivity(icon: level <= 10 ? "battery.0percent" : "battery.25percent",
                                      tint: .red, title: "Low Battery", detail: "\(level)%", duration: 3.5))
        }

        volume.onChange = { [weak self] in self?.showHUD(.volume) }
        brightness.onChange = { [weak self] in
            guard Feature.brightnessHUD.isOn else { return }
            self?.showHUD(.brightness)
        }
        if brightness.isAvailable {
            volume.onBrightnessKey = { [weak self] up in self?.brightness.step(up: up) }
        }

        timer.onFinish = { [weak self] title, detail, kind in
            if kind == .focus { NotificationCenter.default.post(name: .buddyCheer, object: nil) }
            let icon = kind == .plain ? "timer" : (kind == .focus ? "cup.and.saucer.fill" : "brain.head.profile")
            let tint: Color = kind == .focus ? .appleGreen : .islandOrange
            self?.show(IslandActivity(icon: icon, tint: tint, title: title, detail: detail, duration: 5))
        }

        calendar.onSoon = { [weak self] e in
            self?.show(IslandActivity(icon: "calendar", tint: e.color,
                                      title: e.title, detail: CalendarService.when(e), duration: 6))
        }
        calendar.start()

        // Готовый файл из «Загрузок» — сразу на полку (событие показывает папочный наблюдатель).
        downloadsFolder.onNewFile = { [weak self] url in
            guard let self else { return }
            self.shelf.add([url])
            self.showLanded(url)
        }
        downloadsFolder.start()

        // С айфона через iCloud Drive: загрузки Safari, «Сохранить в Файлы», своя папка Dynamic Island.
        try? FileManager.default.createDirectory(at: DownloadsFolderWatcher.iCloudIsland, withIntermediateDirectories: true)
        for w in [iCloudDownloads, iCloudIsland, iCloudRoot] {
            w.onNewFile = { [weak self] url in
                guard let self, Feature.iPhoneFiles.isOn else { return }
                self.shelf.add([url])
                self.showLanded(url, fromIPhone: true)
            }
            w.start()
        }

        // Telegram Desktop — то же самое; если его папки ещё нет, запустим, когда появится.
        telegramFolder.onNewFile = downloadsFolder.onNewFile
        telegramFolder.start()
        downloadsFolder.onFolderEvent = { [weak self] in
            guard let self, !self.telegramFolder.isRunning else { return }
            self.telegramFolder.start()
        }
        downloads.start()

        screenshots.onScreenshot = { [weak self] url in self?.showScreenshot(url) }
        screenshots.start()

        clipboard.onNewText = { [weak self] text in
            guard Feature.smartClipboard.isOn, let s = ClipSuggestion.detect(text) else { return }
            self?.showClip(s)
        }
        clipboard.start()

        weather.onPrecipSoon = { [weak self] minutes, snow in
            guard Feature.rainAlerts.isOn else { return }
            self?.show(IslandActivity(icon: snow ? "cloud.snow.fill" : "cloud.rain.fill", tint: .islandBlue,
                                      title: snow ? "Snow soon" : "Rain soon",
                                      detail: "in \(minutes) min", duration: 6))
        }
        weather.start()

        unread.onIncrease = { [weak self] badge, delta in
            guard let self, Feature.unread.isOn else { return }
            // Уведомление от этого приложения уже было — второй раз не сообщаем.
            if let (app, at) = self.lastNotified, Date().timeIntervalSince(at) < 10,
               badge.name.localizedCaseInsensitiveContains(app) || app.localizedCaseInsensitiveContains(badge.name) { return }
            self.show(IslandActivity(icon: "bubble.left.and.bubble.right.fill", tint: .islandBlue,
                                     title: badge.name, detail: "\(badge.label) unread", duration: 3))
        }
        unread.start()

        network.onEvent = { [weak self] e in
            switch e {
            case .offline: self?.show(IslandActivity(icon: "wifi.slash", tint: .red, title: "No internet", detail: "Offline", duration: 4))
            case .online: self?.show(IslandActivity(icon: "wifi", tint: .appleGreen, title: "Back online", detail: "", duration: 2))
            case .vpnOff: self?.show(IslandActivity(icon: "lock.open.fill", tint: .islandOrange, title: "VPN", detail: "Disconnected", duration: 4))
            case .vpnOn: self?.show(IslandActivity(icon: "lock.shield.fill", tint: .appleGreen, title: "VPN", detail: "Connected", duration: 2))
            }
        }
        network.start()

        system.onActivity = { [weak self] a in self?.show(a) }
        system.onUnlock = { [weak self] in self?.screenUnlocked() }
        system.onLock = { [weak self] in self?.screenLocked() }
        system.onAudioDevice = { [weak self] in self?.yieldToSystem() }
        system.start()

        notifications.onTrustChange = { [weak self] ok in self?.notificationsAllowed = ok }
        notifications.onNotification = { [weak self] n in self?.enqueue(n) }
        notifications.onGone = { [weak self] key in
            // Звонок закончился или на него ответили на iPhone — убираем.
            guard let self, let n = self.notification, n.isCall, n.key == key else { return }
            self.dismissNotification()
        }
        notifications.start()

        // Caps Lock: событие изменения модификаторов, без опроса.
        NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] e in self?.flagsChanged(e) }
        NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in self?.flagsChanged(e); return e }
    }

    var mode: Mode {
        if dropTargeting { return .shelfDrop }
        if unlocking { return .unlock }
        if flyDockHover && !flyDragging { return .compactFly }
        if yielding { return .closed }
        if volumeHUD { return .volume }
        if !convertFiles.isEmpty { return .convert }
        if screenshot != nil { return .screenshot }
        if landed != nil { return .landed }
        if clip != nil { return .clip }
        if notification != nil { return .notification }
        if activity != nil { return .activity }
        if isExpanded { return .expanded }
        if chargingFlash { return .compactCharging }
        if timer.isActive { return .compactTimer }
        if !downloads.items.isEmpty { return .compactDownload }
        if (claudeSince != nil || claudeAttention != nil) && Feature.claude.isOn { return .compactClaude }
        if player.track?.isPlaying == true { return .compactMusic }
        if privacy.isActive { return .compactPrivacy }
        return .closed
    }

    /// Размер чёрной области острова (без «ушек» сверху).
    func size(for mode: Mode) -> CGSize {
        let n = notchSize
        let wide = max(n.width + 300, 490)
        switch mode {
        case .closed:
            return n
        case .compactMusic:
            return CGSize(width: n.width + 2 * 44, height: n.height)
        case .compactCharging:
            return CGSize(width: n.width + 2 * 82, height: n.height)
        case .compactTimer, .compactDownload:
            return CGSize(width: n.width + 2 * 56, height: n.height)
        case .compactClaude:
            return CGSize(width: n.width + 2 * (claudeAttention != nil ? 84 : 64), height: n.height)
        case .compactPrivacy:
            return CGSize(width: n.width + 2 * 26, height: n.height)
        case .compactFly:
            return CGSize(width: n.width + 2 * (flyDockHover ? 40 : 30), height: n.height)
        case .activity:
            return CGSize(width: n.width + 2 * Self.activitySide, height: n.height)
        case .unlock:
            return LockIslandView.cardSize(n)
        case .notification:
            guard let note = notification else { return CGSize(width: max(n.width + 270, 460), height: n.height + 80) }
            if note.isCall { return CGSize(width: max(n.width + 290, 480), height: n.height + 84) }
            let hasRow = replying || note.isMessage || note.canBannerReply || note.actions.contains { !$0.isReply }
            return CGSize(width: max(n.width + 270, 460), height: n.height + 80 + (hasRow ? 40 : 0))
        case .volume:
            return CGSize(width: max(n.width + 150, 340), height: n.height + 36)
        case .screenshot:
            return CGSize(width: max(n.width + 200, 400), height: n.height + 132)
        case .landed:
            return CGSize(width: max(n.width + 260, 460), height: n.height + 84)
        case .clip:
            return CGSize(width: max(n.width + 290, 490), height: n.height + 88)
        case .convert:
            return CGSize(width: max(n.width + 280, 480), height: n.height + 132)
        case .shelfDrop:
            return CGSize(width: wide, height: n.height + 112)
        case .expanded:
            var h = Section.bottom
            switch tab {
            case .home:
                if let t = player.track {
                    h += t.duration > 0 ? Section.player : Section.playerNoProgress
                } else {
                    h += Section.idle
                }
                if timer.isActive { h += Section.timer }   // кнопки таймеров убраны по просьбе
                h += Section.strip
            case .shelf:
                h += shelf.files.isEmpty ? Section.emptyTab : Section.shelfTab
            case .clipboard:
                h += clipboard.entries.isEmpty ? Section.emptyTab
                    : CGFloat(min(clipboard.entries.count, 6)) * Section.clipboardRow + 8
            case .mirror:
                h += Section.mirror
            }
            return CGSize(width: wide, height: n.height + h)
        }
    }

    // MARK: Уведомления

    private func enqueue(_ n: IslandNotification) {
        // Звонок важнее всего: показываем сразу, текущее уведомление ждёт в очереди.
        if n.isCall, let current = notification, !current.isCall {
            queue.insert(current, at: 0)
            present(n)
            return
        }
        if notification == nil { present(n) } else { queue.append(n) }
    }

    /// Пишем ответ прямо в острове (уведомление не прячется, пока пишете).
    @Published var replying = false

    /// Последнее уведомление: от какого приложения и когда (чтобы не дублировать «N unread»).
    private var lastNotified: (String, Date)?

    // MARK: Умный буфер

    @Published private(set) var clip: ClipSuggestion?
    private var clipWork: DispatchWorkItem?

    func showClip(_ s: ClipSuggestion) {
        clip = s
        clipWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hideClipIfIdle() }
        clipWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }

    /// Пользователь что-то делает в карточке (QR, перевод) — не прячем.
    func keepClip() { clipWork?.cancel() }

    private func hideClipIfIdle() {
        if isExpanded {
            let work = DispatchWorkItem { [weak self] in self?.hideClipIfIdle() }
            clipWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
        } else {
            clip = nil
        }
    }

    func dismissClip() {
        clipWork?.cancel()
        clip = nil
    }

    private func present(_ n: IslandNotification) {
        lastNotified = (n.appName, Date())
        notification = n
        replying = false
        // Звонок висит, пока не ответите, не отклоните или он сам не закончится.
        if n.isCall { notificationWork?.cancel() } else { scheduleHide(after: n.isMessage || n.canBannerReply ? 8 : 5.5) }
        if DebugSnapshot.enabled, n.title.contains("DI-TEST") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                MainActor.assumeIsolated {
                    if let self { DebugSnapshot.capture(model: self) }
                }
            }
        }
    }

    /// Пока курсор на острове — уведомление не прячем.
    private func scheduleHide(after delay: TimeInterval) {
        notificationWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.isExpanded || self.replying { self.scheduleHide(after: 1.5) } else { self.dismissNotification() }
        }
        notificationWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func dismissNotification() {
        notificationWork?.cancel()
        replying = false
        // Спрятанный баннер мессенджера больше не нужен — закрываем и возвращаем окно на место.
        if let n = notification, n.canBannerReply, n.element != nil, !replyInFlight {
            NotificationWatcher.discardHidden(n)
        }
        if queue.isEmpty {
            notification = nil
        } else {
            present(queue.removeFirst())
        }
    }

    func openNotification() {
        guard let n = notification else { return }
        NotificationWatcher.open(n)
        queue.removeAll()
        dismissNotification()
    }

    /// Нажали кнопку уведомления (Ответить/Отклонить в звонке, «Отложить» в напоминании…).
    func perform(_ action: NotificationAction) {
        if !action.perform(), let n = notification { NotificationWatcher.open(n) }
        dismissNotification()
    }

    /// Только для отладочных снимков.
    func debugSetNotification(_ n: IslandNotification?) { notification = n }

    func startReply() {
        replying = true
        notificationWork?.cancel()
    }

    private var replyInFlight = false

    func sendReply(_ text: String) {
        guard let n = notification, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let to = n.chat?.sender ?? n.title
        // Telegram, WhatsApp и др.: отвечаем через спрятанный системный баннер.
        if n.canBannerReply {
            replyInFlight = true
            dismissNotification()
            NotificationWatcher.replyViaBanner(n, text: text) { [weak self] result in
                guard let self else { return }
                self.replyInFlight = false
                if result == .sent {
                    self.show(IslandActivity(icon: "paperplane.fill", tint: .islandBlue, title: to, detail: "Sent", duration: 2))
                } else {
                    // Не вышло — открываем чат, текст в буфере обмена: останется вставить.
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    NotificationWatcher.open(n)
                    self.show(IslandActivity(icon: "doc.on.clipboard", tint: .islandOrange,
                                             title: "Reply copied", detail: "Paste in \(n.appName)", duration: 4))
                }
            }
            return
        }
        dismissNotification()
        MessagesSender.send(text, to: to) { [weak self] result in
            guard let self else { return }
            switch result {
            case .sent:
                self.show(IslandActivity(icon: "paperplane.fill", tint: .islandBlue, title: to, detail: "Sent", duration: 2))
            case .chatNotFound, .failed:
                // Не нашли чат или нет разрешения — открываем «Сообщения», текст в буфере обмена.
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Messages.app"))
                self.show(IslandActivity(icon: "doc.on.clipboard", tint: .islandOrange,
                                         title: "Reply copied", detail: "Paste in Messages", duration: 4))
            }
        }
    }

    // MARK: Короткие события

    func show(_ a: IslandActivity) {
        if activity == nil { presentActivity(a) } else { activityQueue.append(a) }
    }

    private func presentActivity(_ a: IslandActivity) {
        activity = a
        activityWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.activity = nil
            if !self.activityQueue.isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    self.presentActivity(self.activityQueue.removeFirst())
                }
            }
        }
        activityWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + a.duration, execute: work)
    }

    // MARK: Громкость и яркость

    /// Индикатор висит 1,6 с после последнего изменения; пока курсор на нём — не прячется.
    func showHUD(_ kind: HUDKind) {
        hudKind = kind
        volumeHUD = true
        scheduleHUDHide(after: 1.6)
    }

    func showVolume() { showHUD(.volume) }

    private func scheduleHUDHide(after delay: TimeInterval) {
        volumeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.isExpanded { self.scheduleHUDHide(after: 0.8) } else { self.volumeHUD = false }
        }
        volumeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: Жесты

    /// Прокрутка по острову — громкость.
    func scrollVolume(by delta: CGFloat) {
        guard Feature.gestures.isOn else { return }
        volume.set(volume: volume.volume + Float(delta) * 0.006)
        showHUD(.volume)
    }

    // MARK: Caps Lock

    private func flagsChanged(_ e: NSEvent) {
        let on = e.modifierFlags.contains(.capsLock)
        guard on != capsOn else { return }
        capsOn = on
        guard Feature.capsLock.isOn else { return }
        show(IslandActivity(icon: on ? "capslock.fill" : "capslock", tint: on ? .appleGreen : .white.opacity(0.6),
                            title: "Caps Lock", detail: on ? "On" : "Off", duration: 1.2))
    }

    // MARK: Скриншоты

    private func showScreenshot(_ url: URL) {
        screenshot = url
        screenshotWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hideScreenshotIfIdle() }
        screenshotWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }

    private func hideScreenshotIfIdle() {
        if isExpanded {
            let work = DispatchWorkItem { [weak self] in self?.hideScreenshotIfIdle() }
            screenshotWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
        } else {
            screenshot = nil
        }
    }

    /// Только что скачанный файл: карточка в острове (уже лежит на полке).
    @Published private(set) var landed: URL?
    private var landedWork: DispatchWorkItem?

    /// Файл пришёл с айфона (через iCloud) — в карточке «FROM IPHONE».
    @Published private(set) var landedFromIPhone = false

    func showLanded(_ url: URL, fromIPhone: Bool = false) {
        landedFromIPhone = fromIPhone
        landed = url
        landedWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hideLandedIfIdle() }
        landedWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }

    private func hideLandedIfIdle() {
        if isExpanded {
            let work = DispatchWorkItem { [weak self] in self?.hideLandedIfIdle() }
            landedWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
        } else {
            landed = nil
        }
    }

    func dismissLanded() {
        landedWork?.cancel()
        landed = nil
    }

    func dismissScreenshot() {
        screenshotWork?.cancel()
        screenshot = nil
    }

    // MARK: Claude Code

    /// dynamicisland://claude/working|done|attention|idle?s=<сессия>&text=… — из хуков Claude Code.
    func handle(url: URL) {
        // dynamicisland://convert?path=/a/b.pdf&to=pptx — конвертация (для быстрых действий и проверки).
        if url.host == "debug", url.path == "/restore" {
            let report = NotificationWatcher.restoreWindows()
            let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DynamicIsland")
            try? report.write(to: dir.appendingPathComponent("restore.log"), atomically: true, encoding: .utf8)
            return
        }
        if url.host == "debug", url.path == "/probe" {
            let report = NotificationWatcher.probeWindows()
            let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DynamicIsland")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? report.write(to: dir.appendingPathComponent("probe.log"), atomically: true, encoding: .utf8)
            return
        }
        if url.host == "shelf" {
            let paths = (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                .filter { $0.name == "path" }.compactMap(\.value).map { URL(fileURLWithPath: $0) }
                .filter { FileManager.default.fileExists(atPath: $0.path) }
            if !paths.isEmpty { shelf.add(paths); showLanded(paths[0]) }
            return
        }
        if url.host == "convert" {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let paths = items.filter { $0.name == "path" }.compactMap(\.value).map { URL(fileURLWithPath: $0) }
            let to = items.first { $0.name == "to" }?.value.flatMap(FileConverter.Format.init(rawValue:))
            startConvert(paths, to: to)
            return
        }
        guard url.host == "claude", Feature.claude.isOn else { return }
        let action = url.pathComponents.dropFirst().first ?? ""
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let text = items.first(where: { $0.name == "text" })?.value
        let sid = items.first(where: { $0.name == "s" })?.value ?? "default"
        let claudeOrange = Color(red: 0.85, green: 0.47, blue: 0.34)
        var session = claudeSessions[sid] ?? ClaudeSession()
        session.lastSeen = Date()

        switch action {
        case "working":
            session.attention = nil
            if session.since == nil { session.since = Date() }
            claudeSessions[sid] = session
        case "done":
            session.since = nil
            claudeSessions[sid] = session
            // Закончил ход вопросом к вам — оставляем «ваш ход», а не «готово».
            guard session.attention == nil else { break }
            claudeSessions[sid] = nil
            show(IslandActivity(icon: "checkmark.circle.fill", tint: .appleGreen,
                                title: "Claude", detail: text ?? "Done", duration: 3.5))
            NotificationCenter.default.post(name: .buddyCheer, object: nil)
        case "attention":
            let t = text ?? "Needs you"
            if session.attention != t {
                show(IslandActivity(icon: "hand.raised.fill", tint: claudeOrange,
                                    title: "Claude", detail: t, duration: 4))
            }
            session.since = nil
            session.attention = t
            session.attentionAt = Date()
            claudeSessions[sid] = session
        default:   // idle — сессия закрыта
            claudeSessions[sid] = nil
        }
        startClaudeWatch()
    }

    /// Уборка: «работает» без сигнала 5 минут и «ждёт вас» дольше 20 минут — снимаем.
    private func startClaudeWatch() {
        guard claudeWatch == nil else { return }
        claudeWatch = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] t in
            guard let self else { return t.invalidate() }
            let now = Date()
            for (id, var s) in self.claudeSessions {
                if s.since != nil && now.timeIntervalSince(s.lastSeen) > 300 { s.since = nil }
                if s.attention != nil && now.timeIntervalSince(s.attentionAt) > 20 * 60 { s.attention = nil }
                self.claudeSessions[id] = (s.since == nil && s.attention == nil) ? nil : s
            }
            if self.claudeSessions.isEmpty { self.claudeWatch = nil; t.invalidate() }
        }
    }

    // MARK: Конвертация

    enum ConvertState: Equatable {
        case choosing
        case working(FileConverter.Format)
        case done([URL])
        case failed(String)
    }

    /// Файлы в карточке конвертации (пусто — карточки нет).
    @Published private(set) var convertFiles: [URL] = []
    @Published private(set) var convertState: ConvertState = .choosing
    private var convertWork: DispatchWorkItem?

    /// Общие для всех файлов форматы, в которые можно конвертировать.
    var convertTargets: [FileConverter.Format] {
        guard let first = convertFiles.first else { return [] }
        return FileConverter.targets(for: first).filter { t in
            convertFiles.allSatisfy { FileConverter.targets(for: $0).contains(t) }
        }
    }

    /// Показать карточку «во что превратить». С форматом — сразу конвертировать.
    func startConvert(_ urls: [URL], to target: FileConverter.Format? = nil) {
        let files = urls.filter { FileConverter.kind(of: $0) != nil }
        guard !files.isEmpty else {
            show(IslandActivity(icon: "questionmark.folder.fill", tint: .orange,
                                title: "Can't convert", detail: urls.first?.pathExtension.uppercased() ?? "", duration: 2.5))
            return
        }
        convertWork?.cancel()
        convertFiles = files
        convertState = .choosing
        if let target { convert(to: target) }
    }

    func convert(to target: FileConverter.Format) {
        let files = convertFiles
        convertState = .working(target)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var results: [URL] = []
            var failure: String?
            for f in files {
                do { results.append(try FileConverter.convert(f, to: target)) }
                catch { failure = error.localizedDescription; break }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                if let failure, results.isEmpty {
                    self.convertState = .failed(failure)
                } else {
                    self.convertState = .done(results)
                    self.shelf.add(results)
                }
                self.scheduleConvertClose(after: failure == nil ? 6 : 10)
            }
        }
    }

    private func scheduleConvertClose(after delay: TimeInterval) {
        convertWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.isExpanded { self.scheduleConvertClose(after: 2) } else { self.closeConvert() }
        }
        convertWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func closeConvert() {
        if case .working = convertState { return }   // не прерываем идущую конвертацию
        convertWork?.cancel()
        convertFiles = []
        convertState = .choosing
    }

    // MARK: Полка

    func dropped(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        shelf.add(urls)
        let word = urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) files"
        show(IslandActivity(icon: "tray.and.arrow.down.fill", tint: .islandBlue,
                            title: "Shelf", detail: word, duration: 1.8))
    }

    // MARK: Экран блокировки

    private func yieldToSystem() {
        yieldWork?.cancel()
        yielding = true
        let work = DispatchWorkItem { [weak self] in self?.yielding = false }
        yieldWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.5, execute: work)
    }

    private func screenLocked() {
        guard lockScreenAvailable else { return }
        lockWork?.cancel()
        lockState.phase = .locked
    }

    private func screenUnlocked() {
        guard lockScreenAvailable, lockState.phase == .locked else { return showUnlock() }
        lockState.phase = .success
        lockWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.lockState.phase = .hidden }
        lockWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + unlockSuccessDuration, execute: work)
    }

    /// Запасной вариант: анимация разблокировки в обычном острове.
    func showUnlock() {
        unlockWork?.cancel()
        unlocking = true
        let work = DispatchWorkItem { [weak self] in self?.unlocking = false }
        unlockWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + unlockSuccessDuration + 0.1, execute: work)
    }

    // MARK: Зарядка

    private func flashCharging() {
        flashWork?.cancel()
        chargingFlash = true
        let work = DispatchWorkItem { [weak self] in self?.chargingFlash = false }
        flashWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: work)
    }
}

/// Доступ к модели из мелких видов (меню файла на полке).
enum IslandModelRef {
    static weak var shared: IslandModel?
}
