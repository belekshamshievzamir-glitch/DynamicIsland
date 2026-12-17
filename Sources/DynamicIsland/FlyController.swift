import AppKit
import QuartzCore

/// Пиксельный человечек, который живёт внизу экрана (раньше здесь была «муха» Claude).
///
/// Ходит по низу экрана, отдыхает, моргает, ночью спит. Наведите курсор — машет рукой;
/// клик — чат с Claude; можно поднять мышкой и отпустить (упадёт вниз) или положить в остров.
/// Всё движение — Core Animation: анимацию крутит система, приложение не просыпается на каждый кадр.
final class FlyController: NSObject, CAAnimationDelegate {
    static var shared: FlyController?

    private let window: NSPanel
    private let flyView = FlyHitView()
    private let container = CALayer()    // положение ног человечка
    private let sprite = CALayer()       // кадры; отражается, когда идёт влево
    private let zzz = CATextLayer()
    private var scheduleWork: DispatchWorkItem?
    private var hovered = false
    private var dragging = false
    private var busy = false             // идёт, падает или прыгает
    private var monitors: [Any] = []
    private let chat = FlyChat()
    private let model: IslandModel
    private var look = BuddyLook.current
    private var images: [BuddyFrame: CGImage] = [:]
    private var musicObserver: Any?
    private var musicPlaying = false
    private var lastTrackKey: String?

    static let scale: CGFloat = 3
    static let size = CGSize(width: 16 * scale, height: 20 * scale)
    static let frameRate = CAFrameRateRange(minimum: 24, maximum: 40, preferred: 40)
    static let orange = NSColor(red: 0.85, green: 0.47, blue: 0.34, alpha: 1)

    init(screen: NSScreen, model: IslandModel) {
        self.model = model
        window = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered, defer: false)
        super.init()

        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        window.setFrame(screen.frame, display: false)

        flyView.wantsLayer = true
        flyView.frame = NSRect(origin: .zero, size: screen.frame.size)
        flyView.onClick = { [weak self] in self?.openChat() }
        flyView.onDrag = { [weak self] p in self?.drag(to: p) }
        flyView.onDragEnd = { [weak self] in self?.endDrag() }
        flyView.onRightClick = { [weak self] e in self?.showMenu(e) }
        window.contentView = flyView

        buildBuddy()
        flyView.layer?.addSublayer(container)
        place(at: CGPoint(x: flyView.bounds.width * .random(in: 0.2...0.8), y: floorY))

        chat.onClose = { [weak self] in
            guard let self, !self.model.flyDocked else { return }
            self.idle(); self.schedule(.random(in: 3...6))
        }

        let mask: NSEvent.EventTypeMask = [.mouseMoved]
        if let g = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in self?.trackMouse() }) {
            monitors.append(g)
        }
        if let l = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] e in self?.trackMouse(); return e }) {
            monitors.append(l)
        }
        NotificationCenter.default.addObserver(forName: .buddyLookChanged, object: nil, queue: .main) { [weak self] _ in
            self?.reloadLook()
        }
        NotificationCenter.default.addObserver(forName: .buddyCheer, object: nil, queue: .main) { [weak self] _ in
            self?.cheer()
        }

        // Не уезжать при листании рабочих столов (как и остров).
        LockScreenSpace.pin(window)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            LockScreenSpace.pin(self.window)
            self.chat.pin()
        }

        // Музыка: поёт, танцует, меняет образ на каждом треке.
        musicObserver = model.player.$track.sink { [weak self] t in
            DispatchQueue.main.async { self?.musicChanged(t) }
        }

        refresh()
    }

    /// Включить/выключить по настройке.
    func refresh() {
        if Feature.fly.isOn {
            window.orderFrontRegardless()
            LockScreenSpace.pin(window)
            container.opacity = model.flyDocked ? 0 : 1
            if model.flyDocked { scheduleWork?.cancel(); scheduleWork = nil; return }
            if !busy && scheduleWork == nil { idle(); schedule(1) }
        } else {
            scheduleWork?.cancel(); scheduleWork = nil
            container.removeAllAnimations()
            chat.close()
            window.orderOut(nil)
        }
    }

    // MARK: Внешний вид

    private func buildBuddy() {
        container.bounds = CGRect(origin: .zero, size: Self.size)
        container.anchorPoint = CGPoint(x: 0.5, y: 0)          // position = точка между ног
        container.shadowColor = NSColor.black.cgColor
        container.shadowOpacity = 0.3
        container.shadowRadius = 3
        container.shadowOffset = CGSize(width: 0, height: -1)

        sprite.frame = container.bounds
        sprite.magnificationFilter = .nearest                   // чёткие пиксели
        container.addSublayer(sprite)

        zzz.string = "z"
        zzz.fontSize = 14
        zzz.font = NSFont.systemFont(ofSize: 14, weight: .heavy)
        zzz.foregroundColor = NSColor.white.cgColor
        zzz.contentsScale = 2
        zzz.alignmentMode = .center
        zzz.frame = CGRect(x: Self.size.width - 8, y: Self.size.height - 8, width: 14, height: 18)
        zzz.opacity = 0
        container.addSublayer(zzz)

        reloadLook()
    }

    private func reloadLook() {
        look = BuddyLook.current
        images = Dictionary(uniqueKeysWithValues: BuddyFrame.allCases.map { ($0, look.image($0)) })
        if !busy && !dragging && !hovered { idle() }
    }

    /// Показать кадры по кругу (или один кадр).
    private func play(_ frames: [BuddyFrame], duration: Double = 0.5, keyTimes: [NSNumber]? = nil, once: Bool = false) {
        sprite.removeAnimation(forKey: "frames")
        CATransaction.begin(); CATransaction.setDisableActions(true)
        sprite.contents = images[frames[0]]
        CATransaction.commit()
        guard frames.count > 1 else { return }
        let a = CAKeyframeAnimation(keyPath: "contents")
        a.values = frames.compactMap { images[$0] }
        a.calculationMode = .discrete
        a.keyTimes = keyTimes
        a.duration = duration
        a.repeatCount = once ? 1 : .infinity
        if once { a.fillMode = .forwards; a.isRemovedOnCompletion = false }
        a.preferredFrameRateRange = CAFrameRateRange(minimum: 4, maximum: 12, preferred: 10)
        sprite.add(a, forKey: "frames")
    }

    private func face(left: Bool) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        sprite.setAffineTransform(left ? CGAffineTransform(scaleX: -1, y: 1) : .identity)
        CATransaction.commit()
    }

    private func place(at p: CGPoint) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        container.position = p
        CATransaction.commit()
    }

    /// Звёздочка-искра Claude — для заголовка чата.
    static func starburst(radius r: CGFloat) -> CGPath {
        let p = CGMutablePath()
        for i in 0..<12 {
            let a = CGFloat(i) / 12 * .pi * 2 + 0.13
            let len = r * (i % 2 == 0 ? 1.0 : 0.78) * (i % 3 == 0 ? 0.92 : 1)
            let w = r * 0.2
            p.addRoundedRect(in: CGRect(x: r * 0.12, y: -w / 2, width: len - r * 0.12, height: w),
                             cornerWidth: w / 2, cornerHeight: w / 2,
                             transform: CGAffineTransform(rotationAngle: a))
        }
        p.addEllipse(in: CGRect(x: -r * 0.28, y: -r * 0.28, width: r * 0.56, height: r * 0.56))
        return p
    }

    // MARK: Жизнь

    /// Пол — над Dock'ом.
    private var floorY: CGFloat {
        guard let s = window.screen ?? NSScreen.main else { return 4 }
        return s.visibleFrame.minY - s.frame.minY + 2
    }

    private var isNight: Bool {
        let h = Calendar.current.component(.hour, from: Date())
        return h >= 23 || h < 7
    }

    private func idle() {
        busy = false
        zzz.removeAllAnimations(); zzz.opacity = 0
        if musicPlaying && !isNight {
            sing()
            return
        }
        zzz.string = "z"
        if isNight {
            play([.sleep])
            let a = CAKeyframeAnimation(keyPath: "opacity")
            a.values = [0, 1, 1, 0]; a.keyTimes = [0, 0.2, 0.7, 1]
            let m = CABasicAnimation(keyPath: "position.y")
            m.byValue = 14
            let g = CAAnimationGroup()
            g.animations = [a, m]; g.duration = 2.4; g.repeatCount = .infinity
            g.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 20, preferred: 15)
            zzz.add(g, forKey: "zzz")
        } else {
            // Моргает раз в ~4 секунды.
            play([.idle, .blink, .idle], duration: 4, keyTimes: [0, 0.94, 0.98])
        }
    }

    private func schedule(_ seconds: TimeInterval) {
        scheduleWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.act() }
        scheduleWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    /// Следующее действие: погулять, иногда подпрыгнуть; ночью — спать.
    private func act() {
        scheduleWork = nil
        // Идёт, прыгает или падает — дождёмся конца (animationDidStop сам запланирует следующее).
        guard !busy else { return }
        guard Feature.fly.isOn, !model.flyDocked, !hovered, !dragging, !chat.isOpen else { return }
        if isNight { idle(); schedule(60); return }
        Self.log("act music=\(musicPlaying) popKing=\(isPopKing)")
        if musicPlaying {
            // Хореография под музыку: лунная походка, на носки, снова поёт.
            let r = Double.random(in: 0...1)
            if r < 0.55 { walk() } else if r < 0.75 { toePose() } else { sing(); schedule(.random(in: 4...7)) }
            return
        }
        if Double.random(in: 0...1) < 0.12 { jump(); return }
        walk()
    }

    private var isPopKing: Bool { look.character == .popKing }

    /// Поёт: рот открывается в такт, вверх летят ноты.
    private func sing() {
        play([.singA, .singB], duration: 0.55)
        zzz.removeAllAnimations()
        zzz.string = "♪"
        zzz.foregroundColor = (isPopKing ? NSColor.white : Self.orange).cgColor
        let a = CAKeyframeAnimation(keyPath: "opacity")
        a.values = [0, 1, 1, 0]; a.keyTimes = [0, 0.15, 0.7, 1]
        let m = CABasicAnimation(keyPath: "position.y"); m.byValue = 18
        let x = CABasicAnimation(keyPath: "position.x"); x.byValue = 6
        let g = CAAnimationGroup()
        g.animations = [a, m, x]; g.duration = 1.3; g.repeatCount = .infinity
        g.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 24, preferred: 20)
        zzz.add(g, forKey: "zzz")
    }

    /// После лунной походки: разворот к зрителю и стойка на носках.
    private func finale() {
        routine += 1
        let id = routine
        busy = true
        face(left: false)
        play([.side, .back, .sideFlip, .idle], duration: 0.5, once: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.routine == id, !self.dragging, !self.hovered else { return }
            self.play([.toe])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                guard let self, self.routine == id, !self.dragging, !self.hovered else { return }
                self.busy = false
                self.idle()
                self.schedule(.random(in: 3...7))
            }
        }
    }

    /// Знаменитая стойка на носках.
    private func toePose() {
        scheduleWork?.cancel(); scheduleWork = nil
        busy = true
        zzz.removeAllAnimations(); zzz.opacity = 0
        play([.toe])
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
            guard let self, self.busy, !self.dragging, !self.hovered else { return }
            self.busy = false
            self.idle()
            self.schedule(.random(in: 2...4))
        }
    }

    // MARK: Музыка

    private func musicChanged(_ t: Track?) {
        let playing = t?.isPlaying == true
        let key = t?.key
        if key != nil && key != lastTrackKey {
            if lastTrackKey != nil && playing { nextOutfit() }
            lastTrackKey = key
        }
        guard playing != musicPlaying else { return }
        musicPlaying = playing
        Self.log("music playing=\(playing)")
        guard Feature.fly.isOn, !model.flyDocked, !hovered, !dragging, !busy else { return }
        // Музыка заиграла — сразу в лунную походку.
        if playing && isPopKing { walk() } else { idle(); schedule(4) }
    }

    /// Новый трек — новый культовый образ, со вспышкой.
    private func nextOutfit() {
        var l = BuddyLook.current
        guard l.character == .popKing, l.fixedOutfit == nil else { return }
        let all = PopOutfit.allCases
        l.outfit = all[((all.firstIndex(of: l.outfit) ?? 0) + 1) % all.count]
        BuddyLook.current = l   // → reloadLook() перерисует кадры

        guard !model.flyDocked else { return }
        let pop = CAKeyframeAnimation(keyPath: "transform.scale")
        pop.values = [1, 1.35, 0.9, 1]; pop.duration = 0.45
        sprite.add(pop, forKey: "pop")
        let flash = CAKeyframeAnimation(keyPath: "shadowRadius")
        flash.values = [3, 16, 3]; flash.duration = 0.45
        container.add(flash, forKey: "flash")
        let glow = CAKeyframeAnimation(keyPath: "shadowColor")
        glow.values = [NSColor.black.cgColor, NSColor.white.cgColor, NSColor.black.cgColor]; glow.duration = 0.45
        container.add(glow, forKey: "glow")
    }

    // MARK: Края экрана: пол, стены, потолок

    /// По какому краю идёт. Ноги всегда на краю, голова — внутрь экрана.
    private enum Edge: Int {
        case floor, right, ceiling, left
        var angle: CGFloat { [0, .pi / 2, .pi, -.pi / 2][rawValue] }
        /// По часовой стрелке вокруг экрана: пол → правая стена → потолок → левая стена.
        var next: Edge { Edge(rawValue: (rawValue + 1) % 4)! }
        var prev: Edge { Edge(rawValue: (rawValue + 3) % 4)! }
    }
    private var edge: Edge = .floor

    /// Концы края (углы экрана). Потолок — под строкой меню.
    private func ends(_ e: Edge) -> (CGPoint, CGPoint) {
        let s = window.screen ?? NSScreen.main!
        let l: CGFloat = 2, r = flyView.bounds.width - 2
        let f = floorY, t = s.visibleFrame.maxY - s.frame.minY - 2
        switch e {
        case .floor:   return (CGPoint(x: l, y: f), CGPoint(x: r, y: f))
        case .right:   return (CGPoint(x: r, y: f), CGPoint(x: r, y: t))
        case .ceiling: return (CGPoint(x: r, y: t), CGPoint(x: l, y: t))
        case .left:    return (CGPoint(x: l, y: t), CGPoint(x: l, y: f))
        }
    }

    private static func dist(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(b.x - a.x, b.y - a.y) }
    private static func toward(_ a: CGPoint, _ b: CGPoint, _ d: CGFloat) -> CGPoint {
        let l = max(dist(a, b), 0.001)
        return CGPoint(x: a.x + (b.x - a.x) * d / l, y: a.y + (b.y - a.y) * d / l)
    }

    private func setRotation(_ angle: CGFloat) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        container.setValue(angle, forKeyPath: "transform.rotation.z")
        CATransaction.commit()
    }

    /// Прогулка: по своему краю или через угол на соседний (стена, потолок).
    private func walk() {
        let p0 = container.position
        let moon = isPopKing
        let (a, b) = ends(edge)
        var segments: [(CGPoint, Edge)] = []
        if Double.random(in: 0...1) < 0.45 {
            // Через угол — на стену или на потолок.
            let toEnd = Bool.random()
            let corner = toEnd ? b : a
            let nextEdge = toEnd ? edge.next : edge.prev
            let (na, nb) = ends(nextEdge)
            let away = Self.dist(corner, na) < 1 ? nb : na
            let d = min(CGFloat.random(in: 160...420), Self.dist(na, nb) - 60)
            segments = [(corner, edge), (Self.toward(corner, away, max(d, 60)), nextEdge)]
        } else {
            // По своему краю, подальше, чтобы было видно.
            let len = Self.dist(a, b)
            let s0 = Self.dist(a, p0)
            var d: CGFloat = moon ? .random(in: 180...420) : .random(in: 80...360)
            d = min(d, len - 80)
            var s1 = s0 + (Bool.random() ? d : -d)
            if s1 < 40 || s1 > len - 40 { s1 = s0 + (s1 < 40 ? d : -d) }
            s1 = min(max(s1, 40), len - 40)
            guard abs(s1 - s0) > 20 else { idle(); schedule(2); return }
            segments = [(Self.toward(a, b, s1), edge)]
        }
        scheduleWork?.cancel(); scheduleWork = nil
        busy = true
        zzz.removeAllAnimations(); zzz.opacity = 0
        Self.log("walk moon=\(moon) edge=\(edge) segments=\(segments.map { "\(Int($0.0.x)),\(Int($0.0.y))@\($0.1)" }) music=\(musicPlaying)")
        routine += 1
        let id = routine
        guard moon else {
            play([.walkA, .walkB], duration: 0.42)
            run(segments, index: 0, moon: false, id: id)
            return
        }
        // Номер: поворот (лицом → боком → спиной → другим боком), затем лунная походка в профиль.
        face(left: false)
        play([.idle, .side, .back, .sideFlip], duration: 0.6, once: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, self.routine == id, self.busy, !self.dragging, !self.hovered else { return }
            self.play([.moonP1, .moonP2, .moonP3, .moonP2], duration: 1.0)
            self.run(segments, index: 0, moon: true, id: id)
        }
    }

    private var routine = 0
    private var afterGlide: (() -> Void)?

    /// Отрезки пути по очереди; на углу — поворот на новый край.
    private func run(_ segments: [(CGPoint, Edge)], index i: Int, moon: Bool, id: Int) {
        guard i < segments.count, routine == id else { return }
        let (target, e) = segments[i]
        let go = { [weak self] in
            guard let self, self.routine == id else { return }
            self.afterGlide = i + 1 < segments.count
                ? { [weak self] in self?.run(segments, index: i + 1, moon: moon, id: id) } : nil
            self.glide(to: target, moon: moon)
        }
        guard e != edge else { go(); return }
        // Угол: поворачиваемся на 90° и встаём на стену/потолок.
        let from = edge.angle
        var to = e.angle
        while to - from > .pi { to -= 2 * .pi }
        while to - from < -.pi { to += 2 * .pi }
        edge = e
        CATransaction.begin()
        CATransaction.setCompletionBlock(go)
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = from; turn.toValue = to
        turn.duration = 0.35
        turn.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        turn.preferredFrameRateRange = Self.frameRate
        setRotation(e.angle)
        container.add(turn, forKey: "turn")
        CATransaction.commit()
    }

    private func glide(to target: CGPoint, moon: Bool) {
        let p0 = container.position
        // Куда «вправо» для человечка на этом краю (с учётом поворота).
        let local = (target.x - p0.x) * cos(edge.angle) + (target.y - p0.y) * sin(edge.angle)
        // Профиль смотрит вправо; лунная походка — лицом против движения.
        face(left: moon ? local > 0 : local < 0)
        let a = CABasicAnimation(keyPath: "position")
        a.fromValue = NSValue(point: p0); a.toValue = NSValue(point: target)
        a.duration = Double(Self.dist(p0, target) / (moon ? 40 : 48))
        a.preferredFrameRateRange = Self.frameRate
        a.delegate = self
        a.setValue("walk", forKey: "kind")
        place(at: target)
        container.add(a, forKey: "move")
    }

    private func jump(height: CGFloat = 26, times: Int = 1) {
        scheduleWork?.cancel(); scheduleWork = nil
        busy = true
        play([.happy])
        // Прыжок «вверх» относительно края, на котором стоит (на потолке — вниз).
        let p = container.position
        let up = CGPoint(x: p.x - sin(edge.angle) * height, y: p.y + cos(edge.angle) * height)
        let a = CAKeyframeAnimation(keyPath: "position")
        var values: [NSValue] = []
        for _ in 0..<times { values += [NSValue(point: p), NSValue(point: up), NSValue(point: p)] }
        a.values = values
        a.duration = 0.42 * Double(times)
        a.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeOut), count: values.count - 1)
        a.preferredFrameRateRange = Self.frameRate
        a.delegate = self
        a.setValue("jump", forKey: "kind")
        container.add(a, forKey: "move")
    }

    /// Повод порадоваться — подпрыгнуть дважды.
    private func cheer() {
        guard Feature.fly.isOn, !model.flyDocked, !hovered, !dragging, !chat.isOpen else { return }
        stopMoving()
        jump(height: 22, times: 2)
    }

    func animationDidStop(_ anim: CAAnimation, finished flag: Bool) {
        guard flag, let kind = anim.value(forKey: "kind") as? String else { return }
        container.removeAnimation(forKey: "move")
        if kind == "walk", let next = afterGlide { afterGlide = nil; next(); return }
        if kind == "fall" { play([.happy]); DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.idle() } }
        else if kind == "walk" && isPopKing { finale(); return }
        else { idle() }
        schedule(kind == "jump" ? .random(in: 2...5) : (isPopKing ? .random(in: 3...7) : .random(in: 5...14)))
    }

    // MARK: Наведение

    /// Где человечек на экране (с учётом идущей анимации) — точка ног.
    private var feet: CGPoint { container.presentation()?.position ?? container.position }

    /// Где человечек на экране — с учётом поворота на стене или потолке.
    private var screenRect: CGRect {
        let f = container.presentation()?.frame ?? container.frame
        return f.offsetBy(dx: window.frame.minX, dy: window.frame.minY)
    }

    private func trackMouse() {
        guard Feature.fly.isOn, !chat.isOpen, !dragging, !model.flyDocked else { return }
        let near = screenRect.insetBy(dx: -6, dy: -6).contains(NSEvent.mouseLocation)
        guard near != hovered else { return }
        hovered = near
        window.ignoresMouseEvents = !near   // клики только по самому человечку
        let f = container.presentation()?.frame ?? container.frame
        flyView.hotspot = near ? CGPoint(x: f.midX, y: f.midY) : nil
        if near {
            stopMoving()
            play([.wave, .idle], duration: 0.7)
        } else {
            idle(); schedule(.random(in: 2...5))
        }
    }

    private func stopMoving() {
        routine += 1
        afterGlide = nil
        face(left: false)
        container.removeAnimation(forKey: "turn")
        setRotation(edge.angle)
        scheduleWork?.cancel(); scheduleWork = nil
        let f = feet
        container.removeAnimation(forKey: "move")
        place(at: f)
        busy = false
    }

    // MARK: Перетаскивание

    /// Человечка держат за голову: ноги болтаются под курсором.
    private func drag(to point: CGPoint) {
        if !dragging {
            dragging = true
            stopMoving()
            // В руке — всегда головой вверх; после броска упадёт на пол.
            edge = .floor
            setRotation(0)
            zzz.removeAllAnimations(); zzz.opacity = 0
            play([.dangle])
        }
        place(at: CGPoint(x: point.x, y: point.y - Self.size.height + 8))
        flyView.hotspot = point
        let over = inDock(point) && !model.flyDragging
        if over != model.flyDockHover {
            if over { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
            model.flyDockHover = over
        }
    }

    /// Отпустили: над вырезом — прыгает в остров; иначе падает на пол.
    func endDrag() {
        model.flyDragging = false
        let cursor = CGPoint(x: container.position.x, y: container.position.y + Self.size.height - 8)
        if inDock(cursor) { dock(); return }
        model.flyDockHover = false
        model.flyDocked = false
        dragging = false
        hovered = false
        window.ignoresMouseEvents = true
        flyView.hotspot = nil
        fall()
    }

    private func fall() {
        let y0 = container.position.y, y1 = floorY
        guard y0 - y1 > 4 else { place(at: CGPoint(x: container.position.x, y: y1)); idle(); schedule(4); return }
        busy = true
        play([.dangle])
        let a = CABasicAnimation(keyPath: "position.y")
        a.fromValue = y0; a.toValue = y1
        a.duration = max(0.25, sqrt(Double(y0 - y1)) / 28)
        a.timingFunction = CAMediaTimingFunction(name: .easeIn)
        a.preferredFrameRateRange = Self.frameRate
        a.delegate = self
        a.setValue("fall", forKey: "kind")
        place(at: CGPoint(x: container.position.x, y: y1))
        container.add(a, forKey: "move")
    }

    // MARK: Остров

    /// Зона над вырезом, куда можно положить человечка (координаты окна = экрана).
    private func inDock(_ p: CGPoint) -> Bool {
        let n = model.notchSize
        let cx = flyView.bounds.midX, top = flyView.bounds.maxY
        return CGRect(x: cx - n.width / 2 - 60, y: top - n.height - 46, width: n.width + 120, height: n.height + 46)
            .contains(p)
    }

    /// Запрыгивает в остров: летит к вырезу, уменьшается и исчезает.
    private func dock() {
        dragging = false
        hovered = false
        busy = false
        scheduleWork?.cancel(); scheduleWork = nil
        window.ignoresMouseEvents = true
        flyView.hotspot = nil

        let target = CGPoint(x: flyView.bounds.midX - model.notchSize.width / 2 - 18,
                             y: flyView.bounds.maxY - model.notchSize.height)
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.28)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeIn))
        CATransaction.setCompletionBlock { [weak self] in
            guard let self else { return }
            self.model.flyDockHover = false
            self.model.flyDocked = true
            CATransaction.begin(); CATransaction.setDisableActions(true)
            self.container.setAffineTransform(.identity)
            CATransaction.commit()
        }
        container.position = target
        container.opacity = 0
        container.setAffineTransform(CGAffineTransform(scaleX: 0.4, y: 0.4))
        CATransaction.commit()
    }

    /// Человечка тянут из острова: он появляется под курсором.
    func dragFromIsland(to screenPoint: CGPoint) {
        let p = CGPoint(x: screenPoint.x - window.frame.minX, y: screenPoint.y - window.frame.minY)
        if !dragging {
            model.flyDragging = true
            edge = .floor
            CATransaction.begin(); CATransaction.setDisableActions(true)
            container.setAffineTransform(.identity)
            container.opacity = 1
            CATransaction.commit()
        }
        drag(to: p)
    }

    /// Клик по человечку в острове — чат прямо под островом.
    func openChatFromIsland() {
        chat.openBelowIsland(on: window.screen ?? NSScreen.main!, notchHeight: model.notchSize.height)
    }

    // MARK: Чат и меню

    private func openChat() {
        stopMoving()
        hovered = false
        window.ignoresMouseEvents = true
        play([.wave, .idle], duration: 0.7)
        let r = screenRect
        chat.open(near: CGPoint(x: r.midX, y: r.maxY), on: window.screen ?? NSScreen.main!)
    }

    private func showMenu(_ e: NSEvent) {
        let menu = NSMenu()
        if isPopKing {
            menu.addItem(withTitle: "Moonwalk!", action: #selector(menuMoonwalk), keyEquivalent: "").target = self
        }
        menu.addItem(withTitle: "Ask Claude…", action: #selector(menuAsk), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Customize…", action: #selector(menuCustomize), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Hide Buddy", action: #selector(menuHide), keyEquivalent: "").target = self
        NSMenu.popUpContextMenu(menu, with: e, for: flyView)
    }

    @objc private func menuAsk() { openChat() }
    @objc private func menuMoonwalk() {
        hovered = false
        window.ignoresMouseEvents = true
        flyView.hotspot = nil
        stopMoving()
        walk()
    }

    /// Журнал действий для отладки (только если включён отладочный режим).
    static func log(_ s: String) {
        guard DebugSnapshot.enabled else { return }
        let url = DebugSnapshot.dir.appendingPathComponent("buddy.log")
        let line = "\(Date()) \(s)\n"
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close() }
        else { try? line.write(to: url, atomically: true, encoding: .utf8) }
    }
    @objc private func menuCustomize() { SettingsWindow.show(model: model) }
    @objc private func menuHide() {
        Feature.fly.isOn = false
        hovered = false
        window.ignoresMouseEvents = true
        refresh()
    }
}

/// Вид на весь экран, который реагирует на клик только около мухи.
final class FlyHitView: NSView {
    var onClick: (() -> Void)?
    var onRightClick: ((NSEvent) -> Void)?
    var hotspot: CGPoint?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let h = hotspot, hypot(point.x - h.x, point.y - h.y) < 30 else { return nil }
        return self
    }

    var onDrag: ((CGPoint) -> Void)?
    var onDragEnd: (() -> Void)?
    private var downAt: CGPoint?
    private var moved = false

    override func mouseDown(with event: NSEvent) {
        downAt = convert(event.locationInWindow, from: nil)
        moved = false
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let d = downAt, !moved, hypot(p.x - d.x, p.y - d.y) < 4 { return }   // дрожание руки — ещё клик
        moved = true
        onDrag?(p)
    }

    override func mouseUp(with event: NSEvent) {
        if moved { onDragEnd?() } else { onClick?() }
        downAt = nil
        moved = false
    }
    override func rightMouseDown(with event: NSEvent) { onRightClick?(event) }
}
