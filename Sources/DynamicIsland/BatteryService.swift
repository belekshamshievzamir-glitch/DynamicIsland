import Foundation
import IOKit.ps

/// Уровень заряда и подключение к сети через IOKit; изменения приходят мгновенно.
final class BatteryService: ObservableObject {
    @Published private(set) var level: Int = 100
    @Published private(set) var isPluggedIn = false
    @Published private(set) var isCharging = false

    /// Вызывается при подключении кабеля питания.
    var onPluggedIn: (() -> Void)?
    /// Заряд опустился до 20% или 10% (без зарядки).
    var onLow: ((Int) -> Void)?
    private var lastWarned = 101

    private var runLoopSource: CFRunLoopSource?

    init() {
        update(initial: true)
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            Unmanaged<BatteryService>.fromOpaque(ctx).takeUnretainedValue().update(initial: false)
        }, context)?.takeRetainedValue() {
            runLoopSource = src
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
        }
    }

    private func update(initial: Bool) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return }

        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  (desc[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType
            else { continue }

            let current = desc[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = desc[kIOPSMaxCapacityKey] as? Int ?? 100
            let plugged = (desc[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            let wasPlugged = isPluggedIn

            level = max > 0 ? Int((Double(current) / Double(max) * 100).rounded()) : current
            isCharging = desc[kIOPSIsChargingKey] as? Bool ?? false
            isPluggedIn = plugged

            if !initial && plugged && !wasPlugged { onPluggedIn?() }

            if plugged {
                lastWarned = 101
            } else if !initial {
                for threshold in [10, 20] where level <= threshold && lastWarned > threshold {
                    lastWarned = threshold
                    onLow?(level)
                    break
                }
            } else {
                lastWarned = level <= 10 ? 10 : (level <= 20 ? 20 : 101)
            }
            return
        }
    }
}
