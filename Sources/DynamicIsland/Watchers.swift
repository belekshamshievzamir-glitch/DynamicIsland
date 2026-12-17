import AppKit

// MARK: - Скриншоты

/// Новые снимки экрана — через Spotlight (kMDItemIsScreenCapture), где бы они ни сохранялись.
final class ScreenshotWatcher {
    var onScreenshot: ((URL) -> Void)?

    private let query = NSMetadataQuery()
    private let startedAt = Date()
    private var seen = Set<String>()

    func start() {
        query.predicate = NSPredicate(format: "kMDItemIsScreenCapture == 1")
        query.searchScopes = [NSMetadataQueryUserHomeScope]
        NotificationCenter.default.addObserver(self, selector: #selector(updated(_:)),
                                               name: .NSMetadataQueryDidUpdate, object: query)
        query.start()
    }

    @objc private func updated(_ note: Notification) {
        let added = note.userInfo?[NSMetadataQueryUpdateAddedItemsKey] as? [NSMetadataItem] ?? []
        for item in added {
            guard let path = item.value(forAttribute: NSMetadataItemPathKey) as? String,
                  !seen.contains(path) else { continue }
            seen.insert(path)
            let created = item.value(forAttribute: NSMetadataItemFSCreationDateKey) as? Date ?? Date()
            guard created > startedAt, Date().timeIntervalSince(created) < 20 else { continue }
            guard Feature.screenshots.isOn else { continue }
            onScreenshot?(URL(fileURLWithPath: path))
        }
    }
}

// MARK: - Загрузки

/// Прогресс загрузок в «Загрузках»: Safari, Chrome и Finder публикуют NSProgress для файлов,
/// на него можно подписаться — так же Finder рисует полоски прогресса на иконках.
final class DownloadWatcher: ObservableObject {
    struct Item: Identifiable, Equatable {
        let id: ObjectIdentifier
        var name: String
        var fraction: Double
    }

    @Published private(set) var items: [Item] = []
    var onFinished: ((String) -> Void)?

    private var subscriber: Any?
    private var observations: [ObjectIdentifier: NSKeyValueObservation] = [:]

    var overall: Double {
        guard !items.isEmpty else { return 0 }
        return items.map(\.fraction).reduce(0, +) / Double(items.count)
    }

    func start() {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        subscriber = Progress.addSubscriber(forFileURL: downloads) { [weak self] progress in
            self?.track(progress)
            return { [weak self] in
                DispatchQueue.main.async { self?.finish(progress) }
            }
        }
    }

    private func track(_ p: Progress) {
        let id = ObjectIdentifier(p)
        let url = p.userInfo[.fileURLKey] as? URL
        let name = (url?.lastPathComponent ?? "Download")
            .replacingOccurrences(of: ".download", with: "")
            .replacingOccurrences(of: ".crdownload", with: "")
        DispatchQueue.main.async {
            guard Feature.downloads.isOn else { return }
            self.items.append(Item(id: id, name: name, fraction: p.fractionCompleted))
        }
        observations[id] = p.observe(\.fractionCompleted) { [weak self] p, _ in
            let f = p.fractionCompleted
            DispatchQueue.main.async {
                guard let self, let i = self.items.firstIndex(where: { $0.id == id }) else { return }
                // Не дёргаем интерфейс на каждый байт — шаг 1%.
                if abs(self.items[i].fraction - f) >= 0.01 || f >= 1 { self.items[i].fraction = f }
            }
        }
    }

    private func finish(_ p: Progress) {
        let id = ObjectIdentifier(p)
        observations[id] = nil
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        let item = items.remove(at: i)
        if !p.isCancelled && (p.fractionCompleted >= 0.99 || p.isFinished) {
            onFinished?(item.name)
        }
    }
}

// MARK: - Буфер обмена

/// Последние 10 скопированных текстов. Буфер не присылает событий, поэтому раз в секунду
/// сверяем только счётчик изменений — это дешёвая операция.
final class ClipboardHistory: ObservableObject {
    @Published private(set) var entries: [String] = []

    private var lastCount = NSPasteboard.general.changeCount
    private var timer: Timer?
    private var ignoreNext = false

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.check() }
        timer?.tolerance = 0.5
    }

    private func check() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastCount else { return }
        lastCount = pb.changeCount
        if ignoreNext { ignoreNext = false; return }
        guard Feature.clipboard.isOn,
              // Пароли из менеджеров паролей помечены как скрытые — их не сохраняем.
              !(pb.types ?? []).contains(NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")),
              let s = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !s.isEmpty
        else { return }
        entries.removeAll { $0 == s }
        entries.insert(s, at: 0)
        if entries.count > 10 { entries.removeLast() }
        onNewText?(s)
    }

    /// Новый скопированный текст (не наш собственный) — для «умного буфера».
    var onNewText: ((String) -> Void)?

    func copy(_ s: String) {
        ignoreNext = true
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        entries.removeAll { $0 == s }
        entries.insert(s, at: 0)
    }

    func clear() { entries.removeAll() }
}

// MARK: - Новые файлы в «Загрузках» → на полку

/// Следит за папкой «Загрузки» (событие ядра на запись в папку, без опроса).
/// Когда появляется готовый файл и его размер перестал меняться — отдаёт его.
/// Недокачанные (.download, .crdownload, .part…) и скрытые файлы пропускаем.
final class DownloadsFolderWatcher {
    var onNewFile: ((URL) -> Void)?

    static let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    /// Telegram Desktop сохраняет файлы в свою подпапку внутри «Загрузок».
    static let telegram = downloads.appendingPathComponent("Telegram Desktop")

    /// iCloud Drive — сюда айфон кладёт загрузки Safari и файлы «Сохранить в Файлы».
    static let iCloud = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
    static let iCloudDownloads = iCloud.appendingPathComponent("Downloads")
    /// Своя папка: «Сохранить в Файлы → iCloud Drive → Dynamic Island» на айфоне.
    static let iCloudIsland = iCloud.appendingPathComponent("Dynamic Island")

    private let folder: URL
    private(set) var isRunning = false
    /// Папка в iCloud: сразу просим Мак скачать файл из облака.
    private let isCloud: Bool
    /// Реагировать только на файлы, пришедшие из облака (с айфона), а не созданные на этом Маке.
    private let cloudOriginOnly: Bool

    init(folder: URL = DownloadsFolderWatcher.downloads, cloudOriginOnly: Bool = false) {
        self.folder = folder
        self.isCloud = folder.path.contains("Mobile Documents")
        self.cloudOriginOnly = cloudOriginOnly
    }

    /// Пришёл из облака: на момент появления ещё не скачан (или качается) на этот Мак.
    private static func fromCloud(_ url: URL) -> Bool {
        let v = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsDownloadingKey])
        if v?.ubiquitousItemIsDownloading == true { return true }
        if let st = v?.ubiquitousItemDownloadingStatus, st != .current { return true }
        return false
    }
    private var known = Set<String>()
    private var source: DispatchSourceFileSystemObject?
    private var scanWork: DispatchWorkItem?

    private static let partial: Set<String> = ["download", "crdownload", "part", "partial", "tmp", "opdownload"]

    func start() {
        // Файлы, скачанные за последние 2 минуты (например, пока остров перезапускался),
        // считаем новыми — иначе они «теряются».
        let recent = Date().addingTimeInterval(-120)
        let all = listing()
        known = Set(all.filter { name in
            let attrs = try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)
            let created = attrs?[.creationDate] as? Date ?? .distantPast
            return created < recent
        })
        let fresh = Set(all).subtracting(known)
        if !fresh.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self else { return }
                for name in fresh {
                    let url = self.folder.appendingPathComponent(name)
                    if self.cloudOriginOnly && !Self.fromCloud(url) { continue }
                    if self.isCloud { try? FileManager.default.startDownloadingUbiquitousItem(at: url) }
                    self.waitUntilStable(url, lastSize: -1, tries: 0)
                }
            }
        }
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        isRunning = true
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename], queue: .main)
        src.setEventHandler { [weak self] in self?.scheduleScan() }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
    }

    /// Только готовые файлы: без скрытых, недокачанных и папок.
    private func listing() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { name in
            guard !name.hasPrefix("."), !Self.partial.contains((name as NSString).pathExtension.lowercased()) else { return false }
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path, isDirectory: &isDir)
            return !isDir.boolValue
        }
    }

    /// Появилась ли подпапка (например, Telegram пересоздал свою) — для повторного запуска наблюдателя.
    var onFolderEvent: (() -> Void)?

    private func scheduleScan() {
        onFolderEvent?()
        scanWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.scan() }
        scanWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    private func scan() {
        let now = Set(listing())
        let added = now.subtracting(known)
        known = now
        for name in added {
            let url = folder.appendingPathComponent(name)
            if cloudOriginOnly && !Self.fromCloud(url) { continue }   // сохранили на этом Маке — не показываем
            if isCloud { try? FileManager.default.startDownloadingUbiquitousItem(at: url) }
            waitUntilStable(url, lastSize: -1, tries: 0)
        }
    }

    /// Файл ещё пишется, пока растёт его размер.
    private func waitUntilStable(_ url: URL, lastSize: Int64, tries: Int) {
        guard tries < 40 else { return }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? -2
        guard size != -2 else { return }   // файл исчез
        if size == lastSize {
            if Feature.downloadsToShelf.isOn { onNewFile?(url) }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.waitUntilStable(url, lastSize: size, tries: tries + 1)
        }
    }
}
