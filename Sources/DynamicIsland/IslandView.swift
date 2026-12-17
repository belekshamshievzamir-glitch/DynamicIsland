import SwiftUI

// Дизайн в духе Dynamic Island на iPhone:
// чёрная капсула, пружинистое «перетекание» формы, контент появляется с размытием,
// компоновка как у Live Activities.

private let flare: CGFloat = 7

extension Animation {
    /// Пружина с лёгким «перелётом», как у острова на iPhone.
    static let island = Animation.spring(response: 0.5, dampingFraction: 0.72)
}

private struct BlurScale: ViewModifier {
    let blur: CGFloat, scale: CGFloat, opacity: Double
    func body(content: Content) -> some View {
        content.blur(radius: blur).scaleEffect(scale, anchor: .top).opacity(opacity)
    }
}

extension AnyTransition {
    /// Контент «проявляется» из размытия и чуть подрастает — как на iPhone.
    static var islandContent: AnyTransition {
        .modifier(active: BlurScale(blur: 12, scale: 0.86, opacity: 0),
                  identity: BlurScale(blur: 0, scale: 1, opacity: 1))
    }
}

struct IslandRootView: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        VStack(spacing: 0) {
            IslandView(model: model)
            Spacer(minLength: 0)
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
    }
}

struct IslandView: View {
    @ObservedObject var model: IslandModel
    /// Только для отладочных снимков: принудительный режим.
    var forcedMode: IslandModel.Mode? = nil
    var unlockPhase: Int? = nil

    var body: some View {
        let mode = forcedMode ?? model.mode
        let size = model.size(for: mode)
        let shape = NotchShape(topFlare: flare, bottomRadius: radius(mode, height: size.height))

        let glass = model.liquidGlass && mode.isLarge

        ZStack(alignment: .top) {
            IslandBackground(shape: shape, glass: glass)
            content(mode)
                .padding(.horizontal, flare)
        }
        .frame(width: size.width + 2 * flare, height: size.height)
        .clipShape(shape)
        .opacity(mode == .closed && !model.hasNotch ? 0 : 1)
        .animation(.island, value: mode)
        .animation(.island, value: size)
        .contextMenu { menu }
    }

    private func radius(_ mode: IslandModel.Mode, height: CGFloat) -> CGFloat {
        switch mode {
        case .closed: return 10
        case .compactMusic, .compactCharging, .compactTimer, .compactPrivacy, .activity, .unlock,
             .compactDownload, .compactClaude, .compactFly:
            return height / 2   // капсула
        case .screenshot: return 28
        case .landed: return 30
        case .clip: return 30
        case .notification: return 30
        case .volume: return 24
        case .shelfDrop: return 34
        case .convert: return 30
        case .expanded: return 38
        }
    }

    @ViewBuilder
    private func content(_ mode: IslandModel.Mode) -> some View {
        let notchH = model.notchSize.height
        switch mode {
        case .closed:
            Color.clear
        case .compactMusic:
            CompactMusicView(player: model.player, privacy: model.privacy, height: notchH)
                .transition(.islandContent)
        case .compactTimer:
            CompactTimerView(timer: model.timer, height: notchH)
                .transition(.islandContent)
        case .compactPrivacy:
            CompactPrivacyView(privacy: model.privacy, height: notchH)
                .transition(.islandContent)
        case .activity:
            if let a = model.activity {
                ActivityView(activity: a, notchWidth: model.notchSize.width, height: notchH)
                    .id(a.id)
                    .transition(.islandContent)
            }
        case .shelfDrop:
            ShelfDropView(model: model)
                .transition(.islandContent)
        case .convert:
            ConvertView(model: model)
                .transition(.islandContent)
        case .unlock:
            // Запасной вариант, если окно над экраном блокировки недоступно.
            UnlockWings(phase: .success, notch: model.notchSize, staticStep: unlockPhase)
                .padding(.horizontal, -7)
                .transition(.islandContent)
        case .compactCharging:
            CompactChargingView(battery: model.battery, height: notchH)
                .transition(.islandContent)
        case .notification:
            if let n = model.notification {
                Group {
                    if n.isCall {
                        CallView(call: n, model: model, notchHeight: notchH)
                    } else {
                        NotificationView(notification: n, model: model, notchHeight: notchH,
                                         onOpen: { model.openNotification() },
                                         onClose: { model.dismissNotification() })
                    }
                }
                .id(n.id)
                .transition(.islandContent)
            }
        case .volume:
            VolumeHUDView(model: model, notchHeight: notchH)
                .transition(.islandContent)
        case .compactFly:
            CompactFlyView(highlight: model.flyDockHover, height: notchH)
                .transition(.islandContent)
        case .compactDownload:
            CompactDownloadView(downloads: model.downloads, height: notchH)
                .transition(.islandContent)
        case .compactClaude:
            CompactClaudeView(since: model.claudeSince ?? Date(), attention: model.claudeAttention, height: notchH)
                .transition(.islandContent)
        case .screenshot:
            if let url = model.screenshot {
                ScreenshotView(url: url, model: model)
                    .id(url)
                    .transition(.islandContent)
            }
        case .clip:
            if let c = model.clip {
                ClipSuggestionView(suggestion: c, model: model)
                    .id(c.id)
                    .transition(.islandContent)
            }
        case .landed:
            if let url = model.landed {
                LandedFileView(url: url, model: model)
                    .id(url)
                    .transition(.islandContent)
            }
        case .expanded:
            ExpandedView(model: model)
                .transition(.islandContent)
        }
    }

    @ViewBuilder
    private var menu: some View {
        Button("Settings…") { SettingsWindow.show(model: model) }
        if !model.notificationsAllowed {
            Button("Enable Notifications…") {
                NSWorkspace.shared.open(URL(string:
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
            }
        }
        Divider()
        Button(LaunchAgent.isEnabled ? "Quit (Until Next Login)" : "Quit") {
            NSApp.terminate(nil)
        }
    }
}

// MARK: - Фон: чёрный или Liquid Glass

/// Маленькие режимы — чистый чёрный (сливаются с вырезом).
/// Большие — стекло Liquid Glass (macOS 26) с тёмным оттенком, чтобы текст читался.
/// При переходе чёрный плавно растворяется, открывая стекло.
struct IslandBackground: View {
    let shape: NotchShape
    let glass: Bool

    var body: some View {
        ZStack {
            if glass, #available(macOS 26, *) {
                Color.clear
                    .glassEffect(.regular.tint(Color.black.opacity(0.42)), in: shape)
                    .transition(.opacity)
            }
            shape.fill(Color.black).opacity(glass && Self.glassAvailable ? 0 : 1)
        }
        .animation(.easeInOut(duration: 0.3), value: glass)
    }

    static var glassAvailable: Bool {
        if #available(macOS 26, *) { return true } else { return false }
    }
}

// MARK: - Громкость

/// Индикатор громкости или яркости с ползунком (тянется мышкой).
struct VolumeHUDView: View {
    @ObservedObject var model: IslandModel
    let notchHeight: CGFloat
    @State private var dragging: Float?

    private var isBrightness: Bool { model.hudKind == .brightness }
    private var muted: Bool { !isBrightness && model.volume.muted }
    private var shown: Float {
        if muted { return 0 }
        return dragging ?? (isBrightness ? model.brightness.level : model.volume.volume)
    }

    private var symbol: String {
        if isBrightness { return shown < 0.5 ? "sun.min.fill" : "sun.max.fill" }
        if muted || shown == 0 { return "speaker.slash.fill" }
        if shown < 0.34 { return "speaker.wave.1.fill" }
        if shown < 0.67 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    private func set(_ f: Float) {
        if isBrightness { model.brightness.set(level: f) } else { model.volume.set(volume: f) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isBrightness ? Color.yellow : .white)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 22, alignment: .leading)
                Spacer()
                Text(muted ? "Muted" : "\(Int((shown * 100).rounded()))%")
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(.white.opacity(0.8))
            }
            .frame(height: notchHeight)
            .padding(.horizontal, 18)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.2))
                    Capsule().fill(.white)
                        .frame(width: max(geo.size.width * CGFloat(shown), shown > 0 ? 8 : 0))
                }
                .frame(height: dragging == nil ? 7 : 11)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            let f = Float(min(max(v.location.x / geo.size.width, 0), 1))
                            dragging = f
                            set(f)
                        }
                        .onEnded { _ in dragging = nil }
                )
            }
            .frame(height: 18)
            .padding(.horizontal, 18)
            .padding(.bottom, 9)
        }
        .foregroundStyle(.white)
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: shown)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: dragging == nil)
    }
}

// MARK: - Компактные виды (по бокам от выреза)

struct CompactMusicView: View {
    @ObservedObject var player: NowPlayingService
    @ObservedObject var privacy: PrivacyMonitor
    let height: CGFloat

    var body: some View {
        HStack {
            ArtworkView(image: player.artwork ?? player.appIcon, size: height - 12, corner: 6)
            Spacer()
            HStack(spacing: 6) {
                PrivacyDots(privacy: privacy)
                EqualizerView(playing: player.track?.isPlaying == true, color: player.accent)
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 14)
        .frame(height: height)
    }
}

struct CompactChargingView: View {
    @ObservedObject var battery: BatteryService
    let height: CGFloat

    var body: some View {
        HStack {
            Text("Charging")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
            Spacer()
            HStack(spacing: 5) {
                Text("\(battery.level)%")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                BatteryGlyph(level: battery.level, charging: true)
            }
            .foregroundStyle(Color.islandGreen)
        }
        .padding(.horizontal, 16)
        .frame(height: height)
    }
}

struct CompactTimerView: View {
    @ObservedObject var timer: TimerService
    let height: CGFloat

    var body: some View {
        HStack {
            Image(systemName: timer.isPaused ? "pause.circle.fill" : TimerStyle.icon(timer.kind))
                .font(.system(size: 14, weight: .semibold))
            Spacer()
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                Text(TimerService.format(timer.remaining(at: ctx.date)))
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText(countsDown: true))
            }
        }
        .foregroundStyle(TimerStyle.color(timer.kind))
        .padding(.horizontal, 14)
        .frame(height: height)
    }
}

/// Цвета и значки таймера: обычный — оранжевый, фокус Pomodoro — красный, отдых — зелёный.
enum TimerStyle {
    static func color(_ k: TimerService.Kind) -> Color {
        switch k {
        case .plain: return .islandOrange
        case .focus: return Color(red: 1, green: 0.36, blue: 0.3)
        case .rest: return .appleGreen
        }
    }
    static func icon(_ k: TimerService.Kind) -> String {
        switch k {
        case .plain: return "timer"
        case .focus: return "brain.head.profile"
        case .rest: return "cup.and.saucer.fill"
        }
    }
}

struct CompactPrivacyView: View {
    @ObservedObject var privacy: PrivacyMonitor
    let height: CGFloat

    var body: some View {
        HStack {
            Image(systemName: privacy.cameraInUse ? "video.fill" : "mic.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(privacy.cameraInUse ? Color.islandGreen : Color.islandOrange)
            Spacer()
            PrivacyDots(privacy: privacy)
        }
        .padding(.horizontal, 11)
        .frame(height: height)
    }
}

/// Точки как на iPhone: зелёная — камера, оранжевая — микрофон.
struct PrivacyDots: View {
    @ObservedObject var privacy: PrivacyMonitor

    var body: some View {
        HStack(spacing: 3) {
            if privacy.cameraInUse { Circle().fill(Color.islandGreen).frame(width: 6, height: 6) }
            if privacy.micInUse { Circle().fill(Color.islandOrange).frame(width: 6, height: 6) }
        }
    }
}

/// Короткое событие: всё содержимое строго по бокам выреза — под камеру ничего не заезжает.
struct ActivityView: View {
    let activity: IslandActivity
    let notchWidth: CGFloat
    let height: CGFloat
    @State private var appeared = false

    var body: some View {
        let side = IslandModel.activitySide - 14
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: activity.icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(activity.tint)
                    .symbolEffect(.bounce, value: appeared)
                Text(activity.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(width: side, alignment: .leading)

            Color.clear.frame(width: notchWidth)

            Text(activity.detail)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(activity.tint == .white ? .white.opacity(0.6) : activity.tint)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: side, alignment: .trailing)
        }
        .foregroundStyle(.white)
        .frame(height: height)
        .onAppear { appeared = true }
    }
}

// MARK: - Полка: зона сброса файлов

/// Зона сброса: слева — положить на полку, справа — конвертировать.
struct ShelfDropView: View {
    @ObservedObject var model: IslandModel
    @State private var shelfTargeted = false
    @State private var convertTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: model.notchSize.height)
            HStack(spacing: 10) {
                zone(icon: "tray.and.arrow.down.fill", title: "Shelf",
                     hint: "Keep it here", targeted: shelfTargeted)
                    .onDrop(of: [.fileURL], delegate: FileDropDelegate(model: model, targeted: $shelfTargeted) { urls in
                        model.dropped(urls)
                    })
                zone(icon: "arrow.triangle.2.circlepath", title: "Convert",
                     hint: "PDF, Word, PowerPoint…", targeted: convertTargeted)
                    .onDrop(of: [.fileURL], delegate: FileDropDelegate(model: model, targeted: $convertTargeted) { urls in
                        model.startConvert(urls)
                    })
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: shelfTargeted)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: convertTargeted)
    }

    private func zone(icon: String, title: String, hint: String, targeted: Bool) -> some View {
        RoundedRectangle(cornerRadius: 22, style: .continuous)
            .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
            .foregroundStyle(.white.opacity(targeted ? 0.85 : 0.35))
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(.white.opacity(targeted ? 0.14 : 0.04)))
            .overlay {
                VStack(spacing: 4) {
                    Image(systemName: icon)
                        .font(.system(size: 22, weight: .semibold))
                        .symbolEffect(.bounce, value: targeted)
                    Text(title).font(.system(size: 13, weight: .semibold))
                    Text(hint).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.5))
                }
                .foregroundStyle(.white.opacity(targeted ? 1 : 0.7))
            }
            .scaleEffect(targeted ? 1.03 : 1)
    }
}

/// Принимает файлы, перетащенные на зону острова.
struct FileDropDelegate: DropDelegate {
    let model: IslandModel
    @Binding var targeted: Bool
    let action: ([URL]) -> Void

    func dropEntered(info: DropInfo) { targeted = true }
    func dropExited(info: DropInfo) { targeted = false }
    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.fileURL]) }

    func performDrop(info: DropInfo) -> Bool {
        let providers = info.itemProviders(for: [.fileURL])
        var urls: [URL] = []
        let group = DispatchGroup()
        for p in providers {
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url { DispatchQueue.main.async { urls.append(url) } }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            targeted = false
            model.dropTargeting = false
            action(urls)
        }
        return true
    }
}

// MARK: - Скачанный файл

/// Файл только что скачан: иконка (можно перетащить), имя, размер и быстрые действия.
struct LandedFileView: View {
    let url: URL
    @ObservedObject var model: IslandModel

    private var size: String {
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if model.landedFromIPhone {
                    Image(systemName: "iphone").font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.5))
                }
                Text(model.landedFromIPhone ? "FROM IPHONE" : "DOWNLOADED")
                    .font(.system(size: 10.5, weight: .semibold)).kerning(0.3)
                    .foregroundStyle(.white.opacity(0.5))
                Spacer()
                Button { model.dismissLanded() } label: {
                    Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold))
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(.white.opacity(0.14)))
                }
                .buttonStyle(PressableStyle())
            }
            .frame(height: model.notchSize.height)
            .padding(.horizontal, 18)

            HStack(spacing: 12) {
                Image(nsImage: ShelfStore.icon(url))
                    .resizable().frame(width: 44, height: 44)
                    .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
                    .help("Drag anywhere")
                VStack(alignment: .leading, spacing: 2) {
                    Text(url.lastPathComponent)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle)
                    Text("\(size) · on Shelf")
                        .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.55))
                }
                Spacer(minLength: 8)
                CircleButton(symbol: "arrow.up.forward.app", tint: .white) {
                    NSWorkspace.shared.open(url); model.dismissLanded()
                }.help("Open")
                CircleButton(symbol: "folder", tint: .islandBlue) {
                    NSWorkspace.shared.activateFileViewerSelecting([url]); model.dismissLanded()
                }.help("Show in Finder")
                if !FileConverter.targets(for: url).isEmpty {
                    CircleButton(symbol: "arrow.triangle.2.circlepath", tint: .islandOrange) {
                        model.dismissLanded(); model.startConvert([url])
                    }.help("Convert")
                }
            }
            .padding(.horizontal, 18)
            .frame(maxHeight: .infinity)
            .padding(.bottom, 12)
        }
        .foregroundStyle(.white)
    }
}

// MARK: - Конвертация

struct ConvertView: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: model.notchSize.height)
            VStack(alignment: .leading, spacing: 10) {
                fileRow
                switch model.convertState {
                case .choosing: chooser
                case .working(let f): working(f)
                case .done(let urls): done(urls)
                case .failed(let msg): failed(msg)
                }
            }
            .padding(.horizontal, 18)
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(.top, 2)
            .padding(.bottom, 12)
        }
        .foregroundStyle(.white)
        .animation(.island, value: model.convertState)
    }

    private var fileRow: some View {
        HStack(spacing: 10) {
            if let f = model.convertFiles.first {
                Image(nsImage: ShelfStore.icon(f)).resizable().frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 0) {
                    Text(f.lastPathComponent).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Text(model.convertFiles.count > 1 ? "+\(model.convertFiles.count - 1) more" : "Convert to…")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
                }
            }
            Spacer()
            Button { model.closeConvert() } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(.white.opacity(0.14)))
            }
            .buttonStyle(PressableStyle())
        }
    }

    private var chooser: some View {
        let targets = model.convertTargets
        return Group {
            if targets.isEmpty {
                Text("These files can't be converted together").font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 8)], spacing: 8) {
                    ForEach(targets) { t in
                        Button { model.convert(to: t) } label: {
                            HStack(spacing: 5) {
                                Image(systemName: t.icon).font(.system(size: 10.5))
                                Text(t.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 28)
                            .background(Capsule().fill(.white.opacity(0.13)))
                        }
                        .buttonStyle(PressableStyle())
                    }
                }
            }
        }
    }

    private func working(_ f: FileConverter.Format) -> some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text("Converting to \(f.title)…").font(.system(size: 13, weight: .medium))
            Spacer()
        }
        .frame(height: 40)
    }

    private func done(_ urls: [URL]) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 20)).foregroundStyle(Color.appleGreen)
            VStack(alignment: .leading, spacing: 0) {
                Text(urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) files converted")
                    .font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text("Saved next to the original · added to Shelf")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
            }
            Spacer()
            if let u = urls.first {
                CircleButton(symbol: "arrow.up.forward.app", tint: .white) { NSWorkspace.shared.open(u) }
                    .help("Open")
                CircleButton(symbol: "folder", tint: .islandBlue) { NSWorkspace.shared.activateFileViewerSelecting(urls) }
                    .help("Show in Finder")
            }
        }
        .frame(height: 40)
    }

    private func failed(_ msg: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(msg).font(.system(size: 12)).foregroundStyle(.white.opacity(0.8)).lineLimit(3)
            Spacer()
        }
        .frame(minHeight: 40)
    }
}

// MARK: - Уведомление (как баннер iOS, но внутри острова)

struct NotificationView: View {
    let notification: IslandNotification
    @ObservedObject var model: IslandModel
    let notchHeight: CGFloat
    let onOpen: () -> Void
    let onClose: () -> Void
    @State private var hover = false

    private var rowVisible: Bool {
        notification.isMessage || notification.canBannerReply || notification.actions.contains { !$0.isReply }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Строка у выреза: приложение слева, крестик справа.
            HStack(spacing: 6) {
                if let icon = notification.icon {
                    Image(nsImage: icon).resizable().frame(width: 14, height: 14)
                }
                Text(notification.appName.uppercased())
                    .font(.system(size: 10.5, weight: .semibold))
                    .kerning(0.3)
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.8))
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(.white.opacity(0.16)))
                }
                .buttonStyle(PressableStyle())
                .opacity(hover ? 1 : 0)
            }
            .frame(height: notchHeight)
            .padding(.horizontal, 18)

            Group {
                if let chat = notification.chat {
                    // Мессенджер: аватар, кто, в каком чате, вложение.
                    ChatNotificationRow(chat: chat, icon: notification.icon)
                } else {
                    HStack(alignment: .center, spacing: 12) {
                        AppIconView(icon: notification.icon, size: 44)

                        VStack(alignment: .leading, spacing: 1) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(notification.title.isEmpty ? notification.appName : notification.title)
                                    .font(.system(size: 15, weight: .semibold))
                                    .lineLimit(1)
                                Spacer(minLength: 8)
                                Text("now")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.white.opacity(0.45))
                            }
                            if !notification.body.isEmpty {
                                Text(notification.body)
                                    .font(.system(size: 13.5))
                                    .foregroundStyle(.white.opacity(0.72))
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
            .frame(maxHeight: .infinity)
            .padding(.bottom, rowVisible ? 4 : 12)

            if model.replying {
                ReplyField(to: notification.chat?.sender ?? notification.title, onSend: { model.sendReply($0) },
                           onCancel: { model.replying = false })
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
            } else if rowVisible {
                HStack(spacing: 8) {
                    if notification.isMessage || notification.canBannerReply {
                        Chip(text: "Reply", icon: "arrowshape.turn.up.left.fill", tint: .islandBlue) { model.startReply() }
                    }
                    ForEach(notification.actions.filter { !$0.isReply }.prefix(3)) { a in
                        Chip(text: a.title, tint: .white) { model.perform(a) }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
            }
        }
        .foregroundStyle(.white)
        .contentShape(Rectangle())
        .onTapGesture { if !model.replying { onOpen() } }
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.15), value: hover)
    }
}

/// Поле быстрого ответа: Enter — отправить, Esc — отмена.
struct ReplyField: View {
    let to: String
    let onSend: (String) -> Void
    let onCancel: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            TextField("Reply to \(to)…", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($focused)
                .onSubmit { onSend(text) }
                .onExitCommand(perform: onCancel)
            Button { onSend(text) } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(text.isEmpty ? Color.white.opacity(0.15) : Color.islandBlue))
            }
            .buttonStyle(PressableStyle())
            .disabled(text.isEmpty)
        }
        .padding(.leading, 12).padding(.trailing, 4)
        .frame(height: 32)
        .background(Capsule().fill(.white.opacity(0.1)))
        .onAppear {
            // Окно острова не активное — даём ему фокус, чтобы можно было печатать.
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first { $0 is IslandPanel && $0.isVisible }?.makeKey()
            focused = true
        }
    }
}

/// Входящий звонок: имя, «iPhone · Incoming call», красная и зелёная кнопки как на iPhone.
struct CallView: View {
    let call: IslandNotification
    @ObservedObject var model: IslandModel
    let notchHeight: CGFloat
    @State private var ring = false

    private var accept: NotificationAction? { call.actions.first { $0.isAccept } }
    private var decline: NotificationAction? { call.actions.first { $0.isDecline } }

    private var initials: String {
        let parts = call.title.split(separator: " ").prefix(2)
        let s = parts.compactMap { $0.first.map(String.init) }.joined()
        return s.isEmpty ? "?" : s.uppercased()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: "iphone").font(.system(size: 11, weight: .semibold))
                Text(call.appName.uppercased()).font(.system(size: 10.5, weight: .semibold)).kerning(0.3)
                Spacer()
            }
            .foregroundStyle(.white.opacity(0.5))
            .frame(height: notchHeight)
            .padding(.horizontal, 20)

            HStack(spacing: 12) {
                ZStack {
                    Circle().fill(LinearGradient(colors: [Color(white: 0.45), Color(white: 0.28)],
                                                 startPoint: .top, endPoint: .bottom))
                    Text(initials).font(.system(size: 17, weight: .semibold, design: .rounded))
                }
                .frame(width: 46, height: 46)

                VStack(alignment: .leading, spacing: 2) {
                    Text(call.title.isEmpty ? "Unknown" : call.title)
                        .font(.system(size: 17, weight: .semibold)).lineLimit(1)
                    Text(call.body.isEmpty ? "Incoming call" : call.body)
                        .font(.system(size: 13)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                }
                Spacer(minLength: 8)

                CallButton(symbol: "phone.down.fill", color: .red) {
                    if let d = decline { model.perform(d) } else { model.dismissNotification() }
                }
                .help(decline?.title ?? "Decline")
                CallButton(symbol: "phone.fill", color: .appleGreen, ringing: true) {
                    if let a = accept { model.perform(a) } else { model.openNotification() }
                }
                .help(accept?.title ?? "Accept")
            }
            .padding(.horizontal, 18)
            .frame(maxHeight: .infinity)
            .padding(.bottom, 10)
        }
        .foregroundStyle(.white)
    }
}

struct CallButton: View {
    let symbol: String
    let color: Color
    var ringing = false
    let action: () -> Void
    @State private var wiggle = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .rotationEffect(.degrees(ringing && wiggle ? 12 : 0))
                .frame(width: 44, height: 44)
                .background(Circle().fill(color))
        }
        .buttonStyle(PressableStyle())
        .onAppear {
            guard ringing else { return }
            // Покачивание трубки, пока звонят (только во время звонка).
            withAnimation(.easeInOut(duration: 0.12).repeatForever(autoreverses: true)) { wiggle = true }
        }
    }
}

// MARK: - Развёрнутый вид

struct ExpandedView: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        VStack(spacing: 0) {
            StatusRow(model: model)
                .frame(height: model.notchSize.height)
                .padding(.horizontal, 22)

            // ZStack, а не стопка: при переходе старая и новая вкладки лежат друг на друге,
            // иначе новая на время анимации уезжает за нижний край острова.
            ZStack(alignment: .top) {
                switch model.tab {
                case .home: home.transition(.islandContent)
                case .shelf:
                    ShelfTab(shelf: model.shelf)
                        .padding(.horizontal, 18)
                        .frame(height: model.shelf.files.isEmpty
                               ? IslandModel.Section.emptyTab : IslandModel.Section.shelfTab)
                        .transition(.islandContent)
                case .clipboard:
                    ClipboardTab(model: model)
                        .padding(.horizontal, 18)
                        .transition(.islandContent)
                case .mirror:
                    MirrorView()
                        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .padding(.horizontal, 18)
                        .padding(.top, 4)
                        .frame(height: IslandModel.Section.mirror)
                        .transition(.islandContent)
                }
            }
            .offset(x: model.swipeOffset)

            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .animation(.island, value: model.tab)
    }

    @ViewBuilder
    private var home: some View {
        VStack(spacing: 0) {
            if let track = model.player.track {
                PlayerView(player: model.player, track: track)
                    .padding(.horizontal, 22)
                    .frame(height: track.duration > 0
                           ? IslandModel.Section.player : IslandModel.Section.playerNoProgress)
            } else {
                IdleView(model: model, battery: model.battery, calendar: model.calendar)
                    .padding(.horizontal, 24)
                    .frame(height: IslandModel.Section.idle)
            }

            // Кнопки таймеров и Pomodoro убраны; если таймер всё же идёт — показываем его.
            if model.timer.isActive {
                TimerRow(timer: model.timer)
                    .padding(.horizontal, 22)
                    .frame(height: IslandModel.Section.timer)
            }

            StatusStrip(unread: model.unread, network: model.network)
                .padding(.horizontal, 22)
                .frame(height: IslandModel.Section.strip)
        }
    }
}

/// Нижняя строка: непрочитанное из Дока слева, сеть справа.
struct StatusStrip: View {
    @ObservedObject var unread: UnreadBadges
    @ObservedObject var network: NetworkMonitor

    var body: some View {
        HStack(spacing: 8) {
            if Feature.unread.isOn && !unread.badges.isEmpty {
                ForEach(unread.badges.prefix(6)) { b in
                    Button { unread.open(b) } label: {
                        ZStack(alignment: .topTrailing) {
                            if let icon = b.icon { Image(nsImage: icon).resizable().frame(width: 22, height: 22) }
                            Text(b.label)
                                .font(.system(size: 9, weight: .bold, design: .rounded))
                                .padding(.horizontal, 4)
                                .frame(minWidth: 14, minHeight: 14)
                                .background(Capsule().fill(Color.red))
                                .offset(x: 6, y: -4)
                        }
                    }
                    .buttonStyle(PressableStyle())
                    .help("\(b.name): \(b.label) unread")
                }
            } else if Feature.unread.isOn {
                Label("All caught up", systemImage: "checkmark.circle")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.4))
            }
            Spacer()
            if Feature.network.isOn {
                if !network.online {
                    Label("Offline", systemImage: "wifi.slash").font(.system(size: 11, weight: .semibold)).foregroundStyle(.red)
                } else {
                    HStack(spacing: 6) {
                        if network.vpn {
                            Image(systemName: "lock.shield.fill").foregroundStyle(Color.appleGreen).help("VPN on")
                        }
                        Image(systemName: network.wifi ? "wifi" : "network")
                        Text("↓ \(NetworkMonitor.format(network.down))  ↑ \(NetworkMonitor.format(network.up))")
                            .monospacedDigit()
                    }
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.6))
                }
            }
        }
    }
}

/// Быстрые действия: таймеры одним нажатием и Pomodoro.
struct QuickActionsRow: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "timer")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.islandOrange)
            ForEach([1, 5, 15], id: \.self) { m in
                Chip(text: "\(m) min", tint: .white) { model.timer.start(minutes: Double(m)) }
            }
            Chip(text: "Pomodoro", icon: "brain.head.profile", tint: TimerStyle.color(.focus)) {
                model.timer.startPomodoro()
            }
            if model.timer.focusToday > 0 {
                Text("×\(model.timer.focusToday)")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.5))
                    .help("Focus sessions today")
            }
        }
    }
}

struct Chip: View {
    let text: String
    var icon: String? = nil
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let icon { Image(systemName: icon).font(.system(size: 10.5, weight: .semibold)) }
                Text(text).font(.system(size: 12, weight: .semibold, design: .rounded))
            }
            .foregroundStyle(tint == .white ? Color.white : tint)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity)
            .frame(height: 28)
            .background(Capsule().fill((tint == .white ? Color.white : tint).opacity(0.14)))
        }
        .buttonStyle(PressableStyle())
    }
}

struct TimerRow: View {
    @ObservedObject var timer: TimerService

    var body: some View {
        HStack(spacing: 14) {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let left = timer.remaining(at: ctx.date)
                HStack(spacing: 12) {
                    ZStack {
                        Circle().stroke(TimerStyle.color(timer.kind).opacity(0.25), lineWidth: 4)
                        Circle()
                            .trim(from: 0, to: timer.total > 0 ? left / timer.total : 0)
                            .stroke(TimerStyle.color(timer.kind), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .animation(.linear(duration: 1), value: left)
                    }
                    .frame(width: 30, height: 30)
                    Text(TimerService.format(left))
                        .font(.system(size: 28, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(TimerStyle.color(timer.kind))
                        .contentTransition(.numericText(countsDown: true))
                }
            }
            Spacer()
            CircleButton(symbol: timer.isPaused ? "play.fill" : "pause.fill", tint: TimerStyle.color(timer.kind)) {
                timer.isPaused ? timer.resume() : timer.pause()
            }
            CircleButton(symbol: "xmark", tint: .white) { timer.cancel() }
        }
    }
}

struct CircleButton: View {
    let symbol: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 36, height: 36)
                .background(Circle().fill(tint.opacity(0.18)))
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(PressableStyle())
    }
}

/// Полка: файлы можно вытащить мышкой, отправить по AirDrop или убрать.
struct ShelfRow: View {
    @ObservedObject var shelf: ShelfStore

    var body: some View {
        HStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(shelf.files, id: \.self) { url in
                        ShelfItem(url: url, shelf: shelf)
                    }
                }
                .padding(.vertical, 4)
            }
            VStack(spacing: 6) {
                CircleButton(symbol: "square.and.arrow.up", tint: .islandBlue) { shelf.airDrop() }
                    .help("Share All via AirDrop")
                CircleButton(symbol: "trash", tint: .white) { shelf.clear() }
                    .help("Clear Shelf")
            }
            .scaleEffect(0.85)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.white.opacity(0.07)))
        .padding(.bottom, 4)
    }
}

struct ShelfItem: View {
    let url: URL
    @ObservedObject var shelf: ShelfStore
    @State private var hover = false

    var body: some View {
        VStack(spacing: 3) {
            Image(nsImage: ShelfStore.icon(url))
                .resizable()
                .frame(width: 36, height: 36)
            Text(url.lastPathComponent)
                .font(.system(size: 9.5))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 58)
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 10).fill(.white.opacity(hover ? 0.1 : 0)))
        .overlay(alignment: .topTrailing) {
            if hover {
                Button { shelf.remove(url) } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.white, .black.opacity(0.6))
                }
                .buttonStyle(.plain)
                .offset(x: 3, y: -3)
            }
        }
        .onHover { hover = $0 }
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        .onTapGesture(count: 2) { NSWorkspace.shared.open(url) }
        .contextMenu {
            Button("Open") { NSWorkspace.shared.open(url) }
            Button("Show in Finder") { shelf.reveal(url) }
            Button("Share via AirDrop") { shelf.airDrop([url]) }
            Divider()
            Menu("Convert to") {
                ForEach(FileConverter.targets(for: url)) { t in
                    Button(t.title) { IslandModelRef.shared?.startConvert([url], to: t) }
                }
            }
            Divider()
            Button("Remove from Shelf") { shelf.remove(url) }
        }
        .help(url.path)
    }
}

/// Строка у выреза: слева вкладки, справа погода и батарея.
struct StatusRow: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        HStack(spacing: 4) {
            ForEach(IslandModel.Tab.allCases, id: \.self) { t in
                Button { model.tab = t } label: {
                    Image(systemName: t.icon)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(model.tab == t ? 1 : 0.4))
                        .frame(width: 26, height: 22)
                        .background(Capsule().fill(.white.opacity(model.tab == t ? 0.16 : 0)))
                        .overlay(alignment: .topTrailing) {
                            if t == .shelf && !model.shelf.files.isEmpty {
                                Circle().fill(Color.islandBlue).frame(width: 5, height: 5).offset(x: -3, y: 3)
                            }
                        }
                }
                .buttonStyle(PressableStyle())
            }
            Spacer()
            if model.flyDocked && Feature.fly.isOn {
                DockedFlyButton(model: model)
                    .padding(.trailing, 2)
            }
            if Feature.weather.isOn, let t = model.weather.temperature {
                HStack(spacing: 4) {
                    Image(systemName: model.weather.symbol)
                        .symbolRenderingMode(.multicolor)
                        .font(.system(size: 11))
                    Text("\(t)°")
                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .padding(.trailing, 6)
            }
            HStack(spacing: 5) {
                Text("\(model.battery.level)%")
                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.7))
                BatteryGlyph(level: model.battery.level, charging: model.battery.isPluggedIn)
            }
        }
    }
}

struct PlayerView: View {
    @ObservedObject var player: NowPlayingService
    let track: Track

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 14) {
                ArtworkView(image: player.artwork ?? player.appIcon, size: 58, corner: 14)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title)
                        .font(.system(size: 16, weight: .semibold))
                        .lineLimit(1)
                    Text(track.artist.isEmpty ? track.appName : track.artist)
                        .font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
                Spacer(minLength: 10)
                EqualizerView(playing: track.isPlaying, color: player.accent)
            }

            if track.duration > 0 {
                ProgressRow(track: track) { player.seek(to: $0) }
            }

            HStack(spacing: 46) {
                ControlButton(symbol: "backward.fill", size: 21) { player.previous() }
                ControlButton(symbol: track.isPlaying ? "pause.fill" : "play.fill", size: 29) { player.playPause() }
                ControlButton(symbol: "forward.fill", size: 21) { player.next() }
            }
        }
    }
}

struct ProgressRow: View {
    let track: Track
    let onSeek: (Double) -> Void
    @State private var dragFraction: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            let pos = track.position(at: ctx.date)
            let live = track.duration > 0 ? min(max(pos / track.duration, 0), 1) : 0
            let frac = dragFraction ?? live
            let shown = frac * track.duration
            HStack(spacing: 10) {
                Text(format(shown)).frame(width: 38, alignment: .leading)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.2))
                        Capsule().fill(.white).frame(width: max(geo.size.width * frac, 6))
                    }
                    .frame(height: dragFraction == nil ? 6 : 10)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { v in dragFraction = min(max(v.location.x / geo.size.width, 0), 1) }
                            .onEnded { v in
                                onSeek(min(max(v.location.x / geo.size.width, 0), 1) * track.duration)
                                dragFraction = nil
                            }
                    )
                    .animation(.spring(response: 0.3, dampingFraction: 0.7), value: dragFraction == nil)
                }
                .frame(height: 14)
                Text("-" + format(track.duration - shown)).frame(width: 42, alignment: .trailing)
            }
            .font(.system(size: 11, weight: .medium, design: .rounded).monospacedDigit())
            .foregroundStyle(.white.opacity(0.5))
        }
    }

    private func format(_ s: Double) -> String {
        guard s.isFinite, s >= 0 else { return "0:00" }
        let t = Int(s.rounded())
        return t >= 3600
            ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
            : String(format: "%d:%02d", t / 60, t % 60)
    }
}

/// Ничего не играет: крупные часы и кольцо батареи, как виджет iPhone.
struct IdleView: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var battery: BatteryService
    @ObservedObject var calendar: CalendarService

    var body: some View {
        TimelineView(.everyMinute) { ctx in
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(ctx.date.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 38, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text(ctx.date.formatted(.dateTime.weekday(.abbreviated).day().month(.wide)))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.55))
                }
                .lineLimit(1)
                .fixedSize()

                InfoTile {
                    if let e = calendar.next {
                        Capsule().fill(e.color).frame(width: 3, height: 30)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(e.title).font(.system(size: 13, weight: .semibold))
                            Text(CalendarService.when(e, now: ctx.date))
                                .font(.system(size: 12)).foregroundStyle(.white.opacity(0.55))
                        }
                        .lineLimit(1)
                    } else {
                        Image(systemName: calendar.authorized ? "checkmark.circle.fill" : "music.note")
                            .font(.system(size: 18)).foregroundStyle(.white.opacity(0.5))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(calendar.authorized ? "All clear" : "Nothing playing")
                                .font(.system(size: 13, weight: .semibold))
                            Text(calendar.authorized ? "No more events today" : "Play something")
                                .font(.system(size: 12)).foregroundStyle(.white.opacity(0.55))
                        }
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    }
                    Spacer(minLength: 0)
                }

                BatteryRing(level: battery.level, charging: battery.isPluggedIn)
            }
        }
        .frame(maxHeight: .infinity)
    }
}

/// Плитка-подложка, чтобы содержимое заполняло остров, а не висело в пустоте.
struct InfoTile<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 10) { content }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.white.opacity(0.09)))
    }
}

// MARK: - Муха в острове

/// Муха сидит в острове: звёздочка слева от камеры. Пока её несут к вырезу — подсвечивается.
struct CompactFlyView: View {
    let highlight: Bool
    let height: CGFloat
    private let orange = Color(red: 0.85, green: 0.47, blue: 0.34)

    var body: some View {
        HStack {
            BuddyHeadView(size: highlight ? 20 : 16)
                .shadow(color: orange.opacity(highlight ? 0.9 : 0), radius: 6)
            Spacer()
            if highlight {
                Image(systemName: "arrow.down.to.line")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(orange)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: height)
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: highlight)
    }
}

/// Звёздочка в верхней строке раскрытого острова: клик — чат, перетащить на экран — муха вылетает.
struct DockedFlyButton: View {
    @ObservedObject var model: IslandModel
    @State private var hover = false
    @State private var dragging = false
    private let orange = Color(red: 0.85, green: 0.47, blue: 0.34)

    var body: some View {
        BuddyHeadView(size: 15)
            .scaleEffect(hover ? 1.25 : 1)
            .opacity(dragging ? 0.3 : 1)
            .frame(width: 26, height: 22)
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .gesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { _ in
                        dragging = true
                        FlyController.shared?.dragFromIsland(to: NSEvent.mouseLocation)
                    }
                    .onEnded { _ in
                        dragging = false
                        FlyController.shared?.endDrag()
                    }
            )
            .simultaneousGesture(TapGesture().onEnded { FlyController.shared?.openChatFromIsland() })
            .help("Click to ask Claude · drag out to let the fly go")
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: hover)
    }
}

// MARK: - Загрузки, Claude, скриншот, вкладки

struct CompactDownloadView: View {
    @ObservedObject var downloads: DownloadWatcher
    let height: CGFloat

    var body: some View {
        let f = downloads.overall
        HStack {
            ZStack {
                Circle().stroke(Color.islandBlue.opacity(0.25), lineWidth: 2.5)
                Circle().trim(from: 0, to: f)
                    .stroke(Color.islandBlue, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: "arrow.down").font(.system(size: 8, weight: .heavy))
            }
            .frame(width: 18, height: 18)
            Spacer()
            Text("\(Int(f * 100))%")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
        }
        .foregroundStyle(Color.islandBlue)
        .padding(.horizontal, 14)
        .frame(height: height)
        .animation(.easeOut(duration: 0.3), value: f)
    }
}

/// Claude Code: работает — искра и время; ждёт вас — оранжевая ладонь и «Your turn».
struct CompactClaudeView: View {
    let since: Date
    let attention: String?
    let height: CGFloat
    @State private var wave = false
    private let orange = Color(red: 0.85, green: 0.47, blue: 0.34)

    var body: some View {
        HStack {
            if attention != nil {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(orange)
                    .symbolEffect(.wiggle, value: wave)   // один раз качнуть при появлении
                    .onAppear { wave.toggle() }
            } else {
                Image(systemName: "sparkle")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(orange)
            }
            Spacer()
            if let attention {
                Text(Self.label(attention))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(orange)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(width: 66, alignment: .trailing)
            } else {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Text(Self.short(ctx.date.timeIntervalSince(since)))
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .frame(width: 52, alignment: .trailing)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: height)
        .help(attention.map { "Claude: \($0)" } ?? "Claude is working")
    }

    /// Короткая подпись в «крыле» справа от камеры.
    static func label(_ s: String) -> String {
        switch s {
        case "Needs permission": return "Allow?"
        case "Has a question": return "Question"
        case "Plan ready": return "Plan"
        default: return "Your turn"
        }
    }

    /// Коротко, чтобы влезло в «крыло» сбоку от камеры: 42s, 12m, 3h 03m.
    static func short(_ t: TimeInterval) -> String {
        let s = Int(t)
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m" }
        return String(format: "%dh %02dm", s / 3600, s / 60 % 60)
    }
}

/// Только что сделанный скриншот: миниатюра, которую можно перетащить куда угодно.
struct ScreenshotView: View {
    let url: URL
    @ObservedObject var model: IslandModel

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: model.notchSize.height)
            HStack(spacing: 14) {
                Group {
                    if let img = NSImage(contentsOf: url) {
                        Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                    } else {
                        Image(systemName: "photo").font(.system(size: 30))
                    }
                }
                .frame(width: 150, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(.white.opacity(0.2)))
                .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
                .onTapGesture { NSWorkspace.shared.open(url); model.dismissScreenshot() }
                .help("Drag anywhere · click to open")

                VStack(alignment: .leading, spacing: 8) {
                    Text("Screenshot").font(.system(size: 14, weight: .semibold))
                    HStack(spacing: 8) {
                        CircleButton(symbol: "tray.and.arrow.down.fill", tint: .islandBlue) {
                            model.shelf.add([url]); model.dismissScreenshot()
                        }.help("Add to Shelf")
                        CircleButton(symbol: "doc.on.doc", tint: .white) {
                            if let img = NSImage(contentsOf: url) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.writeObjects([img])
                            }
                            model.dismissScreenshot()
                        }.help("Copy")
                        CircleButton(symbol: "trash", tint: .red) {
                            try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
                            model.dismissScreenshot()
                        }.help("Move to Trash")
                    }
                    .scaleEffect(0.9, anchor: .leading)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 18)
            .frame(maxHeight: .infinity)
            .padding(.bottom, 12)
        }
        .foregroundStyle(.white)
    }
}

struct ShelfTab: View {
    @ObservedObject var shelf: ShelfStore

    var body: some View {
        if shelf.files.isEmpty {
            InfoTile {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.system(size: 18)).foregroundStyle(Color.islandBlue)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Shelf is empty").font(.system(size: 13, weight: .semibold))
                    Text("Drag files onto the notch to keep them here")
                        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.55))
                }
                Spacer(minLength: 0)
            }
        } else {
            ShelfRow(shelf: shelf)
        }
    }
}

struct ClipboardTab: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        let entries = Array(model.clipboard.entries.prefix(6))
        VStack(spacing: 0) {
            if entries.isEmpty {
                InfoTile {
                    Image(systemName: "list.clipboard.fill")
                        .font(.system(size: 18)).foregroundStyle(Color.appleGreen)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Nothing copied yet").font(.system(size: 13, weight: .semibold))
                        Text("Copied text will appear here")
                            .font(.system(size: 12)).foregroundStyle(.white.opacity(0.55))
                    }
                    Spacer(minLength: 0)
                }
            }
            ForEach(entries, id: \.self) { e in
                ClipboardRow(text: e) {
                    model.clipboard.copy(e)
                    model.show(IslandActivity(icon: "doc.on.clipboard.fill", tint: .appleGreen,
                                              title: "Copied", detail: "", duration: 1.2))
                }
            }
        }
        .padding(.top, 4)
    }
}

struct ClipboardRow: View {
    let text: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "text.alignleft").font(.system(size: 10)).foregroundStyle(.white.opacity(0.4))
                Text(text.replacingOccurrences(of: "\n", with: " "))
                    .font(.system(size: 12.5))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                if hover {
                    Image(systemName: "doc.on.doc").font(.system(size: 10)).foregroundStyle(.white.opacity(0.6))
                }
            }
            .padding(.horizontal, 10)
            .frame(height: IslandModel.Section.clipboardRow - 4)
            .background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(hover ? 0.1 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 2)
        .onHover { hover = $0 }
    }
}

// MARK: - Мелкие компоненты

extension Color {
    static let islandGreen = Color(red: 0.2, green: 0.84, blue: 0.29)
}

struct BatteryGlyph: View {
    let level: Int
    let charging: Bool

    var body: some View {
        let color: Color = charging ? .islandGreen : (level <= 20 ? .red : .white)
        HStack(spacing: 1) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                    .stroke(.white.opacity(0.4), lineWidth: 1)
                    .frame(width: 23, height: 11.5)
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(color)
                    .frame(width: max(2, 19 * CGFloat(level) / 100), height: 7.5)
                    .padding(.leading, 2)
                if charging {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 7.5, weight: .heavy))
                        .foregroundStyle(level > 45 ? .black : .white)
                        .frame(width: 23)
                }
            }
            Capsule().fill(.white.opacity(0.4)).frame(width: 1.5, height: 4)
        }
    }
}

struct BatteryRing: View {
    let level: Int
    let charging: Bool

    var body: some View {
        let color: Color = charging || level > 20 ? .islandGreen : .red
        ZStack {
            Circle().stroke(color.opacity(0.22), lineWidth: 5.5)
            Circle()
                .trim(from: 0, to: CGFloat(level) / 100)
                .stroke(color, style: StrokeStyle(lineWidth: 5.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: -1) {
                if charging {
                    Image(systemName: "bolt.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(color)
                }
                Text("\(level)%")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
        }
        .frame(width: 54, height: 54)
    }
}

struct AppIconView: View {
    let icon: NSImage?
    let size: CGFloat

    var body: some View {
        if let icon {
            Image(nsImage: icon).resizable().frame(width: size, height: size)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                    .fill(LinearGradient(colors: [Color(white: 0.3), Color(white: 0.18)],
                                         startPoint: .top, endPoint: .bottom))
                Image(systemName: "bell.fill")
                    .font(.system(size: size * 0.42))
                    .foregroundStyle(.white)
            }
            .frame(width: size, height: size)
        }
    }
}

struct ArtworkView: View {
    let image: NSImage?
    let size: CGFloat
    let corner: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    LinearGradient(colors: [Color(white: 0.28), Color(white: 0.16)],
                                   startPoint: .top, endPoint: .bottom)
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.42))
                        .foregroundStyle(.white.opacity(0.75))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}

/// Нажатие как на iOS: кнопка чуть сжимается и подсвечивается.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.86 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

struct ControlButton: View {
    let symbol: String
    let size: CGFloat
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 46, height: 40)
                .background(Circle().fill(.white.opacity(hover ? 0.1 : 0)).frame(width: 44, height: 44))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.15), value: hover)
    }
}

/// Эквалайзер на Core Animation: анимацию крутит система (render server),
/// поэтому приложение не просыпается на каждый кадр и почти не тратит батарею.
struct EqualizerView: NSViewRepresentable {
    let playing: Bool
    var color: Color = .white

    func makeNSView(context: Context) -> EqualizerNSView { EqualizerNSView() }

    func updateNSView(_ view: EqualizerNSView, context: Context) {
        view.update(playing: playing, color: NSColor(color).cgColor)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: EqualizerNSView, context: Context) -> CGSize? {
        EqualizerNSView.size
    }
}

final class EqualizerNSView: NSView {
    static let size = CGSize(width: 22, height: 18)
    private var bars: [CALayer] = []
    private var isPlaying: Bool?
    private let count = 5, barWidth: CGFloat = 2.6, gap: CGFloat = 2.2, maxH: CGFloat = 17, minH: CGFloat = 3

    override init(frame: NSRect) {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        wantsLayer = true
        for i in 0..<count {
            let bar = CALayer()
            bar.cornerRadius = barWidth / 2
            bar.bounds = CGRect(x: 0, y: 0, width: barWidth, height: minH)
            bar.position = CGPoint(x: barWidth / 2 + CGFloat(i) * (barWidth + gap), y: Self.size.height / 2)
            layer?.addSublayer(bar)
            bars.append(bar)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { Self.size }

    func update(playing: Bool, color: CGColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bars.forEach { $0.backgroundColor = color }
        CATransaction.commit()

        guard playing != isPlaying else { return }
        isPlaying = playing

        // Разные «ритмы» для каждой полоски — выглядит как живая звуковая волна.
        let patterns: [[CGFloat]] = [
            [0.3, 0.7, 0.4, 0.9, 0.35, 0.6, 0.3],
            [0.8, 0.4, 1.0, 0.3, 0.9, 0.5, 0.8],
            [0.5, 1.0, 0.35, 0.75, 1.0, 0.45, 0.5],
            [0.9, 0.3, 0.8, 1.0, 0.4, 0.65, 0.9],
            [0.4, 0.75, 0.5, 0.3, 0.8, 0.6, 0.4],
        ]
        for (i, bar) in bars.enumerated() {
            bar.removeAnimation(forKey: "eq")
            guard playing else { continue }
            let anim = CAKeyframeAnimation(keyPath: "bounds.size.height")
            anim.values = patterns[i].map { minH + (maxH - minH) * $0 }
            anim.duration = 1.0 + Double(i) * 0.13
            anim.repeatCount = .infinity
            anim.calculationMode = .cubic
            anim.isRemovedOnCompletion = false
            bar.add(anim, forKey: "eq")
        }
    }
}
