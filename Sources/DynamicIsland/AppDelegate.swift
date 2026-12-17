import AppKit
import SwiftUI
import Combine

/// Размер окна-холста: остров рисуется внутри него, прозрачная часть пропускает клики.
let canvasSize = CGSize(width: 680, height: 280)

final class IslandPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class ClickThroughHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var panel: IslandPanel!
    private var model: IslandModel!
    private var monitors: [Any] = []
    private var collapseWork: DispatchWorkItem?
    private var lastMouseInside = false
    private var hoverRect = NSRect.zero

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Один остров на экран: если уже запущен (например, launchd + ручной запуск), выходим.
        // Код выхода 0 — launchd не будет перезапускать этот дубликат.
        let me = ProcessInfo.processInfo.processIdentifier
        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id)
               .contains(where: { $0.processIdentifier != me }) {
            exit(0)
        }

        let screen = Self.notchScreen()
        model = IslandModel(notchSize: Self.notchSize(on: screen))
        model.hasNotch = screen.safeAreaInsets.top > 0
        IslandModelRef.shared = model
        pendingURLs.forEach { model.handle(url: $0) }
        pendingURLs.removeAll()

        panel = IslandPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.contentView = ClickThroughHostingView(rootView: IslandRootView(model: model))

        position(on: screen)
        panel.orderFrontRegardless()

        // Не уезжать при листании рабочих столов. После смены стола закрепляем заново:
        // AppKit может вернуть окно в обычное пространство.
        LockScreenSpace.pin(panel)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            LockScreenSpace.pin(self.panel)
            self.reportSpace()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.reportSpace() }

        setupLockPanel(on: screen)

        // Муха Claude летает по экрану; клик — чат.
        FlyController.shared = FlyController(screen: screen, model: model)

        // Реагируем только на движение мыши — в простое приложение не просыпается.
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            self?.trackMouse()
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.trackMouse()
            return event
        }) { monitors.append(local) }

        // Полка: замечаем, что пользователь тащит файлы к вырезу.
        if let down = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown, handler: { [weak self] _ in
            self?.dragStartCount = NSPasteboard(name: .drag).changeCount
        }) { monitors.append(down) }
        if let drag = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged, handler: { [weak self] _ in
            self?.trackFileDrag()
        }) { monitors.append(drag) }
        if let up = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp, handler: { [weak self] _ in
            self?.endFileDrag()
        }) { monitors.append(up) }

        // Жесты: прокрутка по острову — громкость, свайп двумя пальцами — треки.
        if let scroll = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] e in
            self?.handleScroll(e) ?? e
        }) { monitors.append(scroll) }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
    }

    // MARK: Ссылки dynamicisland:// (хуки Claude Code)

    private var pendingURLs: [URL] = []

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let model else { pendingURLs += urls; return }
        urls.forEach { model.handle(url: $0) }
    }

    private func reportSpace() {
        UserDefaults.standard.set(LockScreenSpace.report(panel), forKey: "islandSpace")
    }

    // MARK: Жесты

    private enum ScrollAxis { case undecided, horizontal, vertical }
    private var scrollAxis: ScrollAxis = .undecided
    private var swipeAccum: CGFloat = 0
    private var swipeFired = false

    /// Горизонтальный свайп — вкладки, с зажатым Option — треки; вертикально на главной — громкость.
    /// Ось выбирается в начале жеста, чтобы свайп не сбивал громкость.
    private func handleScroll(_ e: NSEvent) -> NSEvent? {
        guard Feature.gestures.isOn, e.window === panel,
              model.mode == .expanded || model.mode == .volume
        else { return e }

        // Колёсико мыши: фаз нет, только громкость.
        if e.phase.isEmpty && e.momentumPhase.isEmpty {
            guard model.tab == .home, e.scrollingDeltaY != 0 else { return e }
            let dy = e.isDirectionInvertedFromDevice ? -e.scrollingDeltaY : e.scrollingDeltaY
            model.scrollVolume(by: e.hasPreciseScrollingDeltas ? dy : dy * 8)
            return nil
        }
        // Инерция после отпускания не должна листать дальше.
        if !e.momentumPhase.isEmpty { return scrollAxis == .undecided ? e : nil }

        if e.phase.contains(.began) || e.phase.contains(.mayBegin) {
            scrollAxis = .undecided; swipeAccum = 0; swipeFired = false
        }
        if e.phase.contains(.ended) || e.phase.contains(.cancelled) {
            withAnimation(.island) { model.swipeOffset = 0 }
            return scrollAxis == .undecided ? e : nil
        }

        let dx = abs(e.scrollingDeltaX), dy = abs(e.scrollingDeltaY)
        if scrollAxis == .undecided {
            guard dx + dy > 0 else { return e }
            if dx > dy {
                // Много файлов на полке: в теле вкладки свайп прокручивает их, вкладки — у выреза.
                let inTopRow = e.locationInWindow.y > canvasSize.height - model.notchSize.height
                if model.tab == .shelf && model.shelf.files.count > 5 && !inTopRow { return e }
                guard model.mode == .expanded else { return e }
                scrollAxis = .horizontal
            } else {
                guard model.tab == .home else { return e }
                scrollAxis = .vertical
            }
        }

        // Направление пальцев с учётом «естественной» прокрутки.
        let inverted = e.isDirectionInvertedFromDevice
        if scrollAxis == .vertical {
            model.scrollVolume(by: inverted ? -e.scrollingDeltaY : e.scrollingDeltaY)
            return nil
        }
        guard !swipeFired else { return nil }
        swipeAccum += inverted ? e.scrollingDeltaX : -e.scrollingDeltaX

        if e.modifierFlags.contains(.option) {
            guard model.player.track != nil, abs(swipeAccum) > 50 else { return nil }
            swipeFired = true
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            if swipeAccum < 0 { model.player.next() } else { model.player.previous() }
            return nil
        }

        model.swipeOffset = min(max(swipeAccum * 0.5, -40), 40)
        if abs(swipeAccum) > 50 {
            swipeFired = true
            withAnimation(.island) {
                if model.switchTab(by: swipeAccum < 0 ? 1 : -1) {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                }
                model.swipeOffset = 0
            }
        }
        return nil
    }

    // MARK: Остров на экране блокировки

    private var lockPanel: IslandPanel?
    private var lockObserver: AnyCancellable?

    private func setupLockPanel(on screen: NSScreen) {
        let p = IslandPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = .screenSaver
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        p.contentView = NSHostingView(rootView: LockIslandView(state: model.lockState, notch: model.notchSize))
        p.setFrame(panel.frame, display: true)
        p.alphaValue = 0
        p.orderFrontRegardless()

        model.lockScreenAvailable = LockScreenSpace.attach(p)
        UserDefaults.standard.set(model.lockScreenAvailable, forKey: "lockScreenAttached")
        lockPanel = p

        // Невидим, пока не нужен; после анимации успеха — гасим, когда остров свернулся.
        lockObserver = model.lockState.$phase.sink { [weak p] phase in
            guard let p else { return }
            if phase == .hidden {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    if self.model.lockState.phase == .hidden { p.alphaValue = 0 }
                }
            } else {
                p.alphaValue = 1
            }
        }
    }

    // MARK: Перетаскивание файлов на полку

    private var dragStartCount = 0

    private func trackFileDrag() {
        guard let screen = panel.screen else { return }
        let pb = NSPasteboard(name: .drag)
        // Новый сеанс перетаскивания (буфер изменился после нажатия) и в нём есть файлы.
        guard pb.changeCount != dragStartCount,
              pb.types?.contains(.fileURL) == true else { return }

        let zone = NSRect(x: screen.frame.midX - 280, y: screen.frame.maxY - 150, width: 560, height: 150)
        let near = zone.contains(NSEvent.mouseLocation)
        if near && !model.dropTargeting {
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
            model.dropTargeting = true
            panel.ignoresMouseEvents = false
        } else if !near && model.dropTargeting {
            model.dropTargeting = false
            panel.ignoresMouseEvents = !model.isExpanded
        }
    }

    private func endFileDrag() {
        guard model.dropTargeting else { return }
        // Даём SwiftUI обработать сброс, потом закрываем зону.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.model.dropTargeting else { return }
            self.model.dropTargeting = false
            self.panel.ignoresMouseEvents = !self.model.isExpanded
        }
    }

    @objc private func screensChanged() {
        let screen = Self.notchScreen()
        model.notchSize = Self.notchSize(on: screen)
        model.hasNotch = screen.safeAreaInsets.top > 0
        position(on: screen)
    }

    private func position(on screen: NSScreen) {
        let f = screen.frame
        panel.setFrame(
            NSRect(x: f.midX - canvasSize.width / 2,
                   y: f.maxY - canvasSize.height,
                   width: canvasSize.width,
                   height: canvasSize.height),
            display: true
        )
        lockPanel?.setFrame(panel.frame, display: true)
    }

    /// Активная зона — текущий прямоугольник острова (+ небольшой запас).
    private func trackMouse() {
        guard let screen = panel.screen else { return }
        let size = model.size(for: model.mode)
        let rect = NSRect(
            x: screen.frame.midX - size.width / 2,
            y: screen.frame.maxY - size.height,
            width: size.width,
            height: size.height + 4
        ).insetBy(dx: -8, dy: -6)

        // Остров сжался под курсором (другая вкладка, индикатор громкости) — не сворачиваем его,
        // пока курсор не покинет область, в которой он был до сжатия.
        let mouse = NSEvent.mouseLocation
        var inside = rect.contains(mouse)
        if inside {
            hoverRect = rect
        } else if model.isExpanded && hoverRect.contains(mouse) {
            inside = true
        }
        guard !model.dropTargeting, !model.flyDragging else { return }   // во время перетаскивания файлов управляет полка
        guard inside != lastMouseInside else { return }
        lastMouseInside = inside

        if inside {
            collapseWork?.cancel()
            collapseWork = nil
            if !model.isExpanded {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                model.isExpanded = true
            }
            panel.ignoresMouseEvents = false
        } else if model.isExpanded {
            // Небольшая задержка, чтобы остров не схлопывался от случайного движения.
            let work = DispatchWorkItem { [weak self] in
                guard let self, !self.lastMouseInside else { return }
                self.model.isExpanded = false
                self.panel.ignoresMouseEvents = true
            }
            collapseWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
        } else {
            panel.ignoresMouseEvents = true
        }
    }

    // MARK: - Геометрия выреза

    static func notchScreen() -> NSScreen {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    static func notchSize(on screen: NSScreen) -> CGSize {
        let height = screen.safeAreaInsets.top > 0
            ? screen.safeAreaInsets.top
            : (screen.frame.maxY - screen.visibleFrame.maxY)
        var width: CGFloat = 190
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            width = screen.frame.width - left.width - right.width
        }
        return CGSize(width: width, height: max(height, 24))
    }
}
