import AppKit
import SwiftUI
import IOBluetooth

/// Короткое событие в острове: «Разблокировано», «AirPods подключены», «Низкий заряд»…
struct IslandActivity: Equatable, Identifiable {
    let id = UUID()
    var icon: String
    var tint: Color
    var title: String
    var detail: String
    var duration: TimeInterval = 2.4
}

/// Системные события без опроса: разблокировка экрана и Bluetooth-устройства.
final class SystemEvents: NSObject {
    var onActivity: ((IslandActivity) -> Void)?

    private let startedAt = Date()
    private var connectNote: IOBluetoothUserNotification?

    func start() {
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(unlocked),
            name: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil
        )
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(locked),
            name: NSNotification.Name("com.apple.screenIsLocked"), object: nil
        )
        connectNote = IOBluetoothDevice.register(forConnectNotifications: self,
                                                 selector: #selector(connected(_:device:)))
    }

    var onUnlock: (() -> Void)?
    /// Подключились/отключились наушники — у macOS своя анимация, острову лучше уступить место.
    var onAudioDevice: (() -> Void)?
    var onLock: (() -> Void)?

    @objc private func unlocked() { onUnlock?() }
    @objc private func locked() { onLock?() }

    @objc private func connected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        device.register(forDisconnectNotification: self, selector: #selector(disconnected(_:device:)))
        // При запуске приходят уведомления об уже подключённых устройствах — их не показываем.
        guard Date().timeIntervalSince(startedAt) > 3 else { return }
        if Self.isAudio(device) { onAudioDevice?(); return }
        onActivity?(IslandActivity(icon: Self.icon(for: device), tint: .islandBlue,
                                   title: device.name ?? "Device", detail: "Connected"))
    }

    @objc private func disconnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        note.unregister()
        if Self.isAudio(device) { onAudioDevice?(); return }
        onActivity?(IslandActivity(icon: Self.icon(for: device), tint: .white.opacity(0.6),
                                   title: device.name ?? "Device", detail: "Disconnected"))
    }

    private static func isAudio(_ device: IOBluetoothDevice) -> Bool {
        let name = (device.name ?? "").lowercased()
        return device.deviceClassMajor == 0x04 || name.contains("airpods") || name.contains("beats")
    }

    private static func icon(for device: IOBluetoothDevice) -> String {
        let name = (device.name ?? "").lowercased()
        if name.contains("airpods max") { return "airpodsmax" }
        if name.contains("airpods pro") { return "airpodspro" }
        if name.contains("airpods") { return "airpods" }
        if name.contains("beats") { return "beats.headphones" }
        switch device.deviceClassMajor {
        case 0x04: return "headphones"                       // аудио
        case 0x05:                                            // периферия
            if name.contains("mouse") || name.contains("мыш") { return "magicmouse.fill" }
            if name.contains("trackpad") { return "rectangle.and.hand.point.up.left.fill" }
            return "keyboard.fill"
        case 0x02: return "iphone"                           // телефон
        default: return "dot.radiowaves.left.and.right"
        }
    }
}

extension Color {
    static let islandBlue = Color(red: 0.25, green: 0.6, blue: 1.0)
    static let islandOrange = Color(red: 1.0, green: 0.6, blue: 0.0)
}
