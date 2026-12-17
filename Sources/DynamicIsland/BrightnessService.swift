import AppKit

/// Яркость встроенного экрана через приватный DisplayServices.framework.
/// Изменения ловим уведомлением системы (клавиши, Пункт управления, автояркость).
final class BrightnessService: ObservableObject {
    @Published private(set) var level: Float = 0.5

    /// Яркость изменилась пользователем — показать индикатор.
    var onChange: (() -> Void)?

    private typealias GetFn = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetFn = @convention(c) (UInt32, Float) -> Int32
    private typealias RegisterFn = @convention(c) (UInt32, UnsafeMutableRawPointer?, CFNotificationCallback) -> Int32

    private static let lib = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)
    private static func sym<T>(_ n: String, _ t: T.Type) -> T? {
        guard let lib, let p = dlsym(lib, n) else { return nil }
        return unsafeBitCast(p, to: t)
    }
    private let getFn = BrightnessService.sym("DisplayServicesGetBrightness", GetFn.self)
    private let setFn = BrightnessService.sym("DisplayServicesSetBrightness", SetFn.self)
    private let registerFn = BrightnessService.sym("DisplayServicesRegisterForBrightnessChangeNotifications", RegisterFn.self)

    private let display: CGDirectDisplayID
    private var lastShown = Date.distantPast
    private var startedAt = Date()

    var isAvailable: Bool { getFn != nil && setFn != nil }

    init() {
        var ids = [CGDirectDisplayID](repeating: 0, count: 8)
        var count: UInt32 = 0
        CGGetOnlineDisplayList(8, &ids, &count)
        display = ids.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 } ?? CGMainDisplayID()
        read()

        let observer = Unmanaged.passUnretained(self).toOpaque()
        _ = registerFn?(display, observer) { _, observer, _, _, _ in
            guard let observer else { return }
            let me = Unmanaged<BrightnessService>.fromOpaque(observer).takeUnretainedValue()
            DispatchQueue.main.async { me.changed() }
        }
    }

    func set(level v: Float) {
        let v = min(max(v, 0), 1)
        _ = setFn?(display, v)
        level = v
    }

    /// Шаг клавиши — 1/16, как у системы.
    func step(up: Bool) {
        let step: Float = 1.0 / 16.0
        set(level: (level / step).rounded() * step + (up ? step : -step))
        onChange?()
    }

    private func read() {
        var v: Float = 0
        if getFn?(display, &v) == 0 { level = v }
    }

    private func changed() {
        let old = level
        read()
        // Автояркость меняет яркость плавно и часто — показываем только заметные скачки.
        guard Date().timeIntervalSince(startedAt) > 2, abs(level - old) > 0.02 else { return }
        onChange?()
    }
}
