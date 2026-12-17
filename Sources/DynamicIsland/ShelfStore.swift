import AppKit

/// Полка: файлы, брошенные на вырез. Храним ссылки (файлы не копируем), переживает перезапуск.
final class ShelfStore: ObservableObject {
    @Published private(set) var files: [URL] = []

    private static let key = "shelfFiles"

    init() {
        let paths = UserDefaults.standard.stringArray(forKey: Self.key) ?? []
        files = paths.map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func add(_ urls: [URL]) {
        for u in urls where !files.contains(u) { files.append(u) }
        save()
    }

    func remove(_ url: URL) {
        files.removeAll { $0 == url }
        save()
    }

    func clear() {
        files.removeAll()
        save()
    }

    func airDrop(_ urls: [URL]? = nil) {
        let items = urls ?? files
        guard !items.isEmpty, let service = NSSharingService(named: .sendViaAirDrop) else { return }
        NSApp.activate(ignoringOtherApps: true)
        service.perform(withItems: items)
    }

    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func save() {
        UserDefaults.standard.set(files.map(\.path), forKey: Self.key)
    }

    static func icon(_ url: URL) -> NSImage {
        NSWorkspace.shared.icon(forFile: url.path)
    }
}
