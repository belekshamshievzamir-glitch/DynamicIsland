import AppKit
import Network

// MARK: - Непрочитанное из Дока

/// Красные цифры на иконках в Доке (Telegram 3, Почта 12…) — читаем через Универсальный доступ.
/// Док не присылает событий об изменении значков, поэтому раз в 8 секунд сверяем (дешёвый запрос).
final class UnreadBadges: ObservableObject {
    struct Badge: Identifiable, Equatable {
        let id: String          // путь к приложению
        let name: String
        let label: String       // «3», «12», «•»
        let url: URL?

        var count: Int? { Int(label) }
        var icon: NSImage? { url.map { NSWorkspace.shared.icon(forFile: $0.path) } }
    }

    @Published private(set) var badges: [Badge] = []
    /// Непрочитанных стало больше: (значок, на сколько выросло).
    var onIncrease: ((Badge, Int) -> Void)?

    private var timer: Timer?
    private var first = true

    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 8, repeats: true) { [weak self] _ in self?.refresh() }
        timer?.tolerance = 3
    }

    private func refresh() {
        guard Feature.unread.isOn, AXIsProcessTrusted(),
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        else { if !badges.isEmpty { badges = [] }; return }

        let app = AXUIElementCreateApplication(dock.processIdentifier)
        var found: [Badge] = []
        for list in (NotificationWatcher.attr(app, kAXChildrenAttribute) as [AXUIElement]?) ?? [] {
            for item in (NotificationWatcher.attr(list, kAXChildrenAttribute) as [AXUIElement]?) ?? [] {
                guard let label: String = NotificationWatcher.attr(item, "AXStatusLabel"), !label.isEmpty else { continue }
                let name: String = NotificationWatcher.attr(item, kAXTitleAttribute) ?? "App"
                let url: URL? = (NotificationWatcher.attr(item, kAXURLAttribute) as NSURL?) as URL?
                found.append(Badge(id: url?.path ?? name, name: name, label: label, url: url))
            }
        }

        if DebugSnapshot.enabled {
            var items = 0
            for list in (NotificationWatcher.attr(app, kAXChildrenAttribute) as [AXUIElement]?) ?? [] {
                items += ((NotificationWatcher.attr(list, kAXChildrenAttribute) as [AXUIElement]?) ?? []).count
            }
            let line = "\(Date()) dock items=\(items) badges=\(found.map { "\($0.name)=\($0.label)" })\n"
            let url = DebugSnapshot.dir.appendingPathComponent("unread.log")
            if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close() }
            else { try? line.write(to: url, atomically: true, encoding: .utf8) }
        }
        if !first {
            for b in found {
                let old = badges.first { $0.id == b.id }?.count ?? 0
                if let n = b.count, n > old { onIncrease?(b, n - old) }
            }
        }
        first = false
        if found != badges { badges = found }
    }

    func open(_ b: Badge) {
        if let u = b.url { NSWorkspace.shared.openApplication(at: u, configuration: .init()) }
    }
}

// MARK: - Сеть

/// Интернет и VPN: события от системы (NWPathMonitor), без опроса.
/// Скорость считаем только пока раскрыт остров (раз в секунду по счётчикам интерфейсов).
final class NetworkMonitor: ObservableObject {
    enum Event { case offline, online, vpnOn, vpnOff }

    @Published private(set) var online = true
    @Published private(set) var wifi = false
    @Published private(set) var vpn = false
    @Published private(set) var down: Double = 0   // байт/с
    @Published private(set) var up: Double = 0

    var onEvent: ((Event) -> Void)?

    private let monitor = NWPathMonitor()
    private var started = false
    private var sampler: Timer?
    private var last: (rx: UInt64, tx: UInt64, at: Date)?

    func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async { self?.update(path) }
        }
        monitor.start(queue: .global(qos: .utility))
    }

    private func update(_ path: NWPath) {
        let nowOnline = path.status == .satisfied
        let nowVPN = Self.vpnActive()
        wifi = path.usesInterfaceType(.wifi)
        if started && Feature.network.isOn {
            if nowOnline != online { onEvent?(nowOnline ? .online : .offline) }
            else if nowOnline && nowVPN != vpn { onEvent?(nowVPN ? .vpnOn : .vpnOff) }
        }
        online = nowOnline
        vpn = nowVPN
        started = true
    }

    /// VPN добавляет свои «scoped» настройки прокси на интерфейсах utun/ipsec/ppp/tap/tun.
    static func vpnActive() -> Bool {
        guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any],
              let scoped = settings["__SCOPED__"] as? [String: Any] else { return false }
        return scoped.keys.contains { k in ["utun", "ipsec", "ppp", "tap", "tun"].contains { k.hasPrefix($0) } }
    }

    // MARK: Скорость

    func startSampling() {
        guard sampler == nil else { return }
        last = Self.counters().map { ($0.rx, $0.tx, Date()) }
        sampler = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.sample() }
    }

    func stopSampling() {
        sampler?.invalidate()
        sampler = nil
        last = nil
    }

    private func sample() {
        guard let now = Self.counters(), let prev = last else { return }
        let dt = Date().timeIntervalSince(prev.at)
        guard dt > 0.2 else { return }
        // Счётчики 32-битные и иногда обнуляются — отрицательную разницу пропускаем.
        if now.rx >= prev.rx { down = Double(now.rx - prev.rx) / dt }
        if now.tx >= prev.tx { up = Double(now.tx - prev.tx) / dt }
        last = (now.rx, now.tx, Date())
    }

    /// Сумма принятых/отправленных байт по всем физическим интерфейсам (без lo0 и виртуальных).
    private static func counters() -> (rx: UInt64, tx: UInt64)? {
        var ptr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ptr) == 0, let first = ptr else { return nil }
        defer { freeifaddrs(ptr) }
        var rx: UInt64 = 0, tx: UInt64 = 0
        var cur: UnsafeMutablePointer<ifaddrs>? = first
        while let p = cur {
            let ifa = p.pointee
            if ifa.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), let data = ifa.ifa_data {
                let name = String(cString: ifa.ifa_name)
                if name.hasPrefix("en") || name.hasPrefix("pdp_ip") {
                    let d = data.assumingMemoryBound(to: if_data.self).pointee
                    rx += UInt64(d.ifi_ibytes)
                    tx += UInt64(d.ifi_obytes)
                }
            }
            cur = ifa.ifa_next
        }
        return (rx, tx)
    }

    static func format(_ bps: Double) -> String {
        if bps < 1024 { return "\(Int(bps)) B/s" }
        if bps < 1024 * 1024 { return String(format: "%.0f KB/s", bps / 1024) }
        return String(format: "%.1f MB/s", bps / 1024 / 1024)
    }
}
