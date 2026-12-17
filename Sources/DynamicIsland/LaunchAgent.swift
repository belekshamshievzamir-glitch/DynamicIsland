import Foundation

/// Автозапуск через агент launchd (~/Library/LaunchAgents).
///
/// - RunAtLoad: остров стартует при входе в систему.
/// - KeepAlive.SuccessfulExit = false: launchd перезапускает остров только после сбоя.
///   Обычный «Выйти» завершает процесс с кодом 0, поэтому остров не вернётся до следующего входа.
enum LaunchAgent {
    static let label = "local.dynamicisland.app"

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var isEnabled: Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    static func enable() {
        let exec = Bundle.main.executableURL?.path
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Applications/DynamicIsland.app/Contents/MacOS/DynamicIsland").path
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [exec],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "ThrottleInterval": 10,
            "ProcessType": "Interactive",
            "LimitLoadToSessionType": "Aqua",
        ]
        do {
            try FileManager.default.createDirectory(
                at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: plistURL, options: .atomic)
        } catch {
            NSLog("DynamicIsland: failed to enable launch at login: \(error)")
        }
    }

    /// Убирает автозапуск со следующего входа. Текущий остров продолжает работать.
    static func disable() {
        try? FileManager.default.removeItem(at: plistURL)
    }
}
