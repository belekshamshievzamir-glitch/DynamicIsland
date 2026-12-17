import Foundation

/// Включение/выключение функций острова (окно настроек). Всё включено по умолчанию.
enum Feature: String, CaseIterable, Identifiable {
    case notificationsOnlyInIsland = "hideSystemBanners"
    case volumeHUD = "volumeKeysInIsland"
    case brightnessHUD
    case capsLock
    case screenshots
    case downloads
    case downloadsToShelf
    case iPhoneFiles
    case clipboard
    case weather
    case rainAlerts
    case smartClipboard
    case unread
    case network
    case gestures
    case claude
    case fly
    case liquidGlass

    var id: String { rawValue }

    var title: String {
        switch self {
        case .notificationsOnlyInIsland: return "Show notifications only in the island"
        case .volumeHUD: return "Volume HUD (intercept volume keys)"
        case .brightnessHUD: return "Brightness HUD"
        case .capsLock: return "Caps Lock indicator"
        case .screenshots: return "Screenshot preview"
        case .downloads: return "Download progress"
        case .downloadsToShelf: return "Put downloaded files on the shelf"
        case .iPhoneFiles: return "Files from iPhone (via iCloud Drive)"
        case .rainAlerts: return "Rain / snow alert 15–30 min ahead"
        case .smartClipboard: return "Smart clipboard (links, maths, colours, translation…)"
        case .unread: return "Unread counts from the Dock"
        case .network: return "Network: offline / VPN alerts and speed"
        case .clipboard: return "Clipboard history"
        case .weather: return "Weather"
        case .gestures: return "Gestures (swipe = tabs, Option+swipe = tracks, scroll = volume)"
        case .claude: return "Claude Code status"
        case .fly: return "Pixel buddy (click to ask Claude)"
        case .liquidGlass: return "Liquid Glass"
        }
    }

    var isOn: Bool {
        get { UserDefaults.standard.object(forKey: rawValue) as? Bool ?? true }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: rawValue) }
    }
}
